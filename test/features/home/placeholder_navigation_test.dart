import '../../mock_voice.dart';

import 'package:flutter/services.dart';

import 'package:lerua_zakup/core/voice.dart';
import 'package:lerua_zakup/core/widgets/custom_units.dart';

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
  testWidgets(
    'compound voice purchase from home writes only local scoped draft',
    (tester) async {
      const connectivity = MethodChannel('lerua_zakup/connectivity');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        connectivity,
        (_) async => null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          connectivity,
          null,
        ),
      );
      final database = (await tester.runAsync(() async => _testAppDatabase()))!;
      await tester.runAsync(() async {
        final db = await database.database;
        final wh = await db.insert('warehouses', {
          'moysklad_id': 'w',
          'name': 'Линейная 2Ф',
        });
        final location = await db.insert('storage_locations', {
          'warehouse_id': wh,
          'name': 'Холодильник',
          'created_at': 1,
          'updated_at': 1,
        });
        for (final name in ['Помидоры черри', 'Помидор']) {
          final product = await db.insert('products', {
            'moysklad_id': name,
            'name': name,
            'kind': 'product',
            'uom_name': 'кг',
            'is_purchase': 1,
            'relevance_status': 'relevant',
          });
          await db.insert('product_storage_assignments', {
            'product_id': product,
            'warehouse_id': wh,
            'storage_location_id': location,
            'assigned_at': 1,
          });
          if (name.endsWith('черри')) {
            await CustomUnitsRepository(
              database: database,
            ).saveForProduct(productId: product, name: 'пак', baseQuantity: 4);
          }
        }
      });
      await tester.pumpWidget(
        LeruaZakupApp(
          appDatabase: database,
          settingsRepository: _testRepository(),
          calendarRepository: _EmptyCalendarRepository(),
          appVersionOverride: '1.2.70+85',
        ),
      );
      final mic = MockVoice();
      await mic.start(
        enable: () async {
          await tester.tap(find.byType(VoiceButton));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Включить'));
          await tester.pumpAndSettle();
        },
      );
      Future<void> wait({int rounds = 8, bool Function()? until}) async {
        for (var i = 0; i < rounds; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 35)),
          );
          await tester.pump(const Duration(milliseconds: 50));
          if (until?.call() == true) return;
        }
      }

      await wait();
      const command = 'Новая закупка, склад 2 F, черри 3 пака, помидор 2 кг';
      // No extra mode or setting is selected: activating the microphone is enough.
      await mic.event('partial_nav', command, 1);
      await wait();
      expect(find.byType(PurchaseHomeScreen), findsNothing);
      final db = (await tester.runAsync(() => database.database))!;
      expect(
        (await tester.runAsync(() => db.query('business_operations')))!,
        isEmpty,
        reason: 'Unfinished speech cannot create even a local draft.',
      );
      await mic.event('final', command, 1);
      await wait(
        rounds: 30,
        until: () => find.byType(PurchaseDraftScreen).evaluate().isNotEmpty,
      );
      await wait();
      expect(find.byType(PurchaseDraftScreen), findsOneWidget);

      final operations = (await tester.runAsync(
        () => db.query('business_operations'),
      ))!;
      expect(operations, hasLength(1));
      expect(operations.single['business_status'], 'draft');
      final lines = (await tester.runAsync(
        () => db.query('business_operation_lines'),
      ))!;
      final byName = {
        for (final line in lines) line['product_name_snapshot']: line,
      };
      expect(byName['Помидоры черри']!['quantity'], 12);
      expect(byName['Помидор']!['quantity'], 2);
      await mic.event('final', command, 1);
      await wait();
      expect(
        (await tester.runAsync(() => db.query('business_operations')))!,
        hasLength(1),
      );
      Future<Map<String, Map<String, Object?>>> quantities() async {
        final rows = (await tester.runAsync(
          () => db.query('business_operation_lines'),
        ))!;
        return {
          for (final row in rows) row['product_name_snapshot'] as String: row,
        };
      }

      // Each independent final in the same live microphone session is
      // accepted. No second setting, touch, or microphone restart is needed.
      await tester.runAsync(() => mic.event('final', 'черри 4 пака', 2));
      await tester.runAsync(() => mic.event('final', 'помидор 5 кг', 3));
      await wait();
      var after = await quantities();
      expect(after['Помидоры черри']!['quantity'], 16);
      expect(after['Помидоры черри']!['display_quantity'], 4);
      expect(
        after['Помидоры черри']!['custom_unit_id_snapshot'],
        byName['Помидоры черри']!['custom_unit_id_snapshot'],
      );
      expect(after['Помидор']!['quantity'], 5);

      await tester.runAsync(() => mic.event('final', 'помидор 5 кг', 4));
      await wait();
      expect(
        await quantities(),
        after,
        reason: 'A new identical phrase replaces the amount, not adds it.',
      );

      await tester.runAsync(
        () => mic.event('partial_nav', 'черри 99 паков', 5),
      );
      await tester.runAsync(() => mic.event('partial', 'черри 99 паков', 5));
      await wait();
      expect(
        await quantities(),
        after,
        reason: 'Neither raw partial event may write a quantity.',
      );

      await tester.runAsync(() => mic.event('final', 'черри 6 паков', 5));
      await wait();
      after = await quantities();
      expect(after['Помидоры черри']!['quantity'], 24);
      expect(after['Помидор']!['quantity'], 5);
      await tester.runAsync(() => mic.event('final', 'черри 99 паков', 5));
      await wait();
      expect(
        await quantities(),
        after,
        reason: 'Replayed sequence is rejected.',
      );
      expect(
        (await tester.runAsync(() => db.query('business_operations')))!,
        hasLength(1),
      );
      expect(
        (await tester.runAsync(() => db.query('business_operations')))!
            .single['business_status'],
        'draft',
      );
      await tester.tap(find.byIcon(Icons.mic_off));
      await tester.pumpAndSettle();
      expect(voice.enabled, isFalse);
      await mic.event('final', 'черри 99 паков', 6);
      await wait();
      expect(
        await quantities(),
        after,
        reason: 'Stopped microphone cannot write.',
      );

      await voice.stop();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(database.close);
    },
  );
  testWidgets('one microphone control and no mode switches on actual home', (
    tester,
  ) async {
    await tester.pumpWidget(
      LeruaZakupApp(
        appDatabase: _testAppDatabase(),
        settingsRepository: _testRepository(),
        calendarRepository: _EmptyCalendarRepository(),
      ),
    );
    expect(find.byIcon(Icons.mic_none), findsOneWidget);
    final mic = MockVoice();
    await mic.start(
      enable: () async {
        await tester.tap(find.byType(VoiceButton));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Включить'));
        await tester.pumpAndSettle();
      },
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.mic_off), findsOneWidget);
    expect(
      find.byIcon(Icons.mic),
      findsNothing,
      reason: 'Home must not show a second active microphone control.',
    );
    expect(find.byIcon(Icons.mic_none), findsNothing);
    await tester.tap(find.byIcon(Icons.expand_more).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('voice-data-entry-toggle')), findsNothing);
    expect(
      find.byKey(const ValueKey('continuous-navigation-toggle')),
      findsNothing,
    );
    await tester.tap(find.byIcon(Icons.mic_off));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.mic_none), findsOneWidget);
    expect(voice.enabled, isFalse);

    // Every explicit new microphone session has the same capabilities.
    final previousSession = mic.id;
    await mic.start(
      enable: () async {
        await tester.tap(find.byType(VoiceButton));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Включить'));
        await tester.pumpAndSettle();
      },
    );
    await tester.pumpAndSettle();
    expect(mic.id, isNot(previousSession));
    expect(voice.dataEntryEnabled, isTrue);
    expect(find.byIcon(Icons.mic_off), findsOneWidget);
    expect(find.byIcon(Icons.mic), findsNothing);
    await tester.tap(find.byIcon(Icons.mic_off));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.mic_none), findsOneWidget);
    expect(voice.enabled, isFalse);
  });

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
    expect(find.textContaining('отключается при выходе'), findsOneWidget);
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
