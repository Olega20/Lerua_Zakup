import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_dispatcher.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_repository.dart';
import 'package:lerua_zakup/features/connectivity/domain/api_task.dart';
import 'package:lerua_zakup/features/connectivity/data/moysklad_api_client.dart';
import 'package:lerua_zakup/features/references/data/reference_data_repository.dart';
import 'package:lerua_zakup/features/warehouse_journal/data/warehouse_journal_repository.dart';
import 'package:lerua_zakup/features/references/presentation/reference_screens.dart';
import 'package:lerua_zakup/features/references/presentation/product_inventory_screens.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:lerua_zakup/features/calendar/presentation/full_calendar_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TokenStore implements SecureTokenStore {
  @override
  Future<String?> readToken() async => 'test-token';
  @override
  Future<void> writeToken(String value) async {}
  @override
  Future<void> deleteToken() async {}
}

class _ReceiptTransport
    implements MoySkladHttpTransport, MoySkladHttpWriteTransport {
  final List<Map<String, Object?>> bodies = [];
  final List<Map<String, Object?>> documents = [];
  final List<String> paths = [];
  int? failPost;
  int failureStatus = 400;
  bool storeFailedDocument = false;
  bool omitReadback = false;
  bool duplicateReadback = false;
  bool mismatchReadback = false;

  @override
  Future<MoySkladHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    final filter = uri.queryParameters['filter'];
    final rows = omitReadback
        ? <Map<String, Object?>>[]
        : documents
              .where((d) => filter == 'externalCode=${d['externalCode']}')
              .toList();
    if (duplicateReadback && rows.isNotEmpty)
      rows.add({...rows.first, 'id': 'duplicate'});
    if (mismatchReadback && rows.isNotEmpty)
      rows[0] = {...rows[0], 'applicable': false};
    return MoySkladHttpResponse(
      statusCode: 200,
      body: jsonEncode({
        'rows': rows,
        'meta': {'size': rows.length},
      }),
    );
  }

  @override
  Future<MoySkladHttpResponse> post(
    Uri uri, {
    required Map<String, String> headers,
    required Object body,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    bodies.add(Map<String, Object?>.from(body as Map));
    paths.add(uri.path);
    final doc = {...bodies.last, 'id': 'supply-${bodies.length}'};
    if (failPost == bodies.length) {
      if (storeFailedDocument) documents.add(doc);
      return MoySkladHttpResponse(statusCode: failureStatus, body: '{}');
    }
    documents.add(doc);
    return MoySkladHttpResponse(
      statusCode: 201,
      body: jsonEncode({
        'id': 'supply-${bodies.length}',
        'meta': {
          'href':
              'https://api.moysklad.ru/api/remap/1.2/entity/supply/supply-${bodies.length}',
        },
      }),
    );
  }
}

class _FakeApi extends ApiTaskDispatcher {
  _FakeApi(AppDatabase db)
    : super(
        repository: ApiTaskRepository(database: db),
        apiClient: MoySkladApiClient(),
        tokenStore: _TokenStore(),
        internet: const Stream<bool>.empty(),
      );
  bool failService = false;
  bool omitProductUomName = false;
  List<Map<String, dynamic>>? productRows;
  int? reportedProductCount;
  int productPageRequests = 0;
  int supplierSearchRequests = 0;
  List<Map<String, dynamic>>? supplierRows;
  int warehouseRequests = 0;
  int inventoryRequests = 0;
  int inventoryPositionRequests = 0;
  String? lastReadQueue;
  Map<String, String>? lastReadQuery;
  List<Map<String, dynamic>> inventoryRows = [];
  List<Map<String, dynamic>> inventoryPositionRows = [];
  List<Map<String, dynamic>> organizationRows = [];
  List<Map<String, dynamic>> stockByStoreRows = [];
  bool failStockByStore = false;
  int postRequests = 0;
  final List<String> postedPaths = [];
  final List<Map<String, Object?>> postedBodies = [];
  int putRequests = 0;
  Map<String, Object?>? postedBody;
  String? postedPath;
  Map<String, Object?>? putBody;

  @override
  Future<Map<String, Object?>> requestPost({
    required String uid,
    required String type,
    required String logicalQueue,
    required String path,
    required Map<String, Object?> body,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    postRequests++;
    postedPath = path;
    postedBody = body;
    postedPaths.add(path);
    postedBodies.add(body);
    return {
      'id': 'created-inventory-1',
      'meta': {
        'href': 'https://api.moysklad.ru/api/remap/1.2/entity/inventory/created-inventory-1',
      },
    };
  }

  @override
  Future<Map<String, Object?>> requestPut({
    required String uid,
    required String type,
    required String logicalQueue,
    required String path,
    required Map<String, Object?> body,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    putRequests++;
    putBody = body;
    if (path.endsWith('/positions/position-1') &&
        inventoryPositionRows.isNotEmpty)
      inventoryPositionRows[0]['quantity'] = body['quantity'];
    return {'id': 'updated-position'};
  }

  @override
  Future<List<ApiTask>> listTasks({
    String? logicalQueue,
    Set<ApiTaskStatus>? statuses,
  }) async => [];

  @override
  Future<Map<String, Object?>> requestGet({
    required String uid,
    required String type,
    required String logicalQueue,
    required String path,
    Map<String, String> query = const {},
    Duration timeout = const Duration(minutes: 3),
  }) async {
    lastReadQueue = logicalQueue;
    lastReadQuery = query;
    if (path == '/entity/store') {
      warehouseRequests++;
      return {
        'rows': [
          {'id': 'direct-store-1', 'name': 'Склад напрямую', 'archived': false},
        ],
        'meta': {'size': 1},
      };
    }
    if (path == '/entity/inventory/remote-inventory-1')
      return {'id': 'remote-inventory-1', 'enters': [], 'losses': []};
    if (path.endsWith('/positions/position-1'))
      return inventoryPositionRows.single;
    if (path == '/entity/inventory') inventoryRequests++;
    if (path.endsWith('/positions')) inventoryPositionRequests++;
    if (path == '/entity/inventory') {
      if (postedBody != null &&
          postedPath == '/entity/inventory' &&
          query['filter'] == 'externalCode=${postedBody!['externalCode']}')
        return {
          'rows': [
            {'id': 'created-inventory-1', ...postedBody!},
          ],
          'meta': {'size': 1},
        };
      return {
        'rows': inventoryRows,
        'meta': {'size': inventoryRows.length},
      };
    }
    if (path.endsWith('/positions')) {
      if (path == '/entity/inventory/created-inventory-1/positions' &&
          postedBody != null) {
        final rows = (postedBody!['positions'] as List)
            .map(
              (p) => {
                ...Map<String, Object?>.from(p as Map),
                'calculatedQuantity': 7,
              },
            )
            .toList();
        return {
          'rows': rows,
          'meta': {'size': rows.length},
        };
      }
      return {
        'rows': inventoryPositionRows,
        'meta': {'size': inventoryPositionRows.length},
      };
    }
    if (failService && path == '/entity/service') {
      throw StateError('network');
    }
    if (path == '/entity/product') {
      productPageRequests++;
      final source = productRows == null
          ? (query['filter'] == 'archived=false'
                ? [
                    {
                      'id': 'p-1',
                      'name': 'Крепёж',
                      'archived': false,
                      'productType': 'GOOD',
                      'uom': omitProductUomName
                          ? {
                              'meta': {
                                'href': 'https://api.moysklad.ru/api/remap/1.2/entity/uom/uom-1',
                              },
                            }
                          : {'name': 'шт'},
                      'meta': {
                        'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/p-1',
                      },
                    },
                  ]
                : <Map<String, dynamic>>[])
          : productRows!
                .where(
                  (row) =>
                      row['archived'] == (query['filter'] == 'archived=true'),
                )
                .toList();
      final offset = int.tryParse(query['offset'] ?? '0') ?? 0;
      final limit = int.tryParse(query['limit'] ?? '100') ?? 100;
      final page = source.skip(offset).take(limit).toList();
      return {
        'rows': page,
        'meta': {'size': reportedProductCount ?? source.length},
      };
    }
    if (path == '/entity/counterparty') {
      supplierSearchRequests++;
      if (supplierRows != null) {
        return {
          'rows': supplierRows!,
          'meta': {'size': supplierRows!.length},
        };
      }
      return {
        'rows': [
          {
            'id': 'supplier-search-1',
            'name': '\u041f\u043e\u0441\u0442\u0430\u0432\u0449\u0438\u043a \u0442\u0435\u0441\u0442\u043e\u0432\u044b\u0439',
            'phone': '123',
          },
        ],
        'meta': {'size': 1},
      };
    }
    if (path == '/entity/uom/uom-1') {
      return {'name': '\u0448\u0442'};
    }
    if (path == '/entity/organization') {
      return {
        'rows': organizationRows,
        'meta': {'size': organizationRows.length},
      };
    }
    if (path == '/report/stock/bystore') {
      if (failStockByStore) throw StateError('stock by store unavailable');
      return {
        'rows': stockByStoreRows,
        'meta': {'size': stockByStoreRows.length},
      };
    }
    if (path == '/report/stock/all') {
      return {
        'rows': [
          {
            'meta': {
              'href':
                  'https://api.moysklad.ru/api/remap/1.2/entity/product/p-1',
            },
            'quantity': 7,
          },
        ],
        'meta': {'size': 1},
      };
    }
    return {
      'rows': [],
      'meta': {'size': 0},
    };
  }
}

class _SupplierEditorReferences extends Fake
    implements ReferenceDataRepository {
  final releasePhoneWrite = Completer<void>();
  final supplier = <String, Object?>{
    'id': 42,
    'moysklad_id': 'remote-supplier',
    'name': 'Поставщик из поиска',
    'relevance_status': 'other',
  };

  @override
  Future<List<Map<String, Object?>>> suppliers({
    String search = '',
    String status = 'current',
  }) async => status == 'other' ? [Map.of(supplier)] : [];

  @override
  Future<List<Map<String, dynamic>>> searchSuppliers(String q) async => [
    {'id': 'remote-supplier', 'name': 'Поставщик из поиска'},
  ];

  @override
  Future<void> openSupplierCard(Map<String, dynamic> r) async {}

  @override
  Future<Map<String, Object?>?> supplierByMoyskladId(String id) async =>
      Map.of(supplier);

  @override
  Future<List<Map<String, Object?>>> supplierPaymentDetails(int id) async => [
    Map.of(supplier),
  ];

  @override
  Future<List<Map<String, Object?>>> paymentMethods() async => [
    {'id': 7, 'name': 'Карта организации'},
  ];

  @override
  Future<void> setSupplierPaymentMethod(int id, int? method) async {
    supplier['payment_method_id'] = method;
    supplier['organization_name'] = method == 7 ? 'ООО Снабжение' : null;
  }

  @override
  Future<void> updateSupplierContact({
    required int supplierId,
    required String phone,
    required String method,
  }) async {
    await releasePhoneWrite.future;
    supplier['phone'] = phone;
    supplier['preferred_contact_method'] = method;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late AppDatabase db;
  late _FakeApi api;
  late WarehouseJournalRepository journal;
  late ReferenceDataRepository repository;
  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    api = _FakeApi(db);
    journal = WarehouseJournalRepository(database: db);
    repository = ReferenceDataRepository(
      database: db,
      api: api,
      warehouseJournal: journal,
    );
    final sql = await db.database;
    await sql.insert('warehouses', {'moysklad_id': 'w-1', 'name': 'Склад 1'});
    await sql.insert('warehouses', {'moysklad_id': 'w-2', 'name': 'Склад 2'});
  });
  tearDown(() async {
    await db.close();
  });

  Future<void> seedSearchProducts() async {
    final sql = await db.database;
    for (final entry in [
      ('pkg', 'Упаковка круассан', 'relevant', 0),
      ('fish', 'Лосось на киш', 'relevant', 0),
      ('butter', 'Масло сливочное высшее качество', 'relevant', 0),
      ('honey', 'Мёд цветочный', 'relevant', 0),
      ('wrong', 'Упаковка эклер', 'relevant', 0),
      ('not', 'Круассан упаковочный', 'irrelevant', 0),
      ('old', 'Упаковка круассан архив', 'relevant', 1),
    ]) {
      await sql.insert('products', {
        'moysklad_id': entry.$1,
        'name': entry.$2,
        'kind': 'product',
        'relevance_status': entry.$3,
        'is_archived': entry.$4,
        'is_purchase': entry.$1 == 'pkg' ? 1 : 0,
        'raw_sync_json': jsonEncode({
          'code': entry.$1 == 'pkg' ? 'AB-123' : 'ZZ',
          'article': entry.$1 == 'pkg' ? 'XK 55' : 'ZZ',
        }),
      });
    }
  }

  test('catalog and calendar search use all Unicode word prefixes, preserve filters and codes', () async {
    await seedSearchProducts();
    Future<List<String>> names(
      String q, {
      String? status = 'relevant',
      String? type,
    }) async => (await repository.products(
      search: q,
      status: status,
      operationFilter: type,
    )).map((r) => r['name'] as String).toList();
    expect(await names('упа кру'), ['Упаковка круассан']);
    expect(await names('КРУ   уПА'), ['Упаковка круассан']);
    expect(await names('ло ки'), ['Лосось на киш']);
    expect(await names('ма сли вы'), ['Масло сливочное высшее качество']);
    expect(await names('  мед-ЦВ '), ['Мёд цветочный']);
    expect(await names('упа экл'), ['Упаковка эклер']);
    expect(await names('упа ябл'), isEmpty);
    expect(
      await names('паковка кру'),
      isEmpty,
    ); // inventory uses prefixes, not interior substrings
    expect(await names('AB-123'), ['Упаковка круассан']);
    expect(await names('XK 55'), ['Упаковка круассан']);
    expect(await names('  '), hasLength(5));
    expect(await names('упа кру', type: 'order'), isEmpty);
    expect(await names('упа кру', type: 'purchase'), ['Упаковка круассан']);
    expect(await names('упа кру', status: 'irrelevant'), [
      'Круассан упаковочный',
    ]);
  });
  test('negative and misplaced stock use the same search while warehouse identity stays exact', () async {
    await seedSearchProducts();
    final sql = await db.database;
    final product =
        (await sql.query(
              'products',
              where: 'moysklad_id=?',
              whereArgs: ['pkg'],
            )).single['id']
            as int;
    final wrong =
        (await sql.query(
              'products',
              where: 'moysklad_id=?',
              whereArgs: ['wrong'],
            )).single['id']
            as int;
    final warehouse =
        (await sql.query(
              'warehouses',
              where: 'moysklad_id=?',
              whereArgs: ['w-1'],
            )).single['id']
            as int;
    final location = await sql.insert('storage_locations', {
      'warehouse_id': warehouse,
      'name': 'Полка',
      'created_at': 1,
      'updated_at': 1,
    });
    for (final item in [product, wrong]) {
      await sql.insert('product_warehouse_stock', {
        'product_id': item,
        'warehouse_moysklad_id': 'w-2',
        'warehouse_name': 'Склад 2',
        'stock': -2.0,
        'updated_at': 1,
      });
      await sql.insert('product_storage_assignments', {
        'product_id': item,
        'warehouse_id': warehouse,
        'storage_location_id': location,
        'assigned_at': 1,
      });
    }
    expect(
      (await repository.negativeStockItems(search: 'кру упа'))
          .single['product_id'],
      product,
    );
    expect(
      (await repository.misplacedStockItems(search: 'кру упа'))
          .single['product_id'],
      product,
    );
    expect(await repository.negativeStockItems(search: 'упа ябл'), isEmpty);
    expect(await repository.misplacedStockItems(), hasLength(2));
    expect(
      await repository.products(search: 'упа кру', warehouseMoyskladId: 'w-2'),
      isEmpty,
    );
  });
  test('supplier search uses the same local multi-prefix matcher and one bounded discovery query', () async {
    final sql = await db.database;
    await sql.insert('suppliers', {
      'moysklad_id': 's-local',
      'name': 'Центр упаковки и дизайна',
      'relevance_status': 'current',
    });
    await sql.insert('suppliers', {
      'moysklad_id': 's-wrong',
      'name': 'Центр ремонта',
      'relevance_status': 'current',
    });
    expect(
      (await repository.suppliers(search: 'ДИЗ цен УПА')).single['moysklad_id'],
      's-local',
    );
    api.supplierRows = [
      {'id': 's-remote', 'name': 'Центр упаковки новый'},
      {'id': 'wrong', 'name': 'Центр ремонта'},
    ];
    final remote = await repository.searchSuppliers('цен упак');
    expect(api.supplierSearchRequests, 1);
    expect(api.lastReadQuery?['search'], 'упак');
    expect(remote.map((r) => r['id']), ['s-remote']);
  });
  testWidgets(
    'actual products screen handles partial terms and clears search',
    (tester) async {
      await tester.runAsync(seedSearchProducts);
      await tester.pumpWidget(
        MaterialApp(home: InventoryCatalogScreen(repository: repository)),
      );
      Future<void> wait(Finder finder) async {
        for (
          var attempt = 0;
          attempt < 120 && finder.evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        expect(finder, findsOneWidget);
      }

      await wait(find.text('Лосось на киш'));
      await tester.enterText(find.byType(TextField), 'упа кру');
      await tester.pump();
      await wait(find.text('Упаковка круассан'));
      expect(find.text('Упаковка эклер'), findsNothing);
      await tester.enterText(find.byType(TextField), '');
      await wait(find.text('Лосось на киш'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'calendar quick request uses multi-prefix search and keeps warehouse operation filters',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(() async {
        await seedSearchProducts();
        final sql = await db.database;
        final pkg =
            (await sql.query(
                  'products',
                  where: 'moysklad_id=?',
                  whereArgs: ['pkg'],
                )).single['id']
                as int;
        await sql.insert('product_warehouse_stock', {
          'product_id': pkg,
          'warehouse_moysklad_id': 'w-1',
          'warehouse_name': 'Склад 1',
          'stock': 10.0,
          'updated_at': 1,
        });
      });
      Future<void> wait(Finder finder) async {
        for (
          var attempt = 0;
          attempt < 120 && finder.evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(finder, findsOneWidget);
      }

      await tester.pumpWidget(
        MaterialApp(
          home: FullCalendarScreen(
            now: DateTime(2026, 12, 25),
            repository: CalendarRepository(database: db),
            referenceRepository: repository,
          ),
        ),
      );
      final button = find.byKey(const ValueKey('calendar-add-request'));
      await wait(button);
      await tester.tap(button);
      await tester.pump(const Duration(milliseconds: 300));
      await wait(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'кру упа');
      await tester.pump();
      await wait(find.text('Упаковка круассан'));
      expect(find.text('Круассан упаковочный'), findsNothing);
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      await wait(find.text('Введите название товара'));
      expect(find.text('Упаковка круассан'), findsNothing);
    },
  );

  test('short page cannot mark existing products absent', () async {
    final sql = await db.database;
    await sql.insert('products', {
      'moysklad_id': 'known',
      'name': 'Known',
      'kind': 'product',
    });
    api.reportedProductCount = 250;
    await expectLater(repository.syncProducts(), throwsFormatException);
    expect((await sql.query('products')).single['is_present'], 1);
    expect((await sql.query('sync_runs')).single['status'], 'failed');
  });
  test(
    'receipt unit mode update waits for a concurrent SQLite writer',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'lerua-receipt-unit-busy-',
      );
      final path = '${directory.path}${Platform.pathSeparator}receipt.db';
      final first = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: path,
      );
      final second = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: path,
      );
      final releaseWriter = Completer<void>();
      try {
        final firstDb = await first.database;
        final secondDb = await second.database;
        final operationId = await firstDb.insert('business_operations', {
          'operation_uid': 'receipt-unit-busy',
          'operation_type': 'purchase',
          'business_status': 'completed',
          'payload_json': '{}',
          'created_at': 1,
          'updated_at': 1,
        });
        final lineId = await firstDb.insert('business_operation_lines', {
          'operation_id': operationId,
          'product_moysklad_id_snapshot': 'receipt-unit-product',
          'product_name_snapshot': 'Товар',
          'quantity': 1,
          'uom_name_snapshot': 'шт',
        });

        final writer = secondDb.transaction((txn) async {
          await txn.insert('app_settings', {
            'key': 'hold_receipt_unit_write',
            'value': '1',
            'updated_at': 1,
          });
          await releaseWriter.future;
        });
        final releaseTimer =
            Future<void>.delayed(const Duration(milliseconds: 150)).then((_) {
              if (!releaseWriter.isCompleted) releaseWriter.complete();
            });

        await ReferenceDataRepository(
          database: first,
          api: api,
        ).updateReceiptUnitMode(lineId: lineId, useBaseUnit: true);
        await releaseTimer;
        await writer;

        final saved = await firstDb.query(
          'business_operation_lines',
          where: 'id=?',
          whereArgs: [lineId],
        );
        expect(saved.single['receipt_use_base_unit'], 1);
      } finally {
        if (!releaseWriter.isCompleted) releaseWriter.complete();
        await first.close();
        await second.close();
        await directory.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'invalid second receipt group rolls back all reservations and tasks',
    () async {
      final sql = await db.database;
      final supplier = await sql.insert('suppliers', {
        'moysklad_id': 's',
        'name': 'Supplier',
      });
      final op = await sql.insert('business_operations', {
        'operation_uid': 'op',
        'operation_type': 'purchase',
        'business_status': 'completed',
        'created_at': 1,
        'updated_at': 1,
      });
      final id = await sql.insert('business_operation_lines', {
        'operation_id': op,
        'supplier_id': supplier,
        'product_name_snapshot': 'P',
        'product_moysklad_id_snapshot': 'p',
        'quantity': 1,
        'uom_name_snapshot': 'kg',
      });
      await expectLater(
        repository.createSupplierReceipts(
          items: [
            for (var n = 0; n < 2; n++)
              {
                'line': {
                  'id': id + n,
                  'organization_moysklad_id_snapshot': 'org',
                  'supplier_moysklad_id': 's',
                  'warehouse_moysklad_id_snapshot': 'w-$n',
                  'product_moysklad_id_snapshot': 'p',
                  'product_kind_snapshot': 'product',
                },
                'displayQuantity': 1.0,
                'totalAmountCents': 100,
              },
          ],
        ),
        throwsStateError,
      );
      expect(await sql.query('api_tasks'), isEmpty);
      expect(
        (await sql.query('business_operation_lines'))
            .single['receipt_task_uid'],
        isNull,
      );
    },
  );
  test(
    'batch supplier receipt sends one supply with store and formatted moment',
    () async {
      final sql = await db.database;
      final supplierId = await sql.insert('suppliers', {
        'moysklad_id': 'counterparty-receipt',
        'name': 'Поставщик приёмки',
      });
      final productId = await sql.insert('products', {
        'moysklad_id': 'product-receipt',
        'name': 'Товар приёмки',
        'kind': 'product',
      });
      final operationId = await sql.insert('business_operations', {
        'operation_uid': 'receipt-operation-1',
        'operation_type': 'purchase',
        'business_status': 'completed',
        'supplier_id': supplierId,
        'organization_moysklad_id_snapshot': 'org-receipt',
        'payload_json': '{}',
        'created_at': DateTime.now().millisecondsSinceEpoch,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      });
      final warehouse = (await sql.query(
        'warehouses',
        columns: ['id'],
        where: 'moysklad_id=?',
        whereArgs: ['w-1'],
        limit: 1,
      )).single;
      final lineIds = <int>[];
      for (var index = 0; index < 2; index++) {
        lineIds.add(
          await sql.insert('business_operation_lines', {
            'operation_id': operationId,
            'product_id': productId,
            'product_moysklad_id_snapshot': 'product-receipt',
            'product_name_snapshot': 'Товар приёмки $index',
            'quantity': 2.0,
            'uom_name_snapshot': 'шт',
            'warehouse_id': warehouse['id'],
            'warehouse_name_snapshot': 'Склад 1',
            'supplier_id': supplierId,
            'supplier_name_snapshot': 'Поставщик приёмки',
            'conversion_factor_snapshot': index == 0 ? 12.0 : 10.0,
            'custom_uom_name_snapshot': 'pack',
            'display_uom_name_snapshot': 'pack',
            'display_quantity': 2.0 / (index == 0 ? 12.0 : 10.0),
          }),
        );
      }

      final transport = _ReceiptTransport();
      final dispatcher = ApiTaskDispatcher(
        repository: ApiTaskRepository(database: db),
        apiClient: MoySkladApiClient(transport: transport),
        tokenStore: _TokenStore(),
        internet: const Stream<bool>.empty(),
        connectivitySnapshot: () => true,
      );
      final receiptRepository = ReferenceDataRepository(
        database: db,
        api: dispatcher,
      );
      try {
        await dispatcher.start();
        final result = await receiptRepository.createSupplierReceipts(
          items: [
            for (var index = 0; index < lineIds.length; index++)
              {
                'line': {
                  'id': lineIds[index],
                  'organization_moysklad_id_snapshot': 'org-receipt',
                  'supplier_moysklad_id': 'counterparty-receipt',
                  'product_moysklad_id_snapshot': 'product-receipt',
                  'product_kind_snapshot': 'product',
                  'warehouse_moysklad_id_snapshot': 'w-1',
                  'warehouse_name_snapshot': 'Склад 1',
                  'conversion_factor_snapshot': index == 0 ? 12.0 : 10.0,
                  'uom_name_snapshot': 'шт',
                  'custom_uom_name_snapshot': 'pack',
                  'display_uom_name_snapshot': 'pack',
                  'display_quantity': 2.0 / (index == 0 ? 12.0 : 10.0),
                  'quantity': 2.0,
                  'calendar_uom_name_snapshot': 'pack',
                  'calendar_quantity': 2.0 / (index == 0 ? 12.0 : 10.0),
                  'product_name_snapshot': 'Товар приёмки $index',
                },
                'displayQuantity': index == 0 ? 3.0 : 2.0,
                'totalAmountCents': index == 0 ? 12500 : 12501,
                'useBaseUnit': index == 0,
              },
          ],
        );

        expect(result['status'], 'accepted');
        expect(transport.bodies, hasLength(1));
        final body = transport.bodies.single;
        expect(body['name'], '');
        expect(body['store'], {
          'meta': {
            'href': 'https://api.moysklad.ru/api/remap/1.2/entity/store/w-1',
            'type': 'store',
            'mediaType': 'application/json',
          },
        });
        expect(
          body['moment'],
          matches(
            RegExp(r'^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$'),
          ),
        );
        expect(body['positions'], hasLength(2));
        final positions = body['positions'] as List;
        expect(positions[0]['quantity'], 3.0);
        expect(positions[1]['quantity'], 20.0);
        final firstPrice = positions[0]['price'] as num;
        final secondPrice = positions[1]['price'] as num;
        expect(firstPrice, closeTo(12500 / 3, 0.0000001));
        expect(secondPrice, 625.05);
        // MoySklad's unit price is expressed in kopecks. Fractional
        // kopecks are required to preserve an exact entered line total.
        expect(
          firstPrice * (positions[0]['quantity'] as num),
          closeTo(12500, 0.0000001),
        );
        expect(
          secondPrice * (positions[1]['quantity'] as num),
          closeTo(12501, 0.0000001),
        );
        final saved = await sql.query(
          'business_operation_lines',
          where: 'id IN (?,?)',
          whereArgs: lineIds,
        );
        expect(
          saved.every((line) => line['receipt_status'] == 'accepted'),
          isTrue,
        );
        expect(saved.map((line) => line['receipt_moysklad_id']).toSet(), {
          'supply-1',
        });
        final savedById = {for (final line in saved) line['id']: line};
        expect(savedById[lineIds[0]]?['receipt_use_base_unit'], 1);
        expect(savedById[lineIds[1]]?['receipt_use_base_unit'], 0);
        expect(savedById[lineIds[0]]?['receipt_amount'], 125.0);
        expect(savedById[lineIds[1]]?['receipt_amount'], 125.01);
      } finally {
        await dispatcher.dispose();
      }
    },
  );

  test(
    'remote MoySklad inventories are fetched live and not stored locally',
    () async {
      api.inventoryRows = [
        {
          'id': 'remote-inventory-1',
          'name': 'Пересчёт склада',
          'store': {'name': 'Склад 1'},
        },
      ];

      final remote = await repository.moySkladInventories();

      expect(remote.single['id'], 'remote-inventory-1');
      expect(await repository.inventorySessions(), isEmpty);
      expect(await api.listTasks(), isEmpty);
    },
  );

  test('remote inventory position updates use PUT and are journaled', () async {
    api.inventoryPositionRows = [
      {
        'id': 'position-1',
        'quantity': 3,
        'assortment': {
          'name': 'Саморез',
          'uom': {'name': 'kg'},
          'meta': {
            'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/remote-product',
          },
        },
      },
    ];
    final positions = await repository.moySkladInventoryPositions(
      'remote-inventory-1',
    );
    expect(positions.single['id'], 'position-1');
    expect(api.inventoryPositionRequests, 1);

    await repository.updateMoySkladInventoryPosition(
      inventoryId: 'remote-inventory-1',
      positionId: 'position-1',
      expectedQuantity: 3,
      expectedProductId: 'remote-product',
      productName: 'Саморез',
      quantity: 8,
      documentName: 'Пересчёт склада',
    );

    expect(api.putRequests, 1);
    expect(api.putBody, {'quantity': 8.0});
    final entries = await journal.latestEntries();
    expect(entries.single['summary'], 'Пересчёт склада');
    expect(entries.single['state'], 'updated');
    final events = await journal.events(entries.single['id'] as int);
    expect(events.single['event_type'], 'position_updated');
  });

  test('warehouse sync uses the shared API task dispatcher', () async {
    await repository.syncWarehouses();
    expect(api.warehouseRequests, 1);
    expect(api.lastReadQueue, 'warehouses');
    expect(api.lastReadQuery, {
      'limit': '100',
      'offset': '0',
      'filter': 'archived=false',
    });
    final warehouses = await repository.warehouses();
    expect(warehouses, hasLength(1));
    expect(warehouses.single['moysklad_id'], 'direct-store-1');
    expect(warehouses.single['name'], 'Склад напрямую');
  });

  test('negative stock defaults to current products and can include all non-archived products', () async {
    final sql = await db.database;
    final currentId = await sql.insert('products', {
      'moysklad_id': 'current-negative',
      'name': 'Актуальный отрицательный товар',
      'kind': 'product',
      'relevance_status': 'relevant',
      'uom_name': 'шт',
    });
    final otherId = await sql.insert('products', {
      'moysklad_id': 'other-negative',
      'name': 'Неактуальный отрицательный товар',
      'kind': 'product',
      'relevance_status': 'irrelevant',
      'uom_name': 'шт',
    });
    final archivedId = await sql.insert('products', {
      'moysklad_id': 'archived-negative',
      'name': 'Архивный товар',
      'kind': 'product',
      'is_archived': 1,
    });
    for (final entry in [
      (currentId, -3.0),
      (otherId, -5.0),
      (archivedId, -8.0),
    ]) {
      await sql.insert('product_warehouse_stock', {
        'product_id': entry.$1,
        'warehouse_moysklad_id': 'w-1',
        'warehouse_name': 'Склад 1',
        'stock': entry.$2,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      });
    }

    final currentRows = await repository.negativeStockItems();
    expect(currentRows, hasLength(1));
    expect(currentRows.single['product_id'], currentId);
    expect(currentRows.single['stock'], -3);

    final allRows = await repository.negativeStockItems(includeOther: true);
    expect(allRows, hasLength(2));
    expect(allRows.map((row) => row['product_id']).toSet(), {
      currentId,
      otherId,
    });
    expect(allRows.any((row) => row['product_id'] == archivedId), isFalse);
  });

  test('misplaced stock excludes every assigned warehouse when a product has multiple assignments', () async {
    final sql = await db.database;
    final productId = await sql.insert('products', {
      'moysklad_id': 'misplaced-product',
      'name': 'Товар не на месте',
      'kind': 'product',
      'uom_name': 'шт',
    });
    final warehouse1 =
        (await sql.query(
              'warehouses',
              where: 'moysklad_id=?',
              whereArgs: ['w-1'],
              limit: 1,
            )).single['id']
            as int;
    final warehouse2 =
        (await sql.query(
              'warehouses',
              where: 'moysklad_id=?',
              whereArgs: ['w-2'],
              limit: 1,
            )).single['id']
            as int;
    await sql.insert('warehouses', {'moysklad_id': 'w-3', 'name': 'Склад 3'});
    await repository.saveStorageLocation(warehouse1, 'Стеллаж А');
    await repository.saveStorageLocation(warehouse2, 'Стеллаж Б');
    final location1 =
        (await repository.storageLocations(warehouse1)).single['id'] as int;
    final location2 =
        (await repository.storageLocations(warehouse2)).single['id'] as int;
    await repository.assignProductsToStorageLocation(
      [productId],
      warehouse1,
      location1,
    );
    await repository.assignProductsToStorageLocation(
      [productId],
      warehouse2,
      location2,
    );
    for (final stock in [
      ('w-1', 'Склад 1', 4.0),
      ('w-2', 'Склад 2', 7.0),
      ('w-3', 'Склад 3', 2.0),
    ]) {
      await sql.insert('product_warehouse_stock', {
        'product_id': productId,
        'warehouse_moysklad_id': stock.$1,
        'warehouse_name': stock.$2,
        'stock': stock.$3,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      });
    }

    final rows = await repository.misplacedStockItems();

    expect(rows, hasLength(1));
    expect(rows.single['warehouse_moysklad_id'], 'w-3');
    expect(rows.single['warehouse_name'], 'Склад 3');
    expect(rows.single['stock'], 2);
    expect(
      (rows.single['assigned_warehouse_name'] as String).split(',').toSet(),
      {'Склад 1', 'Склад 2'},
    );
    expect((rows.single['location_name'] as String).split(',').toSet(), {
      'Стеллаж А',
      'Стеллаж Б',
    });
  });

  test('negative stock correction creates an enter document with fresh positive adjustment', () async {
    final sql = await db.database;
    await sql.insert('organizations', {
      'moysklad_id': 'enter-org',
      'name': 'Организация оприходования',
    });
    api.stockByStoreRows = [
      {
        'meta': {
          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/negative-product',
        },
        'stockByStore': [
          {
            'meta': {
              'href': 'https://api.moysklad.ru/api/remap/1.2/entity/store/w-1',
            },
            'name': 'Склад 1',
            'stock': -4,
          },
        ],
      },
    ];

    final documents = await repository.enterNegativeStockToZero(
      organizationMoyskladId: 'enter-org',
      items: [
        {
          'product_moysklad_id': 'negative-product',
          'warehouse_moysklad_id': 'w-1',
          'name': 'Тестовый товар',
        },
      ],
    );

    expect(documents, 1);
    expect(api.postedPath, '/entity/enter');
    expect(api.postedBody?['name'], '');
    expect(api.postedBody?['organization'], isNotNull);
    expect(api.postedBody?['store'], isNotNull);
    final positions = api.postedBody?['positions'] as List;
    expect(positions.single['quantity'], 4.0);
    expect(api.postRequests, 1);
  });

  test('misplaced stock creates one document per warehouse and stock sign', () async {
    final sql = await db.database;
    await sql.insert('organizations', {
      'moysklad_id': 'bulk-org',
      'name': 'Организация массовой корректировки',
    });
    await sql.update('warehouses', {'is_present': 1, 'is_archived': 0});
    api.stockByStoreRows =
        [
              ('bulk-negative-1', 'w-1', -4.0),
              ('bulk-positive-1', 'w-1', 6.0),
              ('bulk-negative-2', 'w-2', -2.0),
              ('bulk-positive-2', 'w-2', 5.0),
            ]
            .map(
              (item) => {
                'meta': {
                  'href':
                      'https://api.moysklad.ru/api/remap/1.2/entity/product/${item.$1}',
                },
                'stockByStore': [
                  {
                    'meta': {
                      'href':
                          'https://api.moysklad.ru/api/remap/1.2/entity/store/${item.$2}',
                    },
                    'stock': item.$3,
                  },
                ],
              },
            )
            .toList();

    final documents = await repository.enterNegativeStockToZero(
      organizationMoyskladId: 'bulk-org',
      allowPositiveStock: true,
      items: [
        {
          'product_moysklad_id': 'bulk-negative-1',
          'warehouse_moysklad_id': 'w-1',
        },
        {
          'product_moysklad_id': 'bulk-positive-1',
          'warehouse_moysklad_id': 'w-1',
        },
        {
          'product_moysklad_id': 'bulk-negative-2',
          'warehouse_moysklad_id': 'w-2',
        },
        {
          'product_moysklad_id': 'bulk-positive-2',
          'warehouse_moysklad_id': 'w-2',
        },
      ],
    );

    expect(documents, 4);
    expect(api.postRequests, 4);
    expect(api.postedPaths, [
      '/entity/enter',
      '/entity/loss',
      '/entity/enter',
      '/entity/loss',
    ]);
    expect(
      api.postedBodies.map((body) => (body['store'] as Map)['meta']['href']),
      [
        'https://api.moysklad.ru/api/remap/1.2/entity/store/w-1',
        'https://api.moysklad.ru/api/remap/1.2/entity/store/w-1',
        'https://api.moysklad.ru/api/remap/1.2/entity/store/w-2',
        'https://api.moysklad.ru/api/remap/1.2/entity/store/w-2',
      ],
    );
    expect(
      api.postedBodies.map(
        (body) => (body['positions'] as List).single['quantity'],
      ),
      [4.0, 6.0, 2.0, 5.0],
    );
  });

  test('misplaced positive stock is zeroed with a loss document', () async {
    final sql = await db.database;
    await sql.insert('organizations', {
      'moysklad_id': 'loss-org',
      'name': 'Организация списания',
    });
    await sql.insert('warehouses', {
      'moysklad_id': 'w-3',
      'name': 'Склад 3',
      'is_present': 1,
      'is_archived': 0,
    });
    api.stockByStoreRows = [
      {
        'meta': {
          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/misplaced-product',
        },
        'stockByStore': [
          {
            'meta': {
              'href': 'https://api.moysklad.ru/api/remap/1.2/entity/store/w-3',
            },
            'name': 'Склад 3',
            'stock': 6,
          },
        ],
      },
    ];

    final documents = await repository.enterNegativeStockToZero(
      organizationMoyskladId: 'loss-org',
      allowPositiveStock: true,
      items: [
        {
          'product_moysklad_id': 'misplaced-product',
          'warehouse_moysklad_id': 'w-3',
          'name': 'Тестовый товар',
        },
      ],
    );

    expect(documents, 1);
    expect(api.postedPath, '/entity/loss');
    expect(api.postedBody?['name'], '');
    final positions = api.postedBody?['positions'] as List;
    expect(positions.single['quantity'], 6.0);
  });

  testWidgets('supplier search shows locally saved phone and organization', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final references = _SupplierEditorReferences();
    await tester.pumpWidget(
      MaterialApp(home: SuppliersScreen(repository: references)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Поставщик');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.text('Номер не указан'), findsOneWidget);
    expect(find.text('Организация не указана'), findsOneWidget);

    await tester.tap(find.text('Поставщик из поиска'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Не назначен'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Карта организации').last);
    await tester.pumpAndSettle();
    expect(find.text('ООО Снабжение'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '+79990001122');
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Карточка поставщика'), findsOneWidget);
    references.releasePhoneWrite.complete();
    await tester.pumpAndSettle();
    expect(find.text('+79990001122 • Поделиться'), findsOneWidget);
    expect(find.text('ООО Снабжение'), findsOneWidget);
    expect(find.text('Номер не указан'), findsNothing);
    expect(find.text('Организация не указана'), findsNothing);
  });

  testWidgets('supplier search waits for typing to pause', (tester) async {
    // SQLite FFI completes on real async work, while the debounce uses the
    // widget test's fake clock. Wait for the observable UI result without
    // advancing fake time or settling an indefinitely animated spinner.
    Future<void> waitForText(Finder finder) async {
      for (
        var attempt = 0;
        attempt < 120 && finder.evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      expect(finder, findsOneWidget);
    }

    await tester.pumpWidget(
      MaterialApp(home: SuppliersScreen(repository: repository)),
    );
    await waitForText(find.text('Нет актуальных поставщиков'));

    await tester.enterText(
      find.byType(TextField),
      '\u0418\u043c\u043f\u0443\u043b',
    );
    await tester.pump(const Duration(milliseconds: 450));
    expect(api.supplierSearchRequests, 0);

    await tester.pump(const Duration(milliseconds: 100));
    final result = find.text(
      '\u041f\u043e\u0441\u0442\u0430\u0432\u0449\u0438\u043a \u0442\u0435\u0441\u0442\u043e\u0432\u044b\u0439',
    );
    await waitForText(result);
    expect(api.supplierSearchRequests, 1);
    expect(result, findsOneWidget);
  });

  test('storage locations are local and unique case-insensitively within a warehouse', () async {
    final sql = await db.database;
    final w1 =
        (await sql.rawQuery(
              "SELECT id FROM warehouses WHERE moysklad_id='w-1'",
            )).single['id']
            as int;
    final w2 =
        (await sql.rawQuery(
              "SELECT id FROM warehouses WHERE moysklad_id='w-2'",
            )).single['id']
            as int;
    await repository.saveStorageLocation(w1, 'Стеллаж A');
    await expectLater(
      repository.saveStorageLocation(w1, 'стеллаж a'),
      throwsA(isA<StateError>()),
    );
    await repository.saveStorageLocation(w2, 'Стеллаж A');
    expect(await repository.storageLocations(w1), hasLength(1));
    expect(await repository.storageLocations(w2), hasLength(1));
  });

  test('product has one storage location per warehouse and location order is persisted', () async {
    final sql = await db.database;
    final product = await sql.insert('products', {
      'moysklad_id': 'storage-product',
      'name': 'Тестовый товар',
      'kind': 'product',
    });
    final warehouse = await sql.insert('warehouses', {
      'moysklad_id': 'storage-warehouse',
      'name': 'Склад тест',
    });
    await repository.saveStorageLocation(warehouse, 'Стеллаж 1');
    await repository.saveStorageLocation(warehouse, 'Стеллаж 2');
    final locations = await repository.storageLocations(warehouse);
    final first = locations[0]['id'] as int;
    final second = locations[1]['id'] as int;

    await repository.assignProductsToStorageLocation(
      [product],
      warehouse,
      first,
    );
    await repository.assignProductsToStorageLocation(
      [product],
      warehouse,
      second,
    );
    var assignments = await repository.productStorageAssignments(product);
    expect(assignments, hasLength(1));
    expect(assignments.single['storage_location_id'], second);

    await repository.reorderStorageLocations(warehouse, [second, first]);
    final reordered = await repository.storageLocations(warehouse);
    expect(reordered.map((r) => r['id']).toList(), [second, first]);
  });

  test('assigning a supplier to products saves a current local supplier and supports warehouse filtering', () async {
    final sql = await db.database;
    final productId = await sql.insert('products', {
      'moysklad_id': 'supplier-product',
      'name': 'Товар с поставщиком',
      'kind': 'product',
    });
    await sql.insert('warehouses', {
      'moysklad_id': 'supplier-warehouse',
      'name': 'Склад для фильтра',
    });
    await sql.insert('product_warehouse_stock', {
      'product_id': productId,
      'warehouse_moysklad_id': 'supplier-warehouse',
      'warehouse_name': 'Склад для фильтра',
      'stock': 7,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });

    final supplier = {
      'id': 'supplier-from-search',
      'name': 'Поставщик из поиска',
      'phone': '+70000000000',
      'meta': {
        'href': 'https://api.moysklad.ru/api/remap/1.2/entity/counterparty/supplier-from-search',
      },
    };
    await repository.assignSupplierToProducts([productId], supplier);

    final assigned = await repository.productSupplier(productId);
    expect(assigned?['name'], 'Поставщик из поиска');
    expect(assigned?['phone'], '+70000000000');
    expect(assigned?['raw_sync_json'], isNotNull);
    expect(
      (await repository.suppliers(status: 'current')).single['moysklad_id'],
      'supplier-from-search',
    );
    expect(
      (await repository.products()).single['supplier_name'],
      'Поставщик из поиска',
    );
    expect(
      (await repository.products(warehouseMoyskladId: 'supplier-warehouse'))
          .single['id'],
      productId,
    );
    expect(
      await repository.products(warehouseMoyskladId: 'missing-warehouse'),
      isEmpty,
    );
    expect(await repository.productSupplier(productId), isNotNull);
  });

  test('inventory draft snapshots only assigned products and persists counts and skipped decisions', () async {
    final sql = await db.database;
    final organizationId = await sql.insert('organizations', {
      'moysklad_id': 'inventory-org',
      'name': 'Организация для инвентаризации',
    });
    final warehouseId =
        (await sql.query(
              'warehouses',
              where: 'moysklad_id=?',
              whereArgs: ['w-1'],
              limit: 1,
            )).single['id']
            as int;
    await repository.saveStorageLocation(warehouseId, 'Зона А');
    final locationId =
        (await repository.storageLocations(warehouseId)).single['id'] as int;
    final product1 = await sql.insert('products', {
      'moysklad_id': 'inventory-product-1',
      'name': 'Товар первый',
      'kind': 'product',
      'relevance_status': 'relevant',
      'uom_name': 'шт',
    });
    final product2 = await sql.insert('products', {
      'moysklad_id': 'inventory-product-2',
      'name': 'Товар второй',
      'kind': 'product',
      'relevance_status': 'relevant',
      'uom_name': 'шт',
    });
    final irrelevant = await sql.insert('products', {
      'moysklad_id': 'irrelevant-inventory',
      'name': 'Irrelevant',
      'kind': 'product',
      'relevance_status': 'irrelevant',
    });
    final unassigned = await sql.insert('products', {
      'moysklad_id': 'unassigned-inventory',
      'name': 'Unassigned',
      'kind': 'product',
    });
    await repository.assignProductsToStorageLocation(
      [product1, product2, irrelevant, unassigned],
      warehouseId,
      locationId,
    );
    final otherWarehouseId =
        (await sql.query(
              'warehouses',
              where: 'moysklad_id=?',
              whereArgs: ['w-2'],
            )).single['id']
            as int;
    await repository.saveStorageLocation(otherWarehouseId, 'Другой склад');
    final otherLocationId =
        (await repository.storageLocations(otherWarehouseId)).single['id']
            as int;
    await repository.assignProductsToStorageLocation(
      [product1],
      otherWarehouseId,
      otherLocationId,
    );
    await sql.insert('product_warehouse_stock', {
      'product_id': product1,
      'warehouse_moysklad_id': 'w-1',
      'warehouse_name': 'Склад 1',
      'stock': 7,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });

    final sessionId = await repository.createInventoryDraft(
      organizationId: organizationId,
      warehouseId: warehouseId,
      storageLocationIds: [locationId],
    );
    var lines = await repository.inventoryLines(sessionId);
    expect(lines, hasLength(2));
    final stockLine = lines.singleWhere(
      (line) => line['product_name_snapshot'] == 'Товар первый',
    );
    final skippedLine = lines.singleWhere(
      (line) => line['product_name_snapshot'] == 'Товар второй',
    );
    expect(stockLine['expected_stock'], 7);
    expect(stockLine['storage_location_name'], 'Зона А');
    expect(skippedLine['storage_location_name'], 'Зона А');
    await sql.delete(
      'product_storage_assignments',
      where: 'product_id=? AND warehouse_id=?',
      whereArgs: [product1, warehouseId],
    );
    final refreshedLines = await repository.inventoryLines(sessionId);
    expect(refreshedLines, hasLength(2));
    expect(
      refreshedLines.singleWhere(
        (line) => line['id'] == stockLine['id'],
      )['storage_location_name'],
      isNull,
      reason: 'Location on another warehouse must not leak into this draft',
    );

    expect(
      lines.map((line) => line['product_name_snapshot']),
      containsAll(['Товар первый', 'Товар второй']),
    );

    await repository.saveInventoryCount(stockLine['id'] as int, 5.5);
    await repository.resolveSkippedInventoryLines(
      sessionId,
      zeroLineIds: {skippedLine['id'] as int},
    );
    lines = await repository.inventoryLines(sessionId);
    final savedLine = lines.singleWhere(
      (line) => line['product_name_snapshot'] == 'Товар первый',
    );
    final zeroLine = lines.singleWhere(
      (line) => line['product_name_snapshot'] == 'Товар второй',
    );
    expect(savedLine['actual_quantity'], 5.5);
    expect(zeroLine['actual_quantity'], 0);
    expect(zeroLine['include_in_inventory'], 1);
    expect((await repository.inventorySessions()).single['status'], 'draft');
    var journalEntries = await journal.latestEntries();
    expect(journalEntries.single['summary'], 'Инвентаризация • Склад 1');
    var journalEvents = await journal.events(
      journalEntries.single['id'] as int,
    );
    expect(journalEvents.single['event_type'], 'draft_created');

    await repository.deleteInventoryDraft(sessionId);
    expect(await repository.inventorySessions(), isEmpty);
    expect(await repository.inventoryLines(sessionId), isEmpty);
    journalEntries = await journal.latestEntries();
    expect(journalEntries.single['state'], 'cancelled');
    journalEvents = await journal.events(journalEntries.single['id'] as int);
    expect(journalEvents.last['event_type'], 'draft_deleted');
  });

  test('sends the completed local inventory to MoySklad and stores its document id', () async {
    final sql = await db.database;
    final organizationId = await sql.insert('organizations', {
      'moysklad_id': 'inventory-org',
      'name': 'Организация',
    });
    final warehouseId =
        (await sql.query(
              'warehouses',
              where: 'moysklad_id=?',
              whereArgs: ['w-1'],
              limit: 1,
            )).single['id']
            as int;
    await repository.saveStorageLocation(warehouseId, 'Зона');
    final locationId =
        (await repository.storageLocations(warehouseId)).single['id'] as int;
    final productId = await sql.insert('products', {
      'moysklad_id': 'inventory-product',
      'relevance_status': 'relevant',
      'name': 'Товар для отправки',
      'kind': 'product',
      'uom_name': 'шт',
    });
    await repository.assignProductsToStorageLocation(
      [productId],
      warehouseId,
      locationId,
    );
    final sessionId = await repository.createInventoryDraft(
      organizationId: organizationId,
      warehouseId: warehouseId,
      storageLocationIds: [locationId],
    );
    final line = (await repository.inventoryLines(sessionId)).single;
    await repository.saveInventoryCount(line['id'] as int, 4.5);
    await repository.syncInventorySession(sessionId);

    expect(api.postRequests, 1);
    final payload = api.postedBody!;
    expect(payload['name'], '');
    expect(payload['externalCode'], isA<String>());
    expect(
      payload['syncId'],
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
    expect(
      (payload['organization'] as Map)['meta']['href'],
      contains('/entity/organization/inventory-org'),
    );
    expect(
      (payload['store'] as Map)['meta']['href'],
      contains('/entity/store/w-1'),
    );
    final positions = payload['positions'] as List;
    expect(positions, hasLength(1));
    expect(positions.single['quantity'], 4.5);
    expect(api.putRequests, 1);
    expect(api.putBody, isEmpty);
    expect(
      (await repository.inventorySessions()).single['status'],
      'completed',
    );
    expect(
      (await repository.inventorySessions()).single['moysklad_id'],
      'created-inventory-1',
    );
    final entries = await journal.latestEntries();
    expect(entries.single['state'], 'in_moysklad');
    final events = await journal.events(entries.single['id'] as int);
    expect(events.map((event) => event['event_type']), [
      'draft_created',
      'sent_to_moysklad',
    ]);
  });

  test('payment method belongs to at most one organization and suppliers may share it', () async {
    final sql = await db.database;
    final o1 = await sql.insert('organizations', {
      'moysklad_id': 'o-1',
      'name': 'Организация 1',
    });
    final o2 = await sql.insert('organizations', {
      'moysklad_id': 'o-2',
      'name': 'Организация 2',
    });
    await repository.savePaymentMethod('Безнал');
    final method = (await repository.paymentMethods()).single['id'] as int;
    await repository.assignPaymentMethod(o1, method);
    await repository.assignPaymentMethod(o2, method);
    expect((await repository.paymentMethods()).single['organization_id'], o2);
    final s1 = await sql.insert('suppliers', {
      'moysklad_id': 's-1',
      'name': 'Поставщик 1',
    });
    final s2 = await sql.insert('suppliers', {
      'moysklad_id': 's-2',
      'name': 'Поставщик 2',
    });
    await repository.setSupplierPaymentMethod(s1, method);
    await repository.setSupplierPaymentMethod(s2, method);
    expect(
      (await repository.supplierPaymentDetails(s1)).single['organization_name'],
      'Организация 2',
    );
    expect(
      (await repository.supplierPaymentDetails(s2))
          .single['payment_method_name'],
      'Безнал',
    );
  });

  test(
    'supplier refresh preserves local identity, status and payment method',
    () async {
      final sql = await db.database;
      await sql.insert('organizations', {
        'moysklad_id': 'o-1',
        'name': 'Организация',
      });
      await repository.savePaymentMethod('Карта');
      final method = (await repository.paymentMethods()).single['id'] as int;
      await repository.openSupplierCard({
        'id': 's-1',
        'name': 'Старое имя',
        'phone': '111',
      });
      final first = (await repository.suppliers(status: 'other')).single;
      await repository.setSupplierStatus(first['id'] as int, 'current');
      await repository.setSupplierPaymentMethod(first['id'] as int, method);
      await repository.openSupplierCard({
        'id': 's-1',
        'name': 'Новое имя',
        'phone': '222',
      });
      final refreshed = (await repository.suppliers(status: 'current')).single;
      expect(refreshed['id'], first['id']);
      expect(refreshed['name'], 'Новое имя');
      expect(refreshed['phone'], '222');
      expect(refreshed['payment_method_id'], method);
    },
  );

  test('manually edited supplier phone and preferred contact survive remote refresh', () async {
    await repository.openSupplierCard({
      'id': 'manual-phone-supplier',
      'name': 'Поставщик',
      'phone': '111',
    });
    final supplier = (await repository.suppliers(status: 'other')).single;
    await repository.updateSupplierContact(
      supplierId: supplier['id'] as int,
      phone: '+79990001122',
      method: 'telegram',
    );
    await repository.openSupplierCard({
      'id': 'manual-phone-supplier',
      'name': 'Поставщик',
      'phone': '222',
    });
    final refreshed = (await repository.suppliers(status: 'other')).single;
    expect(refreshed['phone'], '+79990001122');
    expect(refreshed['phone_is_custom'], 1);
    expect(refreshed['preferred_contact_method'], 'telegram');
  });

  test(
    'product refresh resolves a missing UOM name from its metadata link',
    () async {
      api.omitProductUomName = true;

      await repository.syncProducts();

      final products = await repository.products();
      expect(products.single['uom_name'], '\u0448\u0442');
    },
  );

  test('large product refresh paginates and persists rows without duplicates', () async {
    api.productRows = List.generate(
      1205,
      (index) => {
        'id': 'bulk-$index',
        'name': 'Товар $index',
        'archived': false,
        'productType': 'GOOD',
        'stock': index.toDouble(),
        'uom': {'name': 'шт'},
        'meta': {
          'href':
              'https://api.moysklad.ru/api/remap/1.2/entity/product/bulk-$index',
        },
      },
    );

    await repository.syncProducts();

    var products = await repository.products();
    expect(products, hasLength(1205));
    // 13 active pages plus one empty archived-products request.
    expect(api.productPageRequests, 14);
    final preservedProduct = products.singleWhere(
      (row) => row['moysklad_id'] == 'bulk-700',
    );
    await repository.setProductStatus([
      preservedProduct['id'] as int,
    ], 'relevant');

    api.productPageRequests = 0;
    await repository.syncProducts();

    products = await repository.products();
    expect(products, hasLength(1205));
    // 13 active pages plus one empty archived-products request.
    expect(api.productPageRequests, 14);
    expect(
      products
          .where((row) => row['moysklad_id'] == 'bulk-700')
          .single['relevance_status'],
      'relevant',
    );
    final sql = await db.database;
    final countRows = await sql.rawQuery(
      'SELECT COUNT(*) AS count FROM products WHERE is_present=1',
    );
    expect(countRows.single['count'], 1205);
  });

  test(
    'warehouse overview combines stock rows and local storage-only assignments',
    () async {
      final sql = await db.database;
      final productWithStock = await sql.insert('products', {
        'moysklad_id': 'overview-stock-product',
        'name': 'Товар с остатком',
        'kind': 'product',
      });
      final productWithAssignment = await sql.insert('products', {
        'moysklad_id': 'overview-assigned-product',
        'name': 'Товар только с местом',
        'kind': 'product',
      });
      final warehouse1 = await sql.insert('warehouses', {
        'moysklad_id': 'overview-w-1',
        'name': 'Склад Остатки',
      });
      final warehouse2 = await sql.insert('warehouses', {
        'moysklad_id': 'overview-w-2',
        'name': 'Склад Без отчёта',
      });
      await repository.saveStorageLocation(warehouse1, 'Стеллаж А');
      await repository.saveStorageLocation(warehouse2, 'Зона Б');
      final location1 =
          (await repository.storageLocations(warehouse1)).single['id'] as int;
      final location2 =
          (await repository.storageLocations(warehouse2)).single['id'] as int;
      await sql.insert('product_warehouse_stock', {
        'product_id': productWithStock,
        'warehouse_moysklad_id': 'overview-w-1',
        'warehouse_name': 'Склад Остатки',
        'stock': 12,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      });
      await repository.assignProductsToStorageLocation(
        [productWithStock],
        warehouse1,
        location1,
      );
      await repository.assignProductsToStorageLocation(
        [productWithAssignment],
        warehouse2,
        location2,
      );
      // A balance at a second warehouse must not be shown when the product
      // has a local storage assignment only at the first warehouse.
      await sql.insert('product_warehouse_stock', {
        'product_id': productWithStock,
        'warehouse_moysklad_id': 'overview-w-2',
        'warehouse_name': 'Склад Без назначения',
        'stock': 99,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      });

      expect(
        (await repository.products(warehouseMoyskladId: 'overview-w-1'))
            .map((row) => row['id'])
            .toList(),
        [productWithStock],
      );
      expect(
        (await repository.products(warehouseMoyskladId: 'overview-w-2'))
            .map((row) => row['id']),
        [productWithAssignment],
      );
      expect(
        await repository.products(warehouseMoyskladId: 'unknown-warehouse'),
        isEmpty,
      );

      final overview = await repository.productWarehouseOverview([
        productWithStock,
        productWithAssignment,
      ]);
      expect(overview, hasLength(2));
      final withStock = overview.singleWhere(
        (row) => row['product_id'] == productWithStock,
      );
      expect(withStock['warehouse_name'], 'Склад Остатки');
      expect(withStock['location_name'], 'Стеллаж А');
      expect(withStock['stock'], 12);
      final assignmentOnly = overview.singleWhere(
        (row) => row['product_id'] == productWithAssignment,
      );
      expect(assignmentOnly['warehouse_name'], 'Склад Без отчёта');
      expect(assignmentOnly['location_name'], 'Зона Б');
      expect(assignmentOnly['stock'], isNull);
      expect(await repository.productWarehouseOverview([]), isEmpty);
    },
  );

  test('product refresh stores per-warehouse stock and keeps the last snapshot if the report fails', () async {
    api.stockByStoreRows = [
      {
        'meta': {
          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/product/p-1',
        },
        'stockByStore': [
          {
            'meta': {
              'href': 'https://api.moysklad.ru/api/remap/1.2/entity/store/w-1',
            },
            'name': 'Склад 1',
            'stock': 4,
          },
          {
            'meta': {
              'href': 'https://api.moysklad.ru/api/remap/1.2/entity/store/w-2',
            },
            'name': 'Склад 2',
            'stock': 3,
          },
        ],
      },
    ];
    await repository.syncProducts();
    final product = (await repository.products()).single;
    var stocks = await repository.productWarehouseStocks(product['id'] as int);
    expect(stocks, hasLength(2));
    expect(stocks.map((row) => row['stock']).toList(), [4, 3]);
    expect(stocks.map((row) => row['warehouse_moysklad_id']).toList(), [
      'w-1',
      'w-2',
    ]);

    api.failStockByStore = true;
    await expectLater(
      repository.syncProducts(),
      throwsA(isA<PartialReferenceSyncException>()),
    );
    stocks = await repository.productWarehouseStocks(product['id'] as int);
    expect(stocks, hasLength(2));
    final latestRun = await (await db.database).query(
      'sync_runs',
      orderBy: 'id DESC',
      limit: 1,
    );
    expect(latestRun.single['status'], 'partial');
    expect(latestRun.single['is_complete'], 0);
    expect(
      latestRun.single['safe_error_code'],
      'WAREHOUSE_STOCK_REFRESH_FAILED',
    );
  });

  test(
    'product refresh applies stock and status only after every page succeeds',
    () async {
      await repository.syncProducts();
      var products = await repository.products();
      expect(products.single['stock'], 7);
      expect(products.single['uom_name'], 'шт');
      await repository.setProductStatus([
        products.single['id'] as int,
      ], 'relevant');
      api.failService = true;
      await expectLater(repository.syncProducts(), throwsStateError);
      products = await repository.products();
      // Debug assertion also confirms that a failed page did not mark old rows absent.
      expect(products, hasLength(1));
      expect(products.single['relevance_status'], 'relevant');
      expect(products.single['is_present'], 1);
    },
  );
  test('products can be filtered by each operation marker', () async {
    await repository.syncProducts();
    final product = (await repository.products()).single;
    final id = product['id'] as int;

    await repository.setProductOperationFlags(
      id,
      purchase: true,
      order: false,
      transfer: false,
    );
    expect(
      (await repository.products(operationFilter: 'purchase'))
          .map((p) => p['id']),
      [id],
    );
    expect(await repository.products(operationFilter: 'order'), isEmpty);

    await repository.setProductOperationFlags(
      id,
      purchase: false,
      order: true,
      transfer: false,
    );
    expect(
      (await repository.products(operationFilter: 'order')).map((p) => p['id']),
      [id],
    );
    expect(await repository.products(operationFilter: 'purchase'), isEmpty);

    await repository.setProductOperationFlags(
      id,
      purchase: false,
      order: false,
      transfer: true,
    );
    expect(
      (await repository.products(operationFilter: 'transfer'))
          .map((p) => p['id']),
      [id],
    );
    expect(await repository.products(operationFilter: 'purchase'), isEmpty);
  });

  test('product operation markers are independent local flags', () async {
    await repository.syncProducts();
    final product = (await repository.products()).single;
    final productId = product['id'] as int;

    expect(product['is_purchase'], 0);
    expect(product['is_order'], 0);
    expect(product['is_transfer'], 0);

    await repository.setProductOperationFlags(
      productId,
      purchase: true,
      order: false,
      transfer: true,
    );
    var updated = (await repository.products()).single;
    expect(updated['is_purchase'], 1);
    expect(updated['is_order'], 0);
    expect(updated['is_transfer'], 1);

    await repository.setProductOperationFlags(
      productId,
      purchase: false,
      order: false,
      transfer: false,
    );
    updated = (await repository.products()).single;
    expect(updated['is_purchase'], 0);
    expect(updated['is_order'], 0);
    expect(updated['is_transfer'], 0);
  });

  test(
    'organization refresh stores records using the existing local schema',
    () async {
      api.organizationRows = [
        {'id': 'org-1', 'name': 'ООО Пример', 'archived': false},
      ];

      await repository.syncOrganizations();

      var organizations = await repository.organizations();
      expect(organizations, hasLength(1));
      expect(organizations.single['moysklad_id'], 'org-1');
      expect(organizations.single['name'], 'ООО Пример');

      api.organizationRows = [
        {'id': 'org-1', 'name': 'ООО Пример Новое', 'archived': false},
      ];
      await repository.syncOrganizations();

      organizations = await repository.organizations();
      expect(organizations, hasLength(1));
      expect(organizations.single['name'], 'ООО Пример Новое');
    },
  );
}
