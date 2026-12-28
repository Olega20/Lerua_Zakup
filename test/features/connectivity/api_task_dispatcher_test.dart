import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_dispatcher.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_repository.dart';
import 'package:lerua_zakup/features/connectivity/data/moysklad_api_client.dart';
import 'package:lerua_zakup/features/connectivity/domain/api_task.dart';
import 'package:lerua_zakup/features/connectivity/domain/api_task_execution_exception.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TokenStore implements SecureTokenStore {
  @override
  Future<String?> readToken() async => 'test-token';
  @override
  Future<void> writeToken(String value) async {}
  @override
  Future<void> deleteToken() async {}
}

class _ForbiddenTransport implements MoySkladHttpTransport {
  @override
  Future<MoySkladHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async => const MoySkladHttpResponse(
    statusCode: 403,
    body: '{"errors":[{"code":3004,"error_message":"Нет прав на чтение организаций"}]}',
  );
}

class _SuccessTransport implements MoySkladHttpTransport {
  int requests = 0;

  @override
  Future<MoySkladHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    requests++;
    return const MoySkladHttpResponse(statusCode: 200, body: '{"rows":[]}');
  }
}

class _WriteSuccessTransport
    implements
        MoySkladHttpTransport,
        MoySkladHttpWriteTransport,
        MoySkladHttpUpdateTransport {
  int postRequests = 0;
  Object? postedBody;
  int positionReadbacks = 0;

  @override
  Future<MoySkladHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    if (uri.path.endsWith('/positions/position-1')) {
      positionReadbacks++;
      return MoySkladHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'id': 'position-1',
          'quantity': (putBody as Map)['quantity'],
        }),
      );
    }
    return const MoySkladHttpResponse(statusCode: 200, body: '{"rows":[]}');
  }

  @override
  Future<MoySkladHttpResponse> post(
    Uri uri, {
    required Map<String, String> headers,
    required Object body,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    postRequests++;
    postedBody = body;
    return const MoySkladHttpResponse(
      statusCode: 201,
      body: '{"id":"inventory-1","meta":{"href":"https://api.moysklad.ru/api/remap/1.2/entity/inventory/inventory-1"}}',
    );
  }

  int putRequests = 0;
  Object? putBody;

  @override
  Future<MoySkladHttpResponse> put(
    Uri uri, {
    required Map<String, String> headers,
    required Object body,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    putRequests++;
    putBody = body;
    return const MoySkladHttpResponse(
      statusCode: 200,
      body: '{"id":"position-1","quantity":999}',
    );
  }
}

class _AmbiguousWriteTransport extends _WriteSuccessTransport {
  @override
  Future<MoySkladHttpResponse> post(
    Uri uri, {
    required Map<String, String> headers,
    required Object body,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    postRequests++;
    return const MoySkladHttpResponse(
      statusCode: 503,
      body: '{"errors":[{"error":"Unavailable"}]}',
    );
  }
}

class _RateLimitOnceTransport extends _SuccessTransport {
  @override
  Future<MoySkladHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    if (requests == 0) {
      requests++;
      return const MoySkladHttpResponse(
        statusCode: 429,
        body: '{}',
        headers: {'retry-after': '1'},
      );
    }
    return super.get(
      uri,
      headers: headers,
      connectionTimeout: connectionTimeout,
      responseTimeout: responseTimeout,
    );
  }
}

class _DelayedWriteTransport extends _WriteSuccessTransport {
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<MoySkladHttpResponse> post(
    Uri uri, {
    required Map<String, String> headers,
    required Object body,
    required Duration connectionTimeout,
    required Duration responseTimeout,
  }) async {
    entered.complete();
    await release.future;
    return super.post(
      uri,
      headers: headers,
      body: body,
      connectionTimeout: connectionTimeout,
      responseTimeout: responseTimeout,
    );
  }
}

class _DelayedBackgroundRepository extends ApiTaskRepository {
  _DelayedBackgroundRepository({
    required super.database,
    required this.watchdog,
  });
  final bool watchdog;
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> pauseAll({
    required bool paused,
    String? reason,
    DateTime Function()? clock,
  }) async {
    if (!watchdog &&
        paused &&
        (reason?.contains('интернет') ?? false) &&
        !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    await super.pauseAll(paused: paused, reason: reason, clock: clock);
  }

  @override
  Future<int> markStaleRunningUncertain({
    Duration threshold = const Duration(minutes: 5),
    DateTime Function()? clock,
  }) async {
    if (watchdog && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    return super.markStaleRunningUncertain(threshold: threshold, clock: clock);
  }
}

Future<void> _waitForTask(
  ApiTaskRepository repository,
  String uid,
  ApiTaskStatus status,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (DateTime.now().isBefore(deadline)) {
    if ((await repository.getTaskByUid(uid))?.status == status) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect((await repository.getTaskByUid(uid))?.status, status);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test(
    'aborted maintenance never marks an in-flight write uncertain',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      final internet = StreamController<bool>.broadcast();
      final transport = _DelayedWriteTransport();
      final repository = ApiTaskRepository(database: database);
      final dispatcher = ApiTaskDispatcher(
        repository: repository,
        apiClient: MoySkladApiClient(transport: transport),
        tokenStore: _TokenStore(),
        internet: internet.stream,
        connectivitySnapshot: () => true,
        maintenanceTimeout: const Duration(milliseconds: 50),
      );
      try {
        await dispatcher.start();
        await dispatcher.enqueuePost(
          uid: 'live-write',
          type: 'supplyReceipt',
          logicalQueue: 'documents:supply',
          path: '/entity/supply',
          body: {'positions': []},
        );
        await transport.entered.future;
        expect(
          (await repository.getTaskByUid('live-write'))!.status,
          ApiTaskStatus.running,
        );
        await expectLater(
          dispatcher.suspendForDatabaseMaintenance(),
          throwsA(isA<StateError>()),
        );
        expect(
          (await repository.getTaskByUid('live-write'))!.status,
          ApiTaskStatus.running,
        );
        await dispatcher.enqueueGet(
          uid: 'new-get-after-abort',
          type: 'products',
          logicalQueue: 'catalog',
          path: '/entity/product',
        );
        transport.release.complete();
        await _waitForTask(repository, 'live-write', ApiTaskStatus.succeeded);
        expect(transport.postRequests, 1);
        expect((await repository.getTaskByUid('live-write'))!.attemptsCount, 1);
      } finally {
        if (!transport.release.isCompleted) transport.release.complete();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await dispatcher.dispose();
        await internet.close();
        await database.close();
      }
    },
  );

  for (final watchdog in [false, true]) {
    test(
      watchdog
          ? 'maintenance drains watchdog write before swap'
          : 'maintenance drains connectivity update before swap',
      () async {
        final database = AppDatabase(
          databaseFactory: databaseFactoryFfi,
          databasePath: inMemoryDatabasePath,
        );
        final internet = StreamController<bool>.broadcast();
        final repository = _DelayedBackgroundRepository(
          database: database,
          watchdog: watchdog,
        );
        final dispatcher = ApiTaskDispatcher(
          repository: repository,
          apiClient: MoySkladApiClient(transport: _SuccessTransport()),
          tokenStore: _TokenStore(),
          internet: internet.stream,
          connectivitySnapshot: () => true,
          maintenanceTimeout: const Duration(seconds: 2),
          watchdogInterval: const Duration(milliseconds: 30),
        );
        Future<void>? suspended;
        try {
          await dispatcher.start();
          if (!watchdog) internet.add(false);
          await repository.entered.future.timeout(const Duration(seconds: 2));
          suspended = dispatcher.suspendForDatabaseMaintenance();
          final completedEarly = await Future.any([
            suspended.then((_) => true),
            Future<bool>.delayed(
              const Duration(milliseconds: 100),
              () => false,
            ),
          ]);
          expect(completedEarly, isFalse);
          repository.release.complete();
          await suspended;
        } finally {
          if (!repository.release.isCompleted) repository.release.complete();
          if (suspended != null) await suspended;
          await dispatcher.resumeAfterDatabaseMaintenance();
          await dispatcher.dispose();
          await internet.close();
          await database.close();
        }
      },
    );
  }

  test('aborted maintenance preserves a rate-limit retry deadline', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final internet = StreamController<bool>.broadcast();
    final repository = _DelayedBackgroundRepository(
      database: database,
      watchdog: true,
    );
    final transport = _RateLimitOnceTransport();
    final dispatcher = ApiTaskDispatcher(
      repository: repository,
      apiClient: MoySkladApiClient(transport: transport),
      tokenStore: _TokenStore(),
      internet: internet.stream,
      connectivitySnapshot: () => true,
      maintenanceTimeout: const Duration(milliseconds: 50),
      watchdogInterval: const Duration(milliseconds: 200),
    );
    try {
      await dispatcher.start();
      await dispatcher.enqueueGet(
        uid: 'rate-limited',
        type: 'products',
        logicalQueue: 'catalog',
        path: '/entity/product',
      );
      await _waitForTask(repository, 'rate-limited', ApiTaskStatus.retryWait);
      await repository.entered.future.timeout(const Duration(seconds: 2));
      await expectLater(
        dispatcher.suspendForDatabaseMaintenance(),
        throwsA(isA<StateError>()),
      );
      repository.release.complete();
      await _waitForTask(repository, 'rate-limited', ApiTaskStatus.succeeded);
      expect(transport.requests, 2);
    } finally {
      if (!repository.release.isCompleted) repository.release.complete();
      await dispatcher.dispose();
      await internet.close();
      await database.close();
    }
  });

  test(
    'two callers cannot release each other\'s maintenance ownership',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      final internet = StreamController<bool>.broadcast();
      final repository = ApiTaskRepository(database: database);
      final dispatcher = ApiTaskDispatcher(
        repository: repository,
        apiClient: MoySkladApiClient(transport: _WriteSuccessTransport()),
        tokenStore: _TokenStore(),
        internet: internet.stream,
        connectivitySnapshot: () => true,
      );
      try {
        await dispatcher.start();
        await dispatcher.suspendForDatabaseMaintenance();
        await expectLater(
          dispatcher.suspendForDatabaseMaintenance(),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          dispatcher.enqueuePost(
            uid: 'second-caller-must-not-send',
            type: 'inventory_create',
            logicalQueue: 'inventory',
            path: '/entity/inventory',
            body: {'positions': []},
          ),
          throwsA(isA<StateError>()),
        );
        expect(
          await repository.getTaskByUid('second-caller-must-not-send'),
          isNull,
        );
        await dispatcher.resumeAfterDatabaseMaintenance();
        await dispatcher.enqueueGet(
          uid: 'first-caller-finished',
          type: 'products',
          logicalQueue: 'catalog',
          path: '/entity/product',
        );
        await _waitForTask(
          repository,
          'first-caller-finished',
          ApiTaskStatus.succeeded,
        );
      } finally {
        await dispatcher.resumeAfterDatabaseMaintenance();
        await dispatcher.dispose();
        await internet.close();
        await database.close();
      }
    },
  );

  test('suspended dispatcher rejects new queued writes', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final internet = StreamController<bool>.broadcast();
    final repository = ApiTaskRepository(database: database);
    final dispatcher = ApiTaskDispatcher(
      repository: repository,
      apiClient: MoySkladApiClient(transport: _WriteSuccessTransport()),
      tokenStore: _TokenStore(),
      internet: internet.stream,
      connectivitySnapshot: () => true,
    );
    try {
      await dispatcher.start();
      await dispatcher.suspendForDatabaseMaintenance();
      await expectLater(
        dispatcher.enqueuePost(
          uid: 'forbidden-during-swap',
          type: 'inventory_create',
          logicalQueue: 'inventory',
          path: '/entity/inventory',
          body: {'positions': []},
        ),
        throwsA(isA<StateError>()),
      );
      expect(await repository.getTaskByUid('forbidden-during-swap'), isNull);
    } finally {
      await dispatcher.resumeAfterDatabaseMaintenance();
      await dispatcher.dispose();
      await internet.close();
      await database.close();
    }
  });

  test(
    'dispatcher sends POST once and persists the successful response',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      final internet = StreamController<bool>.broadcast();
      final transport = _WriteSuccessTransport();
      final repository = ApiTaskRepository(database: database);
      final dispatcher = ApiTaskDispatcher(
        repository: repository,
        apiClient: MoySkladApiClient(transport: transport),
        tokenStore: _TokenStore(),
        internet: internet.stream,
        connectivitySnapshot: () => true,
      );

      try {
        await dispatcher.start();
        final verify = await dispatcher.inventoryTokenVerifier();
        final response = await dispatcher.inventoryScopedRequest(
          'inventory-write-1',
          verify,
          () => dispatcher.requestPost(
            uid: 'inventory-write-1',
            type: 'inventory_create',
            logicalQueue: 'inventory',
            path: '/entity/inventory',
            body: {'name': 'Инвентаризация', 'positions': []},
          ),
        );

        expect(response['id'], 'inventory-1');
        expect(transport.postRequests, 1);
        expect(transport.postedBody, {
          'name': 'Инвентаризация',
          'positions': [],
        });
        final task = (await repository.listTasks()).single;
        expect(task.status, ApiTaskStatus.succeeded);
        expect(task.response?['id'], 'inventory-1');
        expect(task.attemptsCount, 1);
      } finally {
        await dispatcher.dispose();
        await internet.close();
        await database.close();
      }
    },
  );

  test('dispatcher sends scoped PUT once and returns the verified position readback', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final internet = StreamController<bool>.broadcast();
    final transport = _WriteSuccessTransport();
    final repository = ApiTaskRepository(database: database);
    final dispatcher = ApiTaskDispatcher(
      repository: repository,
      apiClient: MoySkladApiClient(transport: transport),
      tokenStore: _TokenStore(),
      internet: internet.stream,
      connectivitySnapshot: () => true,
    );

    try {
      await dispatcher.start();
      final verify = await dispatcher.inventoryTokenVerifier();
      final response = await dispatcher.inventoryScopedRequest(
        'inventory-position-update-1',
        verify,
        () => dispatcher.requestPut(
          uid: 'inventory-position-update-1',
          type: 'inventory_position_update',
          logicalQueue: 'inventory',
          path: '/entity/inventory/inventory-1/positions/position-1',
          body: {'quantity': 7},
        ),
      );

      expect(response['id'], 'position-1');
      expect(response['quantity'], 7);
      expect(transport.positionReadbacks, 1);
      expect(transport.putRequests, 1);
      expect(transport.putBody, {'quantity': 7});
      final task = (await repository.listTasks()).single;
      expect(task.status, ApiTaskStatus.succeeded);
      expect(task.attemptsCount, 1);
    } finally {
      await dispatcher.dispose();
      await internet.close();
      await database.close();
    }
  });

  test(
    'ambiguous POST is marked uncertain and is never automatically retried',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      final internet = StreamController<bool>.broadcast();
      final transport = _AmbiguousWriteTransport();
      final repository = ApiTaskRepository(database: database);
      final dispatcher = ApiTaskDispatcher(
        repository: repository,
        apiClient: MoySkladApiClient(transport: transport),
        tokenStore: _TokenStore(),
        internet: internet.stream,
        connectivitySnapshot: () => true,
      );

      try {
        await dispatcher.start();
        Future<Map<String, Object?>> send() async {
          final verify = await dispatcher.inventoryTokenVerifier();
          return dispatcher.inventoryScopedRequest(
            'inventory-write-ambiguous',
            verify,
            () => dispatcher.requestPost(
              uid: 'inventory-write-ambiguous',
              type: 'inventory_create',
              logicalQueue: 'inventory',
              path: '/entity/inventory',
              body: {'name': 'Инвентаризация', 'positions': []},
            ),
          );
        }

        await expectLater(
          send(),
          throwsA(
            isA<ApiTaskExecutionException>().having(
              (error) => error.status,
              'status',
              ApiTaskStatus.uncertain,
            ),
          ),
        );
        await expectLater(send(), throwsA(isA<ApiTaskExecutionException>()));
        expect(transport.postRequests, 1);
        final task = (await repository.listTasks()).single;
        expect(task.status, ApiTaskStatus.uncertain);
        expect(task.attemptsCount, 1);
      } finally {
        await dispatcher.dispose();
        await internet.close();
        await database.close();
      }
    },
  );

  test('unscoped inventory POST and PUT fail before network I/O', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final transport = _WriteSuccessTransport();
    final repository = ApiTaskRepository(database: database);
    final dispatcher = ApiTaskDispatcher(
      repository: repository,
      apiClient: MoySkladApiClient(transport: transport),
      tokenStore: _TokenStore(),
      internet: const Stream<bool>.empty(),
      connectivitySnapshot: () => true,
    );
    try {
      await dispatcher.start();
      await expectLater(
        dispatcher.requestPost(
          uid: 'unscoped-inventory-post',
          type: 'inventory_create',
          logicalQueue: 'inventory',
          path: '/entity/inventory',
          body: {'positions': []},
        ),
        throwsA(
          isA<ApiTaskExecutionException>().having(
            (e) => e.status,
            'status',
            ApiTaskStatus.failed,
          ),
        ),
      );
      await expectLater(
        dispatcher.requestPut(
          uid: 'unscoped-inventory-put',
          type: 'inventory_position_update',
          logicalQueue: 'inventory',
          path: '/entity/inventory/inventory-1/positions/position-1',
          body: {'quantity': 7},
        ),
        throwsA(
          isA<ApiTaskExecutionException>().having(
            (e) => e.status,
            'status',
            ApiTaskStatus.failed,
          ),
        ),
      );
      expect(transport.postRequests, 0);
      expect(transport.putRequests, 0);
      expect(transport.positionReadbacks, 0);
      final tasks = await repository.listTasks();
      expect(tasks, hasLength(2));
      expect(tasks.every((t) => t.status == ApiTaskStatus.failed), isTrue);
    } finally {
      await dispatcher.dispose();
      await database.close();
    }
  });

  test('dispatcher subscribes before recovery and receives an immediate online event', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final internet = StreamController<bool>.broadcast();
    final transport = _SuccessTransport();
    final dispatcher = ApiTaskDispatcher(
      repository: ApiTaskRepository(database: database),
      apiClient: MoySkladApiClient(transport: transport),
      tokenStore: _TokenStore(),
      internet: internet.stream,
    );

    try {
      final starting = dispatcher.start();
      // This event is emitted while recoverAfterProcessRestart is awaiting
      // the database. A late subscription would permanently miss it.
      internet.add(true);
      await starting;

      final response = await dispatcher.requestGet(
        uid: 'startup-race',
        type: 'products',
        logicalQueue: 'catalog',
        path: '/entity/product',
      );

      expect(response, {'rows': []});
      expect(transport.requests, 1);
    } finally {
      await dispatcher.dispose();
      await internet.close();
      await database.close();
    }
  });

  test('dispatcher uses current connectivity snapshot when the event predates start', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final internet = StreamController<bool>.broadcast();
    final transport = _SuccessTransport();
    final dispatcher = ApiTaskDispatcher(
      repository: ApiTaskRepository(database: database),
      apiClient: MoySkladApiClient(transport: transport),
      tokenStore: _TokenStore(),
      internet: internet.stream,
      connectivitySnapshot: () => true,
    );

    try {
      await dispatcher.start();
      final response = await dispatcher.requestGet(
        uid: 'startup-snapshot',
        type: 'products',
        logicalQueue: 'catalog',
        path: '/entity/product',
      );
      expect(response, {'rows': []});
      expect(transport.requests, 1);
    } finally {
      await dispatcher.dispose();
      await internet.close();
      await database.close();
    }
  });

  test(
    'tasks remain queued offline and execute after connectivity is restored',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      final internet = StreamController<bool>.broadcast();
      final transport = _SuccessTransport();
      final repository = ApiTaskRepository(database: database);
      final dispatcher = ApiTaskDispatcher(
        repository: repository,
        apiClient: MoySkladApiClient(transport: transport),
        tokenStore: _TokenStore(),
        internet: internet.stream,
      );

      try {
        await dispatcher.start();
        await dispatcher.enqueueGet(
          uid: 'offline-queued',
          type: 'products',
          logicalQueue: 'catalog',
          path: '/entity/product',
        );
        expect((await repository.listTasks()).single.status.name, 'pending');
        expect(transport.requests, 0);

        internet.add(true);
        final response = await dispatcher.requestGet(
          uid: 'offline-queued',
          type: 'products',
          logicalQueue: 'catalog',
          path: '/entity/product',
        );
        expect(response, {'rows': []});
        expect(transport.requests, 1);
      } finally {
        await dispatcher.dispose();
        await internet.close();
        await database.close();
      }
    },
  );

  test(
    'requestGet exposes HTTP error details from task attempt history',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      final internet = StreamController<bool>.broadcast();
      final dispatcher = ApiTaskDispatcher(
        repository: ApiTaskRepository(database: database),
        apiClient: MoySkladApiClient(transport: _ForbiddenTransport()),
        tokenStore: _TokenStore(),
        internet: internet.stream,
      );

      try {
        await dispatcher.start();
        internet.add(true);
        await Future<void>.delayed(const Duration(milliseconds: 10));

        await expectLater(
          dispatcher.requestGet(
            uid: 'organization-test',
            type: 'organizations',
            logicalQueue: 'organizations',
            path: '/entity/organization',
          ),
          throwsA(
            isA<ApiTaskExecutionException>()
                .having((e) => e.httpStatusCode, 'HTTP status', 403)
                .having((e) => e.safeErrorCode, 'API error code', '3004')
                .having(
                  (e) => e.safeErrorMessage,
                  'API error message',
                  'Нет прав на чтение организаций',
                )
                .having(
                  (e) => e.response?['errors'],
                  'response body',
                  isA<List>(),
                ),
          ),
        );
      } finally {
        await dispatcher.dispose();
        await internet.close();
        await database.close();
      }
    },
  );
}
