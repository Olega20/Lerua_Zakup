import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/app/app.dart';
import 'package:lerua_zakup/app/app_sqlite_activity_bar.dart';
import 'package:lerua_zakup/features/calendar/presentation/full_calendar_screen.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/storage/preferences_store.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _SmokePreferencesStore implements PreferencesStore {
  ThemeMode? theme;
  int? seedColor;
  String? employeeNumber;

  @override
  Future<ThemeMode?> readTheme() async => theme;

  @override
  Future<void> writeTheme(ThemeMode mode) async => theme = mode;

  @override
  Future<int?> readSeedColor() async => seedColor;

  @override
  Future<void> writeSeedColor(int argb) async => seedColor = argb;

  @override
  Future<String?> readEmployeeNumber() async => employeeNumber;

  @override
  Future<void> writeEmployeeNumber(String value) async =>
      employeeNumber = value;

  @override
  Future<int?> readDefaultSmsSubscriptionId() async => null;
  @override
  Future<int?> readDefaultSmsSlotIndex() async => null;
  @override
  Future<String?> readDefaultSmsLabel() async => null;
  @override
  Future<void> writeDefaultSmsSubscription({
    required int subscriptionId,
    required int slotIndex,
    required String label,
  }) async {}

  @override
  Future<void> clearUserPreferences() async {
    theme = null;
    seedColor = null;
    employeeNumber = null;
  }
}

class _SmokeSecureTokenStore implements SecureTokenStore {
  String? token;

  @override
  Future<String?> readToken() async => token;

  @override
  Future<void> writeToken(String value) async => token = value;

  @override
  Future<void> deleteToken() async => token = null;
}

class _EmptyCalendarRepository extends CalendarRepository {
  _EmptyCalendarRepository() : super(database: AppDatabase());

  @override
  Future<List<Map<String, Object?>>> operationsForDate(DateTime date) async =>
      [];
}

CalendarRepository _testCalendarRepository() => _EmptyCalendarRepository();

AppDatabase _testAppDatabase() => AppDatabase(
  databaseFactory: databaseFactoryFfi,
  databasePath: inMemoryDatabasePath,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets('offline app smoke flow and theme persistence', (tester) async {
    SharedPreferences.setMockInitialValues({
      'notification_permission_requested': true,
    });
    final preferences = _SmokePreferencesStore();
    final repository = SettingsRepository(
      preferencesStore: preferences,
      secureTokenStore: _SmokeSecureTokenStore(),
    );

    await tester.pumpWidget(
      LeruaZakupApp(
        startApiTaskDispatcher: false,
        appDatabase: _testAppDatabase(),
        calendarRepository: _testCalendarRepository(),
        settingsRepository: repository,
        appVersionOverride: '1.0.0+1',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Закупка'), findsOneWidget);
    expect(find.text('Заказ'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('connectivity-indicator')),
      findsOneWidget,
    );

    await tester.tap(find.text('Заказ'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Новый заказ'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Перемещение'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Новое перемещение'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Настройки'));
    await tester.tap(find.text('Настройки'));
    await tester.pumpAndSettle();
    expect(find.text('Тема оформления'), findsOneWidget);
    await tester.tap(find.text('Тёмная'));
    await tester.pumpAndSettle();
    expect(preferences.theme, ThemeMode.dark);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Закупка'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('expand-calendar')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('calendar-week-grid')), findsOneWidget);
    expect(find.text('Нет операций за этот день'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('calendar-view-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('calendar-month-grid')), findsOneWidget);
    await tester.tap(find.text('15').first);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Нет операций за этот день'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Настройки'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      LeruaZakupApp(
        appDatabase: _testAppDatabase(),
        startApiTaskDispatcher: false,
        settingsRepository: repository,
        appVersionOverride: '1.0.0+1',
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );
    expect(find.text('Закупка'), findsOneWidget);
  });

  testWidgets('receipt uses the top inset once below the SQLite bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 48, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 24);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    SharedPreferences.setMockInitialValues({
      'notification_permission_requested': true,
    });
    final database = _testAppDatabase();
    await tester.pumpWidget(
      LeruaZakupApp(
        startApiTaskDispatcher: false,
        appDatabase: database,
        calendarRepository: _testCalendarRepository(),
        settingsRepository: SettingsRepository(
          preferencesStore: _SmokePreferencesStore(),
          secureTokenStore: _SmokeSecureTokenStore(),
        ),
        appVersionOverride: '1.0.0+1',
      ),
    );
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ReceiveGoodsScreen(
          lines: const [
            {
              'id': 1,
              'supplier_name_snapshot': 'Supplier',
              'product_name_snapshot': 'Receipt product',
              'warehouse_name_snapshot': 'Warehouse',
              'warehouse_moysklad_id_snapshot': 'w',
              'quantity': 1,
              'calendar_quantity': 1,
              'conversion_factor_snapshot': 1,
              'calendar_uom_name_snapshot': 'kg',
              'uom_name_snapshot': 'kg',
              'purchase_price_snapshot': 100.0,
              'operation_type': 'purchase',
            },
          ],
          onConfirm: ({required items}) async => {'status': 'accepted'},
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bar = tester.getRect(find.byType(AppSqliteActivityBar));
    final appBar = tester.getRect(find.byType(AppBar));
    expect(bar.top, 48);
    expect(appBar.top, bar.bottom);
    expect(
      appBar.height,
      kToolbarHeight,
      reason: 'The activity bar already consumes the status bar inset.',
    );
    expect(
      tester.getRect(find.text('Receipt product')).bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(ListView)).bottom),
    );
    expect(tester.takeException(), isNull);
  });
}
