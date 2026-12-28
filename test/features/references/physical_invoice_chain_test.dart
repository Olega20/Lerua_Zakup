import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_dispatcher.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_repository.dart';
import 'package:lerua_zakup/features/connectivity/data/moysklad_api_client.dart';
import 'package:lerua_zakup/features/references/data/reference_data_repository.dart';

class Token implements SecureTokenStore {
  String? value = 'fake';
  @override
  Future<String?> readToken() async => value;
  @override
  Future<void> writeToken(String token) async {
    value = token;
  }

  @override
  Future<void> deleteToken() async {
    value = null;
  }
}

class Transport implements MoySkladHttpTransport, MoySkladHttpWriteTransport {
  final posts = <Map<String, Object?>>[];
  final documents = <Map<String, Object?>>[];
  final paths = <String>[];
  final postTokens = <String>[];
  final readTokens = <String>[];
  Completer<void>? readStarted, releaseRead;
  bool wrongSum = false, wrongDiscount = false;
  int fail = 0, code = 400;
  bool missingFirstId = false;
  bool saveFailure = false, omit = false, duplicate = false, mismatch = false;
  @override
  Future<MoySkladHttpResponse> post(
    Uri uri, {
    required Map<String, String> headers,
    required Object body,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    final payload = Map<String, Object?>.from(body as Map);
    posts.add(payload);
    paths.add(uri.path);
    postTokens.add(headers['authorization'] ?? headers['Authorization'] ?? '');
    final doc = {...payload, 'id': 'doc-${posts.length}'};
    if (posts.length == fail) {
      if (saveFailure) documents.add(doc);
      return MoySkladHttpResponse(statusCode: code, body: '{}');
    }
    documents.add(doc);
    return MoySkladHttpResponse(
      statusCode: 201,
      body: jsonEncode(
        missingFirstId && posts.length == 1 ? {} : {'id': doc['id']},
      ),
    );
  }

  @override
  Future<MoySkladHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    readTokens.add(headers['authorization'] ?? headers['Authorization'] ?? '');
    if (readStarted != null && !readStarted!.isCompleted) {
      readStarted!.complete();
      await releaseRead!.future;
    }
    final filter = uri.queryParameters['filter'];
    final rows = omit
        ? <Map<String, Object?>>[]
        : documents
              .where((d) => filter == 'externalCode=${d['externalCode']}')
              .toList();
    if (duplicate && rows.isNotEmpty) rows.add({...rows.first, 'id': 'dup'});
    if (wrongSum && rows.isNotEmpty) rows[0] = {...rows[0], 'sum': 999};
    if (wrongDiscount && rows.isNotEmpty) {
      final positions = List<Map<String, Object?>>.from(
        (rows.first['positions'] as List).map(
          (p) => Map<String, Object?>.from(p as Map),
        ),
      );
      positions[0]['discount'] = 10;
      rows[0] = {...rows[0], 'positions': positions};
    }
    if (mismatch && rows.isNotEmpty)
      rows[0] = {...rows[0], 'applicable': false};
    return MoySkladHttpResponse(
      statusCode: 200,
      body: jsonEncode({
        'rows': rows,
        'meta': {'size': rows.length},
      }),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late AppDatabase db;
  late ApiTaskRepository queue;
  late ApiTaskDispatcher dispatcher;
  late ReferenceDataRepository references;
  late Transport transport;
  late Token tokenStore;
  late List<Map<String, Object?>> items;
  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final sql = await db.database;
    final supplier = await sql.insert('suppliers', {
      'moysklad_id': 's',
      'name': 'Supplier',
    });
    final product = await sql.insert('products', {
      'moysklad_id': 'p',
      'name': 'P',
      'kind': 'product',
    });
    final op = await sql.insert('business_operations', {
      'operation_uid': 'op',
      'operation_type': 'order',
      'business_status': 'completed',
      'organization_moysklad_id_snapshot': 'org',
      'created_at': 1,
      'updated_at': 1,
    });
    final stores = <String, int>{};
    for (final name in ['C', 'B', 'A']) {
      stores[name] = await sql.insert('warehouses', {
        'moysklad_id': name,
        'name': name,
      });
    }
    items = [];
    var i = 0;
    for (final name in ['B', 'A', 'C', 'B']) {
      final line = await sql.insert('business_operation_lines', {
        'operation_id': op,
        'supplier_id': supplier,
        'product_id': product,
        'product_moysklad_id_snapshot': 'p',
        'product_name_snapshot': 'P',
        'quantity': 3,
        'uom_name_snapshot': 'kg',
        'warehouse_id': stores[name],
        'warehouse_name_snapshot': name,
        'conversion_factor_snapshot': 3,
        'custom_uom_name_snapshot': 'pack',
        'display_uom_name_snapshot': 'pack',
        'display_quantity': 1.0,
      });
      items.add({
        'line': {
          'id': line,
          'quantity': 3,
          'supplier_moysklad_id': 's',
          'organization_moysklad_id_snapshot': 'org',
          'product_moysklad_id_snapshot': 'p',
          'product_name_snapshot': 'P',
          'product_kind_snapshot': 'product',
          'warehouse_moysklad_id_snapshot': name,
          'warehouse_name_snapshot': name,
          'conversion_factor_snapshot': 3,
          'uom_name_snapshot': 'kg',
          'custom_uom_name_snapshot': 'pack',
          'display_uom_name_snapshot': 'pack',
          'display_quantity': 1.0,
          'calendar_uom_name_snapshot': 'pack',
          'calendar_quantity': 1.0,
        },
        'displayQuantity': (++i).toDouble(),
        'totalAmountCents': 100 + i,
      });
    }
    transport = Transport();
    tokenStore = Token();
    queue = ApiTaskRepository(database: db);
    dispatcher = ApiTaskDispatcher(
      repository: queue,
      apiClient: MoySkladApiClient(transport: transport),
      tokenStore: tokenStore,
      internet: const Stream<bool>.empty(),
      connectivitySnapshot: () => true,
    );
    references = ReferenceDataRepository(database: db, api: dispatcher);
  });
  tearDown(() async {
    await dispatcher.dispose();
    await db.close();
  });
  Future<Map<String, Object?>> until(String uid, String expected) async {
    for (var i = 0; i < 100; i++) {
      final result = (await references.supplierInvoiceStatus(uid))!;
      if (result['status'] == expected) return result;
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    throw StateError(
      'Expected $expected: ${await references.supplierInvoiceStatus(uid)}',
    );
  }

  test('3 stores, same product twice in destination, move failure retries only missing step and keeps immutable rows', () async {
    transport.fail = 3;
    await dispatcher.start();
    final result = await references.createSupplierReceipts(items: items);
    final uid = result['batch_uid'] as String;
    expect(result['status'], 'partial');
    expect(transport.paths.map((p) => p.split('/').last), [
      'supply',
      'move',
      'move',
    ]);
    expect(
      (transport.posts[1]['positions'] as List).map((p) => p['quantity']),
      [3, 12],
    );
    final sql = await db.database;
    final locked = await sql.query('business_operation_lines');
    expect(
      locked.every(
        (l) =>
            l['receipt_task_uid'] == uid &&
            l['receipt_moysklad_id'] == 'doc-1' &&
            l['received_at'] == null,
      ),
      isTrue,
    );
    expect(locked.map((l) => l['warehouse_name_snapshot']), [
      'B',
      'A',
      'C',
      'B',
    ]);
    final failed = (await queue.invoiceSteps(uid)).last;
    final task = await queue.getTaskByUid(failed['step_uid'] as String);
    await expectLater(queue.retryFailed(task!.id), throwsStateError);
    await expectLater(queue.deleteAllTasks(), throwsStateError);
    await expectLater(
      references.createSupplierReceipts(items: items),
      throwsStateError,
    );
    await references.retrySupplierInvoiceStep(uid);
    final done = await until(uid, 'accepted');
    expect(done['accepted_documents'], 3);
    expect(transport.posts.length, 4);
    expect(
      transport.posts[2]['externalCode'],
      transport.posts[3]['externalCode'],
    );
    expect(transport.posts.where((p) => p.containsKey('agent')).length, 1);
    final saved = await sql.query('business_operation_lines');
    expect(
      saved.every(
        (l) => l['receipt_status'] == 'accepted' && l['received_at'] != null,
      ),
      isTrue,
    );
    expect(saved.map((l) => l['receipt_quantity']), [3.0, 6.0, 9.0, 12.0]);
    expect(saved.map((l) => l['receipt_amount']), [1.01, 1.02, 1.03, 1.04]);
  });
  test('lost receipt response is never reposted; zero duplicate mismatch hold; exact readback enables movement', () async {
    transport.fail = 1;
    transport.code = 503;
    transport.saveFailure = true;
    await dispatcher.start();
    final result = await references.createSupplierReceipts(items: items);
    final uid = result['batch_uid'] as String;
    expect(result['status'], 'uncertain');
    expect(transport.posts.length, 1);
    await expectLater(
      references.retrySupplierInvoiceStep(uid),
      throwsStateError,
    );
    final task = await queue.getTaskByUid(uid);
    await expectLater(
      queue.resolveUncertain(task!.id, confirmedSucceeded: true),
      throwsStateError,
    );
    transport.omit = true;
    expect(
      (await references.reconcileSupplierInvoiceStep(uid))['status'],
      'uncertain',
    );
    transport.omit = false;
    transport.duplicate = true;
    expect(
      (await references.reconcileSupplierInvoiceStep(uid))['status'],
      'uncertain',
    );
    transport.duplicate = false;
    transport.mismatch = true;
    expect(
      (await references.reconcileSupplierInvoiceStep(uid))['status'],
      'uncertain',
    );
    transport.mismatch = false;
    expect(transport.posts.length, 1);
    await references.reconcileSupplierInvoiceStep(uid);
    await until(uid, 'accepted');
    expect(transport.posts.length, 3);
    expect(transport.posts.where((p) => p.containsKey('agent')).length, 1);
  });
  test(
    'HTTP success without document ID holds receipt and does not send movement',
    () async {
      transport.missingFirstId = true;
      await dispatcher.start();
      final result = await references.createSupplierReceipts(items: items);
      final uid = result['batch_uid'] as String;
      expect(result['status'], 'uncertain');
      expect(transport.posts.length, 1);
      await references.reconcileSupplierInvoiceStep(uid);
      await until(uid, 'accepted');
      expect(transport.posts.length, 3);
    },
  );
  test('process restart after claim freezes in-flight receipt and never posts it again', () async {
    final result = await references.createSupplierReceipts(items: items);
    final uid = result['batch_uid'] as String;
    final claim = await queue.claimNext();
    expect(claim!.task.uid, uid);
    expect(await queue.recoverAfterProcessRestart(), 1);
    expect(
      (await references.supplierInvoiceStatus(uid))!['status'],
      'uncertain',
    );
    expect(await queue.claimNext(), isNull);
    await dispatcher.start();
    await dispatcher.confirmResumeAfterRestart();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(transport.posts, isEmpty);
    expect(
      (await references.reconcileSupplierInvoiceStep(uid))['status'],
      'uncertain',
    );
    expect(transport.posts, isEmpty);
  });
  test('calendar operation identity, card date and new siblings invalidate stale confirmation atomically', () async {
    final sql = await db.database;
    final op = (await sql.query('business_operations')).single;
    final supplier = (await sql.query('suppliers')).single['id'];
    final card = await sql.insert('business_operation_supplier_cards', {
      'operation_id': op['id'],
      'supplier_id': supplier,
      'calendar_date': '2026-12-28',
      'request_status': 'not_sent',
    });
    for (final item in items) {
      item['line'] = <String, Object?>{
        ...Map<String, Object?>.from(item['line'] as Map),
        'operation_id': op['id'],
        'operation_uid': op['operation_uid'],
        'supplier_card_id': card,
        'supplier_calendar_date': '2026-12-28',
      };
    }
    await sql.update(
      'business_operation_supplier_cards',
      {'calendar_date': '2026-12-29'},
      where: 'id=?',
      whereArgs: [card],
    );
    await expectLater(
      references.createSupplierReceipts(items: items),
      throwsStateError,
    );
    await sql.update(
      'business_operation_supplier_cards',
      {'calendar_date': '2026-12-28'},
      where: 'id=?',
      whereArgs: [card],
    );
    final original = Map<String, Object?>.from(
      (await sql.query('business_operation_lines')).first,
    )..remove('id');
    await sql.insert('business_operation_lines', original);
    await expectLater(
      references.createSupplierReceipts(items: items),
      throwsStateError,
    );
    expect(await sql.query('supplier_invoice_steps'), isEmpty);
    expect(await sql.query('api_tasks'), isEmpty);
    expect(
      (await sql.query('business_operation_lines'))
          .every((l) => l['receipt_task_uid'] == null),
      isTrue,
    );
    expect(transport.posts, isEmpty);
  });
  test('definitely rejected receipt can be abandoned and corrected, audit retained; partial move cannot', () async {
    transport.fail = 1;
    await dispatcher.start();
    final result = await references.createSupplierReceipts(items: items);
    final uid = result['batch_uid'] as String;
    expect(result['status'], 'failed');
    expect(result['can_abandon'], true);
    expect((result['steps'] as List).first['error_code'], isNotNull);
    await references.abandonSupplierInvoice(uid);
    expect(
      (await references.supplierInvoiceStatus(uid))!['status'],
      'abandoned',
    );
    expect(
      (await queue.invoiceSteps(uid)).every((s) => s['state'] == 'abandoned'),
      isTrue,
    );
    final sql = await db.database;
    expect(
      (await sql.query('business_operation_lines')).every(
        (l) =>
            l['receipt_task_uid'] == null &&
            l['receipt_quantity'] != null &&
            l['receipt_amount'] != null,
      ),
      isTrue,
    );
    await expectLater(
      references.retrySupplierInvoiceStep(uid),
      throwsStateError,
    );
    await queue.recoverAfterProcessRestart();
    expect(transport.posts.length, 1);
    transport.fail = 3;
    final second = await references.createSupplierReceipts(items: items);
    expect(second['status'], 'partial');
    expect(second['can_abandon'], false);
    await expectLater(
      references.abandonSupplierInvoice(second['batch_uid'] as String),
      throwsStateError,
    );
  });
  test(
    'cancelled before any I/O can abandon but unknown supply cannot',
    () async {
      final result = await references.createSupplierReceipts(items: items);
      final uid = result['batch_uid'] as String;
      await queue.cancelPending();
      expect(
        (await references.supplierInvoiceStatus(uid))!['can_abandon'],
        true,
      );
      await references.abandonSupplierInvoice(uid);
      transport.fail = 1;
      transport.code = 503;
      await dispatcher.start();
      final second = await references.createSupplierReceipts(items: items);
      expect(second['status'], 'uncertain');
      expect(second['can_abandon'], false);
      await expectLater(
        references.abandonSupplierInvoice(second['batch_uid'] as String),
        throwsStateError,
      );
    },
  );
  test('token replacement during POST readback holds original receipt and does not send movement using old token', () async {
    transport.readStarted = Completer<void>();
    transport.releaseRead = Completer<void>();
    await dispatcher.start();
    final pending = references.createSupplierReceipts(items: items);
    await transport.readStarted!.future;
    await tokenStore.writeToken('new');
    await dispatcher.onTokenSaved();
    transport.releaseRead!.complete();
    final result = await pending;
    expect(result['status'], 'uncertain');
    expect(transport.posts.length, 1);
    expect(transport.postTokens.single, 'Bearer fake');
  });
  test('token replacement during reconcile readback never confirms receipt or moves', () async {
    transport.fail = 1;
    transport.code = 503;
    transport.saveFailure = true;
    await dispatcher.start();
    final result = await references.createSupplierReceipts(items: items);
    final uid = result['batch_uid'] as String;
    transport.readStarted = Completer<void>();
    transport.releaseRead = Completer<void>();
    final pending = references.reconcileSupplierInvoiceStep(uid);
    await transport.readStarted!.future;
    await tokenStore.writeToken('new');
    await dispatcher.onTokenSaved();
    transport.releaseRead!.complete();
    final after = await pending;
    expect(after['status'], 'uncertain');
    expect(transport.posts.length, 1);
  });
  test('receipt readback rejects unchanged quantity and price when header sum or discount differs', () async {
    transport.wrongSum = true;
    await dispatcher.start();
    final result = await references.createSupplierReceipts(items: items);
    final uid = result['batch_uid'] as String;
    expect(result['status'], 'uncertain');
    expect(transport.posts.length, 1);
    transport.wrongSum = false;
    transport.wrongDiscount = true;
    expect(
      (await references.reconcileSupplierInvoiceStep(uid))['status'],
      'uncertain',
    );
    expect(transport.posts.length, 1);
    transport.wrongDiscount = false;
    await references.reconcileSupplierInvoiceStep(uid);
    await until(uid, 'accepted');
  });
  test('physical invoice group with received sibling cannot create a fresh receipt', () async {
    final sql = await db.database;
    final op = (await sql.query('business_operations')).single;
    final supplier = (await sql.query('suppliers')).single['id'];
    final groupUid = 'calendar-split-invoice-123-0';
    await sql.update(
      'business_operations',
      {'operation_uid': groupUid},
      where: 'id=?',
      whereArgs: [op['id']],
    );
    final card = await sql.insert('business_operation_supplier_cards', {
      'operation_id': op['id'],
      'supplier_id': supplier,
      'calendar_date': '2026-12-28',
      'request_status': 'confirmed',
    });
    for (final item in items) {
      item['line'] = <String, Object?>{
        ...Map<String, Object?>.from(item['line'] as Map),
        'operation_id': op['id'],
        'operation_uid': groupUid,
        'supplier_card_id': card,
        'supplier_calendar_date': '2026-12-28',
      };
    }
    final historicOp = await sql.insert('business_operations', {
      'operation_uid': 'calendar-split-invoice-123-1',
      'operation_type': 'order',
      'business_status': 'completed',
      'organization_moysklad_id_snapshot': 'org',
      'created_at': 1,
      'updated_at': 1,
    });
    final historical = Map<String, Object?>.from(
      (await sql.query('business_operation_lines')).first,
    )..remove('id');
    historical.addAll({
      'operation_id': historicOp,
      'received_at': 123,
      'receipt_status': 'accepted',
      'receipt_moysklad_id': 'old-receipt',
    });
    await sql.insert('business_operation_lines', historical);
    await expectLater(
      references.createSupplierReceipts(items: items),
      throwsStateError,
    );
    expect(await sql.query('supplier_invoice_steps'), isEmpty);
    expect(transport.posts, isEmpty);
  });
  test('authoritative unit ambiguity after preview rejects all invoice rows before any queue reservation', () async {
    final sql = await db.database;
    final id = (items.last['line'] as Map)['id'];
    await sql.update(
      'business_operation_lines',
      {
        'custom_uom_name_snapshot': null,
        'display_uom_name_snapshot': 'kg',
        'display_quantity': 3.0,
      },
      where: 'id=?',
      whereArgs: [id],
    );
    await expectLater(
      references.createSupplierReceipts(items: items),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Проверьте единицу товара'),
        ),
      ),
    );
    expect(await sql.query('api_tasks'), isEmpty);
    expect(await sql.query('supplier_invoice_steps'), isEmpty);
    expect(
      (await sql.query('business_operation_lines'))
          .every((r) => r['receipt_task_uid'] == null),
      isTrue,
    );
    expect(transport.posts, isEmpty);
  });
  test('filtered backup queue loss freezes every unfinished step and never automatically writes', () async {
    final result = await references.createSupplierReceipts(items: items);
    final uid = result['batch_uid'] as String;
    expect(result['status'], 'pending');
    final sql = await db.database;
    await sql.delete('api_tasks');
    await queue.recoverAfterProcessRestart();
    final steps = await queue.invoiceSteps(uid);
    expect(steps.every((s) => s['state'] == 'uncertain'), isTrue);
    await dispatcher.start();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(transport.posts, isEmpty);
    expect(
      (await references.reconcileSupplierInvoiceStep(uid))['status'],
      'uncertain',
    );
    expect(transport.posts, isEmpty);
  });
}
