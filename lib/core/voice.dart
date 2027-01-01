import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

part 'warehouse_voice.dart';

enum Command { back, purchase, order, transfer, inventory, next }

const _sections = {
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
  'вернуться назад': Command.back,
  'далее': Command.next,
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

class VoiceController extends ChangeNotifier {
  static const channel = MethodChannel('lerua_zakup/voice');
  int _id = 0, _sequence = 0;
  final _elapsed = Stopwatch();
  Command? _last;
  bool enabled = false, ready = false;
  String? error;
  String stage = 'Запрос разрешений', phrase = '', result = '', signal = '';
  int maxPeak = 0, finals = 0;
  bool copied = false;
  String get report =>
      'Леруа 79 · $stage · $signal · пик $maxPeak · финалов $finals · $result';
  void update(String value) {
    stage = value;
    notifyListeners();
  }

  void clearTrace() {
    stage = 'Запрос разрешений';
    phrase = result = signal = '';
    maxPeak = finals = 0;
    copied = false;
  }

  NavigatorState? navigation;
  int generation = 0;
  String? _lastWords;
  final _wordsTimer = Stopwatch();
  VoidCallback? cancel;
  void cancelPrompt() {
    cancel?.call();
  }

  void resetContext() {
    generation++;
    _lastWords = null;
    cancelPrompt();
  }

  final _targets = <_VoiceTargetState>{};

  Future<void> start() async {
    if (enabled) return;
    final id = ++_id;
    clearTrace();
    _sequence = 0;
    _last = null;
    error = null;
    enabled = true;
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
    resetContext();
    _id++;
    enabled = ready = false;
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

  Future<void> _event(MethodCall call) async {
    final args = call.arguments as List;
    if (!enabled || args[0] != _id) return;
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
        update('RU · есть речь');
      case 'eou':
        update('RU · пауза');
      case 'stale':
        update('Фраза до возврата · повторите');
      case 'ready':
        stage = 'RU · запись включена';
        ready = true;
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
      case 'final':
        final seq = args[1] as int;
        if (!ready || seq <= _sequence) return;
        _sequence = seq;
        if (WidgetsBinding.instance.lifecycleState !=
            AppLifecycleState.resumed) {
          return;
        }
        phrase = args[2] as String;
        finals++;
        copied = false;
        final command = parseCommand(phrase);
        result = command == null ? 'Не команда' : 'Повтор';
        update('RU · финал');
        if (command == null) {
          final words = _key(phrase);
          if (words == _lastWords && _wordsTimer.elapsedMilliseconds < 1200) {
            result = "Повтор";
            return;
          }
          for (final target in _targets.toList().reversed) {
            if (target.mounted &&
                ModalRoute.of(target.context)?.isCurrent == true &&
                TickerMode.valuesOf(target.context).enabled &&
                target.widget.onWords?.call(words) == true) {
              _lastWords = words;
              _wordsTimer
                ..reset()
                ..start();
              result = 'Выбор склада';
              notifyListeners();
              return;
            }
          }
          return;
        }
        if (command == _last && _elapsed.elapsedMilliseconds < 1200) {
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
  });
  final bool Function(String)? onWords;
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
  }

  @override
  void dispose() {
    voice._targets.remove(this);
    super.dispose();
  }

  bool run(Command command) {
    final action = widget.actions[command];
    if (busy || action == null) return false;
    busy = true;
    Future<void>.sync(action).whenComplete(() => busy = false);
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class VoiceButton extends StatelessWidget {
  const VoiceButton({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: voice,
    builder: (context, _) => IconButton(
      tooltip: voice.enabled
          ? 'Выключить микрофон'
          : 'Включить голосовые команды',
      onPressed: voice.enabled
          ? voice.stop
          : () async {
              final start = await showDialog<bool>(
                context: context,
                builder: (dialog) => AlertDialog(
                  title: const Text('Включить микрофон?'),
                  content: const SingleChildScrollView(
                    child: Text(
                      'Распознавание работает на телефоне, даже когда приложение свёрнуто. Звук не сохраняется. Для команды откройте приложение и повторите фразу. Выключить микрофон можно здесь или в уведомлении.',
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
      icon: Icon(voice.enabled ? Icons.mic : Icons.mic_none),
    ),
  );
}

class VoiceBanner extends StatelessWidget {
  const VoiceBanner({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: voice,
    child: child,
    builder: (context, child) => Column(
      children: [
        if (voice.enabled || voice.error != null)
          Material(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: SafeArea(
              bottom: false,
              child: Row(
                children: [
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      voice.error ??
                          [
                            voice.stage,
                            if (voice.signal.isNotEmpty) voice.signal,
                            if (voice.phrase.isNotEmpty)
                              '«${voice.phrase}» · ${voice.result}',
                          ].join('\n'),
                      style: Theme.of(context).textTheme.bodySmall,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (voice.enabled)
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
                        semanticLabel: 'Копировать диагностику без текста речи',
                      ),
                    ),
                  IconButton(
                    onPressed: voice.enabled ? voice.stop : voice._end,
                    icon: Icon(
                      voice.enabled ? Icons.mic_off : Icons.close,
                      semanticLabel: voice.enabled ? 'Остановить' : 'Закрыть',
                    ),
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
