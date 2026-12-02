import 'package:material_ui/material_ui.dart';

import '../../app/app_theme.dart';

/// Shared quantity keypad used by purchasing and inventory workflows.
/// The calculator edits the same field as the numeric keypad; only a
/// successfully evaluated expression becomes a numeric quantity.
class QuantityKeyboard extends StatefulWidget {
  const QuantityKeyboard({
    super.key,
    required this.controller,
    required this.onChanged,
    this.enabled = true,
    this.height = 276,
  });

  final TextEditingController controller;
  final VoidCallback onChanged;
  final bool enabled;
  final double height;

  @override
  State<QuantityKeyboard> createState() => _QuantityKeyboardState();
}

class _QuantityKeyboardState extends State<QuantityKeyboard> {
  bool _calculatorMode = false;

  void _write(String value, {int? cursorOffset}) {
    final offset = (cursorOffset ?? value.length)
        .clamp(0, value.length)
        .toInt();
    widget.controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: offset),
    );
    widget.onChanged();
  }

  void _press(String key) {
    if (!widget.enabled) return;
    final text = widget.controller.text;
    final selection = widget.controller.selection;
    final start = selection.isValid
        ? selection.start.clamp(0, text.length).toInt()
        : text.length;
    final end = selection.isValid
        ? selection.end.clamp(start, text.length).toInt()
        : text.length;

    if (key == '=') {
      try {
        final result = _ExpressionParser(text).parse();
        if (!result.isFinite) throw const FormatException();
        final rounded = double.parse(result.toStringAsFixed(8));
        final output = rounded == rounded.roundToDouble()
            ? rounded.toInt().toString()
            : rounded
                  .toString()
                  .replaceFirst(RegExp(r'0+$'), '')
                  .replaceFirst(RegExp(r'\\.$'), '');
        _write(output);
      } on FormatException {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Проверь математическое выражение.')),
        );
      } on UnsupportedError {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Нельзя делить на ноль.')));
      }
      return;
    }

    if (key == 'C') {
      _write('');
      return;
    }

    if (key == '⌫') {
      if (start != end) {
        _write(text.replaceRange(start, end, ''), cursorOffset: start);
      } else if (start > 0) {
        _write(
          text.replaceRange(start - 1, start, ''),
          cursorOffset: start - 1,
        );
      }
      return;
    }

    if (key == ',' || key == '.') {
      // Check only the number around the caret, not the last number in the
      // whole expression. This allows a decimal separator in e.g. 98.6-14.
      var tokenStart = start;
      while (tokenStart > 0 && !_isExpressionDelimiter(text[tokenStart - 1])) {
        tokenStart--;
      }
      var tokenEnd = end;
      while (tokenEnd < text.length &&
          !_isExpressionDelimiter(text[tokenEnd])) {
        tokenEnd++;
      }
      final token = text.substring(tokenStart, tokenEnd).replaceAll(',', '.');
      if (token.contains('.')) return;

      final needsLeadingZero =
          start == tokenStart ||
          (start > 0 && _isExpressionDelimiter(text[start - 1]));
      final inserted = needsLeadingZero ? '0,' : ',';
      final updated = text.replaceRange(start, end, inserted);
      _write(updated, cursorOffset: start + inserted.length);
      return;
    }

    final updated = text.replaceRange(start, end, key);
    _write(updated, cursorOffset: start + key.length);
  }

  bool _isExpressionDelimiter(String char) =>
      char == '+' ||
      char == '-' ||
      char == '−' ||
      char == '*' ||
      char == '×' ||
      char == '/' ||
      char == '÷' ||
      char == '(' ||
      char == ')' ||
      char.trim().isEmpty;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final keys = _calculatorMode
        ? const [
            'C',
            '(',
            ')',
            '÷',
            '7',
            '8',
            '9',
            '×',
            '4',
            '5',
            '6',
            '−',
            '1',
            '2',
            '3',
            '+',
            '⌫',
            '0',
            ',',
            '=',
          ]
        : const ['7', '8', '9', '4', '5', '6', '1', '2', '3', ',', '0', '⌫'];

    return SizedBox(
      height: widget.height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: [
            SizedBox(
              height: 36,
              child: Row(
                children: [
                  Icon(
                    _calculatorMode
                        ? Icons.calculate_rounded
                        : Icons.dialpad_rounded,
                    size: 18,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _calculatorMode ? 'Калькулятор' : 'Цифровая клавиатура',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: _calculatorMode
                        ? 'Обычная клавиатура'
                        : 'Открыть калькулятор',
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.enabled
                        ? () =>
                              setState(() => _calculatorMode = !_calculatorMode)
                        : null,
                    icon: Icon(
                      _calculatorMode
                          ? Icons.keyboard_alt_outlined
                          : Icons.calculate_outlined,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final columns = _calculatorMode ? 4 : 3;
                  final rows = (keys.length / columns).ceil();
                  const spacing = 6.0;
                  final cellWidth =
                      (constraints.maxWidth - spacing * (columns - 1)) /
                      columns;
                  final cellHeight =
                      (constraints.maxHeight - spacing * (rows - 1)) / rows;
                  final aspectRatio = cellWidth / cellHeight;
                  return GridView.count(
                    physics: const NeverScrollableScrollPhysics(),
                    padding: EdgeInsets.zero,
                    crossAxisCount: columns,
                    childAspectRatio: aspectRatio,
                    mainAxisSpacing: spacing,
                    crossAxisSpacing: spacing,
                    children: [
                      for (final key in keys)
                        FilledButton.tonal(
                          onPressed: widget.enabled ? () => _press(key) : null,
                          style: FilledButton.styleFrom(
                            backgroundColor: colors.primary.withOpacity(
                              AppTheme.surfaceOpacity,
                            ),
                            foregroundColor: colors.primary,
                            side: BorderSide(
                              color: colors.primary.withOpacity(
                                AppTheme.borderOpacity,
                              ),
                              width: 1,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                AppTheme.controlRadius,
                              ),
                            ),
                            padding: EdgeInsets.zero,
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: Text(
                            key,
                            style: TextStyle(
                              fontSize: key.length > 1 ? 18 : 22,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExpressionParser {
  _ExpressionParser(String source)
    : _source = source
          .replaceAll(',', '.')
          .replaceAll('×', '*')
          .replaceAll('÷', '/')
          .replaceAll('−', '-')
          .replaceAll(' ', '');

  final String _source;
  int _index = 0;

  double parse() {
    if (_source.isEmpty) throw const FormatException();
    final result = _expression();
    if (_index != _source.length) throw const FormatException();
    return result;
  }

  double _expression() {
    var value = _term();
    while (_index < _source.length) {
      final operator = _source[_index];
      if (operator != '+' && operator != '-') break;
      _index++;
      final right = _term();
      value = operator == '+' ? value + right : value - right;
    }
    return value;
  }

  double _term() {
    var value = _factor();
    while (_index < _source.length) {
      final operator = _source[_index];
      if (operator != '*' && operator != '/') break;
      _index++;
      final right = _factor();
      if (operator == '/' && right == 0) {
        throw UnsupportedError('division by zero');
      }
      value = operator == '*' ? value * right : value / right;
    }
    return value;
  }

  double _factor() {
    if (_index >= _source.length) throw const FormatException();
    final current = _source[_index];
    if (current == '+' || current == '-') {
      _index++;
      final value = _factor();
      return current == '-' ? -value : value;
    }
    if (current == '(') {
      _index++;
      final value = _expression();
      if (_index >= _source.length || _source[_index] != ')') {
        throw const FormatException();
      }
      _index++;
      return value;
    }

    final start = _index;
    var decimalSeen = false;
    while (_index < _source.length) {
      final char = _source[_index];
      if (char == '.') {
        if (decimalSeen) throw const FormatException();
        decimalSeen = true;
        _index++;
      } else if (char.codeUnitAt(0) >= 48 && char.codeUnitAt(0) <= 57) {
        _index++;
      } else {
        break;
      }
    }
    if (start == _index) throw const FormatException();
    final value = double.tryParse(_source.substring(start, _index));
    if (value == null) throw const FormatException();
    return value;
  }
}
