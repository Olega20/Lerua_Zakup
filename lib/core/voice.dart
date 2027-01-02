import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'voice_data.dart';

part 'warehouse_voice.dart';
part 'continuous_voice.dart';
part 'unified_voice.dart';

enum Command {
  back,
  purchase,
  order,
  transfer,
  inventory,
  next,
  previous,
  calendar,
  settings,
  otherActions,
  catalog,
  suppliers,
  warehouses,
  organizations,
  negativeStock,
  supplierLinks,
  backup,
  warehouseLog,
  operationLog,
  apiManager,
}

const _sections = {
  Command.calendar: ['календарь'],
  Command.settings: ['настройки'],
  Command.otherActions: ['прочие действия', 'другие действия'],
  Command.catalog: [
    'товары',
    'справочник товаров',
    'актуальные товары',
    'актуальные товары мойсклад',
  ],
  Command.suppliers: ['поставщики', 'поставщиков'],
  Command.warehouses: ['склады и места хранения', 'справочник складов'],
  Command.organizations: [
    'организации',
    'организацию',
    'организации и способы оплаты',
  ],
  Command.negativeStock: ['отрицательные остатки', 'товары в минусе'],
  Command.supplierLinks: ['товары и поставщики'],
  Command.backup: ['резервные копии', 'резервные копии и экспорт'],
  Command.warehouseLog: ['журнал склада'],
  Command.operationLog: ['журнал операций'],
  Command.apiManager: ['менеджер апи', 'менеджер api'],

  Command.purchase: ['закупку', 'закупка', 'закупки', 'закупок'],
  Command.order: ['заказ', 'заказы', 'заказа', 'заказов'],
  Command.transfer: ['перемещение', 'перемещения', 'перемещений'],
  Command.inventory: [
    'инвентаризацию',
    'инвентаризация',
    'инвентаризации',
    'инвентаризаций',
  ],
};

final _commands = {
  'назад': Command.back,
  'наза': Command.back,
  'вернуться назад': Command.back,
  'далее': Command.next,
  'вернуть': Command.previous,
  'верни': Command.previous,
  'верните': Command.previous,
  for (final section in _sections.entries)
    for (final noun in section.value)
      for (final prefix in ['', 'открой ', 'открыть ', 'откройте '])
        '$prefix$noun': section.key,
};

Command? parseCommand(String text) {
  return _commands[text
      .toLowerCase()
      .replaceAll(RegExp(r'[\p{P}\s]+', unicode: true), ' ')
      .trim()];
}

final voice = VoiceController();

class VoiceController extends ChangeNotifier with WidgetsBindingObserver {
  static const channel = MethodChannel('lerua_zakup/voice');
  int _id = 0, _sequence = 0, _routeEpoch = 0, _contextRevision = 0;
  final _elapsed = Stopwatch();
  Command? _last;
  bool enabled = false, ready = false;
  // A normal session exposes one contextual voice control.
  // Legacy modes remain reachable by regression tests only.
  bool _unified = false;
  bool continuousNavigation = false;
  bool dataEntryEnabled = false, modeChanging = false;
  _DraftWorkflow? _workflow;
  Timer? _workflowTimer;
  bool _workflowScheduled = false, _dataBusy = false, _dataFeedback = false;

  @visibleForTesting
  Future<void> setDataEntry(bool value) async {
    if (_unified) return;
    if (!enabled || !ready || modeChanging || dataEntryEnabled == value) return;
    if (value && continuousNavigation) await setContinuousNavigation(false);
    if (!enabled || !ready || continuousNavigation || modeChanging) return;
    resetContext();
    dataEntryEnabled = value;
    notifyListeners();
  }

  bool _current(_VoiceTargetState target) =>
      target.mounted &&
      ModalRoute.of(target.context)?.isCurrent == true &&
      TickerMode.valuesOf(target.context).enabled;

  void _cancelWorkflow() {
    _workflowTimer?.cancel();
    _workflowTimer = null;
    _workflow = null;
  }

  void _scheduleWorkflow() {
    if (_workflow == null || _workflowScheduled) return;
    _workflowScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _workflowScheduled = false;
      final flow = _workflow;
      if (flow == null || !flow.valid) {
        _cancelWorkflow();
        return;
      }
      if (_routeEpoch > flow.expectedEpoch) {
        _cancelWorkflow();
        return;
      }
      if (_routeEpoch != flow.expectedEpoch) return;
      if (flow.stage == 0) {
        final target = _targets
            .toList()
            .reversed
            .where(
              (target) =>
                  _current(target) &&
                  target.widget.startCommand == flow.command &&
                  target.widget.onStart != null,
            )
            .firstOrNull;
        if (target == null) return;
        flow.stage = 1;
        final request = VoiceRequest._compound(flow.tail, flow);
        unawaited(
          target.widget.onStart!(request).catchError((Object _) {
            if (identical(_workflow, flow)) _cancelWorkflow();
          }),
        );
      } else if (flow.stage == 2) {
        final target = _targets
            .toList()
            .reversed
            .where(
              (target) =>
                  _current(target) &&
                  target.widget.dataCommand == flow.command &&
                  target.widget.onData != null &&
                  target.widget.dataReady,
            )
            .firstOrNull;
        if (target == null) return;
        final data = flow.data!;
        _cancelWorkflow();
        _queueData(target, data);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _startWorkflow(String raw) {
    if (continuousNavigation || modeChanging) return false;
    final match = _newOperationStart.firstMatch(raw);
    if (match == null) return false;
    final label = _key(match.group(1)!);
    final command = _newOperationLabels.entries
        .where((entry) => entry.value.contains(label))
        .firstOrNull
        ?.key;
    if (command == null) return false;
    if (_dataBusy || _exactPending != 0 || _workflow != null) {
      result = 'Дождитесь предыдущей команды';
      notifyListeners();
      return true;
    }
    final tail = raw
        .substring(match.end)
        .replaceFirst(RegExp(r'^[ ,;:.]+'), '')
        .trim();
    final targets = _targets.toList().reversed.where(_current);
    final startHere = targets.any(
      (target) =>
          target.widget.startCommand == command &&
          target.widget.onStart != null,
    );
    final section = targets
        .where((target) => target.widget.actions[command] != null)
        .firstOrNull;
    if (!startHere && section == null) return false;
    final flow = _DraftWorkflow(
      command,
      tail,
      _id,
      generation,
      _routeEpoch + (startHere ? 0 : 1),
    );
    _workflow = flow;
    _workflowTimer = Timer(const Duration(seconds: 25), () {
      if (identical(_workflow, flow)) {
        _cancelWorkflow();
        result = 'Выберите параметры вручную или повторите команду';
        notifyListeners();
      }
    });
    if (!startHere && !section!.run(command)) {
      _cancelWorkflow();
      return false;
    }
    result = 'Открываю новый черновик';
    notifyListeners();
    _scheduleWorkflow();
    return true;
  }

  // Every distinct final is an independent local instruction. Use the same
  // ordered lane for data and item navigation; a previous save may finish
  // before the widget publishes its next ready state, so wait one frame.
  bool _queueData(_VoiceTargetState target, String raw) {
    if (!dataEntryEnabled || continuousNavigation || modeChanging) return false;
    _dataFeedback = true;
    if (raw.length > 500 ||
        (_exactPending == 0 && !target.widget.dataReady) ||
        _exactPending >= 12) {
      dataRejected++;
      result = _exactPending >= 12
          ? 'Очередь заполнена, повторите фразу после обработки'
          : 'Дождитесь загрузки или сохранения и повторите';
      notifyListeners();
      return false;
    }
    dataQueued++;
    if (_exactPending > 0) {
      result = 'В очереди: ${_exactPending + 1}';
      notifyListeners();
    }
    _enqueueItemWork(target, 1, (valid) async {
      bool stillValid() =>
          valid() && dataEntryEnabled && !continuousNavigation && !modeChanging;
      if (!stillValid()) return;
      if (!target.widget.dataReady ||
          target.busy ||
          target.widget.onData == null) {
        dataRejected++;
        _dataFeedback = true;
        result = 'Ввод здесь недоступен. Повторите после загрузки';
        notifyListeners();
        return;
      }
      _dataBusy = true;
      _dataFeedback = true;
      try {
        final feedback = await target.widget.onData!(raw, stillValid);
        if (stillValid()) {
          dataHandled++;
          _dataFeedback = true;
          result = feedback ?? 'Не распознаны товар, количество или единица';
          notifyListeners();
        }
      } catch (_) {
        if (stillValid()) {
          dataRejected++;
          _dataFeedback = true;
          result = 'Не удалось сохранить голосовой ввод';
          notifyListeners();
        }
      } finally {
        _dataBusy = false;
      }
      if (stillValid()) await WidgetsBinding.instance.endOfFrame;
    });
    return true;
  }

  bool _continuousRoutingReady = false;
  int? _continuousBlockedSeq;
  final _continuousScanner = _ContinuousScanner();
  int _continuousEpoch = 0;
  int? _continuousCommitSeq;
  Set<Command> _continuousCommitCommands = {};
  bool _continuousCommitWarehouse = false;
  Future<void> _continuousQueue = Future<void>.value();
  Future<void>? _exactQueue;
  int _exactEpoch = 0, _exactPending = 0;

  void _resetExact() {
    _exactEpoch++;
    _exactPending = 0;
    // Do not discard the active future: a new context may queue work only
    // after an old transaction has finished or rolled back. All old waiting
    // jobs fail their captured epoch/generation checks and skip their writes.
  }

  void _resetContinuous({bool disable = true}) {
    if (disable) continuousNavigation = false;
    _continuousRoutingReady = false;
    _continuousBlockedSeq = null;
    _continuousEpoch++;
    _continuousScanner.reset();
    _continuousQueue = Future<void>.value();
    _continuousCommitSeq = null;
    _continuousCommitCommands = {};
    _continuousCommitWarehouse = false;
  }

  @visibleForTesting
  Future<void> setContinuousNavigation(bool value) async {
    if (_unified) return;
    if (!enabled || !ready || modeChanging || continuousNavigation == value)
      return;
    modeChanging = true;
    if (value) {
      dataEntryEnabled = false;
      _cancelWorkflow();
    }
    _resetExact();
    final oldCommit = _continuousCommitSeq;
    final oldCommands = _continuousCommitCommands;
    final oldWarehouse = _continuousCommitWarehouse;
    final oldBlocked = _continuousBlockedSeq;
    _resetContinuous();
    // A final already dispatched by a continuous partial/commit must not
    // become a regular command just because the user toggled the mode off.
    if (!value) {
      _continuousCommitSeq = oldCommit;
      _continuousCommitCommands = oldCommands;
      _continuousCommitWarehouse = oldWarehouse;
      _continuousBlockedSeq = oldBlocked;
    }
    final epoch = _continuousEpoch;
    final id = _id;
    notifyListeners();
    try {
      final accepted = await channel.invokeMethod<bool>('continuous', [
        id,
        value,
      ]);
      if (enabled &&
          ready &&
          _id == id &&
          epoch == _continuousEpoch &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        continuousNavigation = value && accepted == true;
        _continuousRoutingReady = continuousNavigation;
        notifyListeners();
      }
    } catch (_) {
      /* Exact final mode remains available. */
    } finally {
      if (_id == id) {
        modeChanging = false;
        notifyListeners();
      }
    }
  }

  void _continuousScreenChanged() {
    if (!continuousNavigation) return;
    _continuousEpoch++;
    _continuousRoutingReady = false;
    _continuousScanner.contextChanged();
    // Keep an already matched commit sequence until the ordinary final
    // arrives; the action itself may have caused this screen transition.
    // The native worker drops hypotheses spoken before this route's epoch.
    final epoch = _continuousEpoch;
    unawaited(
      channel
          .invokeMethod<bool>('continuous', [_id, true])
          .then<void>(
            (accepted) {
              if (epoch != _continuousEpoch) return;
              if (accepted == true) {
                _continuousRoutingReady = true;
              } else {
                _resetContinuous();
              }
              notifyListeners();
            },
            onError: (Object _) {
              if (epoch == _continuousEpoch) {
                _resetContinuous();
                notifyListeners();
              }
            },
          ),
    );
  }

  bool _continuousActive(int epoch) =>
      enabled &&
      ready &&
      continuousNavigation &&
      _continuousRoutingReady &&
      epoch == _continuousEpoch &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _processContinuous(
    String payload, {
    required bool committed,
    required int seq,
    bool settled = false,
  }) {
    if (!_continuousActive(_continuousEpoch)) {
      if (continuousNavigation && committed) _continuousBlockedSeq = seq;
      return;
    }
    final batch = _continuousScanner.observe(
      payload,
      committed: committed,
      settled: settled,
    );
    if (committed) {
      _continuousCommitSeq = seq;
      _continuousCommitCommands = batch.all
          .where((c) => c.command != null)
          .map((c) => c.command!)
          .toSet();
      _continuousCommitWarehouse =
          batch.all.any((c) => c.warehouse) &&
          _targets.any(
            (target) =>
                target.mounted &&
                target.widget.warehouseRows != null &&
                ModalRoute.of(target.context)?.isCurrent == true &&
                TickerMode.valuesOf(target.context).enabled,
          );
    }
    final epoch = _continuousEpoch;
    final session = _id, route = _routeEpoch, context = generation;
    bool valid() =>
        _continuousActive(epoch) &&
        _id == session &&
        _routeEpoch == route &&
        generation == context;
    for (final candidate in batch.fresh) {
      _continuousQueue = _continuousQueue
          .then((_) async {
            if (!valid()) return;
            await _runContinuous(candidate, valid);
          })
          .catchError((Object _) {});
    }
  }

  Future<void> _runContinuous(
    _NavCandidate candidate,
    bool Function() valid,
  ) async {
    if (!valid()) return;
    final command = candidate.command;
    if (command == Command.back) {
      final nav = navigation;
      if (nav != null && nav.mounted && nav.canPop()) {
        resetContext();
        _continuousScreenChanged();
        result = 'Непрерывно: назад';
        notifyListeners();
        await nav.maybePop();
      }
      return;
    }
    for (final target in _targets.toList().reversed) {
      if (!valid()) return;
      if (!target.mounted ||
          ModalRoute.of(target.context)?.isCurrent != true ||
          !TickerMode.valuesOf(target.context).enabled)
        continue;
      if (candidate.warehouse) {
        // Start listening for names. Selection and yes/no remain final-only.
        if (target.widget.warehouseRows != null &&
            target.widget.onWords?.call('склад') == true) {
          result = 'Непрерывно: выбор склада';
          notifyListeners();
          return;
        }
      } else if (command != null && await target.runContinuous(command)) {
        if (!valid()) return;
        result = 'Непрерывно: принято';
        notifyListeners();
        if (command == Command.next || command == Command.previous) {
          await WidgetsBinding.instance.endOfFrame;
        }
        return;
      }
    }
  }

  String? error;
  String stage = 'Запрос разрешений', phrase = '', result = '', signal = '';
  int maxPeak = 0, finals = 0;
  int nativeFinals = 0, staleFinals = 0, replayedFinals = 0;
  int partialEvents = 0, eouEvents = 0;
  int dataQueued = 0, dataHandled = 0, dataRejected = 0;
  int? lastLatencyMs, _timingSeq, _pendingLatency;
  int? lastEndpointMs,
      lastBacklogMs,
      _detailSeq,
      _pendingEndpoint,
      _pendingBacklog;
  bool copied = false;
  String get latencyLabel => lastLatencyMs == null
      ? ''
      : 'Конец слова → финал ≈ $lastLatencyMs мс'
            '${lastEndpointMs == null ? '' : ' · по PCM $lastEndpointMs мс · обработка/очередь $lastBacklogMs мс'}';
  String get report =>
      'Леруа 87 · $stage · $signal · пик $maxPeak · partial $partialEvents · EOU $eouEvents · финалов $finals/$nativeFinals · устарело $staleFinals · повторы $replayedFinals · в очереди $_exactPending · данных принято $dataQueued, обработано $dataHandled, отказов $dataRejected · ${_dataFeedback ? 'Ввод данных' : result}${latencyLabel.isEmpty ? '' : ' · $latencyLabel'}';
  void update(String value) {
    stage = value;
    notifyListeners();
  }

  void clearTrace() {
    stage = 'Запрос разрешений';
    phrase = result = signal = '';
    _dataFeedback = false;
    maxPeak = finals = nativeFinals = staleFinals = replayedFinals = 0;
    dataQueued = dataHandled = dataRejected = partialEvents = eouEvents = 0;
    lastLatencyMs = _timingSeq = _pendingLatency = null;
    lastEndpointMs = lastBacklogMs = _detailSeq = _pendingEndpoint =
        _pendingBacklog = null;
    copied = false;
  }

  NavigatorState? navigation;
  int generation = 0;
  VoidCallback? cancel;
  void cancelPrompt() {
    cancel?.call();
  }

  void resetContext() {
    generation++;
    _cancelWorkflow();
    _resetExact();
    _continuousScanner.contextChanged();
    cancelPrompt();
    _publishBias(_bias, boundary: true);
  }

  final _targets = <_VoiceTargetState>{};
  String _bias = '';
  bool _biasScheduled = false;

  void _publishBias(String text, {bool boundary = false}) {
    if (!enabled || (!boundary && text == _bias)) return;
    if (boundary) _contextRevision++;
    _bias = text;
    // MethodChannel preserves invocation order. Native also validates session ID.
    unawaited(
      channel
          .invokeMethod<void>('context', [_id, text, _contextRevision])
          .catchError(
            (Object _) {}, // Selection still works if bias is unavailable.
          ),
    );
  }

  void _scheduleBias() {
    if (_biasScheduled || !enabled) return;
    _biasScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _biasScheduled = false;
      if (!ready ||
          !enabled ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        _publishBias('');
        return;
      }
      for (final target in _targets.toList().reversed) {
        if (target.mounted &&
            target.widget.warehouseRows != null &&
            ModalRoute.of(target.context)?.isCurrent == true &&
            TickerMode.valuesOf(target.context).enabled) {
          _publishBias(_warehouseBias(target.widget.warehouseRows!));
          return;
        }
      }
      _publishBias('');
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _publishBias(_bias, boundary: true);
      _scheduleBias();
    } else {
      // Cancel pending local actions even if focus is restored before a
      // previous asynchronous save returns.
      if (dataEntryEnabled ||
          (_unified && state != AppLifecycleState.inactive)) {
        // A permission dialog can temporarily make the app inactive before
        // initialization. A real background transition must cancel even then.
        // Once ready, all unified capture is foreground-only.
        unawaited(stop().catchError((Object _) {}));
        return;
      }
      resetContext();
      final changed = continuousNavigation;
      dataEntryEnabled = false;
      if (continuousNavigation) _resetContinuous();
      if (changed) notifyListeners();
      _publishBias('');
    }
  }

  Future<void> start({bool unified = true}) async {
    if (enabled) return;
    final id = ++_id;
    _unified = unified;
    _resetContinuous();
    dataEntryEnabled = modeChanging = false;
    clearTrace();
    _sequence = 0;
    _contextRevision = 0;
    _bias = '';
    _last = null;
    error = null;
    enabled = true;
    WidgetsBinding.instance.addObserver(this);
    channel.setMethodCallHandler(_event);
    notifyListeners();
    try {
      await channel.invokeMethod<void>('start', id);
    } on PlatformException {
      if (_id == id) _end('Микрофон занят. Попробуйте ещё раз.');
    } on MissingPluginException {
      if (_id == id) _end('Голосовой режим недоступен');
    }
  }

  void _end([String? message]) {
    _publishBias('');
    WidgetsBinding.instance.removeObserver(this);
    resetContext();
    _id++;
    enabled = ready = _unified = false;
    _resetContinuous();
    dataEntryEnabled = modeChanging = false;
    clearTrace();
    error = message;
    channel.setMethodCallHandler(null);
    notifyListeners();
  }

  Future<void> stop() async {
    if (!enabled) return;
    _end();
    await channel.invokeMethod<void>('stop');
  }

  // The lane stays serialized even across context resets. A spoken
  // product/quantity may arrive while another local transaction is in flight.
  // Jobs capture the exact route/session and cannot execute on another draft.
  void _enqueueItemWork(
    _VoiceTargetState target,
    int count,
    Future<void> Function(bool Function()) work,
  ) {
    final session = _id, routeEpoch = _routeEpoch;
    final contextGeneration = generation, epoch = _exactEpoch;
    bool valid() =>
        enabled &&
        ready &&
        !continuousNavigation &&
        !modeChanging &&
        _id == session &&
        _exactEpoch == epoch &&
        _routeEpoch == routeEpoch &&
        generation == contextGeneration &&
        _current(target) &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final previous = _exactQueue;
    _exactPending += count;
    Future<void> run() async {
      if (valid()) await work(valid);
    }

    final future = previous == null ? run() : previous.then((_) => run());
    late final Future<void> tracked;
    tracked = future.catchError((Object _) {}).whenComplete(() {
      if (_exactEpoch == epoch) {
        _exactPending -= count;
        if (enabled && _id == session) notifyListeners();
      }
      if (identical(_exactQueue, tracked)) _exactQueue = null;
    });
    _exactQueue = tracked;
  }

  bool _queueExactItem(Command command, int count) {
    final target = _targets
        .toList()
        .reversed
        .where(
          (target) =>
              _current(target) && target.widget.actions.containsKey(command),
        )
        .firstOrNull;
    final limit = dataEntryEnabled ? 12 : 6;
    if (target == null ||
        _exactPending + count > limit ||
        (_exactPending == 0 && target.widget.actions[command] == null)) {
      return false;
    }
    _enqueueItemWork(target, count, (valid) async {
      for (var i = 0; i < count; i++) {
        if (!valid()) return;
        if (!await target.runContinuous(command)) {
          if (valid()) {
            _dataFeedback = false;
            result = 'Недоступно на экране';
            notifyListeners();
          }
          return;
        }
        if (!valid()) return;
        _dataFeedback = false;
        result = 'Принято';
        notifyListeners();
        // Re-evaluate the exact item's current button after its save/render.
        await WidgetsBinding.instance.endOfFrame;
      }
    });
    return true;
  }

  Future<void> _event(MethodCall call) async {
    final args = call.arguments as List;
    if (!enabled || args[0] != _id) return;
    if (call.method == 'final') nativeFinals++;
    // Native attaches the exact recognition-context revision. Old native
    // events queued before a route/touch/opt-in boundary cannot affect a new
    // draft. Data entry fails closed without this revision.
    if (const {
          'final',
          'partial_nav',
          'settled_nav',
          'commit_nav',
        }.contains(call.method) &&
        ((args.length >= 4 && args[3] != _contextRevision) ||
            (dataEntryEnabled && args.length < 4))) {
      if (call.method == 'final') {
        staleFinals++;
        update('RU · устаревшая фраза отклонена');
      }
      return;
    }
    switch (call.method) {
      case 'loading':
        update('Доступ есть · загрузка RU');
      case 'loaded':
        update('RU готова · запуск микрофона');
      case 'meter':
        final level = int.tryParse(args[2] as String) ?? 0;
        if (level > maxPeak) maxPeak = level;
        signal = 'PCM ${(args[1] as int) ~/ 10} с · $level/32768';
        notifyListeners();
      case 'partial':
        partialEvents++;
        update('RU · есть речь');
      case 'partial_nav':
        _processContinuous(
          args[2] as String,
          committed: false,
          seq: args[1] as int,
        );
      case 'settled_nav':
        _processContinuous(
          args[2] as String,
          committed: false,
          seq: args[1] as int,
          settled: true,
        );
      case 'commit_nav':
        _processContinuous(
          args[2] as String,
          committed: true,
          seq: args[1] as int,
        );
      case 'eou':
        eouEvents++;
        update('RU · пауза');
      case 'stale':
        staleFinals++;
        update('Фраза до возврата · повторите');
      case 'ready':
        stage = 'RU · запись включена';
        if (_unified &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          await stop();
          return;
        }
        ready = true;
        dataEntryEnabled = _unified;
        _publishBias(_bias, boundary: true);
        _scheduleBias();
        notifyListeners();
      case 'off':
        _end();
      case 'notifications':
        _end('Разрешите уведомления для управления микрофоном в фоне');
      case 'denied':
        _end('Разрешите доступ к микрофону в настройках приложения');
      case 'model':
        _end('Русская модель TinyASR недоступна на этом устройстве');
      case 'microphone':
        _end('Не удалось включить микрофон');
      case 'timing':
        final seq = args[1] as int;
        final millis = int.tryParse(args[2] as String);
        if (ready &&
            seq > _sequence &&
            millis != null &&
            millis >= 0 &&
            millis <= 60000) {
          _timingSeq = seq;
          _pendingLatency = millis;
        }
      case 'timing_detail':
        final seq = args[1] as int;
        final parts = (args[2] as String).split(',');
        if (ready && seq > _sequence && parts.length == 2) {
          final endpoint = int.tryParse(parts[0]);
          final backlog = int.tryParse(parts[1]);
          if (endpoint != null &&
              backlog != null &&
              endpoint >= 0 &&
              endpoint <= 60000 &&
              backlog >= 0 &&
              backlog <= 60000) {
            _detailSeq = seq;
            _pendingEndpoint = endpoint;
            _pendingBacklog = backlog;
          }
        }
      case 'final':
        final seq = args[1] as int;
        if (!ready) return;
        if (seq <= _sequence) {
          replayedFinals++;
          notifyListeners();
          return;
        }
        _sequence = seq;
        if (WidgetsBinding.instance.lifecycleState !=
            AppLifecycleState.resumed) {
          return;
        }
        lastLatencyMs = _timingSeq == seq ? _pendingLatency : null;
        _timingSeq = _pendingLatency = null;
        lastEndpointMs = _detailSeq == seq ? _pendingEndpoint : null;
        lastBacklogMs = _detailSeq == seq ? _pendingBacklog : null;
        _detailSeq = _pendingEndpoint = _pendingBacklog = null;
        phrase = args[2] as String;
        finals++;
        copied = false;
        if (_continuousBlockedSeq == seq ||
            (continuousNavigation && !_continuousRoutingReady))
          return;
        final command = parseCommand(phrase);
        var finalWords = _key(phrase);
        if (continuousNavigation || _continuousCommitSeq == seq) {
          finalWords = finalWords.replaceFirst(
            RegExp(r'^(?:открыть|открой|откройте) (?=склады?(?: |$))'),
            '',
          );
        }
        if (_continuousCommitSeq == seq &&
            ((command != null && _continuousCommitCommands.contains(command)) ||
                (_continuousCommitWarehouse &&
                    (finalWords == 'склад' || finalWords == 'склады')))) {
          update('RU · финал непрерывной команды');
          return;
        }
        _dataFeedback = false;
        result = command == null ? 'Не команда' : 'Повтор';
        update('RU · финал');
        if (command == null) {
          if (dataEntryEnabled && _startWorkflow(phrase)) return;
          final words = finalWords;
          if (!continuousNavigation && _continuousCommitSeq != seq) {
            final tokens = words.split(' ');
            if (tokens.length >= 2 && tokens.length <= 6) {
              final first = parseCommand(tokens.first);
              if ((first == Command.next || first == Command.previous) &&
                  tokens.every((token) => parseCommand(token) == first)) {
                if (!_queueExactItem(first!, tokens.length)) {
                  result = 'Недоступно на экране';
                  notifyListeners();
                }
                return;
              }
            }
          }
          for (final target in _targets.toList().reversed) {
            if (target.mounted &&
                ModalRoute.of(target.context)?.isCurrent == true &&
                TickerMode.valuesOf(target.context).enabled &&
                target.widget.onWords?.call(words) == true) {
              result = 'Выбор склада';
              notifyListeners();
              return;
            }
          }
          if (dataEntryEnabled && _workflow == null) {
            final target = _targets
                .toList()
                .reversed
                .where(
                  (target) => _current(target) && target.widget.onData != null,
                )
                .firstOrNull;
            if (target != null) {
              _queueData(target, phrase);
              return;
            }
          }
          // Do not steal a compound workflow, incomplete warehouse selection,
          // or item input. A casual menu command only runs on a menu, after
          // the final utterance independently confirms one available section.
          if (_unified &&
              _workflow == null &&
              !_dataBusy &&
              _exactPending == 0) {
            final current = _targets.toList().reversed.where(_current).toList();
            if (!current.any(
              (target) =>
                  target.widget.onWords != null ||
                  target.widget.warehouseRows != null ||
                  target.widget.startCommand != null ||
                  target.widget.onData != null,
            )) {
              final allowed = <Command>{
                for (final target in current)
                  for (final action in target.widget.actions.entries)
                    if (action.value != null) action.key,
              };
              final section = parseUnifiedMenuCommand(phrase, allowed);
              if (section != null) {
                for (final target in current) {
                  if (target.run(section)) {
                    result = 'Принято';
                    notifyListeners();
                    return;
                  }
                }
              }
            }
          }
          return;
        }
        if ((command == Command.next || command == Command.previous) &&
            !continuousNavigation) {
          result = 'Недоступно на экране';
          if (!_queueExactItem(command, 1)) {
            notifyListeners();
          } else if (_exactPending > 1) {
            result = 'В очереди: $_exactPending';
            notifyListeners();
          }
          return;
        }
        if (dataEntryEnabled &&
            (_dataBusy || _exactPending != 0) &&
            command != Command.back) {
          result = 'Дождитесь сохранения';
          notifyListeners();
          return;
        }
        // Native sequence numbers already reject replay; a newly recognized
        // next is a distinct command even when callbacks arrive close together.
        // Leave the previous navigation guard for actions changing the route.
        if (command != Command.next &&
            command != Command.previous &&
            command == _last &&
            _elapsed.elapsedMilliseconds < 1200) {
          return;
        }
        result = 'Недоступно на экране';
        _last = command;
        _elapsed
          ..reset()
          ..start();
        if (command == Command.back) {
          resetContext();
          final nav = navigation;
          if (nav != null && nav.mounted && nav.canPop()) {
            result = 'Назад';
            await nav.maybePop();
          }
          return;
        }
        for (final target in _targets.toList().reversed) {
          if (target.mounted &&
              ModalRoute.of(target.context)?.isCurrent == true &&
              TickerMode.valuesOf(target.context).enabled &&
              target.run(command)) {
            result = 'Принято';
            notifyListeners();
            return;
          }
        }
    }
  }
}

class VoiceTarget extends StatefulWidget {
  const VoiceTarget({
    super.key,
    required this.actions,
    required this.child,
    this.onWords,
    this.warehouseRows,
    this.onData,
    this.dataReady = false,
    this.dataCommand,
    this.startCommand,
    this.onStart,
  });
  final Future<String?> Function(String, bool Function())? onData;
  final bool dataReady;
  final Command? dataCommand, startCommand;
  final Future<void> Function(VoiceRequest)? onStart;
  final bool Function(String)? onWords;
  final List<Map<String, Object?>>? warehouseRows;
  final Map<Command, FutureOr<void> Function()?> actions;
  final Widget child;
  @override
  State<VoiceTarget> createState() => _VoiceTargetState();
}

class _VoiceTargetState extends State<VoiceTarget> {
  bool busy = false;
  @override
  void initState() {
    super.initState();
    voice._targets.add(this);
    voice._scheduleBias();
    voice._scheduleWorkflow();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    voice._scheduleBias();
    voice._scheduleWorkflow();
  }

  @override
  void didUpdateWidget(VoiceTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    voice._scheduleWorkflow();
    if (widget.warehouseRows != null || oldWidget.warehouseRows != null) {
      voice._scheduleBias();
    }
  }

  @override
  void dispose() {
    voice._targets.remove(this);
    if (widget.warehouseRows != null) voice._scheduleBias();
    super.dispose();
  }

  bool run(Command command) {
    final action = widget.actions[command];
    if (busy || action == null) return false;
    busy = true;
    Future<void>.sync(action).whenComplete(() => busy = false);
    return true;
  }

  Future<bool> runContinuous(Command command) async {
    final action = widget.actions[command];
    if (busy || action == null) return false;
    busy = true;
    try {
      await Future<void>.sync(action);
      return true;
    } finally {
      busy = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class VoiceButton extends StatelessWidget {
  const VoiceButton({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: voice,
    builder: (context, _) => voice.enabled
        ? const SizedBox(width: 48, height: 48)
        : IconButton(
            tooltip: 'Включить голосовое управление',
            onPressed: () async {
              final start = await showDialog<bool>(
                context: context,
                builder: (dialog) => AlertDialog(
                  title: const Text('Включить микрофон?'),
                  content: const SingleChildScrollView(
                    child: Text(
                      'Распознавание работает на телефоне. Говорите команды и данные подряд. Аудио не сохраняется. Микрофон отключается при выходе из приложения.',
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('Отмена'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      child: const Text('Включить'),
                    ),
                  ],
                ),
              );
              if (start == true && context.mounted) await voice.start();
            },
            icon: const Icon(Icons.mic_none),
          ),
  );
}

class VoiceBanner extends StatefulWidget {
  const VoiceBanner({super.key, required this.child});
  final Widget child;
  @override
  State<VoiceBanner> createState() => _VoiceBannerState();
}

class _VoiceBannerState extends State<VoiceBanner> {
  bool expanded = false;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: voice,
    child: widget.child,
    builder: (context, child) => Column(
      children: [
        if (voice.enabled || voice.error != null)
          Material(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: SafeArea(
              bottom: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          voice.error ??
                              [
                                if (expanded || voice.phrase.isEmpty)
                                  voice.stage,
                                if (expanded && voice.signal.isNotEmpty)
                                  voice.signal,
                                if (expanded && voice.latencyLabel.isNotEmpty)
                                  voice.latencyLabel,
                                if (voice.phrase.isNotEmpty)
                                  '«${voice.phrase}» · ${voice.result}',
                              ].join('\n'),
                          style: Theme.of(context).textTheme.bodySmall,
                          maxLines: expanded ? 5 : 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (voice.enabled)
                        IconButton(
                          onPressed: () => setState(() => expanded = !expanded),
                          icon: Icon(
                            expanded ? Icons.expand_less : Icons.expand_more,
                            semanticLabel: expanded
                                ? 'Свернуть диагностику'
                                : 'Показать диагностику',
                          ),
                        ),
                      if (voice.enabled && expanded)
                        IconButton(
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: voice.report),
                            );
                            if (voice.enabled) {
                              voice.copied = true;
                              voice.update(voice.stage);
                            }
                          },
                          icon: Icon(
                            voice.copied ? Icons.check : Icons.copy,
                            semanticLabel:
                                'Копировать диагностику без текста речи',
                          ),
                        ),
                      IconButton(
                        onPressed: voice.enabled ? voice.stop : voice._end,
                        icon: Icon(
                          voice.enabled ? Icons.mic_off : Icons.close,
                          semanticLabel: voice.enabled
                              ? 'Остановить'
                              : 'Закрыть',
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        Expanded(key: const ValueKey('navigation'), child: child!),
      ],
    ),
  );
}

// Keep the terminal action out of the voice dispatcher, even when the
// existing button changes from navigation to completion in the same frame.
class VoiceNextButton extends StatelessWidget {
  const VoiceNextButton({
    super.key,
    required this.disabled,
    required this.last,
    required this.next,
    this.finish,
    required this.child,
  });
  final bool disabled, last;
  final Future<void> Function() next;
  final VoidCallback? finish;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final advance = disabled || last ? null : next;
    return VoiceTarget(
      actions: {Command.next: advance},
      child: FilledButton(
        onPressed: disabled
            ? null
            : last
            ? finish
            : advance,
        child: child,
      ),
    );
  }
}
