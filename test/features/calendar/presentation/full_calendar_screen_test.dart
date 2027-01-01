import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:lerua_zakup/features/calendar/presentation/full_calendar_screen.dart';
import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';
import 'package:lerua_zakup/features/references/data/reference_data_repository.dart';

class _QuickReferences extends Fake implements ReferenceDataRepository {
  @override
  Future<List<Map<String, Object?>>> warehouses() async => [
    {'id': 1, 'name': 'Склад 1', 'moysklad_id': 'store'},
  ];

  @override
  Future<List<Map<String, Object?>>> products({
    String search = '',
    String? status,
    String? operationFilter,
    bool archived = false,
    String? warehouseMoyskladId,
  }) async => [
    {'id': 42, 'name': 'Мука', 'uom_name': 'кг'},
  ];
}

class _InvoiceReferences extends Fake implements ReferenceDataRepository {
  _InvoiceReferences({this.canAbandon = false});
  final bool canAbandon;
  var reconciles = 0;
  var abandons = 0;
  @override
  Future<void> abandonSupplierInvoice(String batchUid) async {
    abandons++;
  }

  Map<String, Object?> get snapshot => {
    'status': canAbandon ? 'failed' : 'partial',
    'can_abandon': canAbandon,
    'accepted_documents': canAbandon ? 0 : 1,
    'total_documents': 2,
    'steps': [
      {
        'uid': 'physical-invoice-test',
        'kind': 'supply',
        'destination': 'Альфа',
        'state': canAbandon ? 'failed' : 'succeeded',
        if (!canAbandon) 'remote_id': 'receipt-id',
        'external_code': 'LZ-SUP-test',
        if (canAbandon) 'error_message': 'Недопустимое количество',
      },
      {
        'uid': 'physical-invoice-test-move-1',
        'kind': 'move',
        'destination': 'Бета',
        'state': canAbandon ? 'planned' : 'uncertain',
        'external_code': 'LZ-MOVE-test',
      },
    ],
  };
  @override
  Future<Map<String, Object?>?> supplierInvoiceStatus(String batchUid) async =>
      snapshot;
  @override
  Future<Map<String, Object?>> reconcileSupplierInvoiceStep(
    String batchUid,
  ) async {
    reconciles++;
    return {
      ...snapshot,
      'reconcile_message':
          'Документ пока не найден; повторная отправка запрещена.',
    };
  }
}

class _QuickCalendar extends _EmptyCalendarRepository {
  List<Map<String, Object?>>? saved;

  @override
  Future<int> createQuickRequest({
    required DateTime date,
    required String operationType,
    required int warehouseId,
    required List<Map<String, Object?>> items,
  }) async {
    saved = items;
    return 1;
  }
}

class _EmptyCalendarRepository extends CalendarRepository {
  _EmptyCalendarRepository() : super(database: AppDatabase());

  @override
  Future<List<Map<String, Object?>>> operationsForDate(DateTime date) async =>
      [];
}

class _ExportCalendarRepository extends _EmptyCalendarRepository {
  DateTime? exportedDate;
  String? exportedType;

  @override
  Future<List<Map<String, Object?>>> exportRowsForDate(
    DateTime date, {
    String? operationType,
  }) async {
    exportedDate = date;
    exportedType = operationType;
    return [];
  }
}

class _LinesCalendarRepository extends CalendarRepository {
  _LinesCalendarRepository(this.rows) : super(database: AppDatabase());

  final List<Map<String, Object?>> rows;

  @override
  Future<List<Map<String, Object?>>> operationsForDate(DateTime date) async =>
      rows;
}

class _EditableCalendarRepository extends _LinesCalendarRepository {
  _EditableCalendarRepository(super.rows);

  Set<int>? selected;
  DateTime? newDate;

  @override
  Future<void> changeRequestLines(
    Set<int> lineIds, {
    DateTime? date,
    int? supplierId,
    DateTime? expectedDate,
  }) async {
    selected = lineIds;
    newDate = date;
  }
}

class _StatusCalendarRepository extends _LinesCalendarRepository {
  _StatusCalendarRepository(super.rows);

  Completer<List<Map<String, Object?>>>? refresh;
  int? changedCard;

  @override
  Future<List<Map<String, Object?>>> operationsForDate(DateTime date) =>
      refresh?.future ?? super.operationsForDate(date);

  @override
  Future<void> updateSupplierCardStatus(int cardId, String status) async {
    changedCard = cardId;
    for (final row in rows) {
      if (row['supplier_card_id'] == cardId) row['request_status'] = status;
    }
    refresh = Completer<List<Map<String, Object?>>>();
  }
}

class _QuantityCalendarRepository extends _LinesCalendarRepository {
  _QuantityCalendarRepository(super.rows);
  int edits = 0;
  Map<String, Object?>? expected;
  DateTime? date;
  bool? acknowledged;
  bool fail = false;

  Future<void> changeRequestLineQuantity({
    required Map<String, Object?> expectedLine,
    required double displayQuantity,
    required DateTime expectedDate,
    bool acknowledgeSent = false,
  }) async {
    edits++;
    expected = expectedLine;
    date = expectedDate;
    acknowledged = acknowledgeSent;
    if (fail) throw StateError('Stale quantity');
    final row = rows.singleWhere(
      (r) => r['line_id'] == expectedLine['line_id'],
    );
    row['calendar_quantity'] = displayQuantity;
    row['quantity'] = displayQuantity;
  }
}

void main() {
  final now = DateTime(2026, 11, 19);
  testWidgets(
    'calendar warehouse and item form flat rows and localized amount',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: FullCalendarScreen(
            now: now,
            repository: _LinesCalendarRepository([
              {
                'operation_id': 1,
                'operation_type': 'purchase',
                'calendar_date': '2026-11-19',
                'supplier_card_id': 1,
                'supplier_calendar_date': '2026-11-19',
                'request_status': 'not_sent',
                'line_id': 1,
                'product_name_snapshot': 'Длинный товар',
                'supplier_name_snapshot': 'Поставщик UI',
                'supplier_id': 1,
                'product_moysklad_id_snapshot': 'u1',
                'quantity': 2.5,
                'calendar_quantity': 2.5,
                'calendar_uom_name_snapshot': 'кг',
                'uom_name_snapshot': 'кг',
                'warehouse_id': 1,
                'warehouse_name_snapshot': 'Склад UI',
              },
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Поставщик UI'));
      await tester.pumpAndSettle();
      final nested = find.byWidgetPredicate(
        (w) =>
            w is ExpansionTile &&
            w.title is Text &&
            (w.title as Text).data == 'Склад UI',
      );
      expect(tester.widget<ExpansionTile>(nested).shape, isA<Border>());
      await tester.tap(find.text('Склад UI'));
      await tester.pumpAndSettle();
      expect(find.text('2,5 кг'), findsOneWidget);
      expect(
        tester
            .widget<ListTile>(find.byKey(const ValueKey('request-line-1')))
            .shape,
        isA<Border>(),
      );
    },
  );

  testWidgets(
    'marking supplier sent preserves scroll during and after refresh',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final repository = _StatusCalendarRepository([
        for (var id = 1; id <= 24; id++)
          {
            'operation_id': id,
            'operation_type': 'purchase',
            'calendar_date': '2026-11-19',
            'supplier_card_id': id,
            'supplier_calendar_date': '2026-11-19',
            'request_status': 'not_sent',
            'line_id': id,
            'product_moysklad_id_snapshot': 'product-$id',
            'product_name_snapshot': 'Product $id',
            'supplier_id': id,
            'supplier_name_snapshot': 'Supplier $id',
            'quantity': 1,
            'calendar_quantity': 1,
            'uom_name_snapshot': 'kg',
            'warehouse_id': 1,
            'warehouse_name_snapshot': 'Warehouse',
          },
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: FullCalendarScreen(now: now, repository: repository),
        ),
      );
      await tester.pumpAndSettle();
      final scroll = find.byType(Scrollable).first;
      tester.state<ScrollableState>(scroll).position.jumpTo(800);
      await tester.pumpAndSettle();
      final menu = find.byType(PopupMenuButton<String>).hitTestable().first;
      final offset = tester.state<ScrollableState>(scroll).position.pixels;
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is PopupMenuItem<String> &&
              widget.value == 'not_confirmed',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(repository.changedCard, isNotNull);
      expect(find.byType(Scrollable), findsOneWidget);
      expect(tester.state<ScrollableState>(scroll).position.pixels, offset);
      repository.refresh!.complete(repository.rows);
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(scroll).position.pixels, offset);
      expect(
        repository.rows.singleWhere(
          (row) => row['supplier_card_id'] == repository.changedCard,
        )['request_status'],
        'not_confirmed',
      );
    },
  );

  testWidgets('calendar groups actions and moves selected products together', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = _EditableCalendarRepository([
      for (var id = 1; id <= 3; id++)
        {
          'operation_id': 1,
          'operation_type': 'purchase',
          'calendar_date': '2026-11-19',
          'supplier_card_id': 1,
          'supplier_calendar_date': '2026-11-19',
          'request_status': 'not_sent',
          'line_id': id,
          'product_moysklad_id_snapshot': 'product-$id',
          'product_name_snapshot': 'Товар $id',
          'supplier_id': 1,
          'supplier_name_snapshot': 'Поставщик',
          'supplier_phone': '+7 (999) 123-45-67',
          'quantity': 1,
          'calendar_quantity': 1,
          'uom_name_snapshot': 'шт',
          'warehouse_id': 1,
          'warehouse_name_snapshot': 'Склад 1',
        },
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: FullCalendarScreen(now: now, repository: repository),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Действия с записью'));
    await tester.pumpAndSettle();
    expect(find.text('Поделиться заявкой'), findsOneWidget);
    expect(find.text('Позвонить поставщику'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Поставщик'));
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(find.text('19.11')).dx,
      lessThan(tester.getCenter(find.text('Принять запись')).dx),
    );
    await tester.tap(find.text('Склад 1'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Товар 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Товар 2'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано товаров: 2'), findsOneWidget);
    await tester.tap(find.text('Изменить дату'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    final monday = find.descendant(of: dialog, matching: find.text('Пн'));
    final sunday = find.descendant(of: dialog, matching: find.text('Вс'));
    expect(tester.getCenter(monday).dx, lessThan(tester.getCenter(sunday).dx));
    await tester.tap(
      find.byKey(const ValueKey('calendar-picker-date-2026-11-20')),
    );
    await tester.pumpAndSettle();
    expect(repository.selected, {1, 2});
    expect(repository.newDate, DateTime(2026, 11, 20));
    expect(find.text('Выбрано товаров: 2'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Быстрая заявка требует количество до добавления товара', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = _QuickCalendar();
    await tester.pumpWidget(
      MaterialApp(
        home: FullCalendarScreen(
          now: now,
          repository: repository,
          referenceRepository: _QuickReferences(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar-add-request')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Му');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Добавить товар'));
    await tester.pumpAndSettle();
    final quantity = find.byType(TextFormField);
    expect(quantity, findsOneWidget);
    await tester.enterText(quantity, '0');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(find.text('Введите количество больше нуля'), findsOneWidget);
    await tester.tap(find.text('Отмена').last);
    await tester.pumpAndSettle();
    expect(find.text('В заявке: 1'), findsNothing);
    await tester.tap(find.text('Мука'));
    await tester.pumpAndSettle();
    await tester.enterText(quantity, '2,5');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(find.text('2,5 кг'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('quick-request-quantity-42')));
    await tester.pumpAndSettle();
    await tester.enterText(quantity, '3.75');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Создать'));
    await tester.pumpAndSettle();
    expect(repository.saved, [
      {'product_id': 42, 'quantity': 3.75},
    ]);
  });

  Future<void> pumpCalendar(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: FullCalendarScreen(
          now: now,
          repository: _EmptyCalendarRepository(),
        ),
      ),
    );
  }

  testWidgets(
    'receiving screen shows all lines and submits the record in one action',
    (tester) async {
      List<Map<String, Object?>>? submitted;
      final savedModes = <int, bool>{};
      await tester.pumpWidget(
        MaterialApp(
          home: ReceiveGoodsScreen(
            onUnitModeChanged: ({required lineId, required useBaseUnit}) async {
              savedModes[lineId] = useBaseUnit;
            },
            onConfirm: ({required items}) async {
              submitted = items;
              return {
                'status': 'accepted',
                'accepted_documents': 1,
                'total_documents': 1,
              };
            },
            lines: [
              {
                'id': 42,
                'organization_moysklad_id_snapshot': 'org',
                'supplier_moysklad_id': 'supplier',
                'product_moysklad_id_snapshot': 'product-42',
                'organization_name': 'ООО Организация',
                'supplier_name_snapshot': 'Поставщик',
                'product_name_snapshot': 'Крепёж',
                'quantity': 10,
                'calendar_quantity': 5,
                'calendar_uom_name_snapshot': 'пак',
                'uom_name_snapshot': 'кг',
                'conversion_factor_snapshot': 2,
                'purchase_price_snapshot': 10,
                'operation_type': 'purchase',
                'warehouse_name_snapshot': 'Основной склад',
                'warehouse_moysklad_id_snapshot': 'store-1',
                'receipt_status': 'not_accepted',
              },
              {
                'id': 43,
                'organization_moysklad_id_snapshot': 'org',
                'supplier_moysklad_id': 'supplier',
                'product_moysklad_id_snapshot': 'product-43',
                'organization_name': 'ООО Организация',
                'supplier_name_snapshot': 'Поставщик',
                'product_name_snapshot': 'Саморезы',
                'quantity': 10,
                'calendar_quantity': 10,
                'uom_name_snapshot': 'шт',
                'calendar_uom_name_snapshot': 'шт',
                'conversion_factor_snapshot': 1,
                'purchase_price_snapshot': 4,
                'operation_type': 'order',
                'warehouse_name_snapshot': 'Основной склад',
                'warehouse_moysklad_id_snapshot': 'store-1',
                'receipt_status': 'not_accepted',
              },
            ],
          ),
        ),
      );
      expect(find.text('Приёмка'), findsOneWidget);
      expect(
        find.text('Нельзя определить единицы приёмки'),
        findsNothing,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data)
            .join(' | '),
      );
      expect(find.text('Крепёж'), findsOneWidget);
      expect(find.text('5 пак'), findsOneWidget);
      expect(find.text('100,00 ₽'), findsOneWidget);
      final firstModeCheckbox = find.byKey(
        const ValueKey('receiving-base-unit-0'),
      );
      await tester.ensureVisible(firstModeCheckbox);
      await tester.pumpAndSettle();
      await tester.tap(firstModeCheckbox);
      await tester.pumpAndSettle();
      expect(find.text('10 кг'), findsOneWidget);
      expect(savedModes[42], isTrue);
      await tester.scrollUntilVisible(
        find.text('Саморезы'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Саморезы'), findsOneWidget);
      expect(find.text('10 шт'), findsOneWidget);
      expect(
        tester
            .widget<Checkbox>(
              find.byKey(const ValueKey('receiving-base-unit-1')),
            )
            .value,
        isFalse,
      );
      expect(find.text('40,00 ₽'), findsOneWidget);
      expect(find.text('Принять запись'), findsOneWidget);
      expect(find.text('Назад'), findsOneWidget);
      expect(find.text('Далее'), findsOneWidget);

      await tester.tap(find.text('Далее'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Назад'));
      await tester.pumpAndSettle();

      final amountText = find.text('100,00 ₽');
      await tester.ensureVisible(amountText);
      await tester.pumpAndSettle();
      final amountField = find
          .ancestor(of: amountText, matching: find.byType(InkWell))
          .first;
      tester.widget<InkWell>(amountField).onTap!();
      await tester.pump();
      final keyboard = tester.widget<QuantityKeyboard>(
        find.byType(QuantityKeyboard),
      );
      keyboard.controller.text = '123,45';
      keyboard.onChanged();
      await tester.pump();
      expect(find.text('123,45 ₽'), findsOneWidget);

      await tester.tap(find.text('Принять запись'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Принять'));
      await tester.pumpAndSettle();

      expect(submitted, hasLength(2));
      expect(submitted!.first['displayQuantity'], 10);
      expect(submitted!.first['totalAmountCents'], 12345);
      expect(submitted!.first.containsKey('totalAmount'), isFalse);
      expect(submitted!.first['useBaseUnit'], isTrue);
      expect(submitted!.last['displayQuantity'], 10);
      expect(submitted!.last['useBaseUnit'], isFalse);
    },
  );

  testWidgets('opens on the current week and selects today', (tester) async {
    await pumpCalendar(tester);
    await tester.pumpAndSettle();

    expect(find.text('16–22 ноября 2026'), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar-week-grid')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('calendar-date-2026-11-19')),
      findsOneWidget,
    );
    expect(find.text('Нет операций за этот день'), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar-export-excel')), findsOneWidget);
    final selectedDate = tester.getRect(
      find.byKey(const ValueKey('calendar-date-2026-11-19')),
    );
    final divider = tester.getRect(find.byType(Divider).first);
    expect(divider.top - selectedDate.bottom, greaterThanOrEqualTo(8));
  });

  testWidgets('export menu offers all and two independent operation types', (
    tester,
  ) async {
    await pumpCalendar(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar-export-excel')));
    await tester.pumpAndSettle();
    expect(find.text('Всё'), findsOneWidget);
    expect(find.text('Только заказы'), findsOneWidget);
    expect(find.text('Только закупка'), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(find.text('Только закупка'), findsNothing);
  });

  testWidgets('filtered export uses chosen calendar date, not today', (
    tester,
  ) async {
    final repository = _ExportCalendarRepository();
    await tester.pumpWidget(
      MaterialApp(
        home: FullCalendarScreen(now: now, repository: repository),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar-date-2026-11-18')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar-export-excel')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Только заказы'));
    await tester.pumpAndSettle();
    expect(repository.exportedDate, DateTime(2026, 11, 18));
    expect(repository.exportedType, 'order');
  });

  testWidgets('shows weekday headings and one compact week row by default', (
    tester,
  ) async {
    await pumpCalendar(tester);

    for (final label in ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'calendar-week-row-',
            ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('month view is available separately and can return to week', (
    tester,
  ) async {
    await pumpCalendar(tester);
    expect(find.byKey(const ValueKey('calendar-week-grid')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('calendar-view-toggle')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('calendar-month-grid')), findsOneWidget);
    expect(find.text('Ноябрь'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'calendar-week-row-',
            ),
      ),
      findsNWidgets(6),
    );

    await tester.tap(find.byKey(const ValueKey('calendar-view-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('calendar-week-grid')), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'calendar-week-row-',
            ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('selecting an adjacent-month date selects it and changes month', (
    tester,
  ) async {
    await pumpCalendar(tester);
    await tester.tap(find.byKey(const ValueKey('calendar-view-toggle')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('calendar-date-2026-12-01')));
    await tester.pumpAndSettle();

    expect(find.text('Декабрь'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('calendar-date-2026-12-01')),
      findsOneWidget,
    );
  });

  testWidgets(
    'swiping changes the visible week and moves the selected date by a week',
    (tester) async {
      await pumpCalendar(tester);

      await tester.drag(
        find.byKey(const ValueKey('calendar-week-grid')),
        const Offset(-400, 0),
      );
      await tester.pumpAndSettle();

      expect(find.text('23–29 ноября 2026'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('calendar-date-2026-11-26')),
        findsOneWidget,
      );
      await tester.drag(
        find.byKey(const ValueKey('calendar-week-grid')),
        const Offset(400, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('16–22 ноября 2026'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('calendar-date-2026-11-19')),
        findsOneWidget,
      );
    },
  );
  testWidgets('groups daily totals by configured supplier payment method', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: FullCalendarScreen(
          now: now,
          repository: _LinesCalendarRepository([
            {
              'operation_id': 10,
              'operation_type': 'purchase',
              'calendar_date': '2026-11-19',
              'supplier_card_id': null,
              'supplier_calendar_date': '2026-11-19',
              'line_id': 10,
              'receipt_status': 'not_accepted',
              'product_moysklad_id_snapshot': 'purchase-product',
              'product_name_snapshot': 'Товар закупки',
              'quantity': 2,
              'calendar_quantity': 2,
              'conversion_factor_snapshot': 2,
              'purchase_price_snapshot': 10,
              'payment_method_name': 'Наличные',
              'supplier_id': null,
              'supplier_name_snapshot': null,
              'warehouse_id': 1,
              'warehouse_name_snapshot': 'Склад 1',
            },
            {
              'operation_id': 11,
              'operation_type': 'order',
              'calendar_date': '2026-11-19',
              'supplier_card_id': null,
              'supplier_calendar_date': '2026-11-19',
              'line_id': 11,
              'receipt_status': 'not_accepted',
              'product_moysklad_id_snapshot': 'order-product',
              'product_name_snapshot': 'Товар заказа',
              'quantity': 3,
              'calendar_quantity': 3,
              'conversion_factor_snapshot': 1,
              'purchase_price_snapshot': 5,
              'payment_method_name': 'Карта',
              'supplier_id': null,
              'supplier_name_snapshot': null,
              'warehouse_id': 1,
              'warehouse_name_snapshot': 'Склад 1',
            },
          ]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('По способам оплаты'), findsOneWidget);
    final purchase = find.byKey(const ValueKey('calendar-total-purchase'));
    final order = find.byKey(const ValueKey('calendar-total-order'));
    expect(purchase, findsOneWidget);
    expect(order, findsOneWidget);
    expect(
      find.descendant(of: purchase, matching: find.text('Закупка')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: order, matching: find.text('Заказ')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: purchase, matching: find.text('Наличные')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: order, matching: find.text('Безналичные')),
      findsOneWidget,
    );
    expect(find.text('Наличные'), findsOneWidget);
    expect(find.text('20,00 ₽'), findsOneWidget);
    expect(find.text('Карта'), findsOneWidget);
    expect(find.text('15,00 ₽'), findsOneWidget);
  });

  testWidgets('keeps payment totals separate, unknown and missing explicit', (
    tester,
  ) async {
    Map<String, Object?> row(
      int id,
      String type,
      String? payment,
      num? price,
    ) => {
      'operation_id': id,
      'operation_type': type,
      'calendar_date': '2026-11-19',
      'supplier_calendar_date': '2026-11-19',
      'line_id': id,
      'receipt_status': 'not_accepted',
      'product_name_snapshot': 'Товар $id',
      'quantity': 1,
      'calendar_quantity': 1,
      'purchase_price_snapshot': price,
      'payment_method_name': payment,
      'warehouse_name_snapshot': 'Склад 1',
      'warehouse_id': 1,
    };
    await tester.pumpWidget(
      MaterialApp(
        home: FullCalendarScreen(
          now: now,
          repository: _LinesCalendarRepository([
            row(1, 'purchase', 'Наличные', 12),
            row(2, 'purchase', 'Безналичные', 5),
            row(3, 'purchase', 'Карта', 4),
            row(4, 'purchase', 'Взаимозачёт', 6),
            row(5, 'purchase', null, null),
            row(6, 'order', 'Наличные', 23),
            row(7, 'transfer', 'Наличные', 999),
          ]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final purchase = find.byKey(const ValueKey('calendar-total-purchase'));
    final order = find.byKey(const ValueKey('calendar-total-order'));
    Finder inSection(Finder section, String text) =>
        find.descendant(of: section, matching: find.text(text));
    expect(inSection(purchase, '12,00 ₽'), findsOneWidget);
    expect(inSection(purchase, '9,00 ₽'), findsOneWidget);
    expect(inSection(purchase, 'Карта'), findsOneWidget);
    expect(inSection(purchase, 'Взаимозачёт'), findsOneWidget);
    expect(inSection(purchase, 'Без способа оплаты'), findsOneWidget);
    expect(inSection(purchase, 'нет цены по 1 поз.'), findsOneWidget);
    expect(inSection(order, '23,00 ₽'), findsOneWidget);
    expect(inSection(order, '9,00 ₽'), findsNothing);
    expect(inSection(order, '999,00 ₽'), findsNothing);
  });

  testWidgets(
    'shows completed purchase without supplier without supplier-card actions',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: FullCalendarScreen(
            now: now,
            repository: _LinesCalendarRepository([
              {
                'operation_id': 1,
                'operation_type': 'purchase',
                'calendar_date': '2026-11-19',
                'supplier_card_id': null,
                'supplier_calendar_date': '2026-11-19',
                'request_status': null,
                'line_id': 1,
                'receipt_status': 'not_accepted',
                'receipt_task_uid': null,
                'product_moysklad_id_snapshot': 'product-1',
                'product_name_snapshot': 'Товар без поставщика',
                'quantity': 2,
                'calendar_quantity': 2,
                'uom_name_snapshot': 'шт',
                'calendar_uom_name_snapshot': 'шт',
                'supplier_id': null,
                'supplier_name_snapshot': null,
                'warehouse_id': 1,
                'warehouse_name_snapshot': 'Основной склад',
                'purchase_price_snapshot': null,
              },
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Без поставщика'), findsOneWidget);
      expect(find.byTooltip('Изменить дату поставки'), findsNothing);
      expect(find.byTooltip('Поделиться заявкой'), findsNothing);
      expect(find.text('Принять запись'), findsNothing);
    },
  );
  testWidgets(
    'receipt keyboard and actions fit a compact screen with long names',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.2)),
            child: Scaffold(
              body: ReceiveGoodsScreen(
                lines: [
                  {
                    'id': 77,
                    'supplier_name_snapshot': 'Очень длинное название поставщика для компактного экрана',
                    'product_name_snapshot': 'Очень длинное название товара с подробными характеристиками и размером',
                    'warehouse_name_snapshot': 'Очень длинное название центрального распределительного склада',
                    'warehouse_moysklad_id_snapshot': 'store-77',
                    'calendar_quantity': 120,
                    'quantity': 120,
                    'conversion_factor_snapshot': 1,
                    'uom_name_snapshot': 'шт',
                    'calendar_uom_name_snapshot': 'упаковка',
                    'purchase_price_snapshot': 999999999,
                    'operation_type': 'purchase',
                    'receipt_status': 'not_accepted',
                  },
                ],
                onConfirm: ({required items}) async => {'status': 'accepted'},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(QuantityKeyboard), findsOneWidget);
      expect(find.text('Принять запись'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'split supplier requests remain separate cards for one supplier and day',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: FullCalendarScreen(
            now: now,
            repository: _LinesCalendarRepository([
              {
                'operation_id': 71,
                'operation_uid': 'calendar-split-71',
                'operation_type': 'purchase',
                'calendar_date': '2026-11-19',
                'supplier_card_id': 701,
                'supplier_calendar_date': '2026-11-19',
                'request_status': 'not_sent',
                'line_id': 71,
                'receipt_status': 'not_accepted',
                'product_moysklad_id_snapshot': 'flour',
                'product_name_snapshot': 'Мука',
                'quantity': 150,
                'calendar_quantity': 3,
                'uom_name_snapshot': 'кг',
                'display_uom_name_snapshot': 'мешка',
                'calendar_uom_name_snapshot': 'мешка',
                'supplier_id': 7,
                'supplier_name_snapshot': 'Поставщик',
                'warehouse_id': 1,
                'warehouse_name_snapshot': 'Склад 1',
                'purchase_price_snapshot': null,
              },
              {
                'operation_id': 72,
                'operation_uid': 'calendar-split-72',
                'operation_type': 'order',
                'calendar_date': '2026-11-19',
                'supplier_card_id': 702,
                'supplier_calendar_date': '2026-11-19',
                'request_status': 'confirmed',
                'line_id': 72,
                'receipt_status': 'not_accepted',
                'product_moysklad_id_snapshot': 'sugar',
                'product_name_snapshot': 'Сахар',
                'quantity': 5,
                'calendar_quantity': 5,
                'uom_name_snapshot': 'кг',
                'calendar_uom_name_snapshot': 'кг',
                'supplier_id': 7,
                'supplier_name_snapshot': 'Поставщик',
                'warehouse_id': 2,
                'warehouse_name_snapshot': 'Склад 2',
                'purchase_price_snapshot': null,
              },
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Поставщик'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'supplier card title keeps supplier and item count on one line and clips its content',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: FullCalendarScreen(
            now: now,
            repository: _LinesCalendarRepository([
              {
                'operation_id': 51,
                'operation_type': 'purchase',
                'calendar_date': '2026-11-19',
                'supplier_card_id': 501,
                'supplier_calendar_date': '2026-11-19',
                'request_status': 'not_sent',
                'line_id': 51,
                'receipt_status': 'not_accepted',
                'product_moysklad_id_snapshot': 'flour',
                'product_name_snapshot': 'Мука',
                'quantity': 3,
                'calendar_quantity': 3,
                'uom_name_snapshot': 'мешка',
                'calendar_uom_name_snapshot': 'мешка',
                'supplier_id': 7,
                'supplier_name_snapshot': 'Поставщик',
                'warehouse_id': 1,
                'warehouse_name_snapshot': 'Основной склад',
                'purchase_price_snapshot': null,
              },
              {
                'operation_id': 51,
                'operation_type': 'purchase',
                'calendar_date': '2026-11-19',
                'supplier_card_id': 501,
                'supplier_calendar_date': '2026-11-19',
                'request_status': 'not_sent',
                'line_id': 52,
                'receipt_status': 'not_accepted',
                'product_moysklad_id_snapshot': 'sugar',
                'product_name_snapshot': 'Сахар',
                'quantity': 2,
                'calendar_quantity': 2,
                'uom_name_snapshot': 'кг',
                'calendar_uom_name_snapshot': 'кг',
                'supplier_id': 7,
                'supplier_name_snapshot': 'Поставщик',
                'warehouse_id': 1,
                'warehouse_name_snapshot': 'Основной склад',
                'purchase_price_snapshot': null,
              },
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Поставщик'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Основной склад'));
      await tester.pumpAndSettle();

      // Both the supplier total and its single warehouse have two positions.
      // Assert each counter in its own context, rather than expecting the
      // warehouse's previously malformed plural to differ from the total.
      final supplierCounters = find
          .ancestor(of: find.text('1 склад'), matching: find.byType(Wrap))
          .first;
      expect(
        find.descendant(of: supplierCounters, matching: find.text('2 позиции')),
        findsOneWidget,
      );
      final warehouseTile = tester.widget<ExpansionTile>(
        find
            .ancestor(
              of: find.text('Основной склад'),
              matching: find.byType(ExpansionTile),
            )
            .first,
      );
      expect((warehouseTile.subtitle as Text).data, '2 позиции');
      expect(find.text('3 мешка'), findsOneWidget);
      expect(find.text('Количество: 3 мешка'), findsNothing);
      final productTitle = find.text('Мука');
      final productCard = find
          .ancestor(of: productTitle, matching: find.byType(Card))
          .first;
      expect(
        tester.getRect(productTitle).left - tester.getRect(productCard).left,
        greaterThan(20),
      );
      final cards = tester.widgetList<Card>(find.byType(Card));
      expect(cards, isNotEmpty);
      expect(
        cards.every((card) => card.clipBehavior == Clip.antiAlias),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty receipt screen shows a safe empty state', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ReceiveGoodsScreen(
          lines: const [],
          onConfirm: ({required items}) async => {'status': 'accepted'},
        ),
      ),
    );

    expect(find.text('Приёмка'), findsOneWidget);
    expect(find.text('Нет позиций для приёмки'), findsOneWidget);
    expect(find.byType(QuantityKeyboard), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'calendar remains usable on a compact screen with large totals and text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.3)),
              child: Scaffold(
                body: FullCalendarScreen(
                  now: now,
                  repository: _LinesCalendarRepository([
                    {
                      'operation_id': 900,
                      'operation_type': 'purchase',
                      'calendar_date': '2026-11-19',
                      'supplier_card_id': null,
                      'supplier_calendar_date': '2026-11-19',
                      'line_id': 900,
                      'receipt_status': 'not_accepted',
                      'product_moysklad_id_snapshot': 'very-long-product-id',
                      'product_name_snapshot': 'Очень длинное наименование товара для проверки переполнения интерфейса',
                      'quantity': 1000000000,
                      'calendar_quantity': 1000000000,
                      'conversion_factor_snapshot': 1000000,
                      'purchase_price_snapshot': 1000000000,
                      'supplier_id': null,
                      'supplier_name_snapshot': 'Очень длинное наименование поставщика для узкого экрана',
                      'warehouse_id': 1,
                      'warehouse_name_snapshot': 'Основной склад',
                    },
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('calendar-add-request')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('calendar-week-grid')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('calendar-view-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar-month-grid')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'narrow enlarged calendar collapses payment breakdown but keeps estimate visible',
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
          home: FullCalendarScreen(
            now: now,
            repository: _LinesCalendarRepository([
              {
                'operation_id': 1,
                'operation_type': 'order',
                'calendar_date': '2026-11-19',
                'supplier_calendar_date': '2026-11-19',
                'line_id': 1,
                'receipt_status': 'not_accepted',
                'product_name_snapshot': 'Мука',
                'quantity': 2,
                'calendar_quantity': 2,
                'conversion_factor_snapshot': 1,
                'purchase_price_snapshot': 10,
                'payment_method_name': 'Способ один',
                'warehouse_id': 1,
                'warehouse_name_snapshot': 'Склад',
              },
              {
                'operation_id': 2,
                'operation_type': 'order',
                'calendar_date': '2026-11-19',
                'supplier_calendar_date': '2026-11-19',
                'line_id': 2,
                'receipt_status': 'not_accepted',
                'product_name_snapshot': 'Сахар',
                'quantity': 3,
                'calendar_quantity': 3,
                'conversion_factor_snapshot': 1,
                'purchase_price_snapshot': 5,
                'payment_method_name': 'Способ два',
                'warehouse_id': 1,
                'warehouse_name_snapshot': 'Склад',
              },
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('По способам оплаты'), findsOneWidget);
      expect(find.text('35,00 ₽'), findsOneWidget);
      expect(find.text('Способ один'), findsNothing);
      await tester.ensureVisible(find.text('По способам оплаты'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('По способам оплаты'));
      await tester.pumpAndSettle();
      expect(find.text('Способ один'), findsOneWidget);
      expect(find.text('Способ два'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('short narrow calendar keeps two operation totals compact', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Map<String, Object?> row(int id, String type, String? payment, int price) =>
        {
          'operation_id': id,
          'operation_type': type,
          'calendar_date': '2026-11-19',
          'supplier_calendar_date': '2026-11-19',
          'line_id': id,
          'receipt_status': 'not_accepted',
          'product_name_snapshot': 'Товар $id',
          'quantity': 1,
          'calendar_quantity': 1,
          'purchase_price_snapshot': price,
          'payment_method_name': payment,
          'warehouse_name_snapshot': 'Склад 1',
          'warehouse_id': 1,
        };
    await tester.pumpWidget(
      MaterialApp(
        home: FullCalendarScreen(
          now: now,
          repository: _LinesCalendarRepository([
            row(1, 'purchase', 'Наличные', 12),
            row(2, 'order', 'Карта', 23),
          ]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Закупка'), findsOneWidget);
    expect(find.text('Заказ'), findsOneWidget);
    expect(find.text('12,00 ₽'), findsOneWidget);
    expect(find.text('23,00 ₽'), findsOneWidget);
    expect(find.text('Наличные'), findsNothing);
    expect(find.text('Карта'), findsNothing);
    await tester.tap(find.text('По способам оплаты'));
    await tester.pumpAndSettle();
    expect(find.text('Наличные'), findsOneWidget);
    expect(find.text('Карта'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'physical invoice clones share one visible card, separate physical groups stay separate',
    (tester) async {
      Map<String, Object?> row(int id, String uid, String product) => {
        'operation_id': id,
        'operation_uid': uid,
        'operation_type': 'order',
        'calendar_date': '2026-11-19',
        'supplier_card_id': id,
        'supplier_calendar_date': '2026-11-19',
        'request_status': 'confirmed',
        'line_id': id,
        'receipt_status': 'not_accepted',
        'product_name_snapshot': product,
        'product_moysklad_id_snapshot': 'p$id',
        'quantity': 3,
        'calendar_quantity': 3,
        'uom_name_snapshot': 'кг',
        'calendar_uom_name_snapshot': 'кг',
        'supplier_id': 7,
        'supplier_name_snapshot': 'Поставщик',
        'warehouse_id': 1,
        'warehouse_name_snapshot': 'Склад',
      };
      await tester.pumpWidget(
        MaterialApp(
          home: FullCalendarScreen(
            now: now,
            repository: _LinesCalendarRepository([
              row(1, 'calendar-split-invoice-111-1', 'Мука'),
              row(2, 'calendar-split-invoice-111-2', 'Сахар'),
              row(3, 'calendar-split-invoice-222-3', 'Масло'),
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Поставщик'), findsNWidgets(2));
      expect(find.text('Отдельная накладная'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'partially completed invoice shows recovery and no new acceptance or split action',
    (tester) async {
      final references = _InvoiceReferences();
      await tester.pumpWidget(
        MaterialApp(
          home: FullCalendarScreen(
            now: now,
            referenceRepository: references,
            repository: _LinesCalendarRepository([
              {
                'operation_id': 1,
                'operation_uid': 'op',
                'operation_type': 'order',
                'calendar_date': '2026-11-19',
                'supplier_card_id': 1,
                'supplier_calendar_date': '2026-11-19',
                'request_status': 'confirmed',
                'line_id': 1,
                'receipt_status': 'uncertain',
                'receipt_task_uid': 'physical-invoice-test',
                'receipt_moysklad_id': 'receipt-id',
                'product_name_snapshot': 'Мука',
                'product_moysklad_id_snapshot': 'flour',
                'quantity': 3,
                'calendar_quantity': 3,
                'uom_name_snapshot': 'кг',
                'calendar_uom_name_snapshot': 'кг',
                'supplier_id': 7,
                'supplier_name_snapshot': 'Поставщик',
                'warehouse_id': 1,
                'warehouse_name_snapshot': 'Склад',
              },
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Приёмка создана · перемещения не завершены'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Действия с записью'));
      await tester.pumpAndSettle();
      expect(find.text('Разделить заявку'), findsNothing);
      expect(find.text('Удалить запись поставщика'), findsNothing);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      final tile = find.byKey(const PageStorageKey('request-7:2026-11-19'));
      await tester.ensureVisible(tile);
      await tester.tap(
        find
            .descendant(of: tile, matching: find.byIcon(Icons.expand_more))
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Принять запись'), findsNothing);
      await tester.ensureVisible(find.text('Статус накладной'));
      await tester.tap(find.text('Статус накладной'));
      await tester.pumpAndSettle();
      expect(find.text('Приёмка: Альфа'), findsOneWidget);
      expect(find.text('Перемещение: Бета'), findsOneWidget);
      expect(find.text('Повторить шаг'), findsNothing);
      expect(find.text('Сверить в МС'), findsOneWidget);
      expect(find.byTooltip('Копировать внешний код'), findsNWidgets(2));
      expect(find.text('Вернуть к редактированию'), findsNothing);
    },
  );
  testWidgets(
    'definitely rejected first supply can return to editing only after explicit confirmation',
    (tester) async {
      final references = _InvoiceReferences(canAbandon: true);
      await tester.pumpWidget(
        MaterialApp(
          home: FullCalendarScreen(
            now: now,
            referenceRepository: references,
            repository: _LinesCalendarRepository([
              {
                'operation_id': 1,
                'operation_uid': 'op',
                'operation_type': 'order',
                'calendar_date': '2026-11-19',
                'supplier_card_id': 1,
                'supplier_calendar_date': '2026-11-19',
                'request_status': 'confirmed',
                'line_id': 1,
                'receipt_status': 'uncertain',
                'receipt_task_uid': 'physical-invoice-test',
                'product_name_snapshot': 'Мука',
                'product_moysklad_id_snapshot': 'flour',
                'quantity': 3,
                'calendar_quantity': 3,
                'uom_name_snapshot': 'кг',
                'calendar_uom_name_snapshot': 'кг',
                'supplier_id': 7,
                'supplier_name_snapshot': 'Поставщик',
                'warehouse_id': 1,
                'warehouse_name_snapshot': 'Склад',
              },
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Приёмка в очереди или на сверке'), findsOneWidget);
      await tester.tap(find.byTooltip('Действия с записью'));
      await tester.pumpAndSettle();
      expect(find.text('Разделить заявку'), findsNothing);
      expect(find.text('Удалить запись поставщика'), findsNothing);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      final tile = find.byKey(const PageStorageKey('request-7:2026-11-19'));
      await tester.ensureVisible(tile);
      await tester.tap(
        find
            .descendant(of: tile, matching: find.byIcon(Icons.expand_more))
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Принять запись'), findsNothing);
      await tester.ensureVisible(find.text('Статус накладной'));
      await tester.tap(find.text('Статус накладной'));
      await tester.pumpAndSettle();
      expect(find.text('Недопустимое количество'), findsOneWidget);
      expect(find.text('Вернуть к редактированию'), findsOneWidget);
      await tester.ensureVisible(find.text('Вернуть к редактированию'));
      await tester.tap(find.text('Вернуть к редактированию'));
      await tester.pumpAndSettle();
      expect(references.abandons, 0);
      await tester.tap(find.text('Вернуть'));
      await tester.pumpAndSettle();
      expect(references.abandons, 1);
    },
  );
  Map<String, Object?> quantityRow({
    String status = 'not_sent',
    bool unassigned = false,
  }) => {
    'operation_id': 1,
    'operation_uid': 'op',
    'operation_type': 'order',
    'calendar_date': '2026-11-19',
    'supplier_calendar_date': '2026-11-19',
    'supplier_card_id': unassigned ? null : 1,
    'supplier_id': unassigned ? null : 7,
    'supplier_name_snapshot': unassigned ? null : 'Supplier',
    'request_status': status,
    'line_id': 1,
    'product_name_snapshot': 'Product',
    'product_moysklad_id_snapshot': 'product',
    'quantity': 3.0,
    'calendar_quantity': 3.0,
    'uom_name_snapshot': 'шт',
    'calendar_uom_name_snapshot': 'шт',
    'warehouse_id': 1,
    'warehouse_name_snapshot': 'Warehouse',
    'receipt_status': 'not_accepted',
    'purchase_price_snapshot': 10.0,
  };

  Future<void> openQuantityMenu(
    WidgetTester tester, {
    bool unassigned = false,
  }) async {
    final card = find.byKey(
      PageStorageKey('request-${unassigned ? 'null' : '7'}:2026-11-19'),
    );
    final arrow = find
        .descendant(of: card, matching: find.byIcon(Icons.expand_more))
        .first;
    await tester.ensureVisible(arrow);
    await tester.pumpAndSettle();
    await tester.tap(arrow);
    await tester.pumpAndSettle();
    final warehouse = find.text('Warehouse').last;
    await tester.ensureVisible(warehouse);
    await tester.tap(warehouse);
    await tester.pumpAndSettle();
    final action = find.byTooltip('Действия с товаром');
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'calendar quantity editor compact, invalid discrete amount and cancellation',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repo = _QuantityCalendarRepository([quantityRow()]);
      await tester.pumpWidget(
        MaterialApp(
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(1.6)),
            child: child!,
          ),
          home: FullCalendarScreen(now: now, repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await openQuantityMenu(tester);
      final menu = find.text('Изменить количество');
      expect(menu, findsOneWidget);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(320, 640);
      await tester.pumpAndSettle();
      final editor = find.byKey(const ValueKey('request-quantity-editor'));
      expect(editor, findsOneWidget);
      expect(tester.widget<TextField>(editor).controller!.text, '3');
      expect(tester.takeException(), isNull);
      await tester.enterText(editor, '1,5');
      await tester.pumpAndSettle();
      final save = find.byKey(const ValueKey('request-quantity-save'));
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.tap(find.text('Отмена').last);
      await tester.pumpAndSettle();
      expect(repo.edits, 0);
      expect(repo.rows.single['quantity'], 3);
    },
  );

  testWidgets('calendar quantity editor sent warning, save and stale error', (
    tester,
  ) async {
    final repo = _QuantityCalendarRepository([
      quantityRow(status: 'confirmed'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: FullCalendarScreen(now: now, repository: repo),
      ),
    );
    await tester.pumpAndSettle();
    await openQuantityMenu(tester);
    await tester.tap(find.text('Изменить количество'));
    await tester.pumpAndSettle();
    expect(find.textContaining('сообщите поставщику'), findsOneWidget);
    final editor = find.byKey(const ValueKey('request-quantity-editor'));
    await tester.enterText(editor, '5');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('request-quantity-save')));
    await tester.pumpAndSettle();
    expect(repo.edits, 1);
    expect(repo.acknowledged, isTrue);
    expect(repo.date, now);
    expect(repo.rows.single['request_status'], 'confirmed');
    expect(repo.rows.single['quantity'], 5);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    final action = find.byTooltip('Действия с товаром');
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Изменить количество'));
    await tester.pumpAndSettle();
    repo.fail = true;
    await tester.enterText(editor, '6');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('request-quantity-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Stale quantity'), findsOneWidget);
    expect(repo.rows.single['quantity'], 5);
  });
  testWidgets(
    'calendar quantity editor hidden for receipt draft but available without supplier',
    (tester) async {
      final repo = _QuantityCalendarRepository([
        quantityRow()..['receipt_amount'] = 1.0,
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: FullCalendarScreen(now: now, repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await openQuantityMenu(tester);
      expect(find.text('Изменить количество'), findsNothing);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      final other = _QuantityCalendarRepository([
        quantityRow(unassigned: true),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: FullCalendarScreen(
            key: const ValueKey('unassigned'),
            now: now,
            repository: other,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openQuantityMenu(tester, unassigned: true);
      expect(find.text('Изменить количество'), findsOneWidget);
      await tester.tap(find.text('Изменить количество'));
      await tester.pumpAndSettle();
      expect(find.textContaining('сообщите поставщику'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('request-quantity-editor')),
        '4',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('request-quantity-save')));
      await tester.pumpAndSettle();
      expect(other.edits, 1);
      expect(other.acknowledged, isFalse);
    },
  );
  testWidgets(
    'calendar planned estimate uses authoritative base quantities and excludes unknown prices',
    (tester) async {
      final baseFallback = quantityRow()..['conversion_factor_snapshot'] = 9.0;
      final custom = quantityRow()
        ..addAll({
          'line_id': 2,
          'quantity': 6.0,
          'calendar_quantity': 3.0,
          'calendar_uom_name_snapshot': 'pack',
          'conversion_factor_snapshot': 2.0,
          'purchase_price_snapshot': 5.0,
        });
      final missing = [null, double.nan, -1.0, double.maxFinite];
      final rows = [
        baseFallback,
        custom,
        for (var i = 0; i < missing.length; i++)
          quantityRow()
            ..addAll({'line_id': 3 + i, 'purchase_price_snapshot': missing[i]}),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: FullCalendarScreen(
            now: now,
            repository: _QuantityCalendarRepository(rows),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('60,00 ₽ + 4 поз. без цен'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
