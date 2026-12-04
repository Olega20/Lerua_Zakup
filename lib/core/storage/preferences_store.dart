import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

abstract interface class PreferencesStore {
  Future<ThemeMode?> readTheme();
  Future<void> writeTheme(ThemeMode mode);
  Future<int?> readSeedColor();
  Future<void> writeSeedColor(int argb);
  Future<String?> readEmployeeNumber();
  Future<void> writeEmployeeNumber(String value);
  Future<int?> readDefaultSmsSubscriptionId();
  Future<int?> readDefaultSmsSlotIndex();
  Future<String?> readDefaultSmsLabel();
  Future<void> writeDefaultSmsSubscription({
    required int subscriptionId,
    required int slotIndex,
    required String label,
  });
  Future<void> clearUserPreferences();
}

class SharedPreferencesStore implements PreferencesStore {
  static const _themeKey = 'theme_mode';
  static const _seedColorKey = 'seed_color';
  static const _employeeNumberKey = 'employee_number';
  static const _defaultSmsSubscriptionIdKey = 'default_sms_subscription_id';
  static const _defaultSmsSlotIndexKey = 'default_sms_slot_index';
  static const _defaultSmsLabelKey = 'default_sms_label';

  @override
  Future<ThemeMode?> readTheme() async {
    final preferences = await SharedPreferences.getInstance();
    final value = preferences.getString(_themeKey);
    if (value == null) return null;
    for (final mode in ThemeMode.values) {
      if (mode.name == value) return mode;
    }
    throw FormatException('Unsupported saved theme mode');
  }

  @override
  Future<void> writeTheme(ThemeMode mode) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_themeKey, mode.name);
  }

  @override
  Future<int?> readSeedColor() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getInt(_seedColorKey);
  }

  @override
  Future<void> writeSeedColor(int argb) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt(_seedColorKey, argb);
  }

  @override
  Future<String?> readEmployeeNumber() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getString(_employeeNumberKey);
  }

  @override
  Future<void> writeEmployeeNumber(String value) async {
    final preferences = await SharedPreferences.getInstance();
    final normalized = value.trim();
    if (normalized.isEmpty) {
      await preferences.remove(_employeeNumberKey);
    } else {
      await preferences.setString(_employeeNumberKey, normalized);
    }
  }

  @override
  Future<int?> readDefaultSmsSubscriptionId() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getInt(_defaultSmsSubscriptionIdKey);
  }

  @override
  Future<int?> readDefaultSmsSlotIndex() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getInt(_defaultSmsSlotIndexKey);
  }

  @override
  Future<String?> readDefaultSmsLabel() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getString(_defaultSmsLabelKey);
  }

  @override
  Future<void> writeDefaultSmsSubscription({
    required int subscriptionId,
    required int slotIndex,
    required String label,
  }) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt(_defaultSmsSubscriptionIdKey, subscriptionId);
    await preferences.setInt(_defaultSmsSlotIndexKey, slotIndex);
    await preferences.setString(_defaultSmsLabelKey, label);
  }

  @override
  Future<void> clearUserPreferences() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_themeKey);
    await preferences.remove(_seedColorKey);
    await preferences.remove(_employeeNumberKey);
    await preferences.remove(_defaultSmsSubscriptionIdKey);
    await preferences.remove(_defaultSmsSlotIndexKey);
    await preferences.remove(_defaultSmsLabelKey);
  }
}
