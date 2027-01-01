import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/core/storage/preferences_store.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/settings/data/settings_repository.dart';
import 'package:lerua_zakup/features/settings/presentation/settings_screen.dart';

class TestPreferencesStore implements PreferencesStore {
  ThemeMode? theme;
  int? seedColor;
  String? employeeNumber;
  bool failWrite = false;

  @override
  Future<ThemeMode?> readTheme() async => theme;

  @override
  Future<void> writeTheme(ThemeMode mode) async {
    if (failWrite) throw StateError('preferences failure');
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
  Future<int?> readDefaultSmsSubscriptionId() async => defaultSmsSubscriptionId;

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
    theme = null;
    seedColor = null;
    employeeNumber = null;
    defaultSmsSubscriptionId = null;
    defaultSmsSlotIndex = null;
    defaultSmsLabel = null;
  }
}

class TestSecureStore implements SecureTokenStore {
  String? token;
  bool failWrite = false;

  @override
  Future<String?> readToken() async => token;

  @override
  Future<void> writeToken(String value) async {
    if (failWrite) throw StateError('secure failure');
    token = value;
  }

  @override
  Future<void> deleteToken() async => token = null;
}

void main() {
  late TestPreferencesStore preferences;
  late TestSecureStore secure;
  late SettingsRepository repository;
  var themeChanges = <ThemeMode>[];

  setUp(() {
    preferences = TestPreferencesStore();
    secure = TestSecureStore();
    repository = SettingsRepository(
      preferencesStore: preferences,
      secureTokenStore: secure,
    );
    themeChanges = [];
  });

  Widget app({MediaQueryData? media}) => MaterialApp(
    home: media == null
        ? SettingsScreen(
            repository: repository,
            appVersion: '1.0.0+1',
            onThemeChanged: themeChanges.add,
            onSeedColorChanged: (_) {},
          )
        : MediaQuery(
            data: media,
            child: SettingsScreen(
              repository: repository,
              appVersion: '1.0.0+1',
              onThemeChanged: themeChanges.add,
              onSeedColorChanged: (_) {},
            ),
          ),
  );

  testWidgets(
    'settings separates presentation, connection and destructive actions',
    (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(find.text('Интерфейс'), findsOneWidget);
      for (final label in [
        'Подключение',
        'Данные и синхронизация',
        'Голос и диагностика',
        'Опасные действия',
      ]) {
        await tester.scrollUntilVisible(
          find.text(label),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text(label), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('opens storage usage report from settings', (tester) async {
    const channel = MethodChannel('lerua_zakup/platform');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getStorageBreakdown') {
            return {
              'totalBytes': 1024 * 1024 * 1024,
              'categories': [
                {
                  'name': 'База данных',
                  'description': 'SQLite — очень длинное описание базы данных для проверки переноса текста на узком экране с увеличенным размером шрифта',
                  'bytes': 1024 * 1024 * 1024,
                  'tables': [
                    {
                      'name': 'products',
                      'rows': 250,
                      'bytes': 1024 * 1024,
                      'isExact': true,
                    },
                    {
                      'name': 'warehouse_log',
                      'rows': 12,
                      'bytes': 2048,
                      'isExact': false,
                    },
                  ],
                },
              ],
            };
          }
          return null;
        });
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final tile = find.byKey(const ValueKey('storage-usage-setting'));
    await tester.scrollUntilVisible(
      tile,
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('Занимаемое место'), findsOneWidget);
    expect(find.text('1.00 ГБ'), findsNWidgets(2));
    expect(find.text('База данных'), findsOneWidget);
    expect(find.text('products'), findsOneWidget);
    expect(find.textContaining('Записей: 250'), findsOneWidget);

    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    await tester.tap(find.text('Скопировать отчёт'));
    await tester.pumpAndSettle();
    expect(copiedText, contains('ОТЧЁТ ПО ЗАНИМАЕМОМУ МЕСТУ'));
    expect(copiedText, contains('Общий объём: 1.00 ГБ'));
    expect(copiedText, contains('База данных: 1.00 ГБ'));
    expect(
      copiedText,
      contains('products: 1.00 МБ; записей: 250; точный размер'),
    );
    expect(
      copiedText,
      contains('warehouse_log: 2.0 КБ; записей: 12; оценка данных'),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('selected theme uses readable onPrimary foreground', (
    tester,
  ) async {
    preferences.theme = ThemeMode.light;
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final theme = Theme.of(tester.element(find.text('Светлая')));
    final selected = tester.widget<Text>(find.text('Светлая'));
    expect(selected.style?.color, theme.colorScheme.onPrimary);
  });

  testWidgets('shows three separate theme buttons and applies selection', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('Светлая'), findsOneWidget);
    expect(find.text('Тёмная'), findsOneWidget);
    expect(find.text('Системная'), findsOneWidget);

    await tester.tap(find.text('Тёмная'));
    await tester.pumpAndSettle();
    expect(preferences.theme, ThemeMode.dark);
    expect(themeChanges, [ThemeMode.dark]);
  });

  testWidgets(
    'theme options can wrap with a shared font size on narrow screens',
    (tester) async {
      tester.view.physicalSize = const Size(280, 800);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();

      final labels = ['Светлая', 'Тёмная', 'Системная'];
      final fontSizes = <double?>[];
      for (final label in labels) {
        final text = tester.widget<Text>(find.text(label));
        expect(text.maxLines, isNull);
        expect(text.softWrap, isTrue);
        fontSizes.add(text.style?.fontSize);
      }
      expect(fontSizes.toSet(), hasLength(1));
      expect(tester.takeException(), isNull);

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    },
  );

  testWidgets('color setting row has horizontal inner spacing', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    final tile = tester.widget<ListTile>(
      find.byKey(const ValueKey('primary-color-setting')),
    );
    // Compact global page spacing is 12dp; the framed row still has inner padding.
    expect(tile.contentPadding, const EdgeInsets.symmetric(horizontal: 12));
  });

  testWidgets('shows the saved default SMS SIM in settings', (tester) async {
    preferences.defaultSmsSubscriptionId = 17;
    preferences.defaultSmsSlotIndex = 1;
    preferences.defaultSmsLabel = 'SIM 2 — Operator';
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final simSetting = find.byKey(const ValueKey('default-sms-sim-setting'));
    await tester.scrollUntilVisible(
      simSetting,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('SIM 2 — Operator'), findsOneWidget);
  });

  testWidgets('opens the HSV color selector and persists the confirmed color', (
    tester,
  ) async {
    final colorChanges = <Color>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsScreen(
          repository: repository,
          appVersion: '1.0.0+1',
          onThemeChanged: themeChanges.add,
          onSeedColorChanged: colorChanges.add,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('primary-color-setting')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hue-wheel')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('saturation-value-picker')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('apply-primary-color')));
    await tester.pumpAndSettle();
    expect(preferences.seedColor, AppTheme.defaultSeedColor.toARGB32());
    expect(colorChanges, isNotEmpty);
  });

  testWidgets('token input can be revealed and hidden before saving', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final fieldFinder = find.byKey(const ValueKey('api-token-field'));
    await tester.enterText(fieldFinder, 'temporary-token');
    expect(tester.widget<TextField>(fieldFinder).obscureText, isTrue);

    await tester.tap(find.byKey(const ValueKey('toggle-api-token-visibility')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(fieldFinder).obscureText, isFalse);
    expect(find.text('temporary-token'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('toggle-api-token-visibility')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(fieldFinder).obscureText, isTrue);
  });

  testWidgets('saves token masked and leaves field populated with mask', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('api-token-field')),
      'secret token',
    );
    await tester.tap(find.text('Сохранить токен'));
    await tester.pumpAndSettle();

    expect(secure.token, 'secrettoken');
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('api-token-field')),
    );
    expect(field.obscureText, isTrue);
    expect(field.controller!.text, isNot('secrettoken'));
    expect(
      find.byKey(const ValueKey('toggle-api-token-visibility')),
      findsNothing,
    );
  });

  testWidgets('empty token is not saved', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить токен'));
    await tester.pumpAndSettle();
    expect(secure.token, isNull);
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.text('Введите API-токен'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('deleting token requires confirmation', (tester) async {
    secure.token = 'existing';
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить токен'));
    await tester.pumpAndSettle();
    expect(secure.token, 'existing');
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(secure.token, 'existing');
  });

  testWidgets('reset asks separately before deleting token', (tester) async {
    secure.token = 'existing';
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    final resetButton = find.text('Сбросить настройки');
    await tester.scrollUntilVisible(
      resetButton,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(resetButton);
    await tester.pumpAndSettle();
    expect(find.text('Сбросить настройки?'), findsOneWidget);
    await tester.tap(find.text('Сбросить'));
    await tester.pumpAndSettle();
    expect(find.text('Удалить сохранённый API-токен?'), findsOneWidget);
    await tester.tap(find.text('Оставить токен'));
    await tester.pumpAndSettle();
    expect(secure.token, 'existing');
    expect(preferences.theme, isNull);
  });

  testWidgets('saves the executor employee number from manual input', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('employee-number-field'));
    await tester.enterText(field, '  004271  ');
    final saveButton = find.text('Сохранить номер');
    await tester.scrollUntilVisible(
      saveButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(preferences.employeeNumber, '004271');
    expect(tester.widget<TextField>(field).controller!.text, '004271');
  });

  testWidgets('shows version in Settings', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final version = find.byKey(const ValueKey('app-version-label'));
    await tester.scrollUntilVisible(
      version,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(version, findsOneWidget);
    expect(find.text('Версия приложения: 1.0.0+1'), findsOneWidget);
  });

  testWidgets('confirmed token deletion clears the masked field', (
    tester,
  ) async {
    secure.token = 'existing';
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Удалить токен'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить'));
    await tester.pumpAndSettle();

    expect(secure.token, isNull);
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('api-token-field')),
    );
    expect(field.controller!.text, isEmpty);
    expect(field.readOnly, isFalse);
  });

  testWidgets('reset deletes token only after its second confirmation', (
    tester,
  ) async {
    secure.token = 'existing';
    preferences.theme = ThemeMode.dark;
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    final resetButton = find.text('Сбросить настройки');
    await tester.scrollUntilVisible(
      resetButton,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(resetButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сбросить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить'));
    await tester.pumpAndSettle();

    expect(secure.token, isNull);
    expect(preferences.theme, isNull);
    expect(themeChanges, [ThemeMode.light]);
  });

  testWidgets(
    'secure storage failure keeps entered token in the masked field',
    (tester) async {
      secure.failWrite = true;
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('api-token-field')),
        'private',
      );
      await tester.tap(find.text('Сохранить токен'));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('api-token-field')),
      );
      expect(field.controller!.text, 'private');
      expect(field.obscureText, isTrue);
      expect(find.text('Не удалось сохранить API-токен'), findsOneWidget);
    },
  );
  testWidgets('settings remains scrollable on a compact enlarged-text screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      app(media: const MediaQueryData(textScaler: TextScaler.linear(1.3))),
    );
    await tester.pumpAndSettle();

    expect(find.text('Настройки'), findsOneWidget);
    expect(find.text('Тема оформления'), findsOneWidget);
    final storage = find.byKey(const ValueKey('storage-usage-setting'));
    await tester.scrollUntilVisible(
      storage,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    expect(storage, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
