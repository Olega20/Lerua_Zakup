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

// Expand compact identifiers from the current catalog, not a fixed list of
// warehouses. Use the same aliases for context and exact-ID resolution.
const _digitNames = [
  'ноль',
  'один',
  'два',
  'три',
  'четыре',
  'пять',
  'шесть',
  'семь',
  'восемь',
  'девять',
];
const _letterNames = {
  'а': 'а',
  'б': 'бэ',
  'в': 'вэ',
  'г': 'гэ',
  'д': 'дэ',
  'е': 'е',
  'ж': 'жэ',
  'з': 'зэ',
  'и': 'и',
  'й': 'и краткое',
  'к': 'ка',
  'л': 'эль',
  'м': 'эм',
  'н': 'эн',
  'о': 'о',
  'п': 'пэ',
  'р': 'эр',
  'с': 'эс',
  'т': 'тэ',
  'у': 'у',
  'ф': 'эф',
  'х': 'ха',
  'ц': 'цэ',
  'ч': 'че',
  'ш': 'ша',
  'щ': 'ща',
  'ы': 'ы',
  'э': 'э',
  'ю': 'ю',
  'я': 'я',
  'a': 'эй',
  'b': 'би',
  'c': 'си',
  'd': 'ди',
  'e': 'и',
  'f': 'эф',
  'g': 'джи',
  'h': 'эйч',
  'i': 'ай',
  'j': 'джей',
  'k': 'кей',
  'l': 'эль',
  'm': 'эм',
  'n': 'эн',
  'o': 'оу',
  'p': 'пи',
  'q': 'кью',
  'r': 'ар',
  's': 'эс',
  't': 'ти',
  'u': 'ю',
  'v': 'ви',
  'w': 'дабл ю',
  'x': 'икс',
  'y': 'уай',
  'z': 'зет',
};
// Cyrillic codes sometimes arrive from the Russian model in transliterated
// Latin characters (e.g. the spoken letter дэ). Normalize only compact
// digit-containing tokens, never ordinary words or partial names.
const _latinCodeLetters = {
  'a': 'а',
  'b': 'б',
  'd': 'д',
  'e': 'е',
  'f': 'ф',
  'g': 'г',
  'i': 'и',
  'k': 'к',
  'l': 'л',
  'm': 'м',
  'n': 'н',
  'o': 'о',
  'p': 'п',
  'r': 'р',
  's': 'с',
  't': 'т',
  'u': 'у',
  'v': 'в',
  'z': 'з',
};

// Join only digit-letter code tokens (2 F, 8 D, 2 K 2); never ordinary names.
String _joinCodeTokens(String name) => name.replaceAllMapped(
  RegExp(r'(^| )([0-9]+) *([a-zа-я])(?: *([0-9]+))?(?= |$)'),
  (m) => '${m[1]}${m[2]}${m[3]}${m[4] ?? ''}',
);

String _canonicalCode(String name) =>
    _joinCodeTokens(name)
        .split(' ')
        .map((word) {
          if (word.length > 12 ||
              !RegExp(r'[0-9]').hasMatch(word) ||
              !RegExp(r'^[0-9a-zа-я]+$').hasMatch(word)) {
            return word;
          }
          return word
              .split('')
              .map((letter) => _latinCodeLetters[letter] ?? letter)
              .join();
        })
        .join(' ');

String _spokenCode(String name) => name
    .split(' ')
    .map((word) {
      if (word.length > 12 ||
          !RegExp(r'[0-9]').hasMatch(word) ||
          !RegExp(r'^[0-9a-zа-я]+$').hasMatch(word))
        return word;
      return word
          .split('')
          .map((character) {
            final digit = int.tryParse(character);
            return digit == null
                ? (_letterNames[character] ?? character)
                : _digitNames[digit];
          })
          .join(' ');
    })
    .join(' ');

String _warehouseBias(List<Map<String, Object?>> rows) {
  final names = <String>{};
  for (final row in rows) {
    final name = row['name'];
    if (row['id'] is! int || name is! String) continue;
    final key = _key(name);
    if (key.isNotEmpty && key.length <= 96) names.add(key);
    if (names.length == 48) break;
  }
  final variants = <String>{
    ...names,
    ...names.map(_spokenCode),
    ...names.map(_canonicalCode),
    ...names.map(_canonicalCode).map(_spokenCode),
  };
  // Never truncate an individual phrase. UTF-16 limit also bounds native UTF-8.
  var text = '';
  for (final name in variants) {
    if (text.length + name.length + 1 > 1024) break;
    text += '${text.isEmpty ? '' : '\n'}$name';
  }
  return text;
}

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
    void add(String alias) =>
        names.putIfAbsent(_canonicalCode(alias), () => {}).add(id);
    add(key);
    add(_alias(_spokenCode(_key(name))));
    add(_alias(_spokenCode(_canonicalCode(_key(name)))));
    // A compact identifier can stand alone when it uniquely identifies a
    // catalog row. If two rows share it, the existing set-based matcher rejects.
    final codes = _canonicalCode(key)
        .split(' ')
        .where((part) => RegExp(r'^[0-9]+[a-zа-я][0-9]*$').hasMatch(part))
        .toSet();
    if (codes.length == 1) {
      add(codes.single);
      add(_alias(_spokenCode(codes.single)));
    }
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
      final matches =
          names[_canonicalCode(_alias(words.sublist(start, end).join(' ')))];
      if (matches == null) continue;
      for (final id in matches) {
        if (!ids.contains(id)) visit(end, {...ids, id});
      }
    }
  }

  visit(0, {});
  return budget >= 0 && solutions.length == 1 ? solutions.single : null;
}

// Exact whole-phrase aliases; never fuzzy-match a new-operation button.
const _newOperationLabels = {
  Command.purchase: {'новая закупка', 'новую закупку'},
  Command.order: {'новый заказ'},
  Command.transfer: {'новое перемещение'},
  Command.inventory: {
    'новая',
    'новая инвента',
    'новая инвентаризация',
    'новую инвентаризацию',
  },
};
final _warehousePrefix = RegExp(
  r'^(?:(?:открой|откройте|открыть|выбери|выберите|выбрать) )?склады?(?: |$)',
);
final _allLocationsSuffix = RegExp(
  r'(?:^| )(?:выбрать |выбери |выберите )?все места хранения$',
);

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
    voice._routeEpoch++;
    voice._resetExact();
    voice.cancelPrompt();
    voice._continuousScreenChanged();
    voice._publishBias('');
    voice._scheduleBias();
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
    this.choose,
  });
  final String title;
  final List<Map<String, Object?>> rows;
  final VoiceRequest? initial;
  final bool multiple;
  final FutureOr<bool> Function(Set<int>) select;
  final void Function(Set<int>)? confirm;
  // Only a picker with an unambiguous current manual choice supplies this.
  final bool Function()? choose;
  @override
  State<WarehouseTitle> createState() => _WarehouseTitleState();
}

class _WarehouseTitleState extends State<WarehouseTitle> {
  String message = '';
  bool listening = false, pending = false, allowYesNo = false;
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
    listening = pending = allowYesNo = false;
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
    final explicitAll = _allLocationsSuffix.firstMatch(text);
    final onlyAll = explicitAll?.start == 0;
    if (current != null &&
        (onlyAll || (allowYesNo && (text == 'да' || text == 'нет')))) {
      clear();
      if (onlyAll || text == 'да') widget.confirm!(current);
      return true;
    }
    if (text == 'выбрать' && widget.choose?.call() == true) {
      clear();
      return true;
    }
    final prefix = _warehousePrefix.firstMatch(text);
    if (prefix == null && !listening) return false;
    if (explicitAll != null && (widget.confirm == null || onlyAll))
      return false;
    final start = prefix?.end ?? 0;
    final end = explicitAll?.start ?? text.length;
    clear();
    if (end < start) {
      display('Уточните склад или выберите вручную');
      return true;
    }
    final names = text.substring(start, end).trim();
    if (names.isEmpty) {
      if (explicitAll != null) return true;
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
    unawaited(prepare(ids, revision, explicitAll: explicitAll != null));
    return true;
  }

  Future<void> prepare(
    Set<int> ids,
    int token, {
    required bool explicitAll,
  }) async {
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
    if (explicitAll) {
      clear();
      widget.confirm!(ids);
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
    answer = ids;
    allowYesNo = played;
    display(
      played ? 'Все места хранения? Да / нет' : 'Все места хранения? Скажите «все места хранения» или выберите вручную',
    );
  }

  @override
  Widget build(BuildContext context) => VoiceTarget(
    actions: const {},
    onWords: receive,
    warehouseRows: widget.rows,
    child: Text(message.isEmpty ? widget.title : message),
  );
}

class WarehouseStart extends StatelessWidget {
  const WarehouseStart({
    super.key,
    required this.open,
    required this.child,
    this.newAction,
  });
  final Future<void> Function([VoiceRequest?])? open;
  final Command? newAction;
  final Widget child;
  @override
  Widget build(BuildContext context) => VoiceTarget(
    actions: const {},
    onWords: (words) {
      if (open == null) return false;
      if (_newOperationLabels[newAction]?.contains(words) == true) {
        unawaited(open!(VoiceRequest('')));
        return true;
      }
      if (!_warehousePrefix.hasMatch(words)) return false;
      unawaited(open!(VoiceRequest(words)));
      return true;
    },
    child: child,
  );
}
