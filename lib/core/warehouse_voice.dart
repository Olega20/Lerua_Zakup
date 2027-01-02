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

final _newOperationStart = RegExp(
  r'^(новая закупка|новую закупку|новый заказ|новое перемещение|новая инвентаризация|новая инвента|новую инвентаризацию)(?=$|[\s,;:.])',
  caseSensitive: false,
);

class _DraftWorkflow {
  _DraftWorkflow(
    this.command,
    this.tail,
    this.session,
    this.generation,
    this.expectedEpoch,
  );
  final Command command;
  final String tail;
  final int session, generation;
  int expectedEpoch, stage = 0;
  String? data;
  bool get valid =>
      voice.enabled &&
      voice.ready &&
      voice.dataEntryEnabled &&
      voice._id == session &&
      voice.generation == generation &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
}

class VoiceRequest {
  VoiceRequest(this.text) : generation = voice.generation, _workflow = null;
  VoiceRequest._compound(this.text, this._workflow)
    : generation = voice.generation;
  final _DraftWorkflow? _workflow;
  final int generation;
  final String text;
  bool autoSelectedScope = false;
  bool get autoScopeStillValid {
    final flow = _workflow;
    return autoSelectedScope &&
        flow != null &&
        flow.valid &&
        identical(voice._workflow, flow) &&
        flow.stage == 2 &&
        voice._routeEpoch + 1 == flow.expectedEpoch;
  }

  bool get isCompound => _workflow != null;
  bool get valid =>
      voice.ready &&
      generation == voice.generation &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  /// The single exact warehouse and a completely parsed data tail are required
  /// to bypass the picker. Otherwise its usual manual/voice setup remains.
  Map<int, Set<int>>? compoundScope(
    List<Map<String, Object?>> warehouses,
    Map<int, List<Map<String, Object?>>> locations,
    List<String> units,
  ) {
    final flow = _workflow;
    if (flow == null ||
        !identical(voice._workflow, flow) ||
        !flow.valid ||
        flow.stage != 1 ||
        voice._routeEpoch != flow.expectedEpoch ||
        (flow.command != Command.purchase && flow.command != Command.order))
      return null;
    final prefix = RegExp(
      r'^(?:выбрать |выбери |выберите )?склады?\s+',
      caseSensitive: false,
    ).firstMatch(text);
    if (prefix == null) {
      voice._cancelWorkflow();
      return null;
    }
    final tail = text.substring(prefix.end).trim();
    final candidates = <(int, String)>[];
    for (final boundary in RegExp(r'[\s,;]+').allMatches(tail)) {
      final name = tail.substring(0, boundary.start);
      final ids = resolveWarehouses(name, warehouses);
      if (ids == null || ids.length != 1) continue;
      var data = tail.substring(boundary.end).trim();
      data = data.replaceFirst(
        RegExp(
          r'^(?:выбрать |выбери |выберите )?все места хранения[\s,;]+',
          caseSensitive: false,
        ),
        '',
      );
      if (data.isEmpty || parseVoiceLines(data, unitNames: units) == null)
        continue;
      final id = ids.single;
      if (locations[id]?.isNotEmpty == true) candidates.add((id, data));
    }
    final unique = candidates.toSet();
    if (unique.length != 1) {
      voice._cancelWorkflow();
      return null;
    }
    final (id, data) = unique.single;
    autoSelectedScope = true;
    flow.data = data;
    flow.stage = 2;
    flow.expectedEpoch++;
    voice.result = 'Склад выбран · все места хранения';
    voice.update(voice.stage);
    return {id: locations[id]!.map((row) => row['id'] as int).toSet()};
  }

  void cancelCompound() {
    if (_workflow != null && identical(voice._workflow, _workflow))
      voice._cancelWorkflow();
  }
}

class VoiceRoutes extends NavigatorObserver {
  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    voice.navigation = navigator;
    voice._routeEpoch++;
    voice._resetExact();
    voice.cancelPrompt();
    voice._continuousScreenChanged();
    voice._publishBias('', boundary: true);
    voice._scheduleBias();
    voice._scheduleWorkflow();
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
    this.confirmCurrent,
    this.playQuestion = false,
  });
  final String title;
  final List<Map<String, Object?>> rows;
  final VoiceRequest? initial;
  final bool multiple;
  final FutureOr<bool> Function(Set<int>) select;
  final void Function(Set<int>)? confirm;
  // Only a picker with an unambiguous current manual choice supplies this.
  final bool Function()? choose;
  // Only an explicitly unambiguous current manual warehouse may be expanded.
  final bool Function()? confirmCurrent;
  // Voice selection keeps the microphone receptive by default. Audio is a
  // legacy optional prompt, never required for explicit all-location phrases.
  final bool playQuestion;
  @override
  State<WarehouseTitle> createState() => _WarehouseTitleState();
}

class _WarehouseTitleState extends State<WarehouseTitle> {
  String message = '';
  bool listening = false, pending = false, allowYesNo = false;
  bool explicitAllRequested = false;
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
    listening = pending = allowYesNo = explicitAllRequested = false;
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
    text = _key(text);
    final explicitAll = _allLocationsSuffix.firstMatch(text);
    final onlyAll = explicitAll?.start == 0;
    if (pending) {
      // A separate final can arrive while a selected warehouse's locations
      // load. Remember it only for this exact revision, never another scope.
      if (onlyAll && widget.confirm != null) {
        explicitAllRequested = true;
      } else if (_warehousePrefix.hasMatch(text)) {
        // A superseding warehouse request invalidates the pending selection;
        // never apply a previously queued 'all' to the wrong warehouse.
        clear();
        display('Дождитесь загрузки и повторите склад');
      }
      return true;
    }
    final current = answer;
    if (current != null &&
        (onlyAll || (allowYesNo && (text == 'да' || text == 'нет')))) {
      clear();
      if (onlyAll || text == 'да') widget.confirm!(current);
      return true;
    }
    if (onlyAll && widget.confirm != null) {
      // A manual selection is safe only when the picker explicitly knows the
      // one selected warehouse, and no failed/pending voice selection exists.
      if (message.isEmpty && widget.confirmCurrent?.call() == true) {
        clear();
      } else {
        display('Уточните склад или выберите вручную');
      }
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
    if (explicitAll || explicitAllRequested) {
      clear();
      widget.confirm!(ids);
      return;
    }
    if (!widget.playQuestion) {
      // The visible, scoped prompt is sufficient for legacy yes/no. Do not
      // suspend recognition or wait for a mandatory audio question.
      pending = false;
      answer = ids;
      allowYesNo = true;
      display(
        'Все места хранения? Скажите «все места хранения» или выберите вручную',
      );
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
    if (explicitAllRequested) {
      clear();
      widget.confirm!(ids);
      return;
    }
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
    startCommand: newAction,
    onStart: open == null ? null : (request) => open!(request),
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
