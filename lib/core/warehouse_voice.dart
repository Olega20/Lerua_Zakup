part of 'voice.dart';

String _key(String text) => text
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAll(RegExp(r'[\p{P}\s]+', unicode: true), ' ')
    .trim();

String _alias(String text) => _key(text)
    .replaceAll(
      RegExp(r'^(линейная|линейное|линейный) (?=(?:2|два))'),
      'линейная ',
    )
    .replaceAll(
      RegExp(r'^(линейная )?(?:2|два)\s*(?:эф|ф|f)$'),
      text.toLowerCase().startsWith('лин') ? 'линейная 2ф' : '2ф',
    )
    .replaceAll(
      RegExp(r'^(линейная )?(?:2|два)\s*(?:ка|к|k)\s*(?:2|два)$'),
      text.toLowerCase().startsWith('лин') ? 'линейная 2к2' : '2к2',
    );

// Match complete names only. Reject ambiguous IDs and alternative splits.
Set<int>? resolveWarehouses(
  String input,
  List<Map<String, Object?>> rows, {
  bool multiple = false,
}) {
  final names = <String, Set<int>>{};
  for (final row in rows) {
    final id = row['id'];
    final name = row['name'];
    if (id is! int || name is! String || name.trim().isEmpty) continue;
    final key = _alias(name);
    void add(String alias) => names.putIfAbsent(alias, () => {}).add(id);
    add(key);
    for (final code in ['2ф', '2к2']) {
      if (key == code || key == 'линейная $code') {
        add(code);
        add('линейная $code');
      }
    }
    if (key == 'буфер') add('в буфер');
  }
  final words = _key(input).split(' ');
  if (words.length > 24) return null;
  final solutions = <Set<int>>[];
  var budget = 512;
  void visit(int start, Set<int> ids) {
    if (--budget < 0 || solutions.length > 1) return;
    if (start == words.length) {
      solutions.add(ids);
      return;
    }
    if (start > 0 && words[start] == 'и') start++;
    for (var end = start + 1; end <= words.length; end++) {
      if (!multiple && end != words.length) continue;
      final matches = names[_alias(words.sublist(start, end).join(' '))];
      if (matches == null) continue;
      for (final id in matches) {
        if (!ids.contains(id)) visit(end, {...ids, id});
      }
    }
  }

  visit(0, {});
  return budget >= 0 && solutions.length == 1 ? solutions.single : null;
}

class VoiceRequest {
  VoiceRequest(this.text) : generation = voice.generation;
  final int generation;
  final String text;
  bool get valid =>
      voice.ready &&
      generation == voice.generation &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
}

class VoiceRoutes extends NavigatorObserver {
  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    voice.navigation = navigator;
    voice.cancelPrompt();
  }
}

class WarehouseTitle extends StatefulWidget {
  const WarehouseTitle({
    super.key,
    required this.title,
    required this.rows,
    required this.select,
    this.initial,
    this.multiple = false,
    this.confirm,
  });
  final String title;
  final List<Map<String, Object?>> rows;
  final VoiceRequest? initial;
  final bool multiple;
  final FutureOr<bool> Function(Set<int>) select;
  final void Function(Set<int>)? confirm;
  @override
  State<WarehouseTitle> createState() => _WarehouseTitleState();
}

class _WarehouseTitleState extends State<WarehouseTitle> {
  String message = '';
  bool listening = false, pending = false;
  Set<int>? answer;
  int revision = 0;
  Timer? timeout;
  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    if (initial != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            initial.valid &&
            ModalRoute.of(context)?.isCurrent == true) {
          receive(initial.text);
        }
      });
    }
  }

  void clear() {
    revision++;
    timeout?.cancel();
    if (voice.cancel == clear) voice.cancel = null;
    listening = pending = false;
    answer = null;
    if (message.isNotEmpty && mounted) {
      message = '';
      scheduleMicrotask(() {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    clear();
    super.dispose();
  }

  void display(String text) {
    voice.cancel = clear;
    timeout?.cancel();
    timeout = Timer(const Duration(seconds: 20), clear);
    setState(() => message = text);
  }

  bool receive(String text) {
    if (pending) return true;
    final current = answer;
    if (current != null && (text == 'да' || text == 'нет')) {
      clear();
      if (text == 'да') widget.confirm!(current);
      return true;
    }
    final prefix = RegExp(r'^склады?(?: |$)').firstMatch(text);
    if (prefix == null && !listening) return false;
    final names = text.substring(prefix?.end ?? 0);
    clear();
    if (names.isEmpty) {
      listening = true;
      display('Назовите склад');
      return true;
    }
    final ids = resolveWarehouses(
      names,
      widget.rows,
      multiple: widget.multiple,
    );
    if (ids == null) {
      display('Уточните склад или выберите вручную');
      return true;
    }
    pending = true;
    display('Выбор склада…');
    unawaited(prepare(ids, revision));
    return true;
  }

  Future<void> prepare(Set<int> ids, int token) async {
    bool valid() =>
        mounted &&
        token == revision &&
        voice.ready &&
        ModalRoute.of(context)?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final ok = await widget.select(ids);
    if (!valid()) return;
    if (!ok || widget.confirm == null) {
      clear();
      return;
    }
    display('Все места хранения?');
    var played = false;
    try {
      played =
          await VoiceController.channel
              .invokeMethod<bool>('question')
              .timeout(const Duration(seconds: 6)) ??
          false;
    } catch (_) {
      /* Manual selection stays available. */
    }
    if (!valid()) return;
    pending = false;
    if (!played) {
      display('Все места хранения? Выберите вручную');
      return;
    }
    answer = ids;
    display('Все места хранения? Да / нет');
  }

  @override
  Widget build(BuildContext context) => VoiceTarget(
    actions: const {},
    onWords: receive,
    child: Text(message.isEmpty ? widget.title : message),
  );
}

class WarehouseStart extends StatelessWidget {
  const WarehouseStart({super.key, required this.open, required this.child});
  final Future<void> Function([VoiceRequest?])? open;
  final Widget child;
  @override
  Widget build(BuildContext context) => VoiceTarget(
    actions: const {},
    onWords: (words) {
      if (open == null || !RegExp(r'^склады?( |$)').hasMatch(words)) {
        return false;
      }
      unawaited(open!(VoiceRequest(words)));
      return true;
    },
    child: child,
  );
}
