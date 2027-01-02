import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';
import '../../../core/search/prefix_search.dart';
import '../../../core/diagnostics/emergency_diagnostic_sink.dart';
import '../../connectivity/data/api_task_dispatcher.dart';
import '../../calendar/domain/supplier_invoice_plan.dart';
import '../../calendar/data/calendar_repository.dart'
    show physicalInvoiceGroupId;
import '../../connectivity/domain/api_task_execution_exception.dart';
import '../../warehouse_log/data/warehouse_log_repository.dart';
import '../../warehouse_log/domain/warehouse_log_entry.dart';
import '../../warehouse_journal/data/warehouse_journal_repository.dart';

class PartialReferenceSyncException implements Exception {
  const PartialReferenceSyncException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Durable marker for a new frozen inventory before any POST reservation.
/// It is written/cleared in the same DB transactions as the actual phase changes.
const inventoryPreflightPending =
    'Подготовка инвентаризации: создание документа ещё не начато.';

class ReferenceDataRepository {
  ReferenceDataRepository({
    required this.database,
    required this.api,
    this.warehouseLog,
    this.warehouseJournal,
  });
  final AppDatabase database;
  final ApiTaskDispatcher api;
  final WarehouseLogRepository? warehouseLog;
  final WarehouseJournalRepository? warehouseJournal;
  Future<void>? _productSyncFuture;
  Future<void>? _warehouseSyncFuture;
  Future<void>? _organizationSyncFuture;
  final Map<int, Future<void>> _inventorySyncs = {};
  final Set<String> _inventoryPositionEdits = {};
  Future<Database> get _db => database.database;

  String _newInventoryUid() {
    final random = math.Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20, 32)}';
  }

  Future<T> _guard<T>(
    String component,
    String code,
    Future<T> Function() action,
  ) async {
    try {
      return await action();
    } catch (error) {
      await _recordError(component, code, error);
      rethrow;
    }
  }

  Future<void> _recordError(String component, String code, Object error) async {
    final apiError = error is ApiTaskExecutionException ? error : null;
    final errorCode = code;
    final details = <String>[
      'Тип исключения: ${error.runtimeType}',
      if (apiError == null)
        'Подробности: ${sanitizeDiagnosticText(error.toString())}',
      if (apiError?.taskId != null) 'Задача: ${apiError!.taskId}',
      if (apiError?.attemptNumber != null)
        'Попытка: ${apiError!.attemptNumber}',
      if (apiError?.httpStatusCode != null) 'HTTP: ${apiError!.httpStatusCode}',
      if (apiError?.safeErrorCode != null)
        'Код API: ${apiError!.safeErrorCode}',
      if (apiError?.safeErrorMessage != null)
        'Сообщение API: ${apiError!.safeErrorMessage}',
      if (apiError?.response != null)
        'Фрагмент ответа API: ${jsonEncode(apiError!.response)}',
    ];
    final entry = WarehouseLogEntry(
      timestamp: DateTime.now(),
      level: WarehouseLogLevel.error,
      type: WarehouseLogEventType.syncFailed,
      description: 'Не удалось выполнить операцию справочника: $component.',
      component: component,
      errorCode: errorCode,
      httpStatusCode: apiError?.httpStatusCode,
      apiErrorCode: apiError?.safeErrorCode,
      taskId: apiError?.taskId?.toString(),
      attemptNumber: apiError?.attemptNumber,
      recommendedAction: apiError?.httpStatusCode == 403
          ? 'Проверьте права Access Token на чтение справочника «$component» в МойСклад.'
          : apiError?.httpStatusCode == 404
          ? 'Проверьте доступность endpoint организаций и версию API.'
          : 'Проверьте подробности ответа API и локальной базы данных; повторите действие после устранения причины.',
      technicalDetails: details.join('; '),
    );
    try {
      if (warehouseLog == null) {
        await EmergencyDiagnosticSink.record(component, error);
      } else {
        await warehouseLog!.append(entry);
      }
    } catch (journalError) {
      await EmergencyDiagnosticSink.record('$component.journal', journalError);
    }
  }

  Future<List<Map<String, dynamic>>> _all(
    String path,
    String type,
    String queue, {
    String? filter,
    Map<String, String> extraQuery = const {},
  }) async {
    const limit = 100;
    var offset = 0;
    final result = <Map<String, dynamic>>[];
    while (true) {
      final q = <String, String>{'limit': '$limit', 'offset': '$offset'};
      if (filter != null) q['filter'] = filter;
      q.addAll(extraQuery);
      final data = await api.requestGet(
        uid:
            '$type:${filter ?? 'all'}:$offset:${DateTime.now().microsecondsSinceEpoch}',
        type: 'reference_page',
        logicalQueue: queue,
        path: path,
        query: q,
      );
      final rows = data['rows'];
      if (rows is! List) {
        throw const FormatException('В ответе МойСклад отсутствует rows');
      }
      result.addAll(
        rows.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
      );
      final meta = data['meta'];
      final size = meta is Map ? (meta['size'] as num?)?.toInt() : null;
      if (rows.any((row) => row is! Map) ||
          (size != null &&
              rows.length < limit &&
              offset + rows.length < size)) {
        throw const FormatException(
          'Неполная страница МойСклад. Обновление прервано.',
        );
      }
      if (rows.length < limit ||
          (size != null && offset + rows.length >= size)) {
        break;
      }
      offset += rows.length;
    }
    return result;
  }

  /// Routes live reference reads through the shared FIFO API dispatcher.
  Future<List<Map<String, dynamic>>> _allQueued(
    String path, {
    String? filter,
    Map<String, String> extraQuery = const {},
  }) {
    final queue = path.contains('/store') ? 'warehouses' : 'inventory';
    final type = path.endsWith('/positions')
        ? 'inventory_positions'
        : 'inventory_documents';
    return _all(path, type, queue, filter: filter, extraQuery: extraQuery);
  }

  Future<DateTime?> lastProductSync() async {
    final r = await (await _db).query(
      'sync_runs',
      where: "reference_type='products' AND status='succeeded'",
      orderBy: 'finished_at DESC',
      limit: 1,
    );
    if (r.isEmpty || r.first['finished_at'] == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(r.first['finished_at'] as int);
  }

  Future<void> syncProducts() {
    final active = _productSyncFuture;
    if (active != null) return active;
    final future = _syncProductsInternal();
    _productSyncFuture = future;
    return future.whenComplete(() => _productSyncFuture = null);
  }

  Future<void> _syncProductsInternal() async {
    final db = await _db;
    await db.update('sync_runs', {
      'status': 'failed',
      'is_complete': 0,
      'safe_error_code': 'INTERRUPTED_BY_RESTART',
      'safe_error_message': 'Обновление было прервано закрытием приложения.',
    }, where: "reference_type = 'products' AND status = 'running'");
    final started = DateTime.now().millisecondsSinceEpoch;
    final run = await db.insert('sync_runs', {
      'reference_type': 'products',
      'started_at': started,
      'status': 'running',
    });
    Object? stockByStoreError;
    try {
      final rows = <Map<String, dynamic>>[];
      for (final endpoint in ['/entity/product', '/entity/service']) {
        final localKind = endpoint.endsWith('/service') ? 'service' : 'product';
        for (final archived in [false, true]) {
          final fetched = await _all(
            endpoint,
            '${endpoint.split('/').last}_${archived ? 'archive' : 'active'}',
            'catalog',
            filter: 'archived=$archived',
          );
          rows.addAll(fetched.map((row) => {...row, '_local_kind': localKind}));
        }
      }
      final stockRows = await _all(
        '/report/stock/all',
        'product_stock',
        'catalog',
      );
      final stockById = <String, double>{};
      for (final stockRow in stockRows) {
        final meta = stockRow['meta'];
        final href = meta is Map ? meta['href']?.toString() : null;
        final id = href == null
            ? null
            : Uri.tryParse(href)?.pathSegments
                  .where((s) => s.isNotEmpty)
                  .lastOrNull;
        final quantity = (stockRow['quantity'] as num?)?.toDouble();
        if (id != null && quantity != null) stockById[id] = quantity;
      }
      List<Map<String, dynamic>>? stockByStoreRows;
      try {
        stockByStoreRows = await _all(
          '/report/stock/bystore',
          'product_stock_by_store',
          'catalog',
        );
      } catch (error) {
        // Keep the last successful per-warehouse snapshot, but mark this run
        // partial so stale warehouse balances are never presented as refreshed.
        stockByStoreError = error;
      }
      final uomNames = <String, String>{};
      for (final row in rows) {
        final uom = row['uom'];
        if (uom is! Map) continue;
        final directName = uom['name']?.toString().trim();
        if (directName != null && directName.isNotEmpty) continue;
        final meta = uom['meta'];
        final href = meta is Map ? meta['href']?.toString() : null;
        if (href == null) continue;
        final segments = Uri.tryParse(href)?.pathSegments
            .where((segment) => segment.isNotEmpty)
            .toList();
        if (segments == null || segments.isEmpty) continue;
        final uomId = segments.last;
        if (uomNames.containsKey(uomId)) continue;
        try {
          final details = await api.requestGet(
            uid: 'catalog-uom:$uomId:${DateTime.now().microsecondsSinceEpoch}',
            type: 'reference_item',
            logicalQueue: 'catalog',
            path: '/entity/uom/$uomId',
          );
          final name = details['name']?.toString().trim();
          if (name != null && name.isNotEmpty) uomNames[uomId] = name;
        } catch (_) {
          // Missing unit metadata must not abort an otherwise valid catalog sync.
        }
      }
      final normalized = <Map<String, Object?>>[];
      for (final r in rows) {
        if ([
          'BUNDLE',
          'VARIANT',
        ].contains(r['productType']?.toString().toUpperCase())) {
          continue;
        }
        final id = r['id']?.toString(), name = r['name']?.toString().trim();
        if (id == null || name == null || name.isEmpty) continue;
        final uom = r['uom'];
        final service = r['_local_kind'] == 'service';
        normalized.add({
          'moysklad_id': id,
          'name': name,
          'kind': service ? 'service' : 'product',
          'stock': stockById[id] ?? (r['stock'] as num?)?.toDouble() ?? 0,
          'purchase_price': _purchasePriceFromMoySklad(r['buyPrice']),
          'uom_name': uom is Map
              ? (uom['name']?.toString().trim().isNotEmpty == true
                    ? uom['name'].toString().trim()
                    : _uomNameFromHref(uom, uomNames))
              : '\u041d\u0435 \u0443\u043a\u0430\u0437\u0430\u043d\u043e',
          'is_archived': r['archived'] == true ? 1 : 0,
          'raw_sync_json': jsonEncode(r),
        });
      }
      // Deduplicate remote rows before touching SQLite. Apply bounded chunks
      // so a large catalog cannot hold the write lock for one long transaction.
      final uniqueById = <String, Map<String, Object?>>{};
      for (final row in normalized) {
        uniqueById.putIfAbsent(row['moysklad_id'] as String, () => row);
      }
      final uniqueRows = uniqueById.values.toList(growable: false);
      var unarchivedCount = 0;
      const productChunkSize = 250;
      for (
        var offset = 0;
        offset < uniqueRows.length;
        offset += productChunkSize
      ) {
        final chunk = uniqueRows.skip(offset).take(productChunkSize).toList();
        await database.trackedTransaction(
          'Reference sync: products chunk ${offset ~/ productChunkSize + 1}',
          (txn) async {
            final ids = chunk
                .map((row) => row['moysklad_id'] as String)
                .toList(growable: false);
            final existingRows = await txn.query(
              'products',
              columns: ['id', 'moysklad_id', 'relevance_status', 'is_archived'],
              where:
                  'moysklad_id IN (${List.filled(ids.length, '?').join(',')})',
              whereArgs: ids,
            );
            final existingById = {
              for (final row in existingRows) row['moysklad_id'] as String: row,
            };
            final batch = txn.batch();
            for (final row in chunk) {
              final moyskladId = row['moysklad_id'] as String;
              final old = existingById[moyskladId];
              if (old != null &&
                  old['is_archived'] == 1 &&
                  row['is_archived'] == 0) {
                unarchivedCount++;
              }
              final values = <String, Object?>{
                ...row,
                'is_present': 1,
                'last_synced_at': started,
                'relevance_status':
                    row['is_archived'] == 1 ||
                        old == null ||
                        old['is_archived'] == 1
                    ? 'unassigned'
                    : old['relevance_status'],
              };
              if (old == null) {
                batch.insert('products', values);
              } else {
                batch.update(
                  'products',
                  values,
                  where: 'id = ?',
                  whereArgs: [old['id']],
                );
              }
            }
            await batch.commit(noResult: true);
          },
        );
        await Future<void>.delayed(Duration.zero);
      }

      // Build the per-warehouse stock snapshot in a temporary table using
      // bounded writes. Existing stock remains untouched until the complete
      // replacement snapshot is ready.
      var hasStagedStock = false;
      if (stockByStoreRows != null) {
        await db.execute('''
          CREATE TEMP TABLE IF NOT EXISTS _product_warehouse_stock_stage (
            product_id INTEGER NOT NULL,
            warehouse_moysklad_id TEXT NOT NULL,
            warehouse_name TEXT NOT NULL,
            stock REAL NOT NULL,
            updated_at INTEGER NOT NULL,
            PRIMARY KEY(product_id, warehouse_moysklad_id)
          )
        ''');
        await db.delete('_product_warehouse_stock_stage');
        final localProducts = await db.query(
          'products',
          columns: ['id', 'moysklad_id'],
          where: 'last_synced_at=?',
          whereArgs: [started],
        );
        final localProductIds = {
          for (final product in localProducts)
            product['moysklad_id'] as String: product['id'] as int,
        };
        final stockUpdatedAt = DateTime.now().millisecondsSinceEpoch;
        final stagedRows = <Map<String, Object?>>[];
        for (final stockRow in stockByStoreRows) {
          final productMeta = stockRow['meta'];
          final productHref = productMeta is Map
              ? productMeta['href']?.toString()
              : null;
          final productMoyskladId = productHref == null
              ? null
              : Uri.tryParse(productHref)?.pathSegments
                    .where((segment) => segment.isNotEmpty)
                    .lastOrNull;
          final productId = productMoyskladId == null
              ? null
              : localProductIds[productMoyskladId];
          final storeRows = stockRow['stockByStore'];
          if (productId == null || storeRows is! List) continue;
          for (final storeRow in storeRows.whereType<Map>()) {
            final storeMeta = storeRow['meta'];
            final storeHref = storeMeta is Map
                ? storeMeta['href']?.toString()
                : null;
            final storeId = storeHref == null
                ? null
                : Uri.tryParse(storeHref)?.pathSegments
                      .where((segment) => segment.isNotEmpty)
                      .lastOrNull;
            final storeName = storeRow['name']?.toString();
            final quantity = (storeRow['stock'] as num?)?.toDouble();
            if (storeId == null || storeName == null || quantity == null) {
              continue;
            }
            stagedRows.add({
              'product_id': productId,
              'warehouse_moysklad_id': storeId,
              'warehouse_name': storeName,
              'stock': quantity,
              'updated_at': stockUpdatedAt,
            });
          }
        }
        const stockChunkSize = 300;
        for (
          var offset = 0;
          offset < stagedRows.length;
          offset += stockChunkSize
        ) {
          final chunk = stagedRows.skip(offset).take(stockChunkSize);
          await database.trackedTransaction(
            'Reference sync: stage warehouse stock chunk',
            (txn) async {
              final batch = txn.batch();
              for (final row in chunk) {
                batch.insert(
                  '_product_warehouse_stock_stage',
                  row,
                  conflictAlgorithm: ConflictAlgorithm.replace,
                );
              }
              await batch.commit(noResult: true);
            },
          );
          await Future<void>.delayed(Duration.zero);
        }
        hasStagedStock = true;
      }

      await database.trackedTransaction(
        'Reference sync: finalize products and stock',
        (txn) async {
          // Products not seen in this completed snapshot become absent only
          // after every product chunk has been committed successfully.
          await txn.update(
            'products',
            {'is_present': 0},
            where: 'last_synced_at IS NULL OR last_synced_at <> ?',
            whereArgs: [started],
          );
          if (hasStagedStock) {
            await txn.delete('product_warehouse_stock');
            await txn.execute('''
              INSERT INTO product_warehouse_stock
                (product_id,warehouse_moysklad_id,warehouse_name,stock,updated_at)
              SELECT product_id,warehouse_moysklad_id,warehouse_name,stock,updated_at
              FROM _product_warehouse_stock_stage
            ''');
            await txn.delete('_product_warehouse_stock_stage');
          }
          await txn.insert('app_settings', {
            'key': 'products_unarchived_count',
            'value': '$unarchivedCount',
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
          await txn.update(
            'sync_runs',
            {
              'finished_at': DateTime.now().millisecondsSinceEpoch,
              'status': stockByStoreError == null ? 'succeeded' : 'partial',
              'is_complete': stockByStoreError == null ? 1 : 0,
              'safe_error_code': stockByStoreError == null
                  ? null
                  : 'WAREHOUSE_STOCK_REFRESH_FAILED',
              'safe_error_message': stockByStoreError == null ? null : 'Каталог обновлён, но остатки по складам не обновились. Показаны предыдущие данные.',
            },
            where: 'id=?',
            whereArgs: [run],
          );
        },
      );
      if (stockByStoreError != null) {
        await _recordError(
          'Обновление остатков по складам',
          'WAREHOUSE_STOCK_REFRESH_FAILED',
          stockByStoreError,
        );
        throw const PartialReferenceSyncException(
          'Каталог обновлён, но остатки по складам не обновились. Временно показаны предыдущие остатки; проверьте Журнал ошибок.',
        );
      }
    } catch (error) {
      if (error is PartialReferenceSyncException) rethrow;
      await _recordError('Синхронизация товаров', 'PRODUCT_SYNC_FAILED', error);
      await db.update(
        'sync_runs',
        {
          'finished_at': DateTime.now().millisecondsSinceEpoch,
          'status': 'failed',
          'is_complete': 0,
          'safe_error_code': 'PRODUCT_SYNC_FAILED',
          'safe_error_message':
              'Не удалось полностью загрузить каталог товаров.',
        },
        where: 'id=?',
        whereArgs: [run],
      );
      rethrow;
    }
  }

  double? _purchasePriceFromMoySklad(Object? raw) {
    if (raw is! Map) return null;
    final value = raw['value'];
    if (value is! num || !value.isFinite || value < 0) return null;
    return value / 100;
  }

  String _uomNameFromHref(Map uom, Map<String, String> names) {
    final meta = uom['meta'];
    final href = meta is Map ? meta['href']?.toString() : null;
    if (href == null) {
      return '\u041d\u0435 \u0443\u043a\u0430\u0437\u0430\u043d\u043e';
    }
    final segments = Uri.tryParse(href)?.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments == null || segments.isEmpty) {
      return '\u041d\u0435 \u0443\u043a\u0430\u0437\u0430\u043d\u043e';
    }
    return names[segments.last] ??
        '\u041d\u0435 \u0443\u043a\u0430\u0437\u0430\u043d\u043e';
  }

  Future<int> consumeUnarchivedProductCount() async {
    final db = await _db;
    final rows = await db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: ['products_unarchived_count'],
      limit: 1,
    );
    final count = rows.isEmpty
        ? 0
        : int.tryParse(rows.first['value'] as String) ?? 0;
    await db.insert('app_settings', {
      'key': 'products_unarchived_count',
      'value': '0',
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return count;
  }

  Future<List<Map<String, Object?>>> products({
    String search = '',
    String? status,
    String? operationFilter,
    bool archived = false,
    String? warehouseMoyskladId,
  }) async {
    final clauses = <String>['p.is_archived=?', 'p.is_present=1'];
    final args = <Object?>[archived ? 1 : 0];
    if (status != null) {
      clauses.add('p.relevance_status=?');
      args.add(status);
    }
    if (operationFilter != null) {
      const operationColumns = {
        'purchase': 'p.is_purchase',
        'order': 'p.is_order',
        'transfer': 'p.is_transfer',
      };
      final column = operationColumns[operationFilter];
      if (column == null) throw ArgumentError.value(operationFilter);
      clauses.add('$column=1');
    }
    if (warehouseMoyskladId != null) {
      clauses.add('''
        (
          EXISTS (
            SELECT 1
            FROM product_storage_assignments psa2
            JOIN storage_locations sl2
              ON sl2.id=psa2.storage_location_id AND sl2.is_active=1
            JOIN warehouses w2 ON w2.id=psa2.warehouse_id
            WHERE psa2.product_id=p.id AND w2.moysklad_id=?
          )
          OR (
            NOT EXISTS (
              SELECT 1
              FROM product_storage_assignments psa3
              JOIN storage_locations sl3
                ON sl3.id=psa3.storage_location_id AND sl3.is_active=1
              WHERE psa3.product_id=p.id
            )
            AND EXISTS (
              SELECT 1
              FROM product_warehouse_stock pws2
              WHERE pws2.product_id=p.id
                AND pws2.warehouse_moysklad_id=?
            )
          )
        )
      ''');
      args
        ..add(warehouseMoyskladId)
        ..add(warehouseMoyskladId);
    }
    final rows = await (await _db).rawQuery(
      '''SELECT p.*,s.id AS supplier_id,s.name AS supplier_name,s.phone AS supplier_phone FROM products p LEFT JOIN product_supplier_assignments psa ON psa.product_id=p.id LEFT JOIN suppliers s ON s.id=psa.supplier_id WHERE ${clauses.join(' AND ')} ORDER BY CASE p.relevance_status WHEN 'unassigned' THEN 0 WHEN 'relevant' THEN 1 ELSE 2 END,p.name COLLATE NOCASE''',
      args,
    );
    final query = PrefixSearch(search);
    return query.isEmpty ? rows : rows.where(query.matchesReference).toList();
  }

  /// Fetches live MoySklad documents without persisting their content locally.
  Future<List<Map<String, dynamic>>> moySkladInventories() => _allQueued(
    '/entity/inventory',
    extraQuery: const {
      'expand': 'organization,store,state',
      'order': 'moment,desc',
    },
  );

  /// Positions are fetched on demand and never enter the local task database.
  Future<List<Map<String, dynamic>>> moySkladInventoryPositions(
    String inventoryId,
  ) => _allQueued(
    '/entity/inventory/$inventoryId/positions',
    extraQuery: const {'expand': 'assortment'},
  );

  Future<void> updateMoySkladInventoryPosition({
    required String inventoryId,
    required String positionId,
    required String productName,
    required double quantity,
    required String documentName,
    double? expectedQuantity,
    String? expectedProductId,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(inventoryId) ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(positionId) ||
        !quantity.isFinite ||
        quantity < 0 ||
        expectedQuantity == null ||
        !expectedQuantity.isFinite ||
        expectedQuantity < 0 ||
        expectedProductId == null ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(expectedProductId))
      throw StateError(
        'Обновите документ и фактическое количество перед изменением.',
      );
    final key = '$inventoryId:$positionId';
    if (!_inventoryPositionEdits.add(key))
      throw StateError('Изменение этой позиции уже выполняется.');
    try {
      final verify = await api.inventoryTokenVerifier();
      final db = await _db;
      if ((await db.query(
        'inventory_sessions',
        where: "moysklad_id=? AND status!='completed'",
        whereArgs: [inventoryId],
      )).isNotEmpty)
        throw StateError('Сначала завершите сверку локальной инвентаризации.');
      final baseUid = 'inventory-position-update:$key';
      final path = '/entity/inventory/$inventoryId/positions/$positionId';
      Future<Map<String, Object?>> read(
        String path, {
        Map<String, String> query = const {},
      }) => _inventoryGet(
        'inventory-position-verify:$key:${DateTime.now().microsecondsSinceEpoch}',
        'inventory_position_verify',
        path,
        verify,
        query: query,
      );
      final header = await read('/entity/inventory/$inventoryId');
      bool noLinks(Object? value) {
        if (value is List) return value.isEmpty;
        if (value is! Map) return false;
        final meta = value['meta'];
        final size = meta is Map ? meta['size'] : null;
        final rows = value['rows'];
        if (size != null && size != 0 ||
            rows != null && (rows is! List || rows.isNotEmpty))
          return false;
        return size == 0 || rows is List && rows.isEmpty;
      }

      if (header['id'] != inventoryId ||
          (header.containsKey('enters') && !noLinks(header['enters'])) ||
          (header.containsKey('losses') && !noLinks(header['losses'])))
        throw StateError(
          'Не удалось подтвердить отсутствие связанных оприходований или списаний. Редактирование заблокировано.',
        );
      final position = await read(path);
      final old = position['quantity'];
      if (position['id'] != positionId ||
          old is! num ||
          !old.isFinite ||
          old < 0 ||
          position['pack'] != null ||
          (position['things'] != null &&
              !(position['things'] is List &&
                  (position['things'] as List).isEmpty)) ||
          _inventoryMetaId(position['assortment'], 'product') !=
              expectedProductId)
        throw StateError(
          'Не удалось подтвердить позицию или основную единицу.',
        );
      final assortment = position['assortment'];
      final uom = assortment is Map ? assortment['uom'] : null;
      var unit = uom is Map ? uom['name'] : null;
      if (unit == null) {
        final productId = _inventoryMetaId(assortment, 'product');
        final product = await read(
          '/entity/product/$productId',
          query: {'expand': 'uom'},
        );
        final remoteUom = product['uom'];
        if (product['id'] != productId || remoteUom is! Map)
          throw StateError('Не удалось подтвердить основную единицу товара.');
        unit = remoteUom['name'];
      }
      _validateInventoryQuantity({'uom_name_snapshot': unit}, quantity);
      final tasks = await _inventoryTaskRows(
        db,
        'inventory_position_update',
        baseUid,
      );
      final active = tasks
          .where(
            (r) => const {
              'pending',
              'running',
              'retry_wait',
              'uncertain',
            }.contains(r['status']),
          )
          .toList();
      if (active.isNotEmpty) {
        final previous = active.singleOrNull;
        if (previous == null || previous['status'] != 'uncertain')
          throw StateError('Предыдущее изменение ещё не завершено.');
        final req = jsonDecode(previous['request_json'] as String);
        final oldTarget = req is Map && req['body'] is Map
            ? (req['body'] as Map)['quantity']
            : null;
        if (req is! Map ||
            req['path'] != path ||
            oldTarget is! num ||
            old != oldTarget)
          throw StateError(
            'Результат предыдущего изменения неизвестен. Повторная отправка запрещена.',
          );
        await verify();
        await api.repository.confirmInventoryPositionReadback(
          previous['id'] as int,
          old.toDouble(),
          path,
        );
        if (quantity != old)
          throw StateError(
            'Предыдущее изменение подтверждено. Обновите документ перед новым изменением.',
          );
        return;
      }
      if (old != expectedQuantity)
        throw StateError(
          'Фактическое количество в МойСклад изменилось. Обновите документ.',
        );
      if (old == quantity) return;
      final uid = '$baseUid:${DateTime.now().microsecondsSinceEpoch}';
      await _inventoryPut(uid, 'inventory_position_update', path, {
        'quantity': quantity,
      }, verify);
      try {
        final check = await read(path);
        if (check['id'] != positionId ||
            check['quantity'] != quantity ||
            _inventoryMetaId(check['assortment'], 'product') !=
                expectedProductId)
          throw StateError(
            'Не удалось подтвердить новое количество в МойСклад. Повторная отправка запрещена.',
          );
      } catch (_) {
        await api.repository.markInventoryPositionUnverified(uid);
        rethrow;
      }
      final localSessions = await (await _db).query(
        'inventory_sessions',
        columns: ['session_uid'],
        where: 'moysklad_id = ?',
        whereArgs: [inventoryId],
        limit: 1,
      );
      final journalUid = localSessions.isEmpty
          ? 'moysklad-inventory:$inventoryId'
          : 'inventory:${localSessions.single['session_uid']}';
      await warehouseJournal?.recordInventoryEvent(
        entryUid: journalUid,
        summary: documentName,
        state: 'updated',
        eventType: 'position_updated',
        message:
            'Изменена позиция «$productName»: фактическое количество $quantity',
        snapshot: {
          'moysklad_inventory_id': inventoryId,
          'position_id': positionId,
          'product_name': productName,
          'quantity': quantity,
        },
      );
    } finally {
      _inventoryPositionEdits.remove(key);
    }
  }

  Future<List<Map<String, Object?>>> inventorySessions() async {
    return (await _db).query(
      'inventory_sessions',
      orderBy: 'CASE status WHEN \'draft\' THEN 0 WHEN \'sync_failed\' THEN 1 WHEN \'syncing\' THEN 2 ELSE 3 END, updated_at DESC',
    );
  }

  Future<void> deleteInventoryDraft(int sessionId) async {
    final db = await _db;
    final session = await database.runTransaction(db, (txn) async {
      final rows = await txn.query(
        'inventory_sessions',
        where: "id=? AND status='draft'",
        whereArgs: [sessionId],
      );
      if (rows.isEmpty)
        throw StateError(
          'Удалить можно только локальный черновик инвентаризации.',
        );
      await txn.delete(
        'inventory_sessions',
        where: "id=? AND status='draft'",
        whereArgs: [sessionId],
      );
      return rows.single;
    });
    await warehouseJournal?.recordInventoryEvent(
      entryUid: 'inventory:${session['session_uid']}',
      summary: 'Инвентаризация • ${session['warehouse_name_snapshot']}',
      state: 'cancelled',
      eventType: 'draft_deleted',
      message: 'Локальный черновик инвентаризации удалён',
      snapshot: {
        'organization': session['organization_name_snapshot'],
        'warehouse': session['warehouse_name_snapshot'],
      },
    );
  }

  Future<List<Map<String, Object?>>> inventoryLines(int sessionId) async {
    // Locations are current local reference data, not a stored line snapshot.
    // Keep every original draft line, including products later reassigned or
    // removed from the selected warehouse, without changing its saved count.
    return (await _db).rawQuery(
      '''
      SELECT l.*, sl.name AS storage_location_name
      FROM inventory_lines l
      JOIN inventory_sessions s ON s.id=l.session_id
      LEFT JOIN product_storage_assignments psa
        ON psa.product_id=l.product_id AND psa.warehouse_id=s.warehouse_id
      LEFT JOIN storage_locations sl
        ON sl.id=psa.storage_location_id AND sl.warehouse_id=s.warehouse_id
        AND sl.is_active=1
      WHERE l.session_id=?
      ORDER BY l.sort_order
      ''',
      [sessionId],
    );
  }

  Future<int> createInventoryDraft({
    required int organizationId,
    required int warehouseId,
    required Iterable<int> storageLocationIds,
  }) async {
    final db = await _db;
    final selectedIds = storageLocationIds.toSet().toList()..sort();
    final organizationRows = await db.query(
      'organizations',
      where: 'id=? AND is_present=1 AND is_archived=0',
      whereArgs: [organizationId],
      limit: 1,
    );
    final warehouseRows = await db.query(
      'warehouses',
      where: 'id=? AND is_present=1 AND is_archived=0',
      whereArgs: [warehouseId],
      limit: 1,
    );
    if (organizationRows.isEmpty || warehouseRows.isEmpty) {
      throw StateError(
        'Организация или склад больше недоступны. Обновите справочники.',
      );
    }
    final organization = organizationRows.first;
    final warehouse = warehouseRows.first;
    final locations = await db.query(
      'storage_locations',
      where: 'warehouse_id=? AND is_active=1',
      whereArgs: [warehouseId],
      orderBy: 'sort_order,name COLLATE NOCASE',
    );
    final validIds = locations.map((row) => row['id'] as int).toSet();
    if (selectedIds.any((id) => !validIds.contains(id))) {
      throw StateError('Список мест хранения изменился. Обновите экран.');
    }
    if (locations.isEmpty) {
      throw StateError('На выбранном складе нет активных мест хранения.');
    }
    final locationFilter = selectedIds.isEmpty
        ? ''
        : ' AND psa.storage_location_id IN (${List.filled(selectedIds.length, '?').join(',')})';
    final products = await db.rawQuery(
      '''
      SELECT p.id AS product_id,p.moysklad_id,p.kind,p.name,p.uom_name,
             pws.stock AS expected_stock,psa.storage_location_id,sl.name AS location_name
      FROM product_storage_assignments psa
      JOIN products p ON p.id=psa.product_id
      JOIN storage_locations sl ON sl.id=psa.storage_location_id
      LEFT JOIN product_warehouse_stock pws
        ON pws.product_id=p.id AND pws.warehouse_moysklad_id=?
      WHERE psa.warehouse_id=? AND sl.warehouse_id=psa.warehouse_id AND sl.is_active=1
        AND p.is_archived=0 AND p.is_present=1 AND p.kind='product'
        AND p.relevance_status='relevant'
        $locationFilter
      ORDER BY sl.sort_order,sl.name COLLATE NOCASE,p.name COLLATE NOCASE
      ''',
      [warehouse['moysklad_id'], warehouseId, ...selectedIds],
    );
    if (products.isEmpty) {
      throw StateError('В выбранных местах хранения нет назначенных товаров.');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final uid = _newInventoryUid();
    return database
        .runTransaction(db, (txn) async {
          final sessionId = await txn.insert('inventory_sessions', {
            'session_uid': uid,
            'organization_id': organizationId,
            'organization_moysklad_id_snapshot': organization['moysklad_id'],
            'organization_name_snapshot': organization['name'],
            'warehouse_id': warehouseId,
            'warehouse_moysklad_id_snapshot': warehouse['moysklad_id'],
            'warehouse_name_snapshot': warehouse['name'],
            'selected_location_ids_json': jsonEncode(selectedIds),
            'selected_location_names_json': jsonEncode(
              locations
                  .where((location) => selectedIds.contains(location['id']))
                  .map((location) => location['name'] as String)
                  .toList(),
            ),
            'status': 'draft',
            'created_at': now,
            'updated_at': now,
          });
          for (var i = 0; i < products.length; i++) {
            final product = products[i];
            await txn.insert('inventory_lines', {
              'session_id': sessionId,
              'product_id': product['product_id'],
              'product_moysklad_id_snapshot': product['moysklad_id'],
              'product_kind_snapshot': product['kind'],
              'product_name_snapshot': product['name'],
              'uom_name_snapshot': product['uom_name'],
              'expected_stock': product['expected_stock'],
              'actual_quantity': null,
              'include_in_inventory': 1,
              'sort_order': i,
            });
          }
          return sessionId;
        })
        .then((sessionId) async {
          await warehouseJournal?.recordInventoryEvent(
            entryUid: 'inventory:$uid',
            summary: 'Инвентаризация • ${warehouse['name']}',
            state: 'draft',
            eventType: 'draft_created',
            message: 'Создан локальный черновик инвентаризации',
            snapshot: {
              'session_uid': uid,
              'organization': organization['name'],
              'warehouse': warehouse['name'],
              'products_count': products.length,
            },
          );
          return sessionId;
        });
  }

  /// Atomic local count updates from one explicitly parsed voice phrase.
  /// A completed/syncing session, changed row, or cancelled route rolls back
  /// the whole phrase. The operation never creates a remote document.
  Future<void> saveVoiceInventoryCounts({
    required int sessionId,
    required List<({int lineId, double quantity, String unit})> values,
    required bool Function() stillValid,
  }) async {
    final db = await _db;
    await database.runTransaction(db, (txn) async {
      if (!stillValid()) throw StateError('Команда отменена.');
      final session = await txn.query(
        'inventory_sessions',
        where: "id=? AND status='draft'",
        whereArgs: [sessionId],
        limit: 1,
      );
      if (session.length != 1)
        throw StateError('Изменять можно только черновик инвентаризации.');
      final seen = <int>{};
      for (final value in values) {
        if (!stillValid()) throw StateError('Команда отменена.');
        if (!seen.add(value.lineId) ||
            !value.quantity.isFinite ||
            value.quantity < 0)
          throw StateError('Некорректное количество.');
        final rows = await txn.query(
          'inventory_lines',
          where: 'id=? AND session_id=?',
          whereArgs: [value.lineId, sessionId],
        );
        if (rows.length != 1 || rows.single['uom_name_snapshot'] != value.unit)
          throw StateError('Товар или единица изменились.');
        _validateInventoryQuantity(rows.single, value.quantity);
        if (!stillValid()) throw StateError('Команда отменена.');
        await txn.update(
          'inventory_lines',
          {
            'actual_quantity': value.quantity,
            'include_in_inventory': 1,
            'counted_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: 'id=? AND session_id=?',
          whereArgs: [value.lineId, sessionId],
        );
      }
      if (!stillValid()) throw StateError('Команда отменена.');
      await txn.update(
        'inventory_sessions',
        {'updated_at': DateTime.now().millisecondsSinceEpoch},
        where: 'id=?',
        whereArgs: [sessionId],
      );
      if (!stillValid()) throw StateError('Команда отменена.');
    });
  }

  Future<void> saveInventoryCount(int lineId, double? quantity) async {
    if (quantity != null && (!quantity.isFinite || quantity < 0)) {
      throw ArgumentError.value(
        quantity,
        'quantity',
        'Количество должно быть неотрицательным',
      );
    }
    final db = await _db;
    await database.runTransaction(db, (txn) async {
      final line = (await txn.rawQuery(
        "SELECT l.* FROM inventory_lines l JOIN inventory_sessions s ON s.id=l.session_id WHERE l.id=? AND s.status='draft'",
        [lineId],
      )).firstOrNull;
      if (line == null)
        throw StateError('Изменять можно только черновик инвентаризации.');
      if (quantity != null) _validateInventoryQuantity(line, quantity);
      await txn.update(
        'inventory_lines',
        {
          'actual_quantity': quantity,
          'include_in_inventory': 1,
          'counted_at': quantity == null
              ? null
              : DateTime.now().millisecondsSinceEpoch,
        },
        where: 'id=?',
        whereArgs: [lineId],
      );
      await txn.update(
        'inventory_sessions',
        {'updated_at': DateTime.now().millisecondsSinceEpoch},
        where: 'id=?',
        whereArgs: [line['session_id']],
      );
    });
  }

  static void _validateInventoryQuantity(
    Map<String, Object?> line,
    num quantity,
  ) {
    if (!quantity.isFinite || quantity < 0)
      throw StateError('Количество должно быть неотрицательным числом.');
    final unit = line['uom_name_snapshot']?.toString().trim().toLowerCase();
    if (unit == null || unit.isEmpty || unit == 'не указано')
      throw StateError('Не указана единица товара.');
  }

  Future<void> resolveSkippedInventoryLines(
    int sessionId, {
    required Set<int> zeroLineIds,
  }) async {
    final db = await _db;
    await database.runTransaction(db, (txn) async {
      await _resolveInventorySkipped(txn, sessionId, zeroLineIds);
    });
  }

  Future<void> _resolveInventorySkipped(
    Transaction txn,
    int sessionId,
    Set<int> zeroLineIds, {
    Set<int>? expectedSkippedLineIds,
  }) async {
    if ((await txn.query(
      'inventory_sessions',
      where: "id=? AND status='draft'",
      whereArgs: [sessionId],
    )).isEmpty) {
      throw StateError('Изменять можно только черновик инвентаризации.');
    }
    final skipped = await txn.query(
      'inventory_lines',
      columns: ['id'],
      where:
          'session_id=? AND actual_quantity IS NULL AND include_in_inventory=1',
      whereArgs: [sessionId],
    );
    final skippedIds = skipped.map((r) => r['id'] as int).toSet();
    if (zeroLineIds.difference(skippedIds).isNotEmpty ||
        (expectedSkippedLineIds != null &&
            (expectedSkippedLineIds.length != skippedIds.length ||
                !expectedSkippedLineIds.containsAll(skippedIds)))) {
      throw StateError(
        'Список пропущенных товаров изменился. Обновите инвентаризацию.',
      );
    }
    for (final id in skippedIds) {
      final zero = zeroLineIds.contains(id);
      await txn.update(
        'inventory_lines',
        {
          'actual_quantity': zero ? 0 : null,
          'include_in_inventory': zero ? 1 : 0,
          'counted_at': zero ? DateTime.now().millisecondsSinceEpoch : null,
        },
        where: 'id=? AND session_id=?',
        whereArgs: [id, sessionId],
      );
    }
    await txn.update(
      'inventory_sessions',
      {'updated_at': DateTime.now().millisecondsSinceEpoch},
      where: 'id=?',
      whereArgs: [sessionId],
    );
  }

  Future<void> syncInventorySession(
    int sessionId, {
    Set<int>? zeroLineIds,
    Set<int>? expectedSkippedLineIds,
  }) {
    final active = _inventorySyncs[sessionId];
    if (active != null) return active;
    final future = _syncInventorySession(
      sessionId,
      zeroLineIds: zeroLineIds == null ? null : Set.of(zeroLineIds),
      expectedSkippedLineIds: expectedSkippedLineIds == null
          ? null
          : Set.of(expectedSkippedLineIds),
    );
    _inventorySyncs[sessionId] = future;
    return future.whenComplete(() => _inventorySyncs.remove(sessionId));
  }

  Future<List<Map<String, Object?>>> _inventoryTaskRows(
    Database db,
    String type,
    String baseUid,
  ) => db.query(
    'api_tasks',
    where: 'task_type=? AND (task_uid=? OR substr(task_uid,1,?)=?)',
    whereArgs: [type, baseUid, baseUid.length + 1, '$baseUid:'],
    orderBy: 'fifo_sequence',
  );

  Future<bool> _safeInventoryRetry(
    Database db,
    List<Map<String, Object?>> tasks,
  ) async {
    if (tasks.isEmpty) return false;
    for (final task in tasks) {
      final status = task['status'];
      final attempts = await db.query(
        'api_task_attempts',
        where: 'task_id=?',
        whereArgs: [task['id']],
      );
      if (status == 'cancelled' &&
          attempts.isEmpty &&
          task['attempts_count'] == 0)
        continue;
      if (status != 'failed' ||
          attempts.isEmpty ||
          attempts.length != task['attempts_count'])
        return false;
      if (attempts.any(
        (a) =>
            a['outcome'] != 'failed' ||
            (!const {400, 401, 403, 404, 422}.contains(a['http_status_code']) &&
                !const {
                  'UNSUPPORTED_REQUEST',
                  'TOKEN_CHANGED_BEFORE_IO',
                }.contains(a['safe_error_code'])),
      ))
        return false;
    }
    return true;
  }

  static String? _inventoryMetaId(Object? value, String kind) {
    if (value is! Map) return null;
    final meta = value['meta'];
    final uri = Uri.tryParse(meta is Map ? meta['href']?.toString() ?? '' : '');
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'api.moysklad.ru' ||
        uri.pathSegments.length != 6 ||
        uri.pathSegments[3] != 'entity' ||
        uri.pathSegments[4] != kind)
      return null;
    final id = uri.pathSegments.last;
    return RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id) ? id : null;
  }

  Future<Map<String, Object?>> _inventoryGet(
    String uid,
    String type,
    String path,
    Future<void> Function() verify, {
    Map<String, String> query = const {},
  }) => api.inventoryScopedRequest(
    uid,
    verify,
    () => api.requestGet(
      uid: uid,
      type: type,
      logicalQueue: 'inventory',
      path: path,
      query: query,
      timeout: const Duration(seconds: 45),
    ),
  );
  Future<Map<String, Object?>> _inventoryPut(
    String uid,
    String type,
    String path,
    Map<String, Object?> body,
    Future<void> Function() verify,
  ) => api.inventoryScopedRequest(
    uid,
    verify,
    () => api.requestPut(
      uid: uid,
      type: type,
      logicalQueue: 'inventory',
      path: path,
      body: body,
      timeout: const Duration(minutes: 2),
    ),
  );

  Future<Map<String, Object?>?> _lookupInventory(
    Map<String, Object?> session,
    List<Map<String, Object?>> lines,
    Future<void> Function() verifyToken, {
    String? expectedId,
    bool requireCalculated = false,
    Future<void> Function()? onExisting,
  }) async {
    final uid = session['session_uid'];
    await verifyToken();
    final existing = await _inventoryGet(
      'inventory-lookup:$uid:${DateTime.now().microsecondsSinceEpoch}',
      'inventory_lookup',
      '/entity/inventory',
      verifyToken,
      query: {'filter': 'externalCode=LZ-$uid', 'limit': '2'},
    );
    await verifyToken();
    final rows = existing['rows'];
    final meta = existing['meta'];
    final size = meta is Map ? meta['size'] : null;
    if (rows is List && rows.isNotEmpty || size is num && size != 0)
      await onExisting?.call();
    if (rows is! List ||
        rows.length > 1 ||
        (size is num && size != rows.length) ||
        rows.any((x) => x is! Map))
      throw StateError(
        'Не удалось однозначно определить инвентаризацию в МойСклад. Повторная отправка запрещена.',
      );
    if (rows.isEmpty) return null;
    final doc = Map<String, Object?>.from(rows.single as Map);
    final id = doc['id']?.toString();
    if (id == null ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id) ||
        (expectedId != null && expectedId != id) ||
        doc['externalCode'] != 'LZ-$uid' ||
        (doc['syncId'] != null && doc['syncId'] != uid) ||
        _inventoryMetaId(doc['organization'], 'organization') !=
            session['organization_moysklad_id_snapshot'] ||
        _inventoryMetaId(doc['store'], 'store') !=
            session['warehouse_moysklad_id_snapshot'])
      throw StateError(
        'Найденная инвентаризация не совпадает с организацией, складом или номером. Повторная отправка запрещена.',
      );
    final expected = {
      for (final line in lines)
        line['product_moysklad_id_snapshot'].toString():
            line['actual_quantity'] as num,
    };
    final observed = <String>{};
    var offset = 0;
    const limit = 1000;
    while (true) {
      await verifyToken();
      final result = await _inventoryGet(
        'inventory-readback:$uid:${DateTime.now().microsecondsSinceEpoch}:$offset',
        'inventory_positions_verify',
        '/entity/inventory/$id/positions',
        verifyToken,
        query: {'limit': '$limit', 'offset': '$offset'},
      );
      await verifyToken();
      final positions = result['rows'];
      final pageMeta = result['meta'];
      final total = pageMeta is Map ? pageMeta['size'] : null;
      if (positions is! List ||
          (total is num && total != expected.length) ||
          positions.length > limit)
        throw StateError('Не удалось сверить все позиции инвентаризации.');
      for (final raw in positions) {
        if (raw is! Map)
          throw StateError('Некорректная позиция инвентаризации.');
        final product = _inventoryMetaId(raw['assortment'], 'product');
        final amount = raw['quantity'];
        final calculated = raw['calculatedQuantity'];
        if (product == null ||
            !observed.add(product) ||
            !expected.containsKey(product) ||
            amount is! num ||
            !amount.isFinite ||
            amount != expected[product] ||
            (requireCalculated && (calculated is! num || !calculated.isFinite)))
          throw StateError(
            'Фактические количества в МойСклад не совпадают с инвентаризацией.',
          );
      }
      offset += positions.length;
      if (positions.length < limit) break;
      if (total is num && offset == total) break;
      if (offset > expected.length)
        throw StateError('Лишние позиции инвентаризации.');
    }
    if (observed.length != expected.length)
      throw StateError('Не все позиции инвентаризации найдены.');
    return doc;
  }

  Future<void> _syncInventorySession(
    int sessionId, {
    Set<int>? zeroLineIds,
    Set<int>? expectedSkippedLineIds,
  }) async {
    final db = await _db;
    final snapshot = await database.runTransaction(db, (txn) async {
      final session = (await txn.query(
        'inventory_sessions',
        where: 'id=?',
        whereArgs: [sessionId],
      )).firstOrNull;
      if (session == null) throw StateError('Инвентаризация не найдена');
      if (session['status'] == 'completed') return null;
      if (!const {
        'draft',
        'syncing',
        'sync_failed',
      }.contains(session['status']))
        throw StateError('Недопустимый статус инвентаризации.');
      if (zeroLineIds != null || expectedSkippedLineIds != null) {
        if (zeroLineIds == null || expectedSkippedLineIds == null)
          throw StateError('Список пропущенных товаров не подтверждён.');
        await _resolveInventorySkipped(
          txn,
          sessionId,
          zeroLineIds,
          expectedSkippedLineIds: expectedSkippedLineIds,
        );
      }
      final lines = await txn.query(
        'inventory_lines',
        where: 'session_id=? AND include_in_inventory=1',
        whereArgs: [sessionId],
        orderBy: 'sort_order',
      );
      if (lines.isEmpty) throw StateError('Нет товаров для инвентаризации.');
      if (lines.length > 1000)
        throw StateError(
          'Не более 1000 позиций в одном документе. Разделите инвентаризацию по местам хранения.',
        );
      final ids = <String>{};
      for (final line in lines) {
        final count = line['actual_quantity'];
        final product = line['product_moysklad_id_snapshot'];
        if (count is! num)
          throw StateError('Сначала подтвердите пропущенные товары.');
        _validateInventoryQuantity(line, count);
        if (line['product_kind_snapshot'] != 'product' ||
            product is! String ||
            !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(product) ||
            !ids.add(product))
          throw StateError(
            'Некорректный или повторяющийся товар в инвентаризации.',
          );
      }
      for (final key in [
        'organization_moysklad_id_snapshot',
        'warehouse_moysklad_id_snapshot',
      ]) {
        if (!RegExp(r'^[A-Za-z0-9_-]+$')
            .hasMatch(session[key]?.toString() ?? ''))
          throw StateError(
            'Не определена организация или склад инвентаризации.',
          );
      }
      await txn.update(
        'inventory_sessions',
        {
          'status': 'syncing',
          'sync_error':
              session['moysklad_id'] == null &&
                  (session['status'] == 'draft' ||
                      (session['status'] == 'syncing' &&
                          session['sync_error'] == inventoryPreflightPending))
              ? inventoryPreflightPending
              : null,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'id=?',
        whereArgs: [sessionId],
      );
      return (session: session, lines: lines);
    });
    if (snapshot == null) return;
    final session = snapshot.session;
    final lines = snapshot.lines;
    final uid = session['session_uid'] as String;
    final baseTaskUid = 'inventory-create:$uid';
    final recalcUid = 'inventory-recalculate:$uid';
    final newPreflight =
        session['moysklad_id'] == null &&
        (session['status'] == 'draft' ||
            (session['status'] == 'syncing' &&
                session['sync_error'] == inventoryPreflightPending));
    var mayHaveCreated = !newPreflight;
    try {
      final verifyToken = await api.inventoryTokenVerifier();
      final previous = await _inventoryTaskRows(
        db,
        'inventory_create',
        baseTaskUid,
      );
      if (previous.isNotEmpty) mayHaveCreated = true;
      final knownId = session['moysklad_id']?.toString();
      String? lookupId = knownId;
      for (final task in previous.where((t) => t['status'] == 'succeeded')) {
        final raw = task['response_json'];
        if (raw is! String) continue;
        final response = jsonDecode(raw);
        final priorId = response is Map ? response['id']?.toString() : null;
        if (priorId == null || priorId.isEmpty) continue;
        if (lookupId != null && lookupId != priorId)
          throw StateError(
            'История содержит разные номера инвентаризации. Повторная отправка запрещена.',
          );
        lookupId = priorId;
      }
      var doc = await _lookupInventory(
        session,
        lines,
        verifyToken,
        expectedId: lookupId,
        onExisting: () async {
          mayHaveCreated = true;
          // The local first-write marker is no longer sufficient once a remote
          // document has been observed. Clear it before checking positions.
          await db.update(
            'inventory_sessions',
            {'sync_error': null},
            where: "id=? AND status='syncing'",
            whereArgs: [sessionId],
          );
        },
      );
      if (doc == null) {
        if (knownId != null ||
            mayHaveCreated && !await _safeInventoryRetry(db, previous))
          throw StateError(
            'Результат предыдущей отправки не подтверждён. Документ не найден. Повторное создание запрещено; выполните сверку позже.',
          );
        final selectedLocationNames = List<String>.from(
          jsonDecode(session['selected_location_names_json'] as String? ?? '[]')
              as List,
        );
        final positions = lines
            .map(
              (l) => {
                'quantity': (l['actual_quantity'] as num).toDouble(),
                'assortment': {
                  'meta': {
                    'href':
                        'https://api.moysklad.ru/api/remap/1.2/entity/product/${l['product_moysklad_id_snapshot']}',
                    'type': 'product',
                    'mediaType': 'application/json',
                  },
                },
              },
            )
            .toList();
        final body = <String, Object?>{
          'name': '',
          'externalCode': 'LZ-$uid',
          'syncId': uid,
          if (selectedLocationNames.isNotEmpty)
            'description':
                'Места хранения: ${selectedLocationNames.join(', ')}',
          'organization': {
            'meta': {
              'href':
                  'https://api.moysklad.ru/api/remap/1.2/entity/organization/${session['organization_moysklad_id_snapshot']}',
              'type': 'organization',
              'mediaType': 'application/json',
            },
          },
          'store': {
            'meta': {
              'href':
                  'https://api.moysklad.ru/api/remap/1.2/entity/store/${session['warehouse_moysklad_id_snapshot']}',
              'type': 'store',
              'mediaType': 'application/json',
            },
          },
          'positions': positions,
        };
        await verifyToken();
        final taskUid = previous.isEmpty
            ? baseTaskUid
            : '$baseTaskUid:retry:${DateTime.now().microsecondsSinceEpoch}';
        // Clear the preflight marker in the SAME transaction as reserving the
        // write. A restart can prove either no write was reserved (marker) or
        // that the durable task exists, never guess from an empty queue.
        final created = await api.inventoryScopedRequest(
          taskUid,
          verifyToken,
          () async {
            await database.runTransaction(db, (txn) async {
              await verifyToken();
              final changed = await txn.update(
                'inventory_sessions',
                {'sync_error': null},
                where: "id=? AND status='syncing'",
                whereArgs: [sessionId],
              );
              if (changed != 1)
                throw StateError('Состояние инвентаризации изменилось.');
              await api.repository.enqueue(
                uid: taskUid,
                type: 'inventory_create',
                logicalQueue: 'inventory',
                request: {
                  'method': 'POST',
                  'path': '/entity/inventory',
                  'body': body,
                },
                transaction: txn,
              );
            });
            mayHaveCreated = true;
            return api.requestPost(
              uid: taskUid,
              type: 'inventory_create',
              logicalQueue: 'inventory',
              path: '/entity/inventory',
              body: body,
              timeout: const Duration(minutes: 3),
            );
          },
        );
        await verifyToken();
        final createdId = created['id']?.toString();
        if (createdId == null || createdId.isEmpty)
          throw StateError(
            'МойСклад не подтвердил номер созданной инвентаризации. Выполните сверку.',
          );
        doc = await _lookupInventory(
          session,
          lines,
          verifyToken,
          expectedId: createdId,
        );
        if (doc == null)
          throw StateError(
            'Создание не подтверждено повторным чтением. Повторная отправка запрещена.',
          );
      }
      mayHaveCreated = true;
      final id = doc['id'].toString();
      final href = 'https://api.moysklad.ru/api/remap/1.2/entity/inventory/$id';
      await verifyToken();
      final recalcs = await _inventoryTaskRows(
        db,
        'inventory_recalculate_calculated_quantity',
        recalcUid,
      );
      final recalcPath = '/rpc/inventory/$id/recalcCalculatedQuantity';
      Future<void> persistIdentity(Transaction txn) async {
        final updated = await txn.update(
          'inventory_sessions',
          {
            'moysklad_id': id,
            'moysklad_href': href,
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: "id=? AND status='syncing'",
          whereArgs: [sessionId],
        );
        if (updated != 1)
          throw StateError('Состояние инвентаризации изменилось.');
      }

      if (recalcs.isNotEmpty) {
        await database.runTransaction(db, persistIdentity);
        if (recalcs.last['status'] != 'succeeded' &&
            !await _safeInventoryRetry(db, recalcs))
          throw StateError(
            'Результат пересчёта документа $id неизвестен. Проверьте документ в МойСклад; повторный пересчёт заблокирован.',
          );
        if (recalcs.any((row) {
          final request = jsonDecode(row['request_json'] as String);
          return request is! Map ||
              request['method'] != 'PUT' ||
              request['path'] != recalcPath;
        }))
          throw StateError('История пересчёта документа $id не совпадает.');
      }
      if (recalcs.isEmpty && knownId != null)
        throw StateError(
          'История пересчёта документа $id недоступна. Проверьте документ в МойСклад; повторный пересчёт заблокирован.',
        );
      if (recalcs.isEmpty || recalcs.last['status'] != 'succeeded') {
        final taskUid = recalcs.isEmpty
            ? recalcUid
            : '$recalcUid:retry:${DateTime.now().microsecondsSinceEpoch}';
        await api.inventoryScopedRequest(taskUid, verifyToken, () async {
          await database.runTransaction(db, (txn) async {
            await verifyToken();
            await persistIdentity(txn);
            await api.repository.enqueue(
              uid: taskUid,
              type: 'inventory_recalculate_calculated_quantity',
              logicalQueue: 'inventory',
              request: {
                'method': 'PUT',
                'path': recalcPath,
                'body': <String, Object?>{},
              },
              transaction: txn,
            );
          });
          return api.requestPut(
            uid: taskUid,
            type: 'inventory_recalculate_calculated_quantity',
            logicalQueue: 'inventory',
            path: recalcPath,
            body: const {},
            timeout: const Duration(minutes: 2),
          );
        });
      }
      if (await _lookupInventory(
            session,
            lines,
            verifyToken,
            expectedId: id,
            requireCalculated: true,
          ) ==
          null)
        throw StateError(
          'Не удалось подтвердить инвентаризацию после пересчёта.',
        );
      await verifyToken();
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.update(
        'inventory_sessions',
        {
          'status': 'completed',
          'sync_error': null,
          'completed_at': now,
          'updated_at': now,
        },
        where: "id=? AND status='syncing'",
        whereArgs: [sessionId],
      );
      try {
        await warehouseJournal?.recordInventoryEvent(
          entryUid: 'inventory:$uid',
          summary: 'Инвентаризация • ${session['warehouse_name_snapshot']}',
          state: 'in_moysklad',
          eventType: 'sent_to_moysklad',
          message: 'Инвентаризация создана в МойСклад',
          snapshot: {
            'moysklad_inventory_id': id,
            'moysklad_href': href,
            'organization': session['organization_name_snapshot'],
            'warehouse': session['warehouse_name_snapshot'],
          },
        );
      } catch (_) {
        /* Confirmed remote document remains completed. */
      }
    } catch (error) {
      final safe = sanitizeDiagnosticText(error.toString());
      await db.update(
        'inventory_sessions',
        {
          'status': mayHaveCreated ? 'sync_failed' : 'draft',
          'sync_error': safe,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: "id=? AND status='syncing'",
        whereArgs: [sessionId],
      );
      try {
        await warehouseJournal?.recordInventoryEvent(
          entryUid: 'inventory:$uid',
          summary: 'Инвентаризация • ${session['warehouse_name_snapshot']}',
          state: mayHaveCreated ? 'sync_failed' : 'draft',
          eventType: 'sync_failed',
          level: 'error',
          message: 'Не удалось подтвердить инвентаризацию в МойСклад',
          snapshot: {'error': safe},
        );
      } catch (_) {}
      rethrow;
    }
  }

  Future<Map<String, int>> productCounts() async {
    final rows = await (await _db).rawQuery(
      "SELECT relevance_status,COUNT(*) c FROM products WHERE is_archived=0 AND is_present=1 GROUP BY relevance_status",
    );
    final m = {'unassigned': 0, 'relevant': 0, 'irrelevant': 0};
    for (final r in rows) {
      m[r['relevance_status'] as String] = r['c'] as int;
    }
    return m;
  }

  Future<void> setProductStatus(Iterable<int> ids, String status) => _guard(
    'Изменение актуальности товаров',
    'PRODUCT_STATUS_SAVE_FAILED',
    () => _setProductStatus(ids, status),
  );

  Future<void> _setProductStatus(Iterable<int> ids, String status) async {
    if (!{'unassigned', 'relevant', 'irrelevant'}.contains(status)) {
      throw ArgumentError.value(status);
    }
    final db = await _db;
    await database.runTransaction(db, (t) async {
      for (final id in ids.toSet()) {
        await t.update(
          'products',
          {'relevance_status': status},
          where: 'id=? AND is_archived=0',
          whereArgs: [id],
        );
      }
    });
  }

  Future<void> setProductOperationFlags(
    int productId, {
    required bool purchase,
    required bool order,
    required bool transfer,
  }) async {
    final db = await _db;
    final changed = await db.update(
      'products',
      {
        'is_purchase': purchase ? 1 : 0,
        'is_order': order ? 1 : 0,
        'is_transfer': transfer ? 1 : 0,
      },
      where: 'id=?',
      whereArgs: [productId],
    );
    if (changed == 0) throw StateError('Товар не найден');
  }

  Future<void> syncWarehouses() {
    final active = _warehouseSyncFuture;
    if (active != null) return active;
    final future = _syncWarehousesInternal();
    _warehouseSyncFuture = future;
    return future.whenComplete(() => _warehouseSyncFuture = null);
  }

  Future<void> _syncWarehousesInternal() async {
    try {
      final rows = await _allQueued('/entity/store', filter: 'archived=false');
      final now = DateTime.now().millisecondsSinceEpoch;
      await database.trackedTransaction(
        'Reference sync: warehouses rows=${rows.length}',
        (t) async {
          await t.update('warehouses', {'is_present': 0});
          for (final r in rows) {
            final id = r['id']?.toString(), name = r['name']?.toString();
            if (id == null || name == null) continue;
            final values = {
              'moysklad_id': id,
              'name': name,
              'is_archived': 0,
              'is_present': 1,
              'last_synced_at': now,
              'raw_sync_json': jsonEncode(r),
            };
            final old = await t.query(
              'warehouses',
              columns: ['id'],
              where: 'moysklad_id = ?',
              whereArgs: [id],
              limit: 1,
            );
            if (old.isEmpty) {
              await t.insert('warehouses', values);
            } else {
              await t.update(
                'warehouses',
                values,
                where: 'id = ?',
                whereArgs: [old.first['id']],
              );
            }
          }
        },
      );
    } catch (error) {
      await _recordError(
        'Синхронизация складов',
        'WAREHOUSE_SYNC_FAILED',
        error,
      );
      rethrow;
    }
  }

  Future<List<Map<String, Object?>>> warehouses() => (_db.then(
    (d) => d.query(
      'warehouses',
      where: 'is_present=1 AND is_archived=0',
      orderBy: 'name COLLATE NOCASE',
    ),
  ));
  Future<List<Map<String, Object?>>> storageLocations(int warehouseId) =>
      (_db.then(
        (d) => d.query(
          'storage_locations',
          where: 'warehouse_id=? AND is_active=1',
          whereArgs: [warehouseId],
          orderBy: 'sort_order,name COLLATE NOCASE',
        ),
      ));
  Future<void> saveStorageLocation(int warehouseId, String name, {int? id}) =>
      _guard(
        'Сохранение места хранения',
        'STORAGE_LOCATION_SAVE_FAILED',
        () => _saveStorageLocation(warehouseId, name, id: id),
      );

  Future<void> _saveStorageLocation(
    int warehouseId,
    String name, {
    int? id,
  }) async {
    final n = name.trim();
    if (n.isEmpty) throw ArgumentError('Укажите название места хранения');
    final db = await _db, now = DateTime.now().millisecondsSinceEpoch;
    final existing = await db.query(
      'storage_locations',
      columns: ['id', 'name'],
      where: 'warehouse_id = ? AND is_active = 1',
      whereArgs: [warehouseId],
    );
    final duplicate = existing.any(
      (row) =>
          row['id'] != id &&
          (row['name'] as String).toLowerCase() == n.toLowerCase(),
    );
    if (duplicate) throw StateError('Такое место хранения уже существует');
    if (id == null) {
      final orderRows = await db.rawQuery(
        'SELECT COALESCE(MAX(sort_order), -1) + 1 AS next_order FROM storage_locations WHERE warehouse_id=?',
        [warehouseId],
      );
      final nextOrder = orderRows.first['next_order'] as int;
      await db.insert('storage_locations', {
        'warehouse_id': warehouseId,
        'name': n,
        'sort_order': nextOrder,
        'created_at': now,
        'updated_at': now,
      });
    } else {
      await db.update(
        'storage_locations',
        {'name': n, 'updated_at': now},
        where: 'id=? AND warehouse_id=?',
        whereArgs: [id, warehouseId],
      );
    }
  }

  Future<void> archiveStorageLocation(int id) => _db.then(
    (d) => d.update(
      'storage_locations',
      {'is_active': 0, 'updated_at': DateTime.now().millisecondsSinceEpoch},
      where: 'id=?',
      whereArgs: [id],
    ),
  );

  Future<List<Map<String, Object?>>> productStorageAssignments(int productId) =>
      _db.then(
        (d) => d.rawQuery(
          '''SELECT a.id,a.product_id,a.warehouse_id,a.storage_location_id,a.assigned_at,w.name warehouse_name,w.moysklad_id warehouse_moysklad_id,l.name location_name FROM product_storage_assignments a JOIN warehouses w ON w.id=a.warehouse_id JOIN storage_locations l ON l.id=a.storage_location_id WHERE a.product_id=? AND l.is_active=1 ORDER BY w.name COLLATE NOCASE''',
          [productId],
        ),
      );

  Future<List<Map<String, Object?>>> productWarehouseStocks(int productId) =>
      _db.then(
        (db) => db.query(
          'product_warehouse_stock',
          where: 'product_id=?',
          whereArgs: [productId],
          orderBy: 'warehouse_name COLLATE NOCASE',
        ),
      );

  /// Returns one row per warehouse with either a stock snapshot or a local
  /// storage assignment. Stock is warehouse-level; storage locations are local.
  /// Returns one row per warehouse with either a stock snapshot or a local
  /// storage assignment. Stock is warehouse-level; storage locations are local.
  /// Shows stock only for the warehouse explicitly assigned to the product
  /// through a local storage location. Other warehouse balances are omitted.
  Future<List<Map<String, Object?>>> productWarehouseOverview(
    Iterable<int> productIds,
  ) async {
    final ids = productIds.toSet().toList();
    if (ids.isEmpty) return const [];
    final db = await _db;
    final result = <Map<String, Object?>>[];
    for (var offset = 0; offset < ids.length; offset += 800) {
      final batch = ids.skip(offset).take(800).toList();
      final placeholders = List.filled(batch.length, '?').join(',');
      result.addAll(
        await db.rawQuery('''
          SELECT psa.product_id,
                 w.moysklad_id AS warehouse_moysklad_id,
                 w.name AS warehouse_name,
                 pws.stock,
                 sl.name AS location_name
          FROM product_storage_assignments psa
          JOIN warehouses w ON w.id=psa.warehouse_id
          JOIN storage_locations sl
            ON sl.id=psa.storage_location_id AND sl.is_active=1
          LEFT JOIN product_warehouse_stock pws
            ON pws.product_id=psa.product_id
           AND pws.warehouse_moysklad_id=w.moysklad_id
          WHERE psa.product_id IN ($placeholders)
          ORDER BY psa.product_id,w.name COLLATE NOCASE
          ''', batch),
      );
    }
    return result;
  }

  Future<List<Map<String, Object?>>> negativeStockItems({
    String search = '',
    bool includeOther = false,
  }) async {
    final query = PrefixSearch(search);
    final rows = await (await _db).rawQuery(
      '''
      SELECT p.id AS product_id,p.moysklad_id AS product_moysklad_id,
             p.name,p.uom_name,p.relevance_status,p.raw_sync_json AS _search_raw_sync_json,
             pws.warehouse_moysklad_id,pws.warehouse_name,pws.stock,
             sl.name AS location_name
      FROM product_warehouse_stock pws
      JOIN products p ON p.id=pws.product_id
      LEFT JOIN product_storage_assignments psa
        ON psa.product_id=p.id
       AND psa.warehouse_id=(SELECT w.id FROM warehouses w
         WHERE w.moysklad_id=pws.warehouse_moysklad_id LIMIT 1)
      LEFT JOIN storage_locations sl
        ON sl.id=psa.storage_location_id AND sl.is_active=1
      WHERE p.is_present=1 AND p.is_archived=0 AND p.kind='product'
        AND (?=1 OR p.relevance_status='relevant')
        AND pws.stock<0
      ORDER BY pws.warehouse_name COLLATE NOCASE,p.name COLLATE NOCASE
    ''',
      [includeOther ? 1 : 0],
    );
    return [
      for (final row in rows)
        if (query.matchesReference(row))
          {...row}..remove('_search_raw_sync_json'),
    ];
  }

  Future<List<Map<String, Object?>>> misplacedStockItems({
    String search = '',
  }) async {
    final query = PrefixSearch(search);
    final rows = await (await _db).rawQuery('''
      SELECT p.id AS product_id,p.moysklad_id AS product_moysklad_id,
             p.name,p.uom_name,p.relevance_status,p.raw_sync_json AS _search_raw_sync_json,
             actual.warehouse_moysklad_id,actual.warehouse_name,actual.stock,
             (
               SELECT group_concat(DISTINCT assigned.name)
               FROM product_storage_assignments assigned_link
               JOIN warehouses assigned
                 ON assigned.id=assigned_link.warehouse_id
               JOIN storage_locations assigned_location
                 ON assigned_location.id=assigned_link.storage_location_id
                AND assigned_location.is_active=1
               WHERE assigned_link.product_id=p.id
             ) AS assigned_warehouse_name,
             (
               SELECT group_concat(DISTINCT assigned_location.name)
               FROM product_storage_assignments assigned_link
               JOIN warehouses assigned
                 ON assigned.id=assigned_link.warehouse_id
               JOIN storage_locations assigned_location
                 ON assigned_location.id=assigned_link.storage_location_id
                AND assigned_location.is_active=1
               WHERE assigned_link.product_id=p.id
             ) AS location_name
      FROM product_warehouse_stock actual
      JOIN products p ON p.id=actual.product_id
      WHERE p.is_present=1 AND p.is_archived=0 AND p.kind='product'
        AND actual.stock<>0
        AND EXISTS (
          SELECT 1
          FROM product_storage_assignments assigned_link
          JOIN storage_locations assigned_location
            ON assigned_location.id=assigned_link.storage_location_id
           AND assigned_location.is_active=1
          WHERE assigned_link.product_id=p.id
        )
        AND NOT EXISTS (
          SELECT 1
          FROM product_storage_assignments assigned_link
          JOIN warehouses assigned
            ON assigned.id=assigned_link.warehouse_id
          JOIN storage_locations assigned_location
            ON assigned_location.id=assigned_link.storage_location_id
           AND assigned_location.is_active=1
          WHERE assigned_link.product_id=p.id
            AND assigned.moysklad_id=actual.warehouse_moysklad_id
        )
      ORDER BY p.name COLLATE NOCASE,actual.warehouse_name COLLATE NOCASE
    ''');
    return [
      for (final row in rows)
        if (query.matchesReference(row))
          {...row}..remove('_search_raw_sync_json'),
    ];
  }

  String? _entityIdFromHref(Object? value) {
    if (value is! Map) return null;
    final href = value['href']?.toString();
    if (href == null) return null;
    final segments = Uri.tryParse(href)?.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    return segments == null || segments.isEmpty ? null : segments.last;
  }

  Future<int> enterNegativeStockToZero({
    required String organizationMoyskladId,
    required Iterable<Map<String, Object?>> items,
    bool allowPositiveStock = false,
  }) async {
    final organizationRows = await (await _db).query(
      'organizations',
      where: 'moysklad_id=? AND is_present=1 AND is_archived=0',
      whereArgs: [organizationMoyskladId],
      limit: 1,
    );
    if (organizationRows.isEmpty)
      throw StateError('Организация больше недоступна. Обновите справочники.');
    final freshRows = await _all(
      '/report/stock/bystore',
      'negative_stock_before_enter',
      'inventory',
    );
    final fresh = <String, Map<String, double>>{};
    for (final row in freshRows) {
      final productId = _entityIdFromHref(row['meta']);
      final stores = row['stockByStore'];
      if (productId == null || stores is! List) continue;
      for (final store in stores.whereType<Map>()) {
        final storeId = _entityIdFromHref(store['meta']);
        final stock = (store['stock'] as num?)?.toDouble();
        if (storeId != null && stock != null) {
          (fresh[productId] ??= {})[storeId] = stock;
        }
      }
    }
    final grouped = <String, Map<String, double>>{};
    for (final item in items) {
      final productId = item['product_moysklad_id']?.toString();
      final storeId = item['warehouse_moysklad_id']?.toString();
      if (productId == null || storeId == null) continue;
      final stock = fresh[productId]?[storeId];
      if (stock == null || stock == 0) continue;
      if (stock < 0) {
        (grouped['enter:$storeId'] ??= {})[productId] = -stock;
      } else if (allowPositiveStock) {
        (grouped['loss:$storeId'] ??= {})[productId] = stock;
      }
    }
    if (grouped.isEmpty)
      throw StateError(
        'Выбранные остатки уже равны нулю или изменились. Обновите список.',
      );
    for (final entry in grouped.entries) {
      final parts = entry.key.split(':');
      final documentType = parts.first;
      final storeId = parts.last;
      final storeRows = await (await _db).query(
        'warehouses',
        where: 'moysklad_id=? AND is_present=1 AND is_archived=0',
        whereArgs: [storeId],
        limit: 1,
      );
      if (storeRows.isEmpty)
        throw StateError('Склад больше недоступен. Обновите справочники.');
      final uid = _newInventoryUid();
      final positions = entry.value.entries
          .map(
            (position) => {
              'quantity': position.value,
              'assortment': {
                'meta': {
                  'href':
                      'https://api.moysklad.ru/api/remap/1.2/entity/product/' +
                      position.key,
                  'type': 'product',
                  'mediaType': 'application/json',
                },
              },
            },
          )
          .toList();
      await api.requestPost(
        uid: 'stock-zero-' + uid,
        type: 'stock_zero_' + documentType,
        logicalQueue: 'inventory',
        path: '/entity/' + documentType,
        timeout: const Duration(minutes: 3),
        body: {
          'name': '',
          'description': documentType == 'enter'
              ? 'Автоматическое доведение отрицательных остатков до нуля'
              : 'Автоматическое обнуление остатка на неназначенном складе',
          'externalCode': 'LZ-NEG-' + uid,
          'syncId': uid,
          'organization': {
            'meta': {
              'href':
                  'https://api.moysklad.ru/api/remap/1.2/entity/organization/' +
                  organizationMoyskladId,
              'type': 'organization',
              'mediaType': 'application/json',
            },
          },
          'store': {
            'meta': {
              'href':
                  'https://api.moysklad.ru/api/remap/1.2/entity/store/' +
                  storeId,
              'type': 'store',
              'mediaType': 'application/json',
            },
          },
          'positions': positions,
        },
      );
      await warehouseJournal?.recordInventoryEvent(
        entryUid: 'negative-stock:' + uid,
        summary:
            (documentType == 'enter' ? 'Оприходование • ' : 'Списание • ') +
            (storeRows.single['name']?.toString() ?? storeId),
        state: 'in_moysklad',
        eventType: documentType == 'enter'
            ? 'negative_stock_entered'
            : 'misplaced_stock_written_off',
        message: documentType == 'enter'
            ? 'Создано оприходование для доведения отрицательного остатка до нуля'
            : 'Создано списание для доведения положительного остатка до нуля',
        snapshot: {
          'moysklad_document_type': documentType,
          'organization': organizationRows.single['name'],
          'warehouse': storeRows.single['name'],
          'products_count': positions.length,
        },
      );
    }
    return grouped.length;
  }

  Future<Map<String, Object?>?> productSupplier(int productId) async {
    final rows = await (await _db).rawQuery(
      '''SELECT s.*,psa.assigned_at FROM product_supplier_assignments psa JOIN suppliers s ON s.id=psa.supplier_id WHERE psa.product_id=? LIMIT 1''',
      [productId],
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> assignSupplierToProducts(
    Iterable<int> productIds,
    Map<String, dynamic> supplier,
  ) => _guard(
    'Назначение поставщика товарам',
    'PRODUCT_SUPPLIER_ASSIGNMENT_FAILED',
    () async {
      final moyskladId = supplier['id']?.toString();
      final name = supplier['name']?.toString();
      if (moyskladId == null ||
          moyskladId.isEmpty ||
          name == null ||
          name.isEmpty) {
        throw const FormatException('Карточка поставщика некорректна');
      }
      final db = await _db;
      final now = DateTime.now().millisecondsSinceEpoch;
      await database.runTransaction(db, (txn) async {
        final old = await txn.query(
          'suppliers',
          where: 'moysklad_id=?',
          whereArgs: [moyskladId],
          limit: 1,
        );
        final values = <String, Object?>{
          'moysklad_id': moyskladId,
          'name': name,
          'phone': old.isNotEmpty && old.first['phone_is_custom'] == 1
              ? old.first['phone']
              : supplier['phone']?.toString(),
          'relevance_status': 'current',
          'payment_method_id': old.isEmpty
              ? null
              : old.first['payment_method_id'],
          'last_synced_at': now,
          'raw_sync_json': jsonEncode(supplier),
        };
        late int supplierId;
        if (old.isEmpty) {
          supplierId = await txn.insert('suppliers', values);
        } else {
          supplierId = old.first['id'] as int;
          await txn.update(
            'suppliers',
            values,
            where: 'id=?',
            whereArgs: [supplierId],
          );
        }
        for (final productId in productIds.toSet()) {
          await txn.insert('product_supplier_assignments', {
            'product_id': productId,
            'supplier_id': supplierId,
            'assigned_at': now,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
          await txn.update(
            'business_operation_lines',
            {'supplier_id': supplierId, 'supplier_name_snapshot': name},
            where: """product_id=? AND operation_id IN (
              SELECT id FROM business_operations
              WHERE business_status='draft' AND operation_type IN ('purchase','order'))""",
            whereArgs: [productId],
          );
        }
      });
    },
  );

  Future<void> assignProductsToStorageLocation(
    Iterable<int> productIds,
    int warehouseId,
    int storageLocationId,
  ) => _guard(
    'Назначение мест хранения товарам',
    'PRODUCT_STORAGE_ASSIGNMENT_FAILED',
    () async {
      final db = await _db;
      final location = await db.query(
        'storage_locations',
        columns: ['id'],
        where: 'id=? AND warehouse_id=? AND is_active=1',
        whereArgs: [storageLocationId, warehouseId],
        limit: 1,
      );
      if (location.isEmpty) {
        throw StateError('Место хранения не относится к выбранному складу');
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      await database.runTransaction(db, (t) async {
        for (final productId in productIds.toSet()) {
          await t.insert('product_storage_assignments', {
            'product_id': productId,
            'warehouse_id': warehouseId,
            'storage_location_id': storageLocationId,
            'assigned_at': now,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      });
    },
  );

  Future<void> removeProductStorageAssignment(int assignmentId) => _db.then(
    (d) => d.delete(
      'product_storage_assignments',
      where: 'id=?',
      whereArgs: [assignmentId],
    ),
  );

  Future<void> reorderStorageLocations(int warehouseId, List<int> orderedIds) =>
      _guard(
        'Изменение порядка мест хранения',
        'STORAGE_LOCATION_REORDER_FAILED',
        () async {
          final db = await _db;
          await database.runTransaction(db, (t) async {
            final existing = await t.query(
              'storage_locations',
              columns: ['id'],
              where: 'warehouse_id=? AND is_active=1',
              whereArgs: [warehouseId],
            );
            final expected = existing.map((r) => r['id'] as int).toSet();
            if (orderedIds.toSet().length != orderedIds.length ||
                orderedIds.toSet().difference(expected).isNotEmpty ||
                expected.difference(orderedIds.toSet()).isNotEmpty) {
              throw StateError(
                'Список мест хранения изменился; обновите экран',
              );
            }
            for (var i = 0; i < orderedIds.length; i++) {
              await t.update(
                'storage_locations',
                {
                  'sort_order': i,
                  'updated_at': DateTime.now().millisecondsSinceEpoch,
                },
                where: 'id=? AND warehouse_id=?',
                whereArgs: [orderedIds[i], warehouseId],
              );
            }
          });
        },
      );

  Future<void> syncOrganizations() {
    final active = _organizationSyncFuture;
    if (active != null) return active;
    final future = _syncOrganizationsInternal();
    _organizationSyncFuture = future;
    return future.whenComplete(() => _organizationSyncFuture = null);
  }

  Future<void> _syncOrganizationsInternal() async {
    try {
      final rows = await _all(
        '/entity/organization',
        'organizations',
        'organizations',
        filter: 'archived=false',
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      await database.trackedTransaction(
        'Reference sync: organizations rows=${rows.length}',
        (t) async {
          await t.update('organizations', {'is_present': 0});
          for (final r in rows) {
            final id = r['id']?.toString(), name = r['name']?.toString();
            if (id == null || name == null) continue;
            final values = {
              'moysklad_id': id,
              'name': name,
              'is_archived': 0,
              'is_present': 1,
              'last_synced_at': now,
              'raw_sync_json': jsonEncode(r),
            };
            final old = await t.query(
              'organizations',
              columns: ['id'],
              where: 'moysklad_id = ?',
              whereArgs: [id],
              limit: 1,
            );
            if (old.isEmpty) {
              await t.insert('organizations', values);
            } else {
              await t.update(
                'organizations',
                values,
                where: 'id = ?',
                whereArgs: [old.first['id']],
              );
            }
          }
        },
      );
    } catch (error) {
      await _recordError(
        'Синхронизация организаций',
        'ORGANIZATION_SYNC_FAILED',
        error,
      );
      rethrow;
    }
  }

  Future<List<Map<String, Object?>>> organizations() => _db.then(
    (d) => d.query(
      'organizations',
      where: 'is_present=1 AND is_archived=0',
      orderBy: 'name COLLATE NOCASE',
    ),
  );
  Future<List<Map<String, Object?>>> paymentMethods() => _db.then(
    (d) => d.query('payment_methods', orderBy: 'name COLLATE NOCASE'),
  );
  Future<void> savePaymentMethod(String name, {int? id}) => _guard(
    'Сохранение способа оплаты',
    'PAYMENT_METHOD_SAVE_FAILED',
    () => _savePaymentMethod(name, id: id),
  );

  Future<void> _savePaymentMethod(String name, {int? id}) async {
    final n = name.trim();
    if (n.isEmpty) throw ArgumentError('Укажите название');
    final d = await _db, now = DateTime.now().millisecondsSinceEpoch;
    if (id == null) {
      await d.insert('payment_methods', {
        'name': n,
        'created_at': now,
        'updated_at': now,
      });
    } else {
      await d.update(
        'payment_methods',
        {'name': n, 'updated_at': now},
        where: 'id=?',
        whereArgs: [id],
      );
    }
  }

  Future<void> deletePaymentMethod(int id) => _guard(
    'Удаление способа оплаты',
    'PAYMENT_METHOD_DELETE_FAILED',
    () async {
      await (await _db).delete(
        'payment_methods',
        where: 'id=?',
        whereArgs: [id],
      );
    },
  );
  Future<void> assignPaymentMethod(int orgId, int? methodId) => _guard(
    'Назначение способа оплаты организации',
    'PAYMENT_ASSIGNMENT_FAILED',
    () => _assignPaymentMethod(orgId, methodId),
  );

  Future<void> _assignPaymentMethod(int orgId, int? methodId) async {
    final d = await _db;
    await database.runTransaction(d, (t) async {
      await t.update(
        'payment_methods',
        {'organization_id': null},
        where: 'organization_id=?',
        whereArgs: [orgId],
      );
      if (methodId != null) {
        await t.update(
          'payment_methods',
          {'organization_id': null},
          where: 'id=?',
          whereArgs: [methodId],
        );
        await t.update(
          'payment_methods',
          {'organization_id': orgId},
          where: 'id=?',
          whereArgs: [methodId],
        );
      }
    });
  }

  Future<List<Map<String, dynamic>>> searchSuppliers(String q) async {
    final s = q.trim();
    final matcher = PrefixSearch(s);
    if (s.length < 2 || matcher.isEmpty) return [];
    final r = await api.requestGet(
      uid:
          'supplier-search:${s.toLowerCase()}:${DateTime.now().microsecondsSinceEpoch}',
      type: 'supplier_search',
      logicalQueue: 'suppliers',
      path: '/entity/counterparty',
      query: {'search': matcher.remoteAnchor, 'limit': '50'},
    );
    final rows = r['rows'];
    return rows is List
        ? rows
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .where(
                (row) =>
                    !matcher.hasMultipleTerms || matcher.matchesReference(row),
              )
              .toList()
        : [];
  }

  Future<void> openSupplierCard(Map<String, dynamic> r) => _guard(
    'Сохранение карточки поставщика',
    'SUPPLIER_SAVE_FAILED',
    () => _openSupplierCard(r),
  );

  Future<void> _openSupplierCard(Map<String, dynamic> r) async {
    final id = r['id']?.toString(), name = r['name']?.toString();
    if (id == null || name == null) {
      throw const FormatException('Карточка поставщика некорректна');
    }
    final db = await _db;
    await database.runTransaction(db, (txn) async {
      final values = {
        'moysklad_id': id,
        'name': name,
        'phone': r['phone']?.toString(),
        'last_synced_at': DateTime.now().millisecondsSinceEpoch,
        'raw_sync_json': jsonEncode(r),
      };
      final updated = await txn.rawUpdate(
        'UPDATE suppliers SET name=?, phone=CASE WHEN phone_is_custom=1 '
        'THEN phone ELSE ? END, last_synced_at=?, raw_sync_json=? WHERE moysklad_id=?',
        [
          values['name'],
          values['phone'],
          values['last_synced_at'],
          values['raw_sync_json'],
          id,
        ],
      );
      if (updated == 0) {
        await txn.insert('suppliers', {...values, 'relevance_status': 'other'});
      }
    });
  }

  Future<Map<String, Object?>?> supplierByMoyskladId(String id) async {
    final rows = await (await _db).rawQuery(
      '''SELECT s.*, o.name AS organization_name
         FROM suppliers s
         LEFT JOIN payment_methods p ON p.id=s.payment_method_id
         LEFT JOIN organizations o ON o.id=p.organization_id
         WHERE s.moysklad_id=?''',
      [id],
    );
    return rows.firstOrNull;
  }

  Future<Map<String, Object?>?> productById(int id) async {
    final rows = await (await _db).query(
      'products',
      where: 'id=?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.firstOrNull;
  }

  Future<int?> localProductId(String moyskladId) async {
    final rows = await (await _db).query(
      'products',
      columns: ['id'],
      where: 'moysklad_id=?',
      whereArgs: [moyskladId],
      limit: 1,
    );
    return rows.firstOrNull?['id'] as int?;
  }

  Future<List<Map<String, Object?>>> suppliers({
    String search = '',
    String status = 'current',
  }) async {
    final rows = await (await _db).rawQuery(
      """SELECT s.*, o.name AS organization_name
         FROM suppliers s
         LEFT JOIN payment_methods p ON p.id=s.payment_method_id
         LEFT JOIN organizations o ON o.id=p.organization_id
         WHERE s.relevance_status=?
         ORDER BY s.name COLLATE NOCASE""",
      [status],
    );
    final query = PrefixSearch(search);
    return query.isEmpty ? rows : rows.where(query.matchesReference).toList();
  }

  Future<void> setSupplierStatus(int id, String status) => _db.then(
    (d) => d.update(
      'suppliers',
      {'relevance_status': status},
      where: 'id=?',
      whereArgs: [id],
    ),
  );
  Future<void> setSupplierPaymentMethod(int id, int? method) => _db.then(
    (d) => d.update(
      'suppliers',
      {'payment_method_id': method},
      where: 'id=?',
      whereArgs: [id],
    ),
  );
  Future<void> updateSupplierContact({
    required int supplierId,
    required String phone,
    required String method,
  }) async {
    if (!{'telegram', 'sms', 'share'}.contains(method)) {
      throw ArgumentError.value(method);
    }
    await (await _db).update(
      'suppliers',
      {
        'phone': phone.trim().isEmpty ? null : phone.trim(),
        'phone_is_custom': 1,
        'preferred_contact_method': method,
      },
      where: 'id=?',
      whereArgs: [supplierId],
    );
  }

  Future<void> updateReceiptUnitMode({
    required int lineId,
    required bool useBaseUnit,
  }) async {
    await database.trackOperation(
      'Receipt: update receipt_use_base_unit line=$lineId',
      () async {
        final changed = await (await _db).update(
          'business_operation_lines',
          {'receipt_use_base_unit': useBaseUnit ? 1 : 0},
          where: "id=? AND receipt_task_uid IS NULL AND received_at IS NULL AND receipt_moysklad_id IS NULL AND receipt_status='not_accepted'",
          whereArgs: [lineId],
        );
        if (changed != 1)
          throw StateError('Строка уже отправлена или заблокирована.');
      },
    );
  }

  Future<Map<String, Object?>> createSupplierReceipts({
    required List<Map<String, Object?>> items,
  }) async {
    final preview = previewSupplierInvoice(items);
    final db = await _db;
    final uid = 'physical-invoice-${_newInventoryUid()}';
    final now = DateTime.now();
    final moment =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    await database.runTransaction(db, (txn) async {
      // Re-read original destination, product, supplier, organization and unit
      // factor before reserving any row. The UI snapshot must not override DB.
      final authoritative = <Map<String, Object?>>[];
      for (var i = 0; i < preview.entries.length; i++) {
        final entry = preview.entries[i];
        final rows = await txn.rawQuery(
          """
 SELECT l.*,s.moysklad_id AS supplier_moysklad_id,w.moysklad_id AS warehouse_moysklad_id_snapshot,p.kind AS product_kind_snapshot,
 COALESCE(o.organization_moysklad_id_snapshot,org.moysklad_id) AS organization_moysklad_id_snapshot,
 o.operation_type,o.business_status,o.operation_uid,c.id AS supplier_card_id,c.calendar_date AS supplier_calendar_date,cu.name AS current_custom_unit_name FROM business_operation_lines l JOIN business_operations o ON o.id=l.operation_id
 JOIN suppliers s ON s.id=l.supplier_id JOIN warehouses w ON w.id=l.warehouse_id
 JOIN products p ON p.id=l.product_id LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id
 LEFT JOIN organizations org ON org.id=pm.organization_id LEFT JOIN custom_units cu ON cu.id=l.custom_unit_id_snapshot LEFT JOIN business_operation_supplier_cards c ON c.operation_id=l.operation_id AND c.supplier_id=l.supplier_id WHERE l.id=?
 """,
          [entry.lineId],
        );
        if (rows.length != 1)
          throw StateError(
            'Строка или её справочники изменились. Обновите календарь.',
          );
        final line = rows.single;
        if (line['received_at'] != null ||
            line['receipt_status'] != 'not_accepted' ||
            line['receipt_task_uid'] != null ||
            line['receipt_moysklad_id'] != null ||
            line['business_status'] != 'completed' ||
            !['order', 'purchase'].contains(line['operation_type']) ||
            (line['quantity'] as num) <= 0)
          throw StateError(
            'Строка уже отправлена или изменилась. Обновите календарь.',
          );
        final original = items[i]['line'] as Map;
        // Validate raw authoritative unit metadata before comparing the UI
        // snapshot so corruption produces the same actionable unit error.
        final dbUnit = supplierInvoiceUnitSnapshot(line);
        final uiUnit = supplierInvoiceUnitSnapshot(
          Map<String, Object?>.from(original),
        );

        // Calendar snapshots identify the physical request card as well as
        // the line. An edit/split/date change while confirmation is open
        // must never quietly redirect a stale acceptance.
        for (final key in [
          'operation_id',
          'operation_uid',
          'supplier_card_id',
          'supplier_calendar_date',
          'warehouse_id',
          'warehouse_name_snapshot',
          'storage_location_name_snapshot',
          'supplier_id',
          'uom_name_snapshot',
          'custom_uom_name_snapshot',
          'custom_unit_id_snapshot',
          'display_quantity',
          'display_uom_name_snapshot',
          'use_base_unit_snapshot',
          'product_id',
        ]) {
          if (original.containsKey(key) && original[key] != line[key])
            throw StateError(
              'Строка или её заявка изменилась после открытия. Обновите календарь.',
            );
        }
        if (line['supplier_moysklad_id'] != preview.supplierId ||
            line['organization_moysklad_id_snapshot'] !=
                preview.organizationId ||
            line['warehouse_moysklad_id_snapshot'] != entry.destinationId ||
            line['product_moysklad_id_snapshot'] != entry.productId ||
            line['product_kind_snapshot'] != entry.kind ||
            dbUnit != uiUnit ||
            (original['quantity'] is num &&
                original['quantity'] != line['quantity']))
          throw StateError(
            'Строка изменилась после открытия. Обновите календарь.',
          );
        authoritative.add({...items[i], 'line': line});
      }
      // When invoked from the actual calendar, require exactly the current
      // pending physical card content. New/split/moved siblings invalidate
      // the confirmation instead of leaving hidden rows under the same paper.
      final first = authoritative.first['line'] as Map;
      if (first['supplier_card_id'] != null &&
          first['supplier_calendar_date'] != null) {
        String group(Map row) {
          final uid = row['operation_uid']?.toString() ?? '';
          return uid.startsWith('calendar-split-')
              ? (physicalInvoiceGroupId(uid) ?? row['operation_id'].toString())
              : '';
        }

        final groupKey = group(first);
        final physicalGroup = physicalInvoiceGroupId(
          first['operation_uid']?.toString(),
        );
        if (physicalGroup != null) {
          final siblings = await txn.rawQuery(
            """
 SELECT o.operation_uid,l.received_at,l.receipt_moysklad_id,l.receipt_task_uid,l.receipt_status
 FROM business_operations o JOIN business_operation_lines l ON l.operation_id=o.id
 WHERE l.supplier_id=? AND o.operation_uid LIKE 'calendar-split-invoice-%'
 """,
            [first['supplier_id']],
          );
          if (siblings.any(
            (row) =>
                physicalInvoiceGroupId(row['operation_uid']?.toString()) ==
                    physicalGroup &&
                (row['received_at'] != null ||
                    row['receipt_moysklad_id'] != null ||
                    row['receipt_task_uid'] != null ||
                    row['receipt_status'] != 'not_accepted'),
          ))
            throw StateError(
              'Физическая накладная уже имеет принятую или отправленную строку. Сначала сверка.',
            );
        }

        if (authoritative.any((item) {
          final row = item['line'] as Map;
          return row['supplier_id'] != first['supplier_id'] ||
              row['supplier_calendar_date'] !=
                  first['supplier_calendar_date'] ||
              group(row) != groupKey;
        }))
          throw StateError('Выбраны строки разных физических накладных.');
        final groupRows = await txn.rawQuery(
          """
 SELECT l.id AS line_id,o.id AS operation_id,o.operation_uid FROM business_operation_supplier_cards c
 JOIN business_operations o ON o.id=c.operation_id JOIN business_operation_lines l ON l.operation_id=o.id AND l.supplier_id=c.supplier_id
 WHERE c.supplier_id=? AND c.calendar_date=? AND o.business_status='completed' AND o.operation_type IN ('purchase','order') AND l.quantity>0 AND l.received_at IS NULL
 """,
          [first['supplier_id'], first['supplier_calendar_date']],
        );
        final currentIds = groupRows
            .where((r) => group(r) == groupKey)
            .map((r) => r['line_id'])
            .toSet();
        final selected = preview.entries.map((e) => e.lineId).toSet();
        if (currentIds.length != selected.length ||
            !currentIds.containsAll(selected))
          throw StateError(
            'Состав заявки изменился после открытия. Обновите календарь.',
          );
      }
      final plan = previewSupplierInvoice(authoritative);
      if (plan.primaryWarehouseId != preview.primaryWarehouseId)
        throw StateError('Склад изменился. Обновите календарь.');
      for (final entry in plan.entries) {
        final changed = await txn.update(
          'business_operation_lines',
          {
            'receipt_task_uid': uid,
            'receipt_status': 'not_accepted',
            'receipt_quantity': entry.quantity,
            'receipt_amount': entry.amountCents / 100.0,
            'receipt_use_base_unit': entry.useBaseUnit ? 1 : 0,
          },
          where: "id=? AND receipt_task_uid IS NULL AND received_at IS NULL AND receipt_status='not_accepted' AND receipt_moysklad_id IS NULL",
          whereArgs: [entry.lineId],
        );
        if (changed != 1)
          throw StateError('Строка уже отправлена. Обновите календарь.');
      }
      await api.repository.enqueueSupplierInvoicePlan(
        txn: txn,
        batchUid: uid,
        steps: plan.steps(uid, moment),
        entries: plan.entries,
        now: now.millisecondsSinceEpoch,
      );
    });
    unawaited(api.pump());
    // Briefly wait for a fast path; the durable dispatcher owns all remaining
    // work if the user leaves this screen or connection is unavailable.
    final watch = Stopwatch()..start();
    while (watch.elapsed < const Duration(seconds: 3)) {
      final status = await supplierInvoiceStatus(uid);
      if (status?['status'] != 'pending') return status!;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return (await supplierInvoiceStatus(uid))!;
  }

  Future<Map<String, Object?>?> supplierInvoiceStatus(String batchUid) =>
      api.repository.supplierInvoiceStatus(batchUid);
  Future<void> abandonSupplierInvoice(String batchUid) =>
      api.repository.abandonSupplierInvoice(batchUid);
  Future<Map<String, Object?>> retrySupplierInvoiceStep(String batchUid) async {
    await api.repository.retrySupplierInvoiceStep(batchUid);
    unawaited(api.pump());
    return (await supplierInvoiceStatus(batchUid))!;
  }

  Future<Map<String, Object?>> reconcileSupplierInvoiceStep(String batchUid) =>
      api.reconcileSupplierInvoiceStep(batchUid);

  Future<void> updateSupplierRequestOptions({
    required int supplierId,
    required bool includeOrganization,
    required bool includeWarehouse,
  }) async {
    await (await _db).update(
      'suppliers',
      {
        'include_request_organization': includeOrganization ? 1 : 0,
        'include_request_warehouse': includeWarehouse ? 1 : 0,
      },
      where: 'id=?',
      whereArgs: [supplierId],
    );
  }

  Future<List<Map<String, Object?>>> supplierPaymentDetails(int id) =>
      (_db.then(
        (d) => d.rawQuery(
          '''SELECT s.*,p.name payment_method_name,p.organization_id,o.moysklad_id organization_moysklad_id,o.name organization_name FROM suppliers s LEFT JOIN payment_methods p ON p.id=s.payment_method_id LEFT JOIN organizations o ON o.id=p.organization_id WHERE s.id=?''',
          [id],
        ),
      ));
}
