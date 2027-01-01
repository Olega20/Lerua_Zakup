import '../../mock_voice.dart';

import 'package:lerua_zakup/features/order/presentation/order_screens.dart';
import 'package:lerua_zakup/features/transfer/presentation/transfer_screens.dart';
import 'package:lerua_zakup/features/purchase/presentation/purchase_screens.dart';
import 'package:lerua_zakup/features/references/presentation/inventory_screens.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/app/app.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:lerua_zakup/core/storage/preferences_store.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/settings/data/settings_repository.dart';
import 'package:lerua_zakup/features/warehouse_log/data/warehouse_log_repository.dart';
import 'package:lerua_zakup/features/warehouse_log/data/warehouse_log_storage.dart';
import 'package:lerua_zakup/features/warehouse_log/domain/warehouse_log_entry.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Preferences implements PreferencesStore {
  @override
  Future<ThemeMode?> readTheme() async => null;
  @override
  Future<void> writeTheme(ThemeMode mode) async {}
  @override
  Future<int?> readSeedColor() async => null;
  @override
  Future<void> writeSeedColor(int argb) async {}
  @override
  Future<String?> readEmployeeNumber() async => null;
  @override
  Future<void> writeEmployeeNumber(String value) async {}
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
  Future<void> clearUserPreferences() async {}
}

class _SecureStore implements SecureTokenStore {
  @override
  Future<String?> readToken() async => null;
  @override
  Future<void> writeToken(String token) async {}
  @override
  Future<void> deleteToken() async {}
}

class _TestWarehouseLogStorage implements WarehouseLogStorage {
  final entries = <WarehouseLogEntry>[];

  @override
  Future<void> insert(WarehouseLogEntry entry, {required int limit}) async {
    entries.insert(0, entry);
    if (entries.length > limit) entries.removeRange(limit, entries.length);
  }

  @override
  Future<List<WarehouseLogEntry>> latest({required int limit}) async =>
      entries.take(limit).toList();

  @override
  Future<void> clear() async => entries.clear();
}

class _EmptyCalendarRepository extends CalendarRepository {
  _EmptyCalendarRepository() : super(database: AppDatabase());

  @override
  Future<List<Map<String, Object?>>> operationsForDate(DateTime date) async =>
      [];
}

AppDatabase _testAppDatabase() => AppDatabase(
  databaseFactory: databaseFactoryFfi,
  databasePath: inMemoryDatabasePath,
);

SettingsRepository _testRepository() => SettingsRepository(
  preferencesStore: _Preferences(),
  secureTokenStore: _SecureStore(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  testWidgets('cancel confirmation leaves microphone off', (tester) async {
    await tester.pumpWidget(
      LeruaZakupApp(
        appDatabase: _testAppDatabase(),
        calendarRepository: _EmptyCalendarRepository(),
        settingsRepository: _testRepository(),
      ),
    );
    await tester.tap(find.byIcon(Icons.mic_none));
    await tester.pumpAndSettle();
    expect(find.textContaining('свёрнуто'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.mic_none), findsOneWidget);
    expect(find.byIcon(Icons.mic_off), findsNothing);
  });
  for (final verb in ['', 'Открой ', 'Открыть ', 'Откройте ']) {
    for (final (label, destination) in [
      ('закупку', PurchaseHomeScreen),
      ('заказ', OrderHomeScreen),
      ('перемещение', TransferHomeScreen),
      ('инвентаризацию', InventoryHomeScreen),
    ]) {
      testWidgets('voice from main menu $verb$label', (tester) async {
        await tester.pumpWidget(
          LeruaZakupApp(
            appDatabase: _testAppDatabase(),
            settingsRepository: _testRepository(),
            calendarRepository: _EmptyCalendarRepository(),
            appVersionOverride: '1.0.0+1',
          ),
        );
        final mic = MockVoice();
        await mic.start(
          enable: () async {
            await tester.tap(find.byIcon(Icons.mic_none));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Включить'));
            await tester.pumpAndSettle();
          },
        );
        await tester.pump();
        expect(find.byIcon(Icons.mic_off), findsOneWidget);
        await mic.event('final', '$verb$label.');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(destination), findsOneWidget);
        await tester.tap(find.byIcon(Icons.mic_off));
        await tester.pump();
        expect(find.byIcon(Icons.mic_off), findsNothing);
      });
    }
  }
  testWidgets(
    'remaining placeholder business button shows the exact development message',
    (tester) async {
      await tester.pumpWidget(const LeruaZakupApp());

      for (final label in ['Прочие действия']) {
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.pumpAndSettle();
        expect(find.text('Актуальные товары МойСклад'), findsOneWidget);
      }
    },
  );

  testWidgets('Other actions opens the diagnostic warehouse journal', (
    tester,
  ) async {
    await tester.pumpWidget(
      LeruaZakupApp(
        appDatabase: _testAppDatabase(),
        calendarRepository: _EmptyCalendarRepository(),
        settingsRepository: _testRepository(),
        warehouseLogRepository: WarehouseLogRepository(
          storage: _TestWarehouseLogStorage(),
        ),
        appVersionOverride: '1.0.0+1',
      ),
    );

    await tester.tap(find.text('Прочие действия'));
    await tester.pumpAndSettle();

    expect(find.text('Журнал склада'), findsOneWidget);
    await tester.tap(find.text('Журнал склада'));
    await tester.pumpAndSettle();
    expect(find.text('Журнал пока пуст'), findsOneWidget);
  });

  testWidgets('calendar button opens full calendar and back returns to Home', (
    tester,
  ) async {
    await tester.pumpWidget(
      LeruaZakupApp(
        appDatabase: _testAppDatabase(),
        calendarRepository: _EmptyCalendarRepository(),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('expand-calendar')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('План на '), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar-week-grid')), findsOneWidget);
    expect(find.text('Нет операций за этот день'), findsOneWidget);

    await tester.tap(find.byTooltip('Назад'));
    await tester.pumpAndSettle();
    expect(find.text('Закупка'), findsOneWidget);
  });
}
