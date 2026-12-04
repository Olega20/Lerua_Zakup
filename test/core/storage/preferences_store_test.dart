import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/preferences_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakePreferencesStore implements PreferencesStore {
  ThemeMode? storedTheme;
  int? storedSeedColor;
  String? storedEmployeeNumber;
  bool shouldThrow = false;
  bool cleared = false;

  @override
  Future<ThemeMode?> readTheme() async {
    if (shouldThrow) throw StateError('read failed');
    return storedTheme;
  }

  @override
  Future<void> writeTheme(ThemeMode mode) async {
    if (shouldThrow) throw StateError('write failed');
    storedTheme = mode;
  }

  @override
  Future<int?> readSeedColor() async => storedSeedColor;

  @override
  Future<void> writeSeedColor(int argb) async => storedSeedColor = argb;

  @override
  Future<String?> readEmployeeNumber() async => storedEmployeeNumber;

  @override
  Future<void> writeEmployeeNumber(String value) async =>
      storedEmployeeNumber = value;

  int? defaultSmsSubscriptionId;
  int? defaultSmsSlotIndex;
  String? defaultSmsLabel;

  @override
  Future<int?> readDefaultSmsSubscriptionId() async =>
      defaultSmsSubscriptionId;

  @override
  Future<int?> readDefaultSmsSlotIndex() async => defaultSmsSlotIndex;

  @override
  Future<String?> readDefaultSmsLabel() async => defaultSmsLabel;

  @override
  Future<void> writeDefaultSmsSubscription({
    required int subscriptionId,
    required int slotIndex,
    required String label,
  }) async {
    defaultSmsSubscriptionId = subscriptionId;
    defaultSmsSlotIndex = slotIndex;
    defaultSmsLabel = label;
  }

  @override
  Future<void> clearUserPreferences() async {
    if (shouldThrow) throw StateError('clear failed');
    storedTheme = null;
    storedSeedColor = null;
    storedEmployeeNumber = null;
    defaultSmsSubscriptionId = null;
    defaultSmsSlotIndex = null;
    defaultSmsLabel = null;
    cleared = true;
  }
}

void main() {
  test('returns null when no theme preference exists', () async {
    final store = FakePreferencesStore();
    expect(await store.readTheme(), isNull);
  });

  test('persists all three theme modes', () async {
    final store = FakePreferencesStore();
    for (final mode in ThemeMode.values) {
      await store.writeTheme(mode);
      expect(await store.readTheme(), mode);
    }
  });

  test('persists the selected seed color', () async {
    final store = FakePreferencesStore();
    await store.writeSeedColor(0xFF008577);
    expect(await store.readSeedColor(), 0xFF008577);
  });

  test('persists the default SMS SIM', () async {
    final store = FakePreferencesStore();
    await store.writeDefaultSmsSubscription(
      subscriptionId: 17,
      slotIndex: 1,
      label: 'SIM 2',
    );
    expect(await store.readDefaultSmsSubscriptionId(), 17);
    expect(await store.readDefaultSmsSlotIndex(), 1);
    expect(await store.readDefaultSmsLabel(), 'SIM 2');
  });

  test('clears user preferences on reset', () async {
    final store = FakePreferencesStore()..storedTheme = ThemeMode.dark;
    await store.clearUserPreferences();
    expect(store.cleared, isTrue);
    expect(await store.readTheme(), isNull);
  });

  test(
    'settings reset preserves internal notification and storage markers',
    () async {
      SharedPreferences.setMockInitialValues({
        'theme_mode': 'dark',
        'seed_color': 0xFF008577,
        'default_sms_subscription_id': 17,
        'default_sms_slot_index': 1,
        'default_sms_label': 'SIM 2',
        'notification_permission_requested': true,
        'low_storage_warning_last_shown': 123456,
      });
      final store = SharedPreferencesStore();

      await store.clearUserPreferences();

      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString('theme_mode'), isNull);
      expect(preferences.getInt('seed_color'), isNull);
      expect(preferences.getInt('default_sms_subscription_id'), isNull);
      expect(preferences.getInt('default_sms_slot_index'), isNull);
      expect(preferences.getString('default_sms_label'), isNull);
      expect(preferences.getBool('notification_permission_requested'), isTrue);
      expect(preferences.getInt('low_storage_warning_last_shown'), 123456);
    },
  );

  test('propagates storage errors to its caller', () async {
    final store = FakePreferencesStore()..shouldThrow = true;
    await expectLater(store.readTheme(), throwsStateError);
    await expectLater(store.writeTheme(ThemeMode.dark), throwsStateError);
    await expectLater(store.clearUserPreferences(), throwsStateError);
  });
}
