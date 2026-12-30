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
  @override
  Future<String?> readToken() async => 'fake';
  @override
  Future<void> writeToken(String value) async {}
  @override
  Future<void> deleteToken() async {}
}

class Transport
    implements
        MoySkladHttpTransport,
        MoySkladHttpWriteTransport,
        MoySkladHttpUpdateTransport {
  final posts = <Map<String, Object?>>[];
  Map<String, Object?>? document;
  int postCode = 201, putCode = 200, puts = 0;
  double remoteQuantity = 3;
  bool linkedCorrections = false,
      unknownCorrections = false,
      omitCorrectionFields = false,
      metadataOnlyUom = false,
      wrongRemoteProduct = false,
      omitCalculated = false,
      ignoreRemoteUpdate = false;
  bool wrongStore = false,
      wrongPosition = false,
      omit = false,
      saveFailed = false;
  Completer<void>? postStarted, releasePost, lookupStarted, releaseLookup;
  MoySkladHttpResponse response(int code, Object data) =>
      MoySkladHttpResponse(statusCode: code, body: jsonEncode(data));
  @override
  Future<MoySkladHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    if (uri.path.endsWith('/entity/inventory/remote-inventory'))
      return response(200, {
        'id': 'remote-inventory',
        if (unknownCorrections) 'enters': null,
        if (!unknownCorrections && !omitCorrectionFields)
          'enters': linkedCorrections
              ? [
                  {'id': 'enter'},
                ]
              : [],
        if (!omitCorrectionFields) 'losses': [],
      });
    if (uri.path.endsWith('/entity/product/remote-product'))
      return response(200, {
        'id': 'remote-product',
        'uom': uri.queryParameters['expand'] == 'uom'
            ? {'name': 'pcs'}
            : {
                'meta': {
                  'href': 'https://api.moysklad.ru/api/remap/1.2/entity/uom/pc',
                },
              },
      });
    if (uri.path.endsWith('/positions/remote-position'))
      return response(200, {
        'id': 'remote-position',
        'quantity': remoteQuantity,
        'assortment': {
          'meta': {
            'href':
                'https://api.moysklad.ru/api/remap/1.2/entity/product/${wrongRemoteProduct ? 'wrong' : 'remote-product'}',
          },
          'uom': metadataOnlyUom
              ? {
                  'meta': {
                    'href':
                        'https://api.moysklad.ru/api/remap/1.2/entity/uom/pc',
                  },
                }
              : {'name': 'pcs'},
        },
      });
    if (uri.path.endsWith('/entity/inventory') &&
        lookupStarted != null &&
        !lookupStarted!.isCompleted) {
      lookupStarted!.complete();
      await releaseLookup!.future;
    }
    final doc = document;
    if (uri.path.endsWith('/positions')) {
      final rows = (doc?['positions'] as List? ?? [])
          .map((p) => Map<String, Object?>.from(p as Map))
          .toList();
      for (final row in rows) {
        if (!omitCalculated) row['calculatedQuantity'] = 5;
      }
      if (wrongPosition && rows.isNotEmpty) rows[0]['quantity'] = 999;
      return response(200, {
        'rows': rows,
        'meta': {'size': rows.length},
      });
    }
    final rows = omit || doc == null
        ? <Map<String, Object?>>[]
        : [Map<String, Object?>.of(doc)..remove('positions')];
    if (wrongStore && rows.isNotEmpty)
      rows[0]['store'] = {
        'meta': {
          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/store/wrong',
        },
      };
    return response(200, {
      'rows': rows,
      'meta': {'size': rows.length},
    });
  }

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
    if (postStarted != null && !postStarted!.isCompleted) {
      postStarted!.complete();
      await releasePost!.future;
    }
    if (postCode == 201 || saveFailed)
      document = {
        ...payload,
        'id': 'inventory-record',
        'meta': {
          'href': 'https://api.moysklad.ru/api/remap/1.2/entity/inventory/inventory-record',
        },
      };
    return response(
      postCode,
      postCode == 201
          ? {
              'id': 'inventory-record',
              'meta': {
                'href': 'https://api.moysklad.ru/api/remap/1.2/entity/inventory/inventory-record',
              },
            }
          : {},
    );
  }

  @override
  Future<MoySkladHttpResponse> put(
    Uri uri, {
    required Map<String, String> headers,
    required Object body,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    puts++;
    if (uri.path.endsWith('/positions/remote-position') &&
        !ignoreRemoteUpdate &&
        (putCode == 200 || saveFailed))
      remoteQuantity = ((body as Map)['quantity'] as num).toDouble();
    return response(putCode, {});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late AppDatabase db;
  late ApiTaskRepository queue;
  late ReferenceDataRepository ref;
  late ApiTaskDispatcher api;
  late Transport transport;
  late int sessionId, lineId;
  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final sql = await db.database;
    final org = await sql.insert('organizations', {
      'moysklad_id': 'org',
      'name': 'Org',
    });
    final warehouse = await sql.insert('warehouses', {
      'moysklad_id': 'store',
      'name': 'Store',
    });
    final product = await sql.insert('products', {
      'moysklad_id': 'product',
      'relevance_status': 'relevant',
      'name': 'Product',
      'kind': 'product',
      'uom_name': 'kg',
    });
    transport = Transport();
    queue = ApiTaskRepository(database: db);
    api = ApiTaskDispatcher(
      repository: queue,
      apiClient: MoySkladApiClient(transport: transport),
      tokenStore: Token(),
      internet: const Stream<bool>.empty(),
      connectivitySnapshot: () => true,
    );
    ref = ReferenceDataRepository(database: db, api: api);
    await ref.saveStorageLocation(warehouse, 'Shelf');
    final location =
        (await ref.storageLocations(warehouse)).single['id'] as int;
    await ref.assignProductsToStorageLocation([product], warehouse, location);
    sessionId = await ref.createInventoryDraft(
      organizationId: org,
      warehouseId: warehouse,
      storageLocationIds: [location],
    );
    lineId = (await ref.inventoryLines(sessionId)).single['id'] as int;
    await api.start();
  });
  tearDown(() async {
    await api.dispose();
    await db.close();
  });
  test(
    'explicit count re-includes excluded row, including deliberate zero',
    () async {
      await ref.resolveSkippedInventoryLines(sessionId, zeroLineIds: {});
      expect(
        (await ref.inventoryLines(sessionId)).single['include_in_inventory'],
        0,
      );
      await ref.saveInventoryCount(lineId, 0);
      expect(
        (await ref.inventoryLines(sessionId)).single['include_in_inventory'],
        1,
      );
    },
  );
  test(
    'sync locks counts and duplicate taps share one create and recalculate',
    () async {
      await ref.saveInventoryCount(lineId, 4);
      transport.postStarted = Completer<void>();
      transport.releasePost = Completer<void>();
      final first = ref.syncInventorySession(sessionId);
      await transport.postStarted!.future;
      try {
        await expectLater(ref.saveInventoryCount(lineId, 7), throwsStateError);
        await expectLater(
          ref.resolveSkippedInventoryLines(sessionId, zeroLineIds: {}),
          throwsStateError,
        );
        final second = ref.syncInventorySession(sessionId);
        transport.releasePost!.complete();
        await Future.wait([first, second]);
      } finally {
        if (!transport.releasePost!.isCompleted)
          transport.releasePost!.complete();
        await first;
      }
      expect(transport.posts, hasLength(1));
      expect(transport.puts, 1);
      expect(
        (await ref.inventoryLines(sessionId)).single['actual_quantity'],
        4,
      );
      await expectLater(ref.saveInventoryCount(lineId, 3), throwsStateError);
    },
  );
  test('uncertain create with no document visible never re-POSTs', () async {
    await ref.saveInventoryCount(lineId, 0);
    transport.postCode = 500;
    await expectLater(ref.syncInventorySession(sessionId), throwsA(anything));
    transport.postCode = 201;
    await expectLater(ref.syncInventorySession(sessionId), throwsA(anything));
    expect(transport.posts, hasLength(1));
    expect(transport.puts, 0);
  });
  test('same external code but different warehouse or position holds document before recalculation', () async {
    await ref.saveInventoryCount(lineId, 4);
    transport.postCode = 500;
    transport.saveFailed = true;
    await expectLater(ref.syncInventorySession(sessionId), throwsA(anything));
    transport.postCode = 201;
    transport.wrongStore = true;
    await expectLater(ref.syncInventorySession(sessionId), throwsA(anything));
    transport.wrongStore = false;
    transport.wrongPosition = true;
    await expectLater(ref.syncInventorySession(sessionId), throwsA(anything));
    expect(transport.puts, 0);
    expect(transport.posts, hasLength(1));
    transport.wrongPosition = false;
    await ref.syncInventorySession(sessionId);
    expect(transport.posts, hasLength(1));
    expect(transport.puts, 1);
  });
  test('verified create ID survives recalculate failure, retry never creates again', () async {
    await ref.saveInventoryCount(lineId, 4);
    transport.putCode = 400;
    await expectLater(ref.syncInventorySession(sessionId), throwsA(anything));
    expect(
      (await ref.inventorySessions()).single['moysklad_id'],
      'inventory-record',
    );
    transport.putCode = 200;
    await ref.syncInventorySession(sessionId);
    expect(transport.posts, hasLength(1));
    expect(transport.puts, 2);
  });
  test(
    'stale final skipped choices roll back; explicit zero posts exactly zero',
    () async {
      await expectLater(
        ref.syncInventorySession(
          sessionId,
          zeroLineIds: {lineId},
          expectedSkippedLineIds: {},
        ),
        throwsStateError,
      );
      expect(
        (await ref.inventoryLines(sessionId)).single['actual_quantity'],
        isNull,
      );
      expect(transport.posts, isEmpty);
      await ref.syncInventorySession(
        sessionId,
        zeroLineIds: {lineId},
        expectedSkippedLineIds: {lineId},
      );
      expect(
        (transport.posts.single['positions'] as List).single['quantity'],
        0,
      );
    },
  );
  test('definite rejection allows immutable matching create retry; no editing meanwhile', () async {
    await ref.saveInventoryCount(lineId, 4);
    transport.postCode = 400;
    await expectLater(ref.syncInventorySession(sessionId), throwsA(anything));
    await expectLater(ref.saveInventoryCount(lineId, 5), throwsStateError);
    transport.postCode = 201;
    await ref.syncInventorySession(sessionId);
    expect(transport.posts, hasLength(2));
    expect(transport.posts[0], transport.posts[1]);
  });
  test('recalc readback without calculated quantity remains failed with exact ID; no repeat on recovery', () async {
    await ref.saveInventoryCount(lineId, 4);
    transport.omitCalculated = true;
    await expectLater(ref.syncInventorySession(sessionId), throwsA(anything));
    expect((await ref.inventorySessions()).single['status'], 'sync_failed');
    expect(
      (await ref.inventorySessions()).single['moysklad_id'],
      'inventory-record',
    );
    transport.omitCalculated = false;
    await ref.syncInventorySession(sessionId);
    expect(transport.posts, hasLength(1));
    expect(transport.puts, 1);
  });
  Future<void> remoteEdit(double old, double next) =>
      ref.updateMoySkladInventoryPosition(
        inventoryId: 'remote-inventory',
        positionId: 'remote-position',
        productName: 'P',
        quantity: next,
        documentName: 'Inventory',
        expectedQuantity: old,
        expectedProductId: 'remote-product',
      );
  test('direct edits reject linked/unknown corrections, stale count, different product but allow fractional pieces', () async {
    transport.linkedCorrections = true;
    await expectLater(remoteEdit(3, 4), throwsStateError);
    transport.linkedCorrections = false;
    transport.unknownCorrections = true;
    await expectLater(remoteEdit(3, 4), throwsStateError);
    transport.unknownCorrections = false;
    await expectLater(remoteEdit(2, 4), throwsStateError);
    transport.wrongRemoteProduct = true;
    await expectLater(remoteEdit(3, 4), throwsStateError);
    transport.wrongRemoteProduct = false;
    expect(transport.puts, 0);
    await remoteEdit(3, 4.5);
    expect(transport.remoteQuantity, 4.5);
    await remoteEdit(4.5, 0);
    expect(transport.puts, 2);
    expect(transport.remoteQuantity, 0);
  });
  test('direct write lost confirmation: no new write until exact readback confirms prior target', () async {
    transport.ignoreRemoteUpdate = true;
    await expectLater(remoteEdit(3, 4), throwsA(anything));
    expect(transport.puts, 1);
    await expectLater(remoteEdit(3, 5), throwsStateError);
    expect(transport.puts, 1);
    transport.remoteQuantity = 4;
    await remoteEdit(4, 4);
    expect(transport.puts, 1);
    transport.ignoreRemoteUpdate = false;
    await remoteEdit(4, 5);
    expect(transport.puts, 2);
    expect(transport.remoteQuantity, 5);
  });
  test('restart after persisted preflight freeze resumes first create exactly once', () async {
    await ref.saveInventoryCount(lineId, 4);
    final sql = await db.database;
    await sql.update(
      'inventory_sessions',
      {
        'status': 'syncing',
        'sync_error':
            'Подготовка инвентаризации: создание документа ещё не начато.',
      },
      where: 'id=?',
      whereArgs: [sessionId],
    );
    final restarted = ReferenceDataRepository(database: db, api: api);
    await restarted.syncInventorySession(sessionId);
    expect(transport.posts, hasLength(1));
    expect(transport.puts, 1);
    final completed = (await restarted.inventorySessions()).single;
    expect(completed['status'], 'completed');
    expect(completed['sync_error'], isNull);
  });
  test(
    'legacy syncing without marker/evidence and no remote doc remains held',
    () async {
      await ref.saveInventoryCount(lineId, 4);
      final sql = await db.database;
      await sql.update(
        'inventory_sessions',
        {'status': 'syncing', 'sync_error': null},
        where: 'id=?',
        whereArgs: [sessionId],
      );
      await expectLater(ref.syncInventorySession(sessionId), throwsStateError);
      expect(transport.posts, isEmpty);
      expect(transport.puts, 0);
    },
  );
  test(
    'stale preflight marker cannot override uncertain prior create evidence',
    () async {
      await ref.saveInventoryCount(lineId, 4);
      transport.postCode = 500;
      await expectLater(ref.syncInventorySession(sessionId), throwsA(anything));
      final sql = await db.database;
      await sql.update(
        'inventory_sessions',
        {
          'status': 'syncing',
          'sync_error':
              'Подготовка инвентаризации: создание документа ещё не начато.',
        },
        where: 'id=?',
        whereArgs: [sessionId],
      );
      transport.postCode = 201;
      await expectLater(ref.syncInventorySession(sessionId), throwsStateError);
      expect(transport.posts, hasLength(1));
      expect(transport.puts, 0);
    },
  );

  test('first draft freeze persists preparation before lookup; POST clears marker with durable task', () async {
    await ref.saveInventoryCount(lineId, 4);
    transport.lookupStarted = Completer<void>();
    transport.releaseLookup = Completer<void>();
    transport.postStarted = Completer<void>();
    transport.releasePost = Completer<void>();
    final syncing = ref.syncInventorySession(sessionId);
    try {
      await transport.lookupStarted!.future;
      expect(
        (await ref.inventorySessions()).single['sync_error'],
        inventoryPreflightPending,
      );
      expect(
        (await queue.listTasks()).where((t) => t.type == 'inventory_create'),
        isEmpty,
      );
      transport.releaseLookup!.complete();
      await transport.postStarted!.future;
      expect((await ref.inventorySessions()).single['sync_error'], isNull);
      expect(
        (await queue.listTasks()).where((t) => t.type == 'inventory_create'),
        hasLength(1),
      );
      transport.releasePost!.complete();
      await syncing;
    } finally {
      if (!transport.releaseLookup!.isCompleted)
        transport.releaseLookup!.complete();
      if (!transport.releasePost!.isCompleted)
        transport.releasePost!.complete();
      await syncing;
    }
  });
  test(
    'documented absent optional enters/losses permits ordinary remote edit',
    () async {
      transport.omitCorrectionFields = true;
      transport.metadataOnlyUom = true;
      await remoteEdit(3, 4);
      expect(transport.puts, 1);
      expect(transport.remoteQuantity, 4);
    },
  );
}
