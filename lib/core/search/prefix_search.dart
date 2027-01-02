import 'dart:convert';

/// The inventory's established search semantics, shared by every local text
/// search: all independent prefixes must match, without regard to term order.
/// Exact ID, date, status and quantity filters remain outside this matcher.
class PrefixSearch {
  PrefixSearch(String input) : _raw = input.trim(), _terms = _words(input);

  final String _raw;
  final List<String> _terms;
  static final _separator = RegExp(r'[^a-z0-9а-я]+');
  static final _rawWord = RegExp(r'[a-zA-Z0-9а-яА-ЯёЁ]+');
  static final _identifier = RegExp(r'^[a-zA-Z0-9_-]+$');
  static final _digit = RegExp(r'[0-9]');

  static String _normalize(Object? value) =>
      (value ?? '').toString().toLowerCase().replaceAll('ё', 'е');

  static List<String> _words(Object? value) =>
      _normalize(value)
          .split(_separator)
          .where((word) => word.isNotEmpty)
          .toList(growable: false);

  bool get isEmpty => _terms.isEmpty;
  bool get hasMultipleTerms => _terms.length > 1;

  bool matches(Object? value) {
    if (isEmpty) return true;
    final words = _words(value);
    return _terms.every(
      (prefix) => words.any((word) => word.startsWith(prefix)),
    );
  }

  /// Reference card search includes only the explicitly searchable metadata,
  /// never arbitrary raw JSON, internal identifiers or unrelated attributes.
  bool matchesReference(Map<String, Object?> row) {
    if (matches(row['name'])) return true;
    final raw = row['raw_sync_json'] ?? row['_search_raw_sync_json'];
    Map<dynamic, dynamic> metadata = const {};
    if (raw is Map) {
      metadata = raw;
    } else if (raw is String) {
      try {
        final parsed = jsonDecode(raw);
        if (parsed is Map) metadata = parsed;
      } on FormatException {
        // A missing/invalid snapshot must not break search by name.
      }
    }
    const keys = ['code', 'article', 'externalCode', 'inn', 'phone'];
    final identifiers =
        [
              for (final key in keys) ...[row[key], metadata[key]],
            ]
            .whereType<Object>()
            .map(_normalize)
            .where((value) => value.isNotEmpty)
            .toList(growable: false);
    if (identifiers.any((value) => value.contains(_normalize(_raw)))) {
      return true;
    }
    // Do not turn a literal composite code into an arbitrary cross-field
    // match (e.g. AB-123 must not accidentally match AB-456 plus a name 123).
    if (_identifier.hasMatch(_raw) && _digit.hasMatch(_raw)) return false;
    final words = [..._words(row['name']), ...identifiers.expand(_words)];
    return _terms.every(
      (prefix) => words.any((word) => word.startsWith(prefix)),
    );
  }

  /// Keep one existing bounded discovery request. Preserve a literal code or
  /// single search term; for a multi-term name, query the strongest original
  /// fragment once and refine returned candidates locally.
  String get remoteAnchor {
    if (!hasMultipleTerms ||
        (_identifier.hasMatch(_raw) && _digit.hasMatch(_raw))) {
      return _raw;
    }
    var best = '';
    for (final match in _rawWord.allMatches(_raw)) {
      final part = match.group(0)!;
      if (part.length > best.length) best = part;
    }
    return best;
  }
}
