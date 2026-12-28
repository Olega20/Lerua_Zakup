import 'dart:async';
import 'dart:convert';

import '../../../core/storage/secure_token_store.dart';
import '../../../core/diagnostics/emergency_diagnostic_sink.dart';
import '../domain/api_task.dart';
import '../domain/api_task_execution_exception.dart';
import 'api_task_repository.dart';
import '../../calendar/domain/supplier_invoice_plan.dart';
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
    this.maintenanceTimeout = const Duration(seconds: 30),
    this.watchdogInterval = const Duration(seconds: 30),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final ApiTaskRepository repository;
  final MoySkladApiClient apiClient;
  final SecureTokenStore tokenStore;
  final Stream<bool> internet;
  final DateTime Function() _clock;
  final bool Function()? connectivitySnapshot;
  final Duration maintenanceTimeout;
  final Duration watchdogInterval;

  StreamSubscription<bool>? _subscription;
  Timer? _pumpTimer;
  Timer? _watchdogTimer;
  Timer? _rateLimitTimer;
  String? _rateLimitReason;
  DateTime? _rateLimitDeadline;
  Future<void>? _startFuture;
  bool _online = false;
  bool _hasConnectivityState = false;
  bool _ready = false;
  bool _pumping = false;
  bool _watchdogRunning = false;
  bool _pumpRequested = false;
  bool _disposed = false;
  bool _starting = false;
  bool _maintenanceRequested = false;
  bool _maintenanceDrained = false;
  int _externalWrites = 0;
  Future<void> _connectivityUpdate = Future<void>.value();
  int _tokenGeneration = 0;
  final Map<String, int> _invoiceReadbackGenerations = {};
  final Map<String, Future<void> Function()> _inventoryRequestGuards = {};
  Future<bool> _sameToken(int generation, String token) async {
    if (generation != _tokenGeneration) return false;
    try {
      final current = await tokenStore.readToken();
      return generation == _tokenGeneration && current == token;
    } catch (_) {
      return false;
    }
  }

  /// Keep the inventory's multi-request verification in the same API account.
  Future<Future<void> Function()> inventoryTokenVerifier() async {
    final generation = _tokenGeneration;
    final token = await tokenStore.readToken();
    if (token == null ||
        token.trim().isEmpty ||
        !await _sameToken(generation, token)) {
      throw StateError('Проверьте Access Token перед инвентаризацией.');
    }
    return () async {
      if (!await _sameToken(generation, token)) {
        throw StateError(
          'Access Token изменился; сверка инвентаризации прервана.',
        );
      }
    };
  }

  Future<T> inventoryScopedRequest<T>(
    String uid,
    Future<void> Function() verify,
    Future<T> Function() action,
  ) async {
    await verify();
    _inventoryRequestGuards[uid] = verify;
    try {
      final value = await action();
      await verify();
      return value;
    } finally {
      _inventoryRequestGuards.remove(uid);
    }
  }

  Future<void> _invalidateClaim(
    ApiTaskClaim claim, {
    required bool sent,
  }) async {
    // Deletion may already own the completion of this attempt.
    if (!identical(_activeClaim, claim)) return;
    _activeClaim = null;
    await repository.finishAttempt(
      taskId: claim.task.id,
      attemptNumber: claim.attemptNumber,
      status: sent ? ApiTaskStatus.uncertain : ApiTaskStatus.failed,
      safeErrorCode: sent
          ? 'TOKEN_REMOVED_IN_FLIGHT'
          : 'TOKEN_CHANGED_BEFORE_IO',
      safeErrorMessage: 'Access Token изменён; прежний запрос остановлен.',
      clock: _clock,
    );
  }

  ApiTaskClaim? _activeClaim;
  final Map<String, Completer<Map<String, Object?>>> _requestResults = {};

  void _deliverRequestResult(String uid, Map<String, Object?> data) {
    final completer = _requestResults[uid];
    if (completer != null && !completer.isCompleted) {
      completer.complete(data);
    }
  }

  Future<void> start() {
    if (_disposed || _maintenanceRequested) return Future<void>.value();
    return _startFuture ??= _start();
  }

  Future<void> _start() async {
    _starting = true;
    // Subscribe before the asynchronous database recovery. The connectivity
    // stream is broadcast and does not replay its last value to late listeners.
    _subscription ??= internet.distinct().listen(_onInternet);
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
      if (_disposed || _maintenanceRequested) return;
      _ready = true;
      if (_hasConnectivityState) _applyConnectivityState(_online);
      _startTimers();
    } catch (_) {
      await _subscription?.cancel();
      _subscription = null;
      _startFuture = null;
      rethrow;
    } finally {
      _starting = false;
    }
  }

  void _startTimers() {
    _pumpTimer?.cancel();
    _watchdogTimer?.cancel();
    _pumpTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(pump()),
    );
    _watchdogTimer = Timer.periodic(watchdogInterval, (_) async {
      // Timer.periodic does not await its async callback. Without this guard,
      // a slow watchdog transaction could overlap the next timer tick.
      if (_watchdogRunning || _disposed || !_ready || _maintenanceRequested)
        return;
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
    if (_ready && !_disposed && !_maintenanceRequested)
      _applyConnectivityState(online);
  }

  void _applyConnectivityState(bool online) {
    if (!online) _rateLimitTimer?.cancel();
    _connectivityUpdate = _connectivityUpdate
        .then((_) async {
          // Coalesce rapid changes and apply only the latest known state, in order.
          if (_disposed ||
              !_ready ||
              _maintenanceRequested ||
              online != _online)
            return;
          if (!online) {
            await repository.pauseAll(
              paused: true,
              reason: 'Нет интернет-соединения',
              clock: _clock,
            );
          } else {
            await repository.resumeGlobalIfReason(
              'Нет интернет-соединения',
              clock: _clock,
            );
            if (_online && !_disposed && _ready && !_maintenanceRequested) {
              _armRateLimitTimer();
              await pump();
            }
          }
        })
        .catchError((Object error) async {
          await EmergencyDiagnosticSink.record(
            'ApiTaskDispatcher.connectivity',
            error,
          );
        });
  }

  // The timer is not durable, but a bounded maintenance abort must not
  // discard the original retry deadline and leave the old queue paused.
  void _rememberRateLimit(String reason, Duration delay) {
    _rateLimitReason = reason;
    _rateLimitDeadline = _clock().add(delay);
    _armRateLimitTimer();
  }

  void _armRateLimitTimer() {
    final reason = _rateLimitReason;
    final deadline = _rateLimitDeadline;
    if (reason == null ||
        deadline == null ||
        !_ready ||
        _maintenanceRequested ||
        _disposed ||
        !_online)
      return;
    _rateLimitTimer?.cancel();
    final delay = deadline.difference(_clock());
    _rateLimitTimer = Timer(delay.isNegative ? Duration.zero : delay, () {
      if (!_ready || _maintenanceRequested || _disposed || !_online) return;
      _connectivityUpdate = _connectivityUpdate
          .then((_) async {
            if (!_ready ||
                _maintenanceRequested ||
                _disposed ||
                !_online ||
                _rateLimitDeadline != deadline ||
                _rateLimitReason != reason)
              return;
            await repository.resumeGlobalIfReason(reason, clock: _clock);
            _rateLimitDeadline = null;
            _rateLimitReason = null;
            await pump();
          })
          .catchError((Object error) async {
            await EmergencyDiagnosticSink.record(
              'ApiTaskDispatcher.rateLimit',
              error,
            );
          });
    });
  }

  Future<T> _queueWrite<T>(Future<T> Function() action) async {
    if (_maintenanceRequested) {
      throw StateError('Обслуживание базы данных: дождитесь завершения');
    }
    _externalWrites++;
    try {
      return await action();
    } finally {
      _externalWrites--;
    }
  }

  Future<void> enqueueGet({
    required String uid,
    required String type,
    required String logicalQueue,
    required String path,
    Map<String, String> query = const {},
    Iterable<int> journalEntryIds = const [],
  }) async {
    await _queueWrite(
      () => repository.enqueue(
        uid: uid,
        type: type,
        logicalQueue: logicalQueue,
        request: {'method': 'GET', 'path': path, 'query': query},
        journalEntryIds: journalEntryIds,
        clock: _clock,
      ),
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
    await _queueWrite(
      () => repository.enqueue(
        uid: uid,
        type: type,
        logicalQueue: logicalQueue,
        request: {'method': 'POST', 'path': path, 'body': body},
        clock: _clock,
      ),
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
    await _queueWrite(
      () => repository.enqueue(
        uid: uid,
        type: type,
        logicalQueue: logicalQueue,
        request: {'method': 'PUT', 'path': path, 'body': body},
        clock: _clock,
      ),
    );
    if (_ready && _online) unawaited(pump());
  }

  Future<void> pump() async {
    if (_disposed || !_ready || !_online || _maintenanceRequested) return;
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
      while (!_disposed && _online && _ready && !_maintenanceRequested) {
        if (!await _sameToken(tokenGeneration, token)) break;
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
        if (!await _sameToken(requestGeneration, token)) {
          await _invalidateClaim(claim, sent: false);
          break;
        }
        if (claim.task.type == 'physicalInvoiceReadback' &&
            _invoiceReadbackGenerations[claim.task.uid] != requestGeneration) {
          await _invalidateClaim(claim, sent: false);
          continue;
        }
        if (isInventoryWriteTask(claim.task.type) ||
            const {
              'inventory_lookup',
              'inventory_positions_verify',
              'inventory_position_verify',
            }.contains(claim.task.type)) {
          final guard = _inventoryRequestGuards[claim.task.uid];
          try {
            if (guard == null)
              throw StateError('Inventory action needs fresh confirmation');
            await guard();
          } catch (_) {
            await _invalidateClaim(claim, sent: false);
            continue;
          }
        }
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
        if (!await _sameToken(requestGeneration, token)) {
          await _invalidateClaim(claim, sent: true);
          break;
        }
        if (result.isSuccess) {
          if (isPhysicalInvoiceTask(claim.task.type)) {
            String? verifiedId;
            final responseId = result.data?['id']?.toString();
            if (responseId != null && responseId.isNotEmpty) {
              try {
                verifiedId = await _verifyInvoiceReadback(
                  Map<String, Object?>.from(rawBody as Map),
                  path,
                  (requestPath, query) async {
                    if (!await _sameToken(requestGeneration, token))
                      return null;
                    final r = await apiClient.getResource(
                      token,
                      requestPath,
                      query: query,
                    );
                    return await _sameToken(requestGeneration, token) &&
                            r.isSuccess
                        ? r.data
                        : null;
                  },
                  expectedId: responseId,
                );
              } catch (_) {
                /* A readback failure cannot justify retrying a POST. */
              }
            }
            if (!await _sameToken(requestGeneration, token)) {
              await _invalidateClaim(claim, sent: true);
              break;
            }
            if (!identical(_activeClaim, claim)) break;
            _activeClaim = null;
            try {
              await repository.finishAttempt(
                taskId: claim.task.id,
                attemptNumber: claim.attemptNumber,
                status: verifiedId == null
                    ? ApiTaskStatus.uncertain
                    : ApiTaskStatus.succeeded,
                response: verifiedId == null ? null : {'id': verifiedId},
                httpStatusCode: result.statusCode,
                safeErrorCode: verifiedId == null
                    ? 'INVOICE_READBACK_UNVERIFIED'
                    : null,
                clock: _clock,
                stillAuthorized: () => _sameToken(requestGeneration, token),
              );
            } catch (error) {
              if (await _sameToken(requestGeneration, token)) rethrow;
              // The guarded transaction rolled back instead of chaining a move.
              await repository.finishAttempt(
                taskId: claim.task.id,
                attemptNumber: claim.attemptNumber,
                status: ApiTaskStatus.uncertain,
                safeErrorCode: 'TOKEN_REMOVED_IN_FLIGHT',
                clock: _clock,
              );
              break;
            }
            if (!await _sameToken(requestGeneration, token)) break;
            continue;
          }
          if (claim.task.type == 'inventory_position_update') {
            final expected = (rawBody as Map)['quantity'];
            Map<String, Object?>? confirmed;
            try {
              if (await _sameToken(requestGeneration, token)) {
                final check = await apiClient.getResource(token, path);
                if (check.isSuccess &&
                    check.data?['id'] == path.split('/').last &&
                    check.data?['quantity'] == expected)
                  confirmed = check.data;
              }
            } catch (_) {
              /* Hold an unverified write. */
            }
            if (!await _sameToken(requestGeneration, token)) {
              await _invalidateClaim(claim, sent: true);
              break;
            }
            await repository.finishAttempt(
              taskId: claim.task.id,
              attemptNumber: claim.attemptNumber,
              status: confirmed == null
                  ? ApiTaskStatus.uncertain
                  : ApiTaskStatus.succeeded,
              httpStatusCode: result.statusCode,
              safeErrorCode: confirmed == null
                  ? 'INVENTORY_READBACK_UNVERIFIED'
                  : null,
              clock: _clock,
            );
            if (confirmed != null)
              _deliverRequestResult(claim.task.uid, confirmed);
            _activeClaim = null;
            continue;
          }
          final receipt = claim.task.type == 'supplyReceipt';
          final hasId =
              result.data?['id']?.toString().trim().isNotEmpty == true;
          await repository.finishAttempt(
            taskId: claim.task.id,
            attemptNumber: claim.attemptNumber,
            status: (receipt || claim.task.type == 'inventory_create') && !hasId
                ? ApiTaskStatus.uncertain
                : ApiTaskStatus.succeeded,
            response:
                (receipt || claim.task.type == 'inventory_create') && hasId
                ? {'id': result.data!['id']}
                : null,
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
              ((isPhysicalInvoiceTask(claim.task.type) ||
                      isInventoryWriteTask(claim.task.type)) &&
                  ![400, 401, 403, 404, 422].contains(result.statusCode)) ||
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
            _rememberRateLimit(pauseReason, delay);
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

  Future<Map<String, Object?>> reconcileSupplierInvoiceStep(
    String batchUid,
  ) async {
    final generation = _tokenGeneration;
    final token = await tokenStore.readToken();
    if (token == null ||
        token.trim().isEmpty ||
        !await _sameToken(generation, token))
      throw StateError('Проверьте Access Token перед сверкой.');
    final steps = await repository.invoiceSteps(batchUid);
    final step = steps.where((s) => s['state'] != 'succeeded').firstOrNull;
    if (step == null || step['state'] != 'uncertain')
      throw StateError('Нет неопределённого шага накладной.');
    final request = Map<String, Object?>.from(
      jsonDecode(step['request_json'] as String) as Map,
    );
    final body = Map<String, Object?>.from(request['body'] as Map);
    var getIndex = 0;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    String? id;
    try {
      id = await _verifyInvoiceReadback(body, request['path'] as String, (
        path,
        query,
      ) async {
        if (!await _sameToken(generation, token)) return null;
        final uid = '${step['step_uid']}-reconcile-$stamp-${getIndex++}';
        _invoiceReadbackGenerations[uid] = generation;
        try {
          final result = await requestGet(
            uid: uid,
            type: 'physicalInvoiceReadback',
            logicalQueue: 'documents:physicalInvoice',
            path: path,
            query: query,
            timeout: const Duration(seconds: 45),
          );
          return await _sameToken(generation, token) ? result : null;
        } finally {
          _invoiceReadbackGenerations.remove(uid);
        }
      });
    } catch (_) {
      return {
        ...(await repository.supplierInvoiceStatus(batchUid))!,
        'reconcile_message':
            'Не удалось прочитать документ. Повторная отправка заблокирована.',
        'reconciliation_message':
            'Не удалось прочитать документ. Повторная отправка заблокирована.',
      };
    }
    if (id == null || !await _sameToken(generation, token))
      return {
        ...(await repository.supplierInvoiceStatus(batchUid))!,
        'reconcile_message': 'Документ не найден или не совпадает. Повторная отправка заблокирована.',
        'reconciliation_message': 'Документ не найден или не совпадает. Повторная отправка заблокирована.',
      };
    await repository.confirmReconciledInvoiceStep(
      batchUid,
      step['step_uid'] as String,
      id,
      stillAuthorized: () => _sameToken(generation, token),
    );
    unawaited(pump());
    return (await repository.supplierInvoiceStatus(batchUid))!;
  }

  Future<String?> _verifyInvoiceReadback(
    Map<String, Object?> body,
    String path,
    Future<Map<String, dynamic>?> Function(String, Map<String, String>) get, {
    String? expectedId,
  }) async {
    final result = await get(path, {
      'filter': 'externalCode=${body['externalCode']}',
      'limit': '2',
    });
    final rows = result?['rows'];
    if (rows is! List || rows.length != 1 || rows.single is! Map) return null;
    final document = Map<String, dynamic>.from(rows.single as Map);
    final id = document['id']?.toString();
    if (id == null ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id) ||
        (expectedId != null && expectedId != id))
      return null;
    final size = (result?['meta'] is Map)
        ? (result!['meta'] as Map)['size']
        : null;
    if (size is num && size != 1) return null;
    final expectedPositions = body['positions'];
    if (expectedPositions is! List) return null;
    final positions = <dynamic>[];
    if (document['positions'] is List) {
      positions.addAll(document['positions'] as List);
    } else {
      var offset = 0;
      while (offset < expectedPositions.length) {
        final page = await get('$path/$id/positions', {
          'limit': '1000',
          'offset': '$offset',
        });
        final batch = page?['rows'];
        if (batch is! List || batch.isEmpty) return null;
        positions.addAll(batch);
        offset += batch.length;
        final total = page?['meta'] is Map
            ? (page!['meta'] as Map)['size']
            : null;
        if (total is num && total != expectedPositions.length) return null;
        if (batch.length < 1000 && offset < expectedPositions.length)
          return null;
      }
      if (expectedPositions.length == positions.length &&
          expectedPositions.length % 1000 == 0) {
        final page = await get('$path/$id/positions', {
          'limit': '1',
          'offset': '$offset',
        });
        if (page?['rows'] is! List || (page!['rows'] as List).isNotEmpty)
          return null;
      }
    }
    return invoiceDocumentMatches(body, document, positions) ? id : null;
  }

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
    try {
      await enqueueGet(
        uid: uid,
        type: type,
        logicalQueue: logicalQueue,
        path: path,
        query: query,
      );
    } catch (_) {
      _requestResults.remove(uid);
      rethrow;
    }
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
    try {
      await enqueuePost(
        uid: uid,
        type: type,
        logicalQueue: logicalQueue,
        path: path,
        body: body,
      );
    } catch (_) {
      _requestResults.remove(uid);
      rethrow;
    }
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
    try {
      await enqueuePut(
        uid: uid,
        type: type,
        logicalQueue: logicalQueue,
        path: path,
        body: body,
      );
    } catch (_) {
      _requestResults.remove(uid);
      rethrow;
    }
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

  Future<void> retryFailed(int taskId) => _queueWrite(() async {
    await repository.retryFailed(taskId, clock: _clock);
    await pump();
  });

  Future<void> resolveUncertain(
    int taskId, {
    required bool confirmedSucceeded,
  }) => _queueWrite(
    () => repository.resolveUncertain(
      taskId,
      confirmedSucceeded: confirmedSucceeded,
      clock: _clock,
    ),
  );

  Future<void> setGlobalPaused(bool paused) => _queueWrite(
    () => repository.pauseAll(
      paused: paused,
      reason: paused ? 'Пауза пользователя' : null,
      clock: _clock,
    ),
  );

  Future<void> confirmResumeAfterRestart() => _queueWrite(() async {
    await repository.confirmResumeAfterRestart(clock: _clock);
    await pump();
  });

  Future<int> cancelPending({String? logicalQueue}) => _queueWrite(
    () => repository.cancelPending(logicalQueue: logicalQueue, clock: _clock),
  );

  Future<int> deleteAllTasks() => _queueWrite(() async {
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
  });

  Future<void> onTokenSaved() {
    _tokenGeneration++;
    return _queueWrite(() async {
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
    });
  }

  Future<void> onTokenDeleted() {
    _tokenGeneration++;
    return _queueWrite(() async {
      final active = _activeClaim;
      if (active != null) {
        _activeClaim = null;
        await repository.finishAttempt(
          taskId: active.task.id,
          attemptNumber: active.attemptNumber,
          status: ApiTaskStatus.uncertain,
          safeErrorCode: 'TOKEN_REMOVED_IN_FLIGHT',
          safeErrorMessage:
              'Access Token удалён во время запроса; результат не подтверждён.',
          clock: _clock,
        );
      }
      await repository.pauseAll(
        paused: true,
        reason: 'Access Token удалён',
        clock: _clock,
      );
      await repository.cancelPending(clock: _clock);
    });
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

  Future<void> setQueuePaused(String queue, bool paused) => _queueWrite(
    () => repository.pauseQueue(
      queue,
      paused: paused,
      reason: paused ? 'Пауза пользователя' : null,
      clock: _clock,
    ),
  );

  Future<Map<String, List<Map<String, Object?>>>> taskHistory(int taskId) =>
      repository.taskHistory(taskId);

  Future<ApiTask?> taskById(int taskId) => repository.getTaskById(taskId);

  Future<void> suspendForDatabaseMaintenance() async {
    if (_maintenanceRequested) {
      throw StateError('Обслуживание базы данных уже выполняется');
    }
    // Close the admission gate before waiting. Keep the stream subscription
    // alive so we remember connectivity changes without performing DB writes.
    _maintenanceRequested = true;
    try {
      _maintenanceDrained = false;
      _ready = false;
      _pumpTimer?.cancel();
      _watchdogTimer?.cancel();
      _rateLimitTimer?.cancel();

      var connectivityIdle = false;
      unawaited(
        _connectivityUpdate.then<void>(
          (_) {
            connectivityIdle = true;
          },
          onError: (Object _, StackTrace __) {
            connectivityIdle = true;
          },
        ),
      );
      final wait = Stopwatch()..start();
      bool drained() =>
          connectivityIdle &&
          !_pumping &&
          !_watchdogRunning &&
          !_starting &&
          _externalWrites == 0;
      while (!drained() && wait.elapsed < maintenanceTimeout) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      if (!drained()) {
        // The caller MUST NOT replace the file. The still-running HTTP request
        // or background transaction remains attached to the original database.
        throw StateError(
          'Не удалось дождаться завершения текущего запроса или записи в базу',
        );
      }
      await repository.pauseAll(
        paused: true,
        reason: 'Обслуживание базы данных',
        clock: _clock,
      );
      _maintenanceDrained = true;
    } catch (_) {
      await _abortDatabaseMaintenance();
      rethrow;
    }
  }

  Future<void> _abortDatabaseMaintenance() async {
    _maintenanceDrained = false;
    await resumeAfterDatabaseMaintenance();
  }

  Future<void> resumeAfterDatabaseMaintenance() async {
    if (_disposed || !_maintenanceRequested) return;
    final recoveredFromSwap = _maintenanceDrained;
    _ready = false;
    try {
      if (_subscription == null) {
        _subscription = internet.distinct().listen(_onInternet);
        final snapshot = connectivitySnapshot?.call();
        if (snapshot != null) {
          _online = snapshot;
          _hasConnectivityState = true;
        }
      }
      // Only a completely drained maintenance operation can safely recover
      // the queue of the possibly replaced database. On timeout, the existing
      // HTTP request is still in flight; never label it a process restart.
      if (recoveredFromSwap) {
        // The new backup deliberately excludes the old executable queue.
        _rateLimitReason = null;
        _rateLimitDeadline = null;
        await repository.recoverAfterProcessRestart(clock: _clock);
      }
      if (recoveredFromSwap && _online) {
        await repository.resumeGlobalIfReason(
          'Обслуживание базы данных',
          clock: _clock,
        );
      }
    } finally {
      _maintenanceRequested = false;
      _maintenanceDrained = false;
    }
    if (_disposed) return;
    _ready = true;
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
