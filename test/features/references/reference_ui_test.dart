import '../../mock_voice.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:lerua_zakup/features/calendar/presentation/full_calendar_screen.dart';
import 'package:lerua_zakup/features/calendar/presentation/supplier_invoice_split_dialog.dart';
import 'package:lerua_zakup/features/references/data/reference_data_repository.dart';
import 'package:lerua_zakup/features/references/presentation/reference_screens.dart';
import 'package:lerua_zakup/features/references/presentation/product_inventory_screens.dart';

final auditNow = DateTime(2026, 12, 25);

class _CalendarUiRepository extends CalendarRepository {
  _CalendarUiRepository() : super(database: AppDatabase());
  String? selectedStatus;
  Map<int, double>? splitSelection;
  List<int>? splitGroup;
  @override
  Future<int> splitSupplierInvoice({
    required int supplierId,
    required DateTime date,
    required List<int> groupLineIds,
    required Map<int, double> selectedDisplayQuantities,
    Map<int, double>? expectedDisplayQuantities,
    List<Map<String, Object?>>? expectedLines,
  }) async {
    splitSelection = selectedDisplayQuantities;
    splitGroup = groupLineIds;
    return 99;
  }

  @override
  Future<void> updateSupplierCardStatus(int id, String status) async {
    selectedStatus = status;
  }

  @override
  Future<List<Map<String, Object?>>> operationsForDate(DateTime date) async => [
    for (var i = 0; i < 4; i++)
      {
        'operation_id': 1,
        'operation_type': 'purchase',
        'calendar_date': '2026-12-25',
        'supplier_card_id': 1,
        'supplier_calendar_date': '2026-12-25',
        'request_status': selectedStatus ?? 'not_sent',
        'line_id': i + 1,
        'product_moysklad_id_snapshot': 'test-$i',
        'product_name_snapshot': [
          'Молоко ультрапастеризованное для приготовления капучино',
          'Сливки кондитерские 33%',
          'Мука пшеничная высшего сорта',
          'Сыр творожный сливочный',
        ][i],
        'supplier_id': 1,
        'supplier_name_snapshot':
            'Поставщик продуктов для кондитерского производства',
        'quantity': 3,
        'calendar_quantity': 3,
        'uom_name_snapshot': 'кг',
        'warehouse_id': i < 2 ? 1 : 2,
        'warehouse_name_snapshot': i < 2 ? 'Линейная 2К2' : 'Линейная 2Ф',
        'purchase_price_snapshot': 495.25,
      },
    {
      'operation_id': 2,
      'operation_type': 'order',
      'calendar_date': '2026-12-25',
      'supplier_card_id': 2,
      'supplier_calendar_date': '2026-12-25',
      'request_status': 'confirmed',
      'line_id': 5,
      'product_moysklad_id_snapshot': 'test-5',
      'product_name_snapshot': 'Кофе зерновой',
      'supplier_id': 2,
      'supplier_name_snapshot': 'Поставщик кофе',
      'quantity': 12,
      'calendar_quantity': 12,
      'uom_name_snapshot': 'кг',
      'warehouse_id': 1,
      'warehouse_name_snapshot': 'Линейная 2К2',
      'purchase_price_snapshot': 1500,
    },
  ];
}

class _ReferenceUiRepository extends Fake implements ReferenceDataRepository {
  bool failProducts = false, failSuppliers = false, failSearch = false;
  @override
  Future<List<Map<String, Object?>>> products({
    String search = '',
    String? status,
    String? operationFilter,
    bool archived = false,
    String? warehouseMoyskladId,
  }) async => failProducts
      ? throw StateError('unavailable')
      : [
              {
                'id': 1,
                'name':
                    'Молоко ультрапастеризованное для приготовления капучино',
                'uom_name': 'л',
                'relevance_status': 'unassigned',
                'is_purchase': 1,
                'is_order': 1,
                'is_transfer': 0,
                'supplier_name':
                    'Поставщик продуктов для кондитерского производства',
              },
              {
                'id': 2,
                'name': 'Сливки кондитерские 33%',
                'uom_name': 'кг',
                'relevance_status': 'unassigned',
                'is_purchase': 1,
                'is_order': 0,
                'is_transfer': 1,
                'supplier_name': 'Поставщик молочных продуктов',
              },
              {
                'id': 3,
                'name': 'Сыр творожный сливочный',
                'uom_name': 'кг',
                'relevance_status': 'relevant',
                'is_purchase': 1,
                'is_order': 0,
                'is_transfer': 1,
              },
            ]
            .where((p) => status == null || p['relevance_status'] == status)
            .toList()
            .cast<Map<String, Object?>>();
  @override
  Future<List<Map<String, Object?>>> productWarehouseOverview(
    Iterable<int> ids,
  ) async => [
    for (final id in ids)
      {
        'product_id': id,
        'warehouse_name': 'Линейная 2К2',
        'location_name': 'Холодильник',
        'stock': 12.5,
      },
  ];
  @override
  Future<Map<String, int>> productCounts() async => {
    'unassigned': 2,
    'relevant': 1,
    'irrelevant': 0,
  };
  @override
  Future<DateTime?> lastProductSync() async => DateTime(2026, 12, 25, 11, 45);
  @override
  Future<int> consumeUnarchivedProductCount() async => 0;
  @override
  Future<List<Map<String, Object?>>> suppliers({
    String search = '',
    String status = 'current',
  }) async => failSuppliers
      ? throw StateError('unavailable')
      : status == 'current'
      ? [
          {
            'id': 1,
            'name': 'Поставщик продуктов для кондитерского производства',
            'moysklad_id': 's1',
            'phone': '+7 900 000 00 01',
            'organization_name': 'Кондитерский цех',
            'preferred_contact_method': 'telegram',
          },
          {
            'id': 2,
            'name': 'Поставщик молочных продуктов и сливок',
            'moysklad_id': 's2',
          },
          {
            'id': 3,
            'name': 'Кофе и чай',
            'moysklad_id': 's3',
            'phone': '+7 900 000 00 02',
            'organization_name': 'Кондитерский цех',
          },
        ]
      : [];
  @override
  Future<List<Map<String, dynamic>>> searchSuppliers(String q) async =>
      failSearch ? throw StateError('unavailable') : [];
}

class _SequenceUiRepository extends _ReferenceUiRepository {
  @override
  Future<List<Map<String, Object?>>> productStorageAssignments(
    int productId,
  ) async => [];
  @override
  Future<Map<String, Object?>?> productSupplier(int productId) async => null;
}

void main() {
  Future<void> show(
    WidgetTester tester,
    Widget screen, {
    double scale = 1,
  }) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: screen,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'voice previous stays inside product sequence including first item',
    (tester) async {
      final repo = _SequenceUiRepository();
      await show(
        tester,
        ProductSequenceScreen(
          repository: repo,
          items: const [
            {'id': 1, 'name': 'Alpha'},
            {'id': 2, 'name': 'Beta'},
          ],
          index: 1,
        ),
      );
      final mic = MockVoice();
      await mic.start();
      expect(find.text('Beta'), findsOneWidget);
      await mic.event('final', 'вернуть', 1);
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsOneWidget);
      await mic.event('final', 'верни', 2);
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsOneWidget);
    },
  );

  testWidgets('calendar statuses are readable and still open the status menu', (
    tester,
  ) async {
    final repo = _CalendarUiRepository();
    await show(
      tester,
      FullCalendarScreen(
        now: auditNow,
        repository: repo,
        referenceRepository: _ReferenceUiRepository(),
      ),
    );
    expect(find.text('Не отправлена'), findsOneWidget);
    expect(find.text('Подтверждена'), findsOneWidget);
    expect(
      find.widgetWithText(FilledButton, 'Добавить заявку'),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Изменить статус заявки').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Не подтверждена').last);
    await tester.pumpAndSettle();
    expect(repo.selectedStatus, 'not_confirmed');
    expect(find.text('Не подтверждена'), findsOneWidget);
  });
  testWidgets('split request remains in actions and requires confirmation', (
    tester,
  ) async {
    final repo = _CalendarUiRepository();
    await show(
      tester,
      FullCalendarScreen(
        now: auditNow,
        repository: repo,
        referenceRepository: _ReferenceUiRepository(),
      ),
    );
    await tester.tap(find.byTooltip('Действия с записью').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Разделить заявку'));
    await tester.pumpAndSettle();
    expect(find.byType(SupplierInvoiceSplitDialog), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Разделить'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(find.byType(SupplierInvoiceSplitDialog), findsNothing);
    expect(repo.splitSelection, isNull);
    await tester.tap(find.byTooltip('Действия с записью').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Разделить заявку'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('invoice-split-line-1')),
    );
    await tester.tap(find.byKey(const ValueKey('invoice-split-line-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Разделить'));
    await tester.pumpAndSettle();
    expect(repo.splitSelection, {1: 3.0});
    expect(repo.splitGroup, [1, 2, 3, 4]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'catalog avoids repeated disabled status tags and enlarges filter layout',
    (tester) async {
      await show(
        tester,
        ProductCatalogScreen(repository: _ReferenceUiRepository()),
        scale: 1.6,
      );
      expect(find.text('Товары'), findsOneWidget);
      expect(find.text('Нераспределённые'), findsOneWidget);
      expect(find.byType(FilterChip), findsNothing);
      final filters = find.byType(DropdownButtonFormField<String?>);
      expect(filters, findsNWidgets(2));
      expect(
        tester.getRect(filters.at(1)).top,
        greaterThan(tester.getRect(filters.first).bottom),
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('supplier list describes empty groups and empty search', (
    tester,
  ) async {
    await show(tester, SuppliersScreen(repository: _ReferenceUiRepository()));
    await tester.tap(find.text('Прочие'));
    await tester.pumpAndSettle();
    expect(find.text('Нет прочих поставщиков'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'zz');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.text('Поставщики не найдены'), findsOneWidget);
  });
  testWidgets(
    'local suppliers are searchable by reordered parts even during remote failure',
    (tester) async {
      final repo = _ReferenceUiRepository()..failSearch = true;
      await show(tester, SuppliersScreen(repository: repo));
      await tester.enterText(find.byType(TextField), 'ча коф');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('Кофе и чай'), findsOneWidget);
      expect(find.text('Не удалось выполнить поиск'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(find.text('Актуальные'), findsOneWidget);
    },
  );
  testWidgets(
    'supplier picker also matches prefixes and retains the exact local supplier id',
    (tester) async {
      final repo = _ReferenceUiRepository()..failSearch = true;
      await show(
        tester,
        SupplierPickerDialog(repository: repo, showLocalSuppliers: true),
      );
      await tester.enterText(find.byType(TextField), 'ча коф');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('Кофе и чай'), findsOneWidget);
      expect(
        find.text('Поставщик продуктов для кондитерского производства'),
        findsNothing,
      );
    },
  );
  testWidgets('catalog failure is not empty and can be retried', (
    tester,
  ) async {
    final repo = _ReferenceUiRepository()..failProducts = true;
    await show(tester, ProductCatalogScreen(repository: repo));
    expect(find.text('Не удалось загрузить товары'), findsOneWidget);
    expect(find.text('Товаров нет'), findsNothing);
    repo.failProducts = false;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(
      find.text('Молоко ультрапастеризованное для приготовления капучино'),
      findsOneWidget,
    );
  });
  testWidgets(
    'supplier local and search failures have retry state rather than no matches',
    (tester) async {
      final repo = _ReferenceUiRepository()..failSuppliers = true;
      await show(tester, SuppliersScreen(repository: repo));
      expect(find.text('Не удалось загрузить поставщиков'), findsOneWidget);
      repo.failSuppliers = false;
      await tester.tap(find.text('Повторить'));
      await tester.pumpAndSettle();
      expect(find.text('Кофе и чай'), findsOneWidget);
      repo.failSearch = true;
      await tester.enterText(find.byType(TextField), 'xx');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('Не удалось выполнить поиск'), findsOneWidget);
      expect(find.text('Поставщики не найдены'), findsNothing);
      repo.failSearch = false;
      await tester.tap(find.text('Повторить'));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('Поставщики не найдены'), findsOneWidget);
    },
  );
}
