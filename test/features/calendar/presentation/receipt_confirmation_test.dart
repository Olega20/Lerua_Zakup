import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/features/calendar/presentation/full_calendar_screen.dart';

void main() {
  final lines = [
    <String, Object?>{
      'id': 1,
      'organization_moysklad_id_snapshot': 'org',
      'supplier_moysklad_id': 'supplier',
      'product_moysklad_id_snapshot': 'product1',
      'warehouse_moysklad_id_snapshot': 'warehouse-b',
      'product_name_snapshot': 'Мука',
      'quantity': 3,
      'uom_name_snapshot': 'кг',
      'purchase_price_snapshot': 10.0,
      'warehouse_name_snapshot': 'Склад',
      'operation_type': 'order',
    },
    <String, Object?>{
      'id': 2,
      'organization_moysklad_id_snapshot': 'org',
      'supplier_moysklad_id': 'supplier',
      'product_moysklad_id_snapshot': 'product2',
      'warehouse_moysklad_id_snapshot': 'warehouse-b',
      'product_name_snapshot': 'Сахар',
      'quantity': 4,
      'uom_name_snapshot': 'кг',
      'purchase_price_snapshot': 20.0,
      'warehouse_name_snapshot': 'Склад',
      'operation_type': 'order',
    },
  ];
  testWidgets(
    'review receipt warns of untouched defaults, cancel keeps edits, explicit confirmation sends once',
    (tester) async {
      var calls = 0;
      List<Map<String, Object?>>? submitted;
      final completion = Completer<Map<String, Object?>>();
      await tester.pumpWidget(
        MaterialApp(
          home: ReceiveGoodsScreen(
            lines: lines,
            onConfirm: ({required items}) {
              calls++;
              submitted = items;
              return completion.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final keyboard = tester.widget<QuantityKeyboard>(
        find.byType(QuantityKeyboard),
      );
      keyboard.controller.text = '5';
      keyboard.onChanged();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Принять запись'));
      await tester.pumpAndSettle();
      expect(find.text('Проверить приёмку'), findsOneWidget);
      expect(find.textContaining('Не проверено: 2'), findsOneWidget);
      expect(find.textContaining('130,00'), findsOneWidget);
      expect(calls, 0);
      await tester.tap(find.text('Вернуться'));
      await tester.pumpAndSettle();
      expect(calls, 0);
      expect(
        tester
            .widget<QuantityKeyboard>(find.byType(QuantityKeyboard))
            .controller
            .text,
        '5',
      );
      await tester.tap(find.text('Принять запись'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Принять'));
      await tester.pump();
      expect(calls, 1);
      expect(submitted!.first['displayQuantity'], 5);
      completion.complete({'status': 'pending'});
      await tester.pumpAndSettle();
      expect(calls, 1);
    },
  );
  testWidgets('invalid quantity is summarized and cannot be accepted', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ReceiveGoodsScreen(
          lines: lines,
          onConfirm: ({required items}) async {
            calls++;
            return {'status': 'accepted'};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final keyboard = tester.widget<QuantityKeyboard>(
      find.byType(QuantityKeyboard),
    );
    keyboard.controller.text = '';
    keyboard.onChanged();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Принять запись'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Не заполнено или ошибка: 1'), findsOneWidget);
    final accept = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Принять'),
    );
    expect(accept.onPressed, isNull);
    await tester.tap(find.text('Вернуться'));
    await tester.pumpAndSettle();
    expect(calls, 0);
  });
  testWidgets(
    'short enlarged-text receipt offers compact navigation and full form when keypad hidden',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(1.6)),
            child: child!,
          ),
          home: ReceiveGoodsScreen(
            lines: [lines.first],
            onConfirm: ({required items}) async => {'status': 'accepted'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Далее'), findsOneWidget);
      await tester.tap(find.byTooltip('Скрыть клавиатуру'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Показать клавиатуру'), findsOneWidget);
      expect(find.text('Общая сумма'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'large-text confirmation exposes warning and total before acceptance',
    (tester) async {
      tester.view.physicalSize = const Size(320, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.6)),
            child: child!,
          ),
          home: ReceiveGoodsScreen(
            lines: [lines.first],
            onConfirm: ({required items}) async => {'status': 'accepted'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Скрыть клавиатуру'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Принять запись'));
      await tester.tap(find.text('Принять запись'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('непроверенные', findRichText: true).hitTestable(),
        findsOneWidget,
      );
      expect(find.textContaining('Итого:').hitTestable(), findsOneWidget);
      expect(find.text('Принять').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'pending unit-mode change disables acceptance until the displayed values are settled',
    (tester) async {
      final pending = Completer<void>();
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ReceiveGoodsScreen(
            lines: [
              {
                ...lines.first,
                'quantity': 6,
                'calendar_uom_name_snapshot': 'упаковка',
                'conversion_factor_snapshot': 2,
                'calendar_quantity': 3,
              },
            ],
            onUnitModeChanged: ({required lineId, required useBaseUnit}) =>
                pending.future,
            onConfirm: ({required items}) async {
              calls++;
              return {'status': 'pending'};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Принять запись'),
      );
      expect(button.onPressed, isNull);
      expect(calls, 0);
      pending.complete();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Принять запись'),
            )
            .onPressed,
        isNotNull,
      );
    },
  );

  testWidgets(
    'physical invoice previews primary and destination before confirming',
    (tester) async {
      List<Map<String, Object?>>? actual;
      await tester.pumpWidget(
        MaterialApp(
          home: ReceiveGoodsScreen(
            lines: [
              lines.first,
              {
                ...lines.last,
                'warehouse_name_snapshot': 'Альфа',
                'warehouse_moysklad_id_snapshot': 'warehouse-a',
              },
            ],
            onConfirm: ({required items}) async {
              actual = items;
              return {'status': 'accepted'};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Принять запись'));
      await tester.pumpAndSettle();
      expect(find.text('Приёмка: Альфа'), findsOneWidget);
      expect(find.textContaining('Перемещение: Склад'), findsOneWidget);
      expect(actual, isNull);
      await tester.tap(find.text('Вернуться'));
      await tester.pumpAndSettle();
      expect(actual, isNull);
      await tester.tap(find.text('Принять запись'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Принять'));
      await tester.pumpAndSettle();
      expect(
        (actual!.first['line'] as Map)['warehouse_moysklad_id_snapshot'],
        'warehouse-b',
      );
      expect(
        (actual!.last['line'] as Map)['warehouse_moysklad_id_snapshot'],
        'warehouse-a',
      );
    },
  );
  testWidgets(
    'physical invoice rejects mixed organizations before any submission',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ReceiveGoodsScreen(
            lines: [
              lines.first,
              {...lines.last, 'organization_moysklad_id_snapshot': 'other'},
            ],
            onConfirm: ({required items}) async {
              calls++;
              return {'status': 'accepted'};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Принять запись'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Принять'))
            .onPressed,
        isNull,
      );
      expect(calls, 0);
    },
  );

  testWidgets(
    'reopened rejected receipt preserves draft values but requires review again',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ReceiveGoodsScreen(
            lines: [
              {...lines.first, 'receipt_quantity': 2.5, 'receipt_amount': 42.0},
            ],
            onConfirm: ({required items}) async => {'status': 'accepted'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final keypad = tester.widget<QuantityKeyboard>(
        find.byType(QuantityKeyboard),
      );
      expect(keypad.controller.text, '2.5');
      await tester.tap(find.text('Принять запись'));
      await tester.pumpAndSettle();
      expect(find.text('Проверено: 0 из 1'), findsOneWidget);
      expect(find.textContaining('42,00'), findsWidgets);
    },
  );
  testWidgets(
    'ambiguous legacy receipt conversion blocks all calculation and submission',
    (tester) async {
      var confirms = 0;
      var toggles = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ReceiveGoodsScreen(
            lines: [
              {
                ...lines.first,
                'quantity': 3.0,
                'calendar_quantity': 3.0,
                'calendar_uom_name_snapshot': 'упаковка',
                'conversion_factor_snapshot': 2.0,
              },
            ],
            onUnitModeChanged: ({required lineId, required useBaseUnit}) async {
              toggles++;
            },
            onConfirm: ({required items}) async {
              confirms++;
              return {'status': 'accepted'};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Нельзя определить единицы приёмки'), findsOneWidget);
      expect(
        find.textContaining(lines.first['product_name_snapshot'].toString()),
        findsOneWidget,
      );
      expect(find.byType(QuantityKeyboard), findsNothing);
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text('Принять запись'), findsNothing);
      expect(tester.takeException(), isNull);
      expect(confirms, 0);
      expect(toggles, 0);
    },
  );

  testWidgets(
    'native legacy zero factor uses authoritative base quantity and amount',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ReceiveGoodsScreen(
            lines: [
              {
                ...lines.first,
                'quantity': 3.0,
                'calendar_quantity': 3.0,
                'calendar_uom_name_snapshot': lines.first['uom_name_snapshot'],
                'conversion_factor_snapshot': 0.0,
                'receipt_use_base_unit': 1,
              },
            ],
            onConfirm: ({required items}) async => {'status': 'accepted'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(QuantityKeyboard), findsOneWidget);
      expect(
        tester
            .widget<QuantityKeyboard>(find.byType(QuantityKeyboard))
            .controller
            .text,
        '3',
      );
      expect(find.text('30,00 ₽'), findsOneWidget);
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<QuantityKeyboard>(find.byType(QuantityKeyboard))
            .controller
            .text,
        '3',
      );
      expect(find.text('30,00 ₽'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
