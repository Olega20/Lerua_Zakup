import 'dart:async';

import '../../../core/storage/secure_token_store.dart';
import '../../../core/diagnostics/emergency_diagnostic_sink.dart';
import '../domain/api_task.dart';
import '../domain/api_task_execution_exception.dart';
import 'api_task_repository.dart';
import 'moysklad_api_client.dart';

/// Single-flight FIFO executor. GET requests may be retried; writes are
/// dispatched once and ambiguous outcomes are marked uncertain, never retried.
class ApiTaskDispatcher {
  ApiTaskDispatcher({
    required this.repository,
    required this.apiClient,
    required this.tokenStore,
    required this.internet,
    this.connectivitySnapshot,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final ApiTaskRepository repository;
  final MoySkladApiClient apiClient;
  final SecureTokenStore tokenStore;
  final Stream<bool> internet;
  final DateTime Function() _clock;
  final bool Function()? connectivitySnapshot;

  StreamSubscription<bool>? _subscription;
  Timer? _pumpTimer;
  Timer? _watchdogTimer;
  Timer? _rateLimitTimer;
  Future<void>? _startFuture;
  bool _online = false;
  bool _hasConnectivityState = false;
  bool _ready = false;
  bool _pumping = false;
  bool _watchdogRunning = false;
  bool _pumpRequested = false;
  bool _disposed = false;
  Future<void> _connectivityUpdate = Future<void>.value();
  int _tokenGeneration = 0;
  ApiTaskClaim? _activeClaim;
  final Map<String, Completer<Map<String, Object?>>> _requestResults = {};

  void _deliverRequestResult(String uid, Map<String, Object?> data) {
    final completer = _requestResults[uid];
    if (completer != null && !completer.isCompleted) {
      completer.complete(data);
    }
  }

  Future<void> start() {
    if (_disposed) return Future<void>.value();
    return _startFuture ??= _start();
  }

  Future<void> _start() async {
    // Subscribe before the asynchronous database recovery. The connectivity
    // stream is broadcast and does not replay its last value to late listeners.
    _subscription = internet.distinct().listen(_onInternet);
    // The API manager may already have received the broadcast event before
    // this dispatcher was started. Read its current snapshot after subscribing.
    final snapshot = connectivitySnapshot?.call();
    if (snapshot != null) {
      _online = snapshot;
      _hasConnectivityState = true;
    }
    try {
      await repository.recoverAfterProcessRestart(clock: _clock);
      // Queue pauses are session-scoped: every logical queue resumes on app start.
      await repository.resumeAllQueuesAfterProcessRestart(clock: _clock);
      if (_disposed) return;
      _ready = true;
      if (_hasConnectivityState) _applyConnectivityState(_online);
      _startTimers();
    } catch (_) {
      await _subscription?.cancel();
      _subscription = null;
      _startFuture = null;
      rethrow;
    }
  }

  void _startTimers() {
    _pumpTimer?.cancel();
    _watchdogTimer?.cancel();
    _pumpTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(pump()),
    );
    _watchdogTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
      // Timer.periodic does not await its async callback. Without this guard,
      // a slow watchdog transaction could overlap the next timer tick.
      if (_watchdogRunning || _disposed) return;
      _watchdogRunning = true;
      try {
        await repository.markStaleRunningUncertain(clock: _clock);
      } catch (error) {
        await EmergencyDiagnosticSink.record(
          'ApiTaskDispatcher.watchdog',
          error,
        );
      } finally {
        _watchdogRunning = false;
      }
    });
  }

  void _onInternet(bool online) {
    _online = online;
    _hasConnectivityState = true;
    // During recovery only retain the newest state. Applying pause/resume
    // concurrently with recovery could overwrite the recovered queue state.
    if (_ready && !_disposed) _applyConnectivityState(online);
  }

  void _applyConnectivityState(bool online) {
    if (!online) _rateLimitTimer?.cancel();
    _connectivityUpdate = _connectivityUpdate
        .then((_) async {
          // Coalesce rapid changes and apply only the latest known state, in order.
          if (_disposed || online != _online) return;
          if (!online) {
            await repository.pauseAll(
              paused: true,
              reason: 'Нет интернет-соединения',
              clock: _clock,
            );
          } else {
            _rateLimitTimer?.cancel();
            await repository.resumeGlobalIfReason(
              'Нет интернет-соединения',
              clock: _clock,
            );
            if (_online && !_disposed) await pump();
          }
        })
        .catchError((Object error) async {
          await EmergencyDiagnosticSink.record(
            'ApiTaskDispatcher.connectivity',
            error,
          );
        });
  }

  Future<void> enqueueGet({
    required String uid,
    required String type,
    required String logicalQueue,
    required String path,
    Map<String, String> query = const {},
    Iterable<int> journalEntryIds = const [],
  }) async {
    await repository.enqueue(
      uid: uid,
      type: type,
      logicalQueue: logicalQueue,
      request: {'method': 'GET', 'path': path, 'query': query},
      journalEntryIds: journalEntryIds,
      clock: _clock,
    );
    if (_ready && _online) unawaited(pump());
  }

  Future<void> enqueuePost({
    required String uid,
    required String type,
    required String logicalQueue,
    required String path,
    required Map<String, Object?> body,
  }) async {
    await repository.enqueue(
      uid: uid,
      type: type,
      logicalQueue: logicalQueue,
      request: {'method': 'POST', 'path': path, 'body': body},
      clock: _clock,
    );
    if (_ready && _online) unawaited(pump());
  }

  Future<void> enqueuePut({
    required String uid,
    required String type,
    required String logicalQueue,
    required String path,
    required Map<String, Object?> body,
  }) async {
    await repository.enqueue(
      uid: uid,
      type: type,
      logicalQueue: logicalQueue,
      request: {'method': 'PUT', 'path': path, 'body': body},
      clock: _clock,
    );
    if (_ready && _online) unawaited(pump());
  }

  Future<void> pump() async {
    if (_disposed || !_ready || !_online) return;
    if (_pumping) {
      _pumpRequested = true;
      return;
    }
    _pumping = true;
    try {
      final tokenGeneration = _tokenGeneration;
      final token = await tokenStore.readToken();
      if (tokenGeneration != _tokenGeneration) return;
      if (token == null || token.trim().isEmpty) {
        await repository.pauseAll(
          paused: true,
          reason: 'Не сохранён Access Token',
          clock: _clock,
        );
        await repository.cancelPending(clock: _clock);
        return;
      }
      while (!_disposed && _online) {
        final claim = await repository.claimNext(clock: _clock);
        if (claim == null) break;
        _activeClaim = claim;
        final requestGeneration = tokenGeneration;
        final request = claim.task.request;
        final method = request['method'];
        final path = request['path'];
        final rawBody = request['body'];
        if ((method != 'GET' && method != 'POST' && method != 'PUT') ||
            path is! String ||
            !path.startsWith('/') ||
            (method != 'GET' && rawBody is! Map)) {
          await repository.finishAttempt(
            taskId: claim.task.id,
            attemptNumber: claim.attemptNumber,
            status: ApiTaskStatus.failed,
            safeErrorCode: 'UNSUPPORTED_REQUEST',
            safeErrorMessage:
                'Менеджер API получил неподдерживаемый тип или формат запроса.',
            clock: _clock,
          );
          _activeClaim = null;
          continue;
        }
        final rawQuery = request['query'];
        final query = rawQuery is Map
            ? rawQuery.map(
                (key, value) => MapEntry(key.toString(), value.toString()),
              )
            : <String, String>{};
        final ApiResourceResult result;
        if (method == 'GET') {
          result = await apiClient.getResource(token, path, query: query);
        } else if (method == 'POST') {
          result = await apiClient.postResource(
            token,
            path,
            Map<String, dynamic>.from(rawBody as Map),
          );
        } else {
          result = await apiClient.putResource(
            token,
            path,
            Map<String, dynamic>.from(rawBody as Map),
          );
        }
        if (requestGeneration != _tokenGeneration) {
          await repository.finishAttempt(
            taskId: claim.task.id,
            attemptNumber: claim.attemptNumber,
            status: ApiTaskStatus.uncertain,
            safeErrorCode: 'TOKEN_REMOVED_IN_FLIGHT',
            safeErrorMessage: 'Access Token удалён во время запроса; результат не подтверждён.',
            clock: _clock,
          );
          _activeClaim = null;
          break;
        }
        if (result.isSuccess) {
          final receipt = claim.task.type == 'supplyReceipt';
          final hasId =
              result.data?['id']?.toString().trim().isNotEmpty == true;
          await repository.finishAttempt(
            taskId: claim.task.id,
            attemptNumber: claim.attemptNumber,
            status: receipt && !hasId
                ? ApiTaskStatus.uncertain
                : ApiTaskStatus.succeeded,
            response: receipt && hasId ? {'id': result.data!['id']} : null,
            httpStatusCode: result.statusCode,
            clock: _clock,
          );
          _deliverRequestResult(
            claim.task.uid,
            result.data ?? <String, Object?>{},
          );
          _activeClaim = null;
          continue;
        }
        if (method != 'GET') {
          // Writes are never automatically retried. A timeout or server error
          // may happen after MoySklad has created the document.
          final ambiguous =
              result.statusCode == 408 ||
              result.statusCode >= 500 ||
              (result.statusCode >= 200 &&
                  result.statusCode < 300 &&
                  result.data == null);
          await repository.finishAttempt(
            taskId: claim.task.id,
            attemptNumber: claim.attemptNumber,
            status: ambiguous ? ApiTaskStatus.uncertain : ApiTaskStatus.failed,
            response: result.errorResponse ?? result.data,
            httpStatusCode: result.statusCode,
            safeErrorCode: ambiguous
                ? 'WRITE_RESULT_UNCERTAIN'
                : result.errorCode ?? 'API_REJECTED',
            safeErrorMessage: ambiguous
                ? 'Результат записи не подтверждён. Проверьте документ в МойСклад перед повторной отправкой.'
                : result.errorMessage ?? _messageFor(result.statusCode),
            clock: _clock,
          );
          _activeClaim = null;
          if (result.statusCode == 401 || result.statusCode == 403) {
            await repository.pauseAll(
              paused: true,
              reason: 'МойСклад отклонил доступ',
              clock: _clock,
            );
            break;
          }
          continue;
        }
        if (result.isRetryable) {
          final delay =
              result.retryAfter ??
              Duration(seconds: 2 * (1 << (claim.attemptNumber - 1)));
          await repository.finishAttempt(
            taskId: claim.task.id,
            attemptNumber: claim.attemptNumber,
            status: ApiTaskStatus.retryWait,
            response: result.errorResponse ?? result.data,
            httpStatusCode: result.statusCode,
            safeErrorCode: result.errorCode ?? 'TEMPORARY_API_ERROR',
            safeErrorMessage:
                result.errorMessage ?? _messageFor(result.statusCode),
            nextAttemptAt: _clock().add(delay),
            clock: _clock,
          );
          _activeClaim = null;
          if (result.statusCode >= 500 || result.statusCode == 429) {
            final pauseReason =
                'МойСклад временно недоступен (HTTP ${result.statusCode})';
            await repository.pauseAll(
              paused: true,
              reason: pauseReason,
              clock: _clock,
            );
            _rateLimitTimer?.cancel();
            _rateLimitTimer = Timer(delay, () {
              unawaited(
                repository
                    .resumeGlobalIfReason(pauseReason, clock: _clock)
                    .then((_) => pump()),
              );
            });
            break;
          }
        } else {
          await repository.finishAttempt(
            taskId: claim.task.id,
            attemptNumber: claim.attemptNumber,
            status: ApiTaskStatus.failed,
            response: result.errorResponse ?? result.data,
            httpStatusCode: result.statusCode,
            safeErrorCode: result.errorCode ?? 'API_REJECTED',
            safeErrorMessage:
                result.errorMessage ?? _messageFor(result.statusCode),
            clock: _clock,
          );
          _activeClaim = null;
          if (result.statusCode == 401 || result.statusCode == 403) {
            await repository.pauseAll(
              paused: true,
              reason: 'МойСклад отклонил доступ',
              clock: _clock,
            );
            break;
          }
        }
      }
    } catch (error) {
      await EmergencyDiagnosticSink.record('ApiTaskDispatcher.pump', error);
    } finally {
      _pumping = false;
      final shouldPumpAgain = _pumpRequested;
      _pumpRequested = false;
      if (shouldPumpAgain && !_disposed && _ready && _online) {
        unawaited(pump());
      }
    }
  }

  String _messageFor(int status) => switch (status) {
    401 => 'МойСклад не принял Access Token.',
    403 => 'У Access Token недостаточно прав.',
    404 => 'Запрошенный ресурс в МойСклад не найден.',
    429 => 'МойСклад ограничил частоту запросов.',
    >= 500 => 'Сервис МойСклад временно недоступен.',
    408 => 'Истекло время ожидания ответа МойСклад.',
    _ => 'МойСклад отклонил запрос (HTTP $status).',
  };

  Future<Map<String, Object?>> requestGet({
    required String uid,
    required String type,
    required String logicalQueue,
    required String path,
    Map<String, String> query = const {},
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final resultCompleter = _requestResults.putIfAbsent(
      uid,
      Completer<Map<String, Object?>>.new,
    );
    await enqueueGet(
      uid: uid,
      type: type,
      logicalQueue: logicalQueue,
      path: path,
      query: query,
    );
    final deadline = _clock().add(timeout);
    while (_clock().isBefore(deadline) && !_disposed) {
      final task = await repository.getTaskByUid(uid);
      if (task == null && resultCompleter.isCompleted) {
        _requestResults.remove(uid);
        return resultCompleter.future;
      }
      if (task != null) {
        if (task.status == ApiTaskStatus.succeeded) {
          final storedResponse = task.response;
          if (storedResponse != null) {
            _requestResults.remove(uid);
            return storedResponse;
          }
          if (!resultCompleter.isCompleted) {
            _requestResults.remove(uid);
            return <String, Object?>{};
          }
          final response = await resultCompleter.future;
          _requestResults.remove(uid);
          return response;
        }
        if (task.status == ApiTaskStatus.failed ||
            task.status == ApiTaskStatus.uncertain ||
            task.status == ApiTaskStatus.cancelled) {
          final history = await repository.taskHistory(task.id);
          final attempts = history['attempts'] ?? const [];
          final lastAttempt = attempts.isEmpty ? null : attempts.last;
          _requestResults.remove(uid);
          throw ApiTaskExecutionException(
            task.status,
            task.response,
            taskId: task.id,
            attemptNumber: lastAttempt?['attempt_number'] as int?,
            httpStatusCode: lastAttempt?['http_status_code'] as int?,
            safeErrorCode: lastAttempt?['safe_error_code'] as String?,
            safeErrorMessage: lastAttempt?['safe_error_message'] as String?,
          );
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    _requestResults.remove(uid);
    throw TimeoutException('API task did not complete in time');
  }

  Future<Map<String, Object?>> requestPost({
    required String uid,
    required String type,
    required String logicalQueue,
    required String path,
    required Map<String, Object?> body,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final resultCompleter = _requestResults.putIfAbsent(
      uid,
      Completer<Map<String, Object?>>.new,
    );
    await enqueuePost(
      uid: uid,
      type: type,
      logicalQueue: logicalQueue,
      path: path,
      body: body,
    );
    final deadline = _clock().add(timeout);
    while (_clock().isBefore(deadline) && !_disposed) {
      final task = await repository.getTaskByUid(uid);
      if (task == null && resultCompleter.isCompleted) {
        _requestResults.remove(uid);
        return resultCompleter.future;
      }
      if (task != null) {
        if (task.status == ApiTaskStatus.succeeded) {
          final storedResponse = task.response;
          if (storedResponse != null) {
            _requestResults.remove(uid);
            return storedResponse;
          }
          if (!resultCompleter.isCompleted) {
            _requestResults.remove(uid);
            return <String, Object?>{};
          }
          final response = await resultCompleter.future;
          _requestResults.remove(uid);
          return response;
        }
        if (task.status == ApiTaskStatus.failed ||
            task.status == ApiTaskStatus.uncertain ||
            task.status == ApiTaskStatus.cancelled) {
          final history = await repository.taskHistory(task.id);
          final attempts = history['attempts'] ?? const [];
          final lastAttempt = attempts.isEmpty ? null : attempts.last;
          _requestResults.remove(uid);
          throw ApiTaskExecutionException(
            task.status,
            task.response,
            taskId: task.id,
            attemptNumber: lastAttempt?['attempt_number'] as int?,
            httpStatusCode: lastAttempt?['http_status_code'] as int?,
            safeErrorCode: lastAttempt?['safe_error_code'] as String?,
            safeErrorMessage: lastAttempt?['safe_error_message'] as String?,
          );
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    _requestResults.remove(uid);
    throw TimeoutException('API write task did not complete in time');
  }

  Future<Map<String, Object?>> requestPut({
    required String uid,
    required String type,
    required String logicalQueue,
    required String path,
    required Map<String, Object?> body,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final resultCompleter = _requestResults.putIfAbsent(
      uid,
      Completer<Map<String, Object?>>.new,
    );
    await enqueuePut(
      uid: uid,
      type: type,
      logicalQueue: logicalQueue,
      path: path,
      body: body,
    );
    final deadline = _clock().add(timeout);
    while (_clock().isBefore(deadline)) {
      final task = await repository.getTaskByUid(uid);
      if (task == null && resultCompleter.isCompleted) {
        _requestResults.remove(uid);
        return resultCompleter.future;
      }
      if (task == null) throw StateError('Задача PUT потеряна из очереди');
      if (task.status == ApiTaskStatus.succeeded) {
        final storedResponse = task.response;
        if (storedResponse != null) return storedResponse;
        if (!resultCompleter.isCompleted) {
          _requestResults.remove(uid);
          return <String, Object?>{};
        }
        final response = await resultCompleter.future;
        _requestResults.remove(uid);
        return response;
      }
      if (task.status == ApiTaskStatus.failed ||
          task.status == ApiTaskStatus.uncertain ||
          task.status == ApiTaskStatus.cancelled) {
        _requestResults.remove(uid);
        throw ApiTaskExecutionException(
          task.status,
          task.response,
          taskId: task.id,
          safeErrorCode: task.status == ApiTaskStatus.uncertain
              ? 'WRITE_RESULT_UNCERTAIN'
              : 'API_REJECTED',
          safeErrorMessage: task.status == ApiTaskStatus.uncertain
              ? 'Результат изменения не подтверждён. Обновите документ перед повтором.'
              : 'МойСклад отклонил изменение документа.',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    _requestResults.remove(uid);
    throw TimeoutException('Истекло время ожидания ответа МойСклад для PUT');
  }

  Future<ApiTask?> taskByUid(String uid) => repository.getTaskByUid(uid);

  Future<void> retryFailed(int taskId) async {
    await repository.retryFailed(taskId, clock: _clock);
    await pump();
  }

  Future<void> resolveUncertain(
    int taskId, {
    required bool confirmedSucceeded,
  }) => repository.resolveUncertain(
    taskId,
    confirmedSucceeded: confirmedSucceeded,
    clock: _clock,
  );

  Future<void> setGlobalPaused(bool paused) => repository.pauseAll(
    paused: paused,
    reason: paused ? 'Пауза пользователя' : null,
    clock: _clock,
  );

  Future<void> confirmResumeAfterRestart() async {
    await repository.confirmResumeAfterRestart(clock: _clock);
    await pump();
  }

  Future<int> cancelPending({String? logicalQueue}) =>
      repository.cancelPending(logicalQueue: logicalQueue, clock: _clock);

  Future<int> deleteAllTasks() async {
    final wasPaused = await repository.isQueuePaused();
    await repository.pauseAll(
      paused: true,
      reason: 'Очистка Менеджера API',
      clock: _clock,
    );
    try {
      while (_pumping && !_disposed) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      return await repository.deleteAllTasks();
    } finally {
      if (!wasPaused) {
        await repository.pauseAll(paused: false, clock: _clock);
        if (_online) unawaited(pump());
      }
    }
  }

  Future<void> onTokenSaved() async {
    if (_online) {
      await repository.resumeGlobalIfReason(
        'Не сохранён Access Token',
        clock: _clock,
      );
      await repository.resumeGlobalIfReason(
        'Access Token удалён',
        clock: _clock,
      );
      await repository.resumeGlobalIfReason(
        'МойСклад отклонил доступ',
        clock: _clock,
      );
      await pump();
    }
  }

  Future<void> onTokenDeleted() async {
    _tokenGeneration++;
    final active = _activeClaim;
    if (active != null) {
      await repository.finishAttempt(
        taskId: active.task.id,
        attemptNumber: active.attemptNumber,
        status: ApiTaskStatus.uncertain,
        safeErrorCode: 'TOKEN_REMOVED_IN_FLIGHT',
        safeErrorMessage:
            'Access Token удалён во время запроса; результат не подтверждён.',
        clock: _clock,
      );
      _activeClaim = null;
    }
    await repository.pauseAll(
      paused: true,
      reason: 'Access Token удалён',
      clock: _clock,
    );
    await repository.cancelPending(clock: _clock);
  }

  Future<List<ApiTask>> listTasks({
    String? logicalQueue,
    Set<ApiTaskStatus>? statuses,
  }) => repository.listTasks(logicalQueue: logicalQueue, statuses: statuses);

  Future<List<ApiTask>> listTaskSummaries({
    String? logicalQueue,
    Set<ApiTaskStatus>? statuses,
  }) => repository.listTaskSummaries(
    logicalQueue: logicalQueue,
    statuses: statuses,
  );

  Future<bool> isGloballyPaused() => repository.isQueuePaused();

  Future<bool> isQueuePaused(String queue) => repository.isQueuePaused(queue);

  Future<void> setQueuePaused(String queue, bool paused) =>
      repository.pauseQueue(
        queue,
        paused: paused,
        reason: paused ? 'Пауза пользователя' : null,
        clock: _clock,
      );

  Future<Map<String, List<Map<String, Object?>>>> taskHistory(int taskId) =>
      repository.taskHistory(taskId);

  Future<ApiTask?> taskById(int taskId) => repository.getTaskById(taskId);

  Future<void> suspendForDatabaseMaintenance() async {
    await repository.pauseAll(
      paused: true,
      reason: 'Обслуживание базы данных',
      clock: _clock,
    );
    _ready = false;
    _pumpTimer?.cancel();
    _watchdogTimer?.cancel();
    _rateLimitTimer?.cancel();
    await _subscription?.cancel();
    _subscription = null;
    _online = false;
    _hasConnectivityState = false;
    // Do not let native SQLite maintenance race an in-flight API request.
    final wait = Stopwatch()..start();
    while (_pumping && wait.elapsed < const Duration(seconds: 30)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (_pumping) {
      throw StateError(
        'Не удалось дождаться завершения текущего запроса к МойСклад',
      );
    }
  }

  Future<void> resumeAfterDatabaseMaintenance() async {
    if (_disposed) return;
    _ready = false;
    _subscription = internet.distinct().listen(_onInternet);
    final snapshot = connectivitySnapshot?.call();
    if (snapshot != null) {
      _online = snapshot;
      _hasConnectivityState = true;
    }
    await repository.recoverAfterProcessRestart(clock: _clock);
    if (_disposed) return;
    _ready = true;
    if (_online) {
      await repository.resumeGlobalIfReason(
        'Обслуживание базы данных',
        clock: _clock,
      );
    }
    if (_hasConnectivityState) _applyConnectivityState(_online);
    _startTimers();
  }

  Future<void> dispose() async {
    _disposed = true;
    _ready = false;
    _pumpTimer?.cancel();
    _watchdogTimer?.cancel();
    _rateLimitTimer?.cancel();
    await _subscription?.cancel();
    await _connectivityUpdate;
  }
}
