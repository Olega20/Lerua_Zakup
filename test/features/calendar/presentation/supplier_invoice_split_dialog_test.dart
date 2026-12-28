import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/features/calendar/presentation/supplier_invoice_split_dialog.dart';

void main() {
  const lines = <Map<String, Object?>>[
    {
      'line_id': 1,
      'product_name_snapshot': 'Мука',
      'warehouse_name_snapshot': 'Склад А',
      'calendar_quantity': 3.0,
      'calendar_uom_name_snapshot': 'мешок',
    },
    {
      'line_id': 2,
      'product_name_snapshot': 'Мука',
      'warehouse_name_snapshot': 'Склад Б',
      'calendar_quantity': 2.0,
      'calendar_uom_name_snapshot': 'мешок',
    },
  ];
  testWidgets(
    'manual split defaults to full selected row and allows explicit partial quantity',
    (tester) async {
      Map<int, double>? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () async {
                  result = await showDialog<Map<int, double>>(
                    context: context,
                    builder: (_) =>
                        const SupplierInvoiceSplitDialog(lines: lines),
                  );
                },
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Разделить'),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const ValueKey('invoice-split-line-1')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('invoice-split-qty-1')),
            )
            .controller!
            .text,
        '3',
      );
      await tester.enterText(
        find.byKey(const ValueKey('invoice-split-qty-1')),
        '1,5',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Разделить'));
      await tester.pumpAndSettle();
      expect(result, {1: 1.5});
    },
  );
  testWidgets(
    'empty remainder or invalid split quantity is blocked; cancellation returns null',
    (tester) async {
      Map<int, double>? result = {99: 1};
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () async {
                  result = await showDialog<Map<int, double>>(
                    context: context,
                    builder: (_) =>
                        const SupplierInvoiceSplitDialog(lines: lines),
                  );
                },
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('invoice-split-line-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('invoice-split-line-2')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Разделить'),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(
        find.byKey(const ValueKey('invoice-split-qty-1')),
        '999',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Разделить'),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(result, isNull);
    },
  );

  testWidgets(
    'fractional display package is allowed only for whole base pieces',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SupplierInvoiceSplitDialog(
              lines: [
                {
                  ...lines.first,
                  'quantity': 12.0,
                  'uom_name_snapshot': 'шт',
                  'calendar_quantity': 3.0,
                  'calendar_uom_name_snapshot': 'уп.',
                },
                lines.last,
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('invoice-split-line-1')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('invoice-split-qty-1')),
        '0,3',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Разделить'),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(
        find.byKey(const ValueKey('invoice-split-qty-1')),
        '0,5',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Разделить'),
            )
            .onPressed,
        isNotNull,
      );
    },
  );

  testWidgets(
    'split selector stays usable with 160 percent text and keyboard insets',
    (tester) async {
      tester.view.physicalSize = const Size(320, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpWidget(
        MaterialApp(
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(1.6)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () => showDialog<Map<int, double>>(
                  context: context,
                  builder: (_) =>
                      const SupplierInvoiceSplitDialog(lines: lines),
                ),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('invoice-split-line-1')),
      );
      await tester.tap(find.byKey(const ValueKey('invoice-split-line-1')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('invoice-split-qty-1')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('invoice-split-qty-1')),
        '1,5',
      );
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Разделить').hitTestable(), findsOneWidget);
    },
  );
}
