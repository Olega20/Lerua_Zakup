import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// The selected quantity is expressed in the exact displayed calendar unit.
/// The repository revalidates the original group/quantity snapshots atomically.
class SupplierInvoiceSplitDialog extends StatefulWidget {
  const SupplierInvoiceSplitDialog({super.key, required this.lines});
  final List<Map<String, Object?>> lines;

  static double displayQuantity(Map<String, Object?> line) =>
      ((line['calendar_quantity'] ??
                  line['display_quantity'] ??
                  line['quantity'])
              as num?)
          ?.toDouble() ??
      0;

  @override
  State<SupplierInvoiceSplitDialog> createState() =>
      _SupplierInvoiceSplitDialogState();
}

class _SupplierInvoiceSplitDialogState
    extends State<SupplierInvoiceSplitDialog> {
  final selected = <int>{};
  late final Map<int, TextEditingController> quantities;
  String _format(double value) => value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toString();

  @override
  void initState() {
    super.initState();
    quantities = {
      for (final line in widget.lines)
        line['line_id'] as int: TextEditingController(
          text: _format(SupplierInvoiceSplitDialog.displayQuantity(line)),
        ),
    };
  }

  @override
  void dispose() {
    for (final controller in quantities.values) {
      controller.dispose();
    }
    super.dispose();
  }

  double? _value(int id) =>
      double.tryParse(quantities[id]!.text.trim().replaceAll(',', '.'));
  bool _valid(int id, double max) {
    final value = _value(id);
    if (value == null ||
        !value.isFinite ||
        value <= 0 ||
        value > max ||
        !max.isFinite ||
        max <= 0)
      return false;
    if (value == max) return true;
    final line = widget.lines.firstWhere((row) => row['line_id'] == id);
    final unit = (line['uom_name_snapshot'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final discrete = {
      'шт',
      'шт.',
      'штука',
      'штук',
      'pcs',
      'piece',
      'pieces',
    }.contains(unit);
    if (discrete) {
      bool whole(double q) => (q - q.roundToDouble()).abs() <= 1e-8;
      for (final key in ['quantity', 'receipt_quantity']) {
        final raw = line[key];
        if (raw is! num || !raw.isFinite || !whole(raw.toDouble())) continue;
        final portion = raw.toDouble() * value / max;
        if (!whole(portion) || !whole(raw.toDouble() - portion)) return false;
      }
    }
    return true;
  }

  Map<int, double>? get _selection {
    if (selected.isEmpty) return null;
    var hasRemainder = false;
    final result = <int, double>{};
    for (final line in widget.lines) {
      final id = line['line_id'] as int;
      final max = SupplierInvoiceSplitDialog.displayQuantity(line);
      if (!selected.contains(id)) {
        hasRemainder = true;
        continue;
      }
      if (!_valid(id, max)) return null;
      final v = _value(id)!;
      if (v < max) hasRemainder = true;
      result[id] = v;
    }
    return hasRemainder ? result : null;
  }

  @override
  Widget build(BuildContext context) {
    final result = _selection;
    final rows = ListView.builder(
      key: const ValueKey('invoice-split-lines'),
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: widget.lines.length + 2,
      itemBuilder: (context, index) {
        if (index == 0)
          return const Padding(
            padding: EdgeInsets.fromLTRB(4, 4, 4, 8),
            child: Text(
              'Выберите строки второй накладной. Количество можно уменьшить.',
              style: TextStyle(fontSize: 14),
            ),
          );
        if (index == widget.lines.length + 1)
          return Padding(
            padding: const EdgeInsets.all(4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Выбрано строк: ${selected.length}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                if (selected.isNotEmpty && result == null)
                  Text(
                    'Объём должен быть корректным, в исходной накладной должен остаться товар.',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 12,
                    ),
                  ),
              ],
            ),
          );
        final line = widget.lines[index - 1], id = line['line_id'] as int;
        final max = SupplierInvoiceSplitDialog.displayQuantity(line);
        final unit =
            (line['calendar_uom_name_snapshot'] ??
                    line['display_uom_name_snapshot'] ??
                    line['uom_name_snapshot'] ??
                    '')
                .toString();
        final isSelected = selected.contains(id), value = _value(id);
        return Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CheckboxListTile(
                key: ValueKey('invoice-split-line-$id'),
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                value: isSelected,
                onChanged: (checked) {
                  setState(() {
                    if (checked == true) {
                      selected.add(id);
                    } else {
                      selected.remove(id);
                      quantities[id]!.text = _format(max);
                    }
                  });
                },
                title: Text(
                  line['product_name_snapshot']?.toString() ?? 'Товар',
                ),
                subtitle: Text(
                  '${line['warehouse_name_snapshot'] ?? 'Без склада'} · ${_format(max)} $unit',
                ),
              ),
              if (isSelected)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        key: ValueKey('invoice-split-qty-$id'),
                        controller: quantities[id],
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: 'В новую накладную, $unit',
                          errorText: _valid(id, max)
                              ? null
                              : 'Проверьте объём (0–${_format(max)}) и целые штуки',
                        ),
                      ),
                      if (_valid(id, max))
                        Text(
                          'Останется: ${_format(max - value!)} $unit',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      if (_valid(id, max) && line['receipt_amount'] is num) ...[
                        Builder(
                          builder: (context) {
                            final cents =
                                ((line['receipt_amount'] as num) * 100).round();
                            final moved = (cents * value! / max).round();
                            return Text(
                              'Сумма: ${(moved / 100).toStringAsFixed(2)} ₽; остаток: ${((cents - moved) / 100).toStringAsFixed(2)} ₽',
                              style: Theme.of(context).textTheme.bodySmall,
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
    final actions = <Widget>[
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: result == null ? null : () => Navigator.pop(context, result),
        child: const Text('Разделить'),
      ),
    ];
    final title = const Text(
      'Разделить заявку',
      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
    );
    final size = MediaQuery.sizeOf(context);
    if (size.width < 440 || MediaQuery.textScalerOf(context).scale(14) > 18) {
      // A full-height sheet on phones keeps line editing usable even when the
      // native decimal keyboard occupies most of a small viewport.
      return Dialog.fullscreen(
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                title,
                const SizedBox(height: 6),
                Expanded(child: rows),
                const Divider(height: 8),
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 8,
                  children: actions,
                ),
              ],
            ),
          ),
        ),
      );
    }
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      titlePadding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
      title: title,
      contentPadding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      content: SizedBox(
        width: 520,
        height: math.min(
          420,
          (size.height - MediaQuery.viewInsetsOf(context).bottom) * 0.65,
        ),
        child: rows,
      ),
      actions: actions,
    );
  }
}
