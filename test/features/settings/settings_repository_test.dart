import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/preferences_store.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/settings/data/settings_repository.dart';

class MemoryPreferencesStore implements PreferencesStore {
  ThemeMode? theme;
  int? seedColor;
  String? employeeNumber;
  bool failRead = false;
  bool failWrite = false;
  bool failClear = false;

  @override
  Future<ThemeMode?> readTheme() async {
    if (failRead) throw StateError('preferences read failed');
    return theme;
  }

  @override
  Future<void> writeTheme(ThemeMode mode) async {
    if (failWrite) throw StateError('preferences write failed');
    theme = mode;
  }

  @override
  Future<int?> readSeedColor() async => seedColor;

  @override
  Future<void> writeSeedColor(int argb) async => seedColor = argb;

  @override
  Future<String?> readEmployeeNumber() async => employeeNumber;

  @override
  Future<void> writeEmployeeNumber(String value) async =>
      employeeNumber = value;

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
    if (failClear) throw StateError('preferences clear failed');
    theme = null;
    seedColor = null;
    employeeNumber = null;
    defaultSmsSubscriptionId = null;
    defaultSmsSlotIndex = null;
    defaultSmsLabel = null;
  }
}

class MemorySecureTokenStore implements SecureTokenStore {
  String? token;
  bool failRead = false;
  bool failWrite = false;
  bool failDelete = false;

  @override
  Future<String?> readToken() async {
    if (failRead) throw StateError('secure read failed');
    return token;
  }

  @override
  Future<void> writeToken(String value) async {
    if (failWrite) throw StateError('secure write failed');
    token = value;
  }

  @override
  Future<void> deleteToken() async {
    if (failDelete) throw StateError('secure delete failed');
    token = null;
  }
}

void main() {
  late MemoryPreferencesStore preferences;
  late MemorySecureTokenStore secure;
  late SettingsRepository repository;

  setUp(() {
    preferences = MemoryPreferencesStore();
    secure = MemorySecureTokenStore();
    repository = SettingsRepository(
      preferencesStore: preferences,
      secureTokenStore: secure,
    );
  });

  test('falls back to System when theme is absent or unreadable', () async {
    expect(await repository.loadTheme(), ThemeMode.light);
    preferences.failRead = true;
    expect(await repository.loadTheme(), ThemeMode.system);
  });

  test('persists and loads a custom seed color', () async {
    const color = Color(0xFF008577);
    await repository.saveSeedColor(color);
    expect(await repository.loadSeedColor(), color);
  });

  test('falls back to green when seed color is missing', () async {
    expect(await repository.loadSeedColor(), const Color(0xFF2E7D32));
  });

  test('persists and restores employee number', () async {
    await repository.saveEmployeeNumber('  004271  ');
    expect(preferences.employeeNumber, '004271');
    expect(await repository.loadEmployeeNumber(), '004271');
  });

  test('persists and restores the default SMS SIM', () async {
    await repository.saveDefaultSmsSubscription(
      subscriptionId: 17,
      slotIndex: 1,
      label: 'SIM 2 — Operator',
    );
    expect(await repository.loadDefaultSmsSubscriptionId(), 17);
    expect(await repository.loadDefaultSmsSlotIndex(), 1);
    expect(await repository.loadDefaultSmsLabel(), 'SIM 2 — Operator');
  });

  test('reset clears the default SMS SIM', () async {
    await repository.saveDefaultSmsSubscription(
      subscriptionId: 17,
      slotIndex: 1,
      label: 'SIM 2',
    );
    await repository.resetSettings(confirmTokenDeletion: false);
    expect(await repository.loadDefaultSmsSubscriptionId(), isNull);
    expect(await repository.loadDefaultSmsSlotIndex(), isNull);
    expect(await repository.loadDefaultSmsLabel(), isNull);
  });

  test('persists theme selection', () async {
    await repository.saveTheme(ThemeMode.dark);
    expect(preferences.theme, ThemeMode.dark);
  });

  test('removes all whitespace before saving token', () async {
    final result = await repository.saveToken('  ab c\n d\t e  ');
    expect(result, SaveTokenResult.saved);
    expect(secure.token, 'abcde');
  });

  test('empty token is rejected without storage access', () async {
    final result = await repository.saveToken(' \n\t ');
    expect(result, SaveTokenResult.emptyInput);
    expect(secure.token, isNull);
  });

  test('existing token must be deleted before replacement', () async {
    secure.token = 'existing';
    final result = await repository.saveToken('replacement');
    expect(result, SaveTokenResult.tokenAlreadyExists);
    expect(secure.token, 'existing');
  });

  test('does not expose secure storage exceptions as token data', () async {
    secure.failWrite = true;
    final result = await repository.saveToken('private-token');
    expect(result, SaveTokenResult.storageError);
    expect(secure.token, isNull);
  });

  test('failed theme write is propagated for UI feedback', () async {
    preferences.failWrite = true;
    await expectLater(repository.saveTheme(ThemeMode.dark), throwsStateError);
  });

  test(
    'reset preserves token unless its separate confirmation was given',
    () async {
      preferences.theme = ThemeMode.dark;
      preferences.seedColor = 0xFF008577;
      secure.token = 'keep-me';
      await repository.resetSettings(confirmTokenDeletion: false);
      expect(preferences.theme, isNull);
      expect(preferences.seedColor, isNull);
      expect(preferences.employeeNumber, isNull);
      expect(secure.token, 'keep-me');
    },
  );

  test('reset deletes token only after explicit confirmation', () async {
    preferences.theme = ThemeMode.dark;
    secure.token = 'delete-me';
    await repository.resetSettings(confirmTokenDeletion: true);
    expect(preferences.theme, isNull);
    expect(secure.token, isNull);
  });

  test('settings remain available after repository recreation', () async {
    await repository.saveTheme(ThemeMode.dark);
    expect(
      await repository.saveToken('persistent-token'),
      SaveTokenResult.saved,
    );

    final recreated = SettingsRepository(
      preferencesStore: preferences,
      secureTokenStore: secure,
    );

    expect(await recreated.loadTheme(), ThemeMode.dark);
    expect(await recreated.loadToken(), 'persistent-token');
  });

  test('reset reports storage failure', () async {
    preferences.failClear = true;
    await expectLater(
      repository.resetSettings(confirmTokenDeletion: false),
      throwsStateError,
    );
  });
}
