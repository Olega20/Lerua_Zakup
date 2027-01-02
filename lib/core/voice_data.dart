import 'search/prefix_search.dart';

/// A local, final ASR item. Empty [product] means an explicitly spoken
/// quantity for the current row. A missing unit does not imply a conversion.
class VoiceLineInput {
  const VoiceLineInput({
    required this.product,
    required this.quantity,
    this.unit,
    this.warehouse,
    this.location,
    this.supplier,
  });

  final String product;
  final double quantity;
  final String? unit;
  final String? warehouse;
  final String? location;
  final String? supplier;
}

String _normal(String text) => text
    .toLowerCase()
    .replaceAll('ё', 'е')
    .trim()
    .replaceAll(RegExp(r'\s+'), ' ');

const _unitAliases = <String, List<String>>{
  'кг': ['kg', 'кг', 'килограмм', 'килограмма', 'килограммов', 'кило'],
  'г': ['g', 'г', 'гр', 'грамм', 'грамма', 'граммов'],
  'л': ['l', 'л', 'литр', 'литра', 'литров'],
  'мл': ['ml', 'мл', 'миллилитр', 'миллилитра', 'миллилитров'],
  'шт': [
    'pcs',
    'pc',
    'шт',
    'штука',
    'штуки',
    'штук',
    'штуку',
    'штучка',
    'штучки',
    'штучек',
  ],
  'пак': ['пак', 'пака', 'паков', 'пакет', 'пакета', 'пакетов', 'пакеты'],
  'упак': ['упак', 'упаковка', 'упаковки', 'упаковок', 'упаковку'],
  'пачка': ['пачка', 'пачки', 'пачек', 'пачку'],
  'коробка': ['коробка', 'коробки', 'коробок', 'коробку'],
  'короб': ['короб', 'короба', 'коробов'],
  'ящик': ['ящик', 'ящика', 'ящиков', 'ящики'],
  'бутылка': ['бут', 'бутылка', 'бутылки', 'бутылок', 'бутылку'],
  'банка': ['банка', 'банки', 'банок', 'банку'],
  'мешок': ['мешок', 'мешка', 'мешков', 'мешки'],
  'лоток': ['лоток', 'лотка', 'лотков', 'лотки'],
  'блок': ['блок', 'блока', 'блоков', 'блоки'],
  'ведро': ['ведро', 'ведра', 'ведер'],
  'рулон': ['рулон', 'рулона', 'рулонов'],
  'порция': ['порция', 'порции', 'порций', 'порцию'],
  'комплект': ['комплект', 'комплекта', 'комплектов'],
  'пара': ['пара', 'пары', 'пар', 'пару'],
  'м': ['м', 'метр', 'метра', 'метров'],
  'см': ['см', 'сантиметр', 'сантиметра', 'сантиметров'],
};
final _knownUnits = <String, String>{
  for (final entry in _unitAliases.entries)
    for (final alias in entry.value) alias: entry.key,
};

/// Only explicit synonyms/inflections are collapsed. Unknown custom units
/// retain their exact normalized name; e.g. grams never equal kilograms.
String normalizeVoiceUnit(String unit) {
  final normal = _normal(unit).replaceAll(RegExp(r'\.$'), '');
  return _knownUnits[normal] ?? normal;
}

const _ones = <String, int>{
  'ноль': 0,
  'нуль': 0,
  'один': 1,
  'одна': 1,
  'одно': 1,
  'два': 2,
  'две': 2,
  'три': 3,
  'четыре': 4,
  'пять': 5,
  'шесть': 6,
  'семь': 7,
  'восемь': 8,
  'девять': 9,
};
const _teens = <String, int>{
  'десять': 10,
  'одиннадцать': 11,
  'двенадцать': 12,
  'тринадцать': 13,
  'четырнадцать': 14,
  'пятнадцать': 15,
  'шестнадцать': 16,
  'семнадцать': 17,
  'восемнадцать': 18,
  'девятнадцать': 19,
};
const _tens = <String, int>{
  'двадцать': 20,
  'тридцать': 30,
  'сорок': 40,
  'пятьдесят': 50,
  'шестьдесят': 60,
  'семьдесят': 70,
  'восемьдесят': 80,
  'девяносто': 90,
};
const _hundreds = <String, int>{
  'сто': 100,
  'двести': 200,
  'триста': 300,
  'четыреста': 400,
  'пятьсот': 500,
  'шестьсот': 600,
  'семьсот': 700,
  'восемьсот': 800,
  'девятьсот': 900,
};
const _thousands = {'тысяча', 'тысячи', 'тысяч'};
const _decimalMarkers = {'точка', 'запятая', 'и', 'целая', 'целых', 'целое'};
const _fractionScales = <String, int>{
  'десятая': 10,
  'десятых': 10,
  'сотая': 100,
  'сотых': 100,
  'тысячная': 1000,
  'тысячных': 1000,
  'десятитысячная': 10000,
  'десятитысячных': 10000,
};
final _forbidden = RegExp(
  r'(^|\s)(?:отправь|отправить|отправьте|проведи|провести|проведите|удали|удалить|удалите|архивируй|архивировать|заверши|завершить|завершите|оприхoдуй|оприходуй|оприходовать|спиши|списать|подтверди|подтвердить|финализируй|сохрани|сохранить|плюс|минус|умножить|умножь|разделить|раздели|поделить|равно|нан|nan|infinity|бесконечность)(?=\s|$)',
);
final _lex = RegExp(r'\d+(?:[.,]\d+)?%?|[a-zа-я]+|[,;.!?]');
final _digits = RegExp(r'^\d+$');
final _number = RegExp(r'^\d+(?:[.,]\d+)?$');
final _words = RegExp(r'^[a-zа-я]+$');

bool _numberStart(String token) =>
    _number.hasMatch(token) ||
    _ones.containsKey(token) ||
    _teens.containsKey(token) ||
    _tens.containsKey(token) ||
    _hundreds.containsKey(token) ||
    _thousands.contains(token);

int? _under1000(List<String> words) {
  if (words.isEmpty) return null;
  if (words.length == 1 && _digits.hasMatch(words.single)) {
    final n = int.tryParse(words.single);
    return n != null && n <= 999 ? n : null;
  }
  var index = 0;
  var result = 0;
  if (_hundreds.containsKey(words[index])) {
    result += _hundreds[words[index++]]!;
    if (index == words.length) return result;
  }
  final current = words[index];
  if (_teens.containsKey(current)) {
    result += _teens[current]!;
    return index + 1 == words.length ? result : null;
  }
  if (_tens.containsKey(current)) {
    result += _tens[current]!;
    index++;
    if (index == words.length) return result;
  }
  final one = _ones[words[index]];
  if (one == null || (one == 0 && result != 0)) return null;
  return index + 1 == words.length ? result + one : null;
}

int? _integer(List<String> words) {
  if (words.isEmpty) return null;
  if (words.length == 1 && _digits.hasMatch(words.single)) {
    final n = int.tryParse(words.single);
    return n != null && n <= 1000000 ? n : null;
  }
  final thousandPositions = <int>[
    for (var i = 0; i < words.length; i++)
      if (_thousands.contains(words[i])) i,
  ];
  if (thousandPositions.isEmpty) return _under1000(words);
  if (thousandPositions.length != 1) return null;
  final i = thousandPositions.single;
  final high = i == 0 ? 1 : _under1000(words.sublist(0, i));
  final low = i == words.length - 1 ? 0 : _under1000(words.sublist(i + 1));
  if (high == null || high == 0 || low == null) return null;
  return high * 1000 + low;
}

String? _fractionDigits(List<String> words) {
  if (words.isEmpty) return null;
  if (words.length == 1 && _digits.hasMatch(words.single)) return words.single;
  final digitWords = <String>[];
  for (final word in words) {
    final digit = _ones[word];
    if (digit != null) {
      digitWords.add(digit.toString());
    } else if (_digits.hasMatch(word) && word.length == 1) {
      digitWords.add(word);
    } else {
      digitWords.clear();
      break;
    }
  }
  if (digitWords.isNotEmpty) return digitWords.join();
  return _integer(words)?.toString();
}

double? _parseQuantity(List<String> words) {
  if (words.isEmpty) return null;
  if (words.length == 1 && _number.hasMatch(words.single)) {
    final normalized = words.single.replaceAll(',', '.');
    final decimal = normalized.split('.');
    if (decimal.length > 1 && decimal.last.length > 6) return null;
    final n = double.tryParse(normalized);
    return n != null && n.isFinite && n >= 0 && n <= 1000000 ? n : null;
  }
  final asInt = _integer(words);
  if (asInt != null) return asInt.toDouble();
  final markers = <int>[
    for (var i = 0; i < words.length; i++)
      if (_decimalMarkers.contains(words[i])) i,
  ];
  if (markers.length != 1) return null;
  final marker = markers.single;
  final whole = _integer(words.sublist(0, marker));
  if (whole == null || marker == words.length - 1) return null;
  final tail = words.sublist(marker + 1);
  final kind = words[marker];
  if (kind == 'целая' || kind == 'целое' || kind == 'целых') {
    final scale = _fractionScales[tail.last];
    if (scale == null) return null;
    final part = _integer(tail.sublist(0, tail.length - 1));
    if (part == null || part >= scale) return null;
    final result = whole + part / scale;
    return result <= 1000000 ? result : null;
  }
  final digits = _fractionDigits(tail);
  if (digits == null || digits.length > 6) return null;
  final result = double.tryParse('$whole.$digits');
  return result != null && result <= 1000000 ? result : null;
}

const _qualifiers = {'склад', 'место', 'поставщик'};

/// A qualifier is only recognized after a quantity (and an optional unit) in
/// a comma/semicolon-separated item. Repeated or empty qualifiers are invalid.
/// We do not infer a supplier/location by a similar product name.
Map<String, String>? _parseQualifiers(List<String> tokens, int start) {
  final result = <String, String>{};
  var offset = start;
  while (offset < tokens.length) {
    final label = tokens[offset++];
    if (!_qualifiers.contains(label) || result.containsKey(label)) return null;
    if (label == 'место' &&
        offset < tokens.length &&
        tokens[offset] == 'хранения') {
      offset++;
    }
    final valueStart = offset;
    while (offset < tokens.length && !_qualifiers.contains(tokens[offset])) {
      offset++;
    }
    if (offset == valueStart || offset - valueStart > 12) return null;
    result[label] = tokens.sublist(valueStart, offset).join(' ');
  }
  return result;
}

bool _productWord(String token) =>
    (_words.hasMatch(token) &&
        !_numberStart(token) &&
        !_qualifiers.contains(token) &&
        (!_decimalMarkers.contains(token) || token == 'и') &&
        !_fractionScales.containsKey(token)) ||
    RegExp(r'^\d+(?:[.,]\d+)?%$').hasMatch(token);

List<VoiceLineInput>? _parseClause(
  List<String> tokens,
  Set<String> units, {
  required bool allowCurrent,
}) {
  if (tokens.isEmpty || tokens.length > 60) return null;
  final solutions = <List<VoiceLineInput>>[];
  var budget = 1000;
  void visit(int start, List<VoiceLineInput> parsed) {
    if (--budget < 0 || solutions.length > 1 || parsed.length > 20) return;
    if (start == tokens.length) {
      solutions.add(parsed);
      return;
    }
    var numberStart = start;
    while (numberStart < tokens.length && _productWord(tokens[numberStart])) {
      numberStart++;
    }
    if (numberStart == tokens.length || !_numberStart(tokens[numberStart])) {
      return;
    }
    if (numberStart == start && (!allowCurrent || parsed.isNotEmpty)) return;
    final product = tokens.sublist(start, numberStart).join(' ');
    for (
      var numberEnd = numberStart + 1;
      numberEnd <= tokens.length && numberEnd - numberStart <= 12;
      numberEnd++
    ) {
      final quantity = _parseQuantity(tokens.sublist(numberStart, numberEnd));
      if (quantity == null) continue;
      for (
        var end = numberEnd;
        end <= tokens.length && end - numberEnd <= 6;
        end++
      ) {
        final spokenUnit = end == numberEnd
            ? null
            : tokens.sublist(numberEnd, end).join(' ');
        if (spokenUnit != null &&
            !units.contains(normalizeVoiceUnit(spokenUnit)))
          continue;
        final tail = end < tokens.length;
        Map<String, String>? qualifiers;
        if (tail && _qualifiers.contains(tokens[end])) {
          qualifiers = _parseQualifiers(tokens, end);
          if (qualifiers == null || product.isEmpty) continue;
        } else if (tail && (spokenUnit == null || product.isEmpty)) {
          // No punctuation and no unit means the boundary is uncertain.
          continue;
        }
        final input = VoiceLineInput(
          product: product,
          quantity: quantity,
          unit: spokenUnit,
          warehouse: qualifiers?['склад'],
          location: qualifiers?['место'],
          supplier: qualifiers?['поставщик'],
        );
        visit(qualifiers != null ? tokens.length : end, [...parsed, input]);
      }
    }
  }

  visit(0, const []);
  return budget >= 0 && solutions.length == 1 ? solutions.single : null;
}

/// Parse an entire final ASR phrase, never a partial hypothesis. A list is
/// accepted only when every item can be parsed and the clause boundaries are
/// unique. Commas inside adjacent digits are decimal marks; other commas and
/// semicolons and non-decimal periods separate items. Without punctuation, every non-final item must
/// speak its unit to separate it from the next product. Expressions are never
/// evaluated. A quantity without a product is allowed only as the sole item.
List<VoiceLineInput>? parseVoiceLines(
  String text, {
  List<String> unitNames = const [],
}) {
  if (text.trim().isEmpty || text.length > 500) return null;
  var normal = _normal(text);
  // A hyphen inside an ordinary product name is just a word separator. A
  // signed number, subtraction, or other expression is an invalid fragment.
  if (RegExp(r'[+*/=−]|-\s*\d|\d\s*-').hasMatch(normal)) return null;
  normal = normal.replaceAll(RegExp(r'[-–—]'), ' ');
  final semantic = normal.replaceAll(RegExp(r'[,;.!?]'), ' ');
  if (_forbidden.hasMatch(semantic)) return null;
  final tokens = <String>[];
  var last = 0;
  for (final match in _lex.allMatches(normal)) {
    if (normal.substring(last, match.start).trim().isNotEmpty) return null;
    tokens.add(match.group(0)!);
    last = match.end;
  }
  if (normal.substring(last).trim().isNotEmpty ||
      tokens.isEmpty ||
      tokens.length > 80)
    return null;
  // ASR commonly supplies final punctuation; do not make a stray trailing
  // comma a valid list fragment, nor permit punctuation embedded in a name.
  while (tokens.isNotEmpty && const {'.', '!', '?'}.contains(tokens.last)) {
    tokens.removeLast();
  }
  if (tokens.isEmpty) return null;
  if (tokens.any((t) => const {'!', '?'}.contains(t))) return null;
  final clauses = <List<String>>[[]];
  for (final token in tokens) {
    if (token == ',' || token == ';' || token == '.') {
      if (clauses.last.isEmpty) return null;
      clauses.add([]);
    } else {
      clauses.last.add(token);
    }
  }
  if (clauses.last.isEmpty || clauses.length > 20) return null;
  final units = <String>{
    ..._knownUnits.values,
    ...unitNames.where((n) => n.trim().isNotEmpty).map(normalizeVoiceUnit),
  };
  final result = <VoiceLineInput>[];
  for (final clause in clauses) {
    final parsed = _parseClause(
      clause,
      units,
      allowCurrent: clauses.length == 1,
    );
    if (parsed == null) return null;
    result.addAll(parsed);
  }
  if (result.isEmpty ||
      result.length > 20 ||
      (result.length > 1 && result.any((line) => line.product.isEmpty)))
    return null;
  return List.unmodifiable(result);
}

// Normalize only compact warehouse codes. Never collapse ordinary Latin and
// Cyrillic names, since their source IDs may refer to different warehouses.
const _codeLetters = <String, String>{
  'a': 'а',
  'b': 'б',
  'c': 'с',
  'd': 'д',
  'e': 'е',
  'f': 'ф',
  'g': 'г',
  'h': 'х',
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
  'x': 'х',
  'z': 'з',
};
String _warehouseCode(String text) {
  final compact = _normal(text)
      .split(' ')
      .map((word) {
        final digit = _ones[word];
        if (digit != null) return digit.toString();
        return const {'эф': 'ф', 'ка': 'к', 'кей': 'к'}[word] ?? word;
      })
      .join('');
  if (!RegExp(r'^\d+[a-zа-я]\d*$').hasMatch(compact)) return '';
  return compact.split('').map((c) => _codeLetters[c] ?? c).join();
}

bool _matchesWarehouse(String expected, Object? actual) {
  final name = (actual ?? '').toString();
  final code = _warehouseCode(expected);
  if (code.isNotEmpty) {
    final parts = _normal(name).split(' ');
    for (var i = 0; i < parts.length; i++) {
      for (var j = i + 1; j <= parts.length && j <= i + 3; j++) {
        if (_warehouseCode(parts.sublist(i, j).join(' ')) == code) return true;
      }
    }
    return false;
  }
  return PrefixSearch(expected).matches(name);
}

String _rowName(Map<String, Object?> row) =>
    (row['product_name_snapshot'] ?? row['product_name'] ?? row['name'] ?? '')
        .toString();

bool _matchesField(String? expected, Object? actual) =>
    expected == null ||
    (actual != null && PrefixSearch(expected).matches(actual));

// Percentages in a spoken product name are explicit identifiers, not numeric
// prefixes. For example, 33% cream must not match 330 ml or 33.5% cream.
final _percentToken = RegExp(r'(?<![a-zа-я0-9.,])(\d+(?:[.,]\d+)?)\s*%');
Set<double> _percentValues(String text) => _percentToken
    .allMatches(_normal(text))
    .map((match) => double.parse(match.group(1)!.replaceAll(',', '.')))
    .toSet();

/// Return every matching *row*, not every product ID: identical goods on
/// different warehouses are ambiguous unless explicitly qualified. Exact name
/// matching takes precedence but never arbitrarily selects a duplicate row.
List<Map<String, Object?>> matchVoiceRows(
  VoiceLineInput line,
  List<Map<String, Object?>> rows,
) {
  if (line.product.trim().isEmpty) return const [];
  final eligible = rows
      .where(
        (row) =>
            (line.warehouse == null ||
                _matchesWarehouse(
                  line.warehouse!,
                  row['warehouse_name_snapshot'] ?? row['warehouse_name'],
                )) &&
            _matchesField(
              line.location,
              row['location_name_snapshot'] ??
                  row['storage_location_name_snapshot'] ??
                  row['location_name'] ??
                  row['storage_location_name'],
            ) &&
            _matchesField(
              line.supplier,
              row['supplier_name_snapshot'] ?? row['supplier_name'],
            ),
      )
      .toList();
  final exact = eligible
      .where((row) => _normal(_rowName(row)) == _normal(line.product))
      .toList();
  if (exact.isNotEmpty) return exact;
  final percentages = _percentValues(line.product);
  final search = PrefixSearch(
    _normal(line.product).replaceAll(_percentToken, ' '),
  );
  return eligible.where((row) {
    final name = _rowName(row);
    if (!search.matches(name)) return false;
    if (percentages.isEmpty) return true;
    return _percentValues(name).containsAll(percentages);
  }).toList();
}
