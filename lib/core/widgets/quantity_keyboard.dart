import 'package:material_ui/material_ui.dart';

import '../../app/app_theme.dart';

/// Scrolls a lazily built draft list to the existing current row. A bounded
/// search across built indices is used rather than assuming equal row heights.
/// Selection and quantities remain in the screen's existing state.
class DraftListAnchor {
  final controller = ScrollController();
  final _keys = <int, GlobalKey>{};
  int _revision = 0;
  bool _disposed = false;

  GlobalKey keyFor(int index) => _keys.putIfAbsent(index, GlobalKey.new);

  void cancel() => _revision++;

  void reveal(int index, int count) {
    final revision = ++_revision;
    var attempts = 0;
    var low = 0.0;
    var high = double.infinity;
    void step(Duration _) {
      if (_disposed ||
          revision != _revision ||
          !controller.hasClients ||
          index < 0 ||
          count <= index ||
          attempts++ >= 18)
        return;
      final target = _keys[index]?.currentContext;
      if (target != null && target.findRenderObject()?.attached == true) {
        Scrollable.ensureVisible(
          target,
          alignment: 0.12,
          duration: Duration.zero,
        );
        return;
      }
      final position = controller.position;
      if (!position.hasContentDimensions || position.maxScrollExtent <= 0)
        return;
      high = high.clamp(0, position.maxScrollExtent).toDouble();
      final mounted =
          _keys.entries
              .where((e) => e.value.currentContext != null)
              .map((e) => e.key)
              .toList()
            ..sort();
      if (mounted.isNotEmpty) {
        if (index > mounted.last) low = position.pixels;
        if (index < mounted.first) high = position.pixels;
      }
      if (low > high) {
        low = 0;
        high = position.maxScrollExtent;
      }
      var offset = attempts == 1
          ? position.maxScrollExtent * index / (count - 1).clamp(1, count)
          : (low + high) / 2;
      if ((offset - position.pixels).abs() < 1) {
        offset =
            position.pixels +
            (mounted.isNotEmpty && index > mounted.last
                ? position.viewportDimension
                : -position.viewportDimension);
      }
      offset = offset.clamp(0, position.maxScrollExtent).toDouble();
      controller.jumpTo(offset);
      WidgetsBinding.instance.addPostFrameCallback(step);
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    WidgetsBinding.instance.addPostFrameCallback(step);
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void dispose() {
    _disposed = true;
    cancel();
    controller.dispose();
  }
}

/// Visible quantity field when the numeric keypad is editing a list row.
/// Keeps the controller and focus node used by the single-item screen.
class ListQuantityInput extends StatelessWidget {
  const ListQuantityInput({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.unit,
  });
  final TextEditingController controller;
  final FocusNode focusNode;
  final String unit;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 2),
      child: TextField(
        key: const ValueKey('list-quantity-input'),
        controller: controller,
        focusNode: focusNode,
        readOnly: true,
        showCursor: true,
        maxLines: 1,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.titleLarge,
        decoration: InputDecoration(
          labelText: 'Количество',
          suffixText: unit.isEmpty ? null : unit,
          isDense: true,
        ),
      ),
    ),
  );
}

/// Warehouse/location text used for a particular draft row, not the overall operation.
String draftWarehouseContext(Map<String, Object?> line) {
  final warehouse = line['warehouse_name_snapshot']?.toString().trim() ?? '';
  final location =
      line['storage_location_name_snapshot']?.toString().trim() ?? '';
  return [
    if (warehouse.isNotEmpty) warehouse,
    if (location.isNotEmpty) location,
  ].join(' • ');
}

/// Shared quantity keypad used by purchasing and inventory workflows.
/// The calculator edits the same field as the numeric keypad; only a
/// successfully evaluated expression becomes a numeric quantity.
class QuantityKeyboard extends StatefulWidget {
  const QuantityKeyboard({
    super.key,
    required this.controller,
    required this.onChanged,
    this.enabled = true,
    this.onModeChanged,
    this.allowWideCalculator = true,
    this.height = AppTheme.quantityKeypadHeight,
  });

  final TextEditingController controller;
  final VoidCallback onChanged;
  final bool enabled;
  final ValueChanged<bool>? onModeChanged;
  final bool allowWideCalculator;
  final double height;

  @override
  State<QuantityKeyboard> createState() => _QuantityKeyboardState();
}

class _QuantityKeyboardState extends State<QuantityKeyboard> {
  bool _calculatorMode = false;
  bool _hidden = false;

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
    if (_hidden) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: SizedBox(
          height: 48,
          width: double.infinity,
          child: Tooltip(
            message: 'Показать клавиатуру',
            child: OutlinedButton.icon(
              onPressed: widget.enabled
                  ? () {
                      setState(() => _hidden = false);
                      widget.onModeChanged?.call(_calculatorMode);
                    }
                  : null,
              icon: const Icon(Icons.keyboard_outlined),
              label: const Text('Показать клавиатуру'),
            ),
          ),
        ),
      );
    }
    final colors = Theme.of(context).colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final wideCalculator =
        _calculatorMode &&
        widget.allowWideCalculator &&
        screen.width - MediaQuery.paddingOf(context).horizontal >= 340;
    final keys = wideCalculator
        ? const [
            '7',
            '8',
            '9',
            '÷',
            'C',
            '4',
            '5',
            '6',
            '×',
            '(',
            '1',
            '2',
            '3',
            '−',
            ')',
            '⌫',
            '0',
            ',',
            '+',
            '=',
          ]
        : _calculatorMode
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

    final compact =
        screen.height < 680 ||
        screen.width < 355 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    return Material(
      color: colors.surface,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        height: wideCalculator
            ? AppTheme.quantityKeypadHeight
            : _calculatorMode
            ? AppTheme.calculatorKeypadHeight
            : widget.height,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 8 : AppTheme.pageHorizontalPadding,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                children: [
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: IconButton(
                      tooltip: _calculatorMode
                          ? 'Обычная клавиатура'
                          : 'Открыть калькулятор',
                      visualDensity: VisualDensity.standard,
                      style: IconButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: widget.enabled
                          ? () {
                              setState(
                                () => _calculatorMode = !_calculatorMode,
                              );
                              widget.onModeChanged?.call(_calculatorMode);
                            }
                          : null,
                      icon: Icon(
                        _calculatorMode
                            ? Icons.keyboard_alt_outlined
                            : Icons.calculate_outlined,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: IconButton(
                      tooltip: 'Скрыть клавиатуру',
                      onPressed: widget.enabled
                          ? () {
                              setState(() => _hidden = true);
                              widget.onModeChanged?.call(_calculatorMode);
                            }
                          : null,
                      icon: const Icon(Icons.keyboard_hide_outlined),
                      style: IconButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 4),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = wideCalculator
                        ? 5
                        : _calculatorMode
                        ? 4
                        : 3;
                    final rows = (keys.length / columns).ceil();
                    const spacing = AppTheme.keypadSpacing;
                    final verticalSpacing = _calculatorMode && !wideCalculator
                        ? 0.0
                        : spacing;
                    final cellWidth =
                        (constraints.maxWidth - spacing * (columns - 1)) /
                        columns;
                    final cellHeight =
                        (constraints.maxHeight - verticalSpacing * (rows - 1)) /
                        rows;
                    final aspectRatio = cellWidth / cellHeight;
                    return GridView.count(
                      physics: const NeverScrollableScrollPhysics(),
                      padding: EdgeInsets.zero,
                      crossAxisCount: columns,
                      childAspectRatio: aspectRatio,
                      mainAxisSpacing: verticalSpacing,
                      crossAxisSpacing: spacing,
                      children: [
                        for (final key in keys) _keyButton(key, colors),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _keyButton(String key, ColorScheme colors) {
    final button = FilledButton.tonal(
      onPressed: widget.enabled ? () => _press(key) : null,
      style: FilledButton.styleFrom(
        backgroundColor: Color.alphaBlend(
          AppTheme.controlSurfaceColor(colors),
          colors.surface,
        ),
        foregroundColor: colors.primary,
        side: AppTheme.controlBorderSide(colors),
        shape: AppTheme.controlShape(colors),
        padding: EdgeInsets.zero,
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: key == '⌫'
          ? const Icon(
              Icons.backspace_outlined,
              size: 22,
              semanticLabel: 'Удалить символ',
            )
          : FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                key,
                style: TextStyle(
                  fontSize: key.length > 1
                      ? AppTheme.keypadOperatorFontSize
                      : AppTheme.keypadKeyFontSize,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
    );
    final tooltip = switch (key) {
      '⌫' => 'Удалить символ',
      'C' => 'Очистить',
      '=' => 'Вычислить',
      _ => null,
    };
    return tooltip == null
        ? button
        : Tooltip(
            message: tooltip,
            excludeFromSemantics: key == '⌫',
            child: button,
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
