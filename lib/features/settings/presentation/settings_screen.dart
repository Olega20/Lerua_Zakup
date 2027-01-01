import 'package:material_ui/material_ui.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:flutter/services.dart';

import '../../../app/app_theme.dart';
import '../../../core/feedback/snackbar_service.dart';
import '../data/settings_repository.dart';
import '../../connectivity/data/api_task_dispatcher.dart';
import 'color_picker_dialog.dart';
import 'storage_usage_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.repository,
    required this.appVersion,
    this.api,
    required this.onThemeChanged,
    this.onSeedColorChanged,
    this.onTokenSaved,
    this.onTokenDeleted,
  });

  final SettingsRepository repository;
  final String appVersion;
  final ApiTaskDispatcher? api;
  final ValueChanged<ThemeMode> onThemeChanged;
  final ValueChanged<Color>? onSeedColorChanged;
  final VoidCallback? onTokenSaved;
  final VoidCallback? onTokenDeleted;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final TextEditingController _tokenController = TextEditingController();
  final TextEditingController _employeeNumberController =
      TextEditingController();
  final SnackbarService _snackbar = SnackbarService();
  ThemeMode _themeMode = ThemeMode.light;
  Color _seedColor = AppTheme.defaultSeedColor;
  bool _hasToken = false;
  bool _loading = true;
  bool _saving = false;
  bool _tokenDirty = false;
  bool _obscureToken = true;
  bool _employeeNumberDirty = false;
  bool _savingEmployeeNumber = false;
  int? _defaultSmsSubscriptionId;
  String? _defaultSmsLabel;
  bool _loadingSmsSubscriptions = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final theme = await widget.repository.loadTheme();
    final token = await widget.repository.loadToken();
    final seedColor = await widget.repository.loadSeedColor();
    final employeeNumber = await widget.repository.loadEmployeeNumber();
    final smsSubscriptionId = await widget.repository
        .loadDefaultSmsSubscriptionId();
    final smsLabel = await widget.repository.loadDefaultSmsLabel();
    if (!mounted) return;
    setState(() {
      _themeMode = theme;
      _seedColor = seedColor;
      _employeeNumberController.text = employeeNumber;
      _defaultSmsSubscriptionId = smsSubscriptionId;
      _defaultSmsLabel = smsLabel;
      _hasToken = token != null && token.isNotEmpty;
      if (_hasToken) _tokenController.text = '••••••••';
      _loading = false;
    });
  }

  @override
  void dispose() {
    _tokenController.dispose();
    _employeeNumberController.dispose();
    super.dispose();
  }

  void _message(String message) {
    _snackbar.show(context, message);
  }

  Widget _themeButton(
    ThemeMode mode,
    String label, {
    required TextStyle textStyle,
  }) {
    final selected = _themeMode == mode;
    final content = Text(
      label,
      softWrap: true,
      textAlign: TextAlign.center,
      style: textStyle.copyWith(
        color: selected
            ? Theme.of(context).colorScheme.onPrimary
            : Theme.of(context).colorScheme.primary,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: selected
          ? FilledButton(
              onPressed: () => _changeTheme(mode),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
                textStyle: textStyle,
              ),
              child: content,
            )
          : OutlinedButton(
              onPressed: () => _changeTheme(mode),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 10,
                ),
                textStyle: textStyle,
              ),
              child: content,
            ),
    );
  }

  Future<void> _pickSeedColor() async {
    final initialColor = _seedColor;
    final selectedColor = await showDialog<Color>(
      context: context,
      builder: (dialogContext) => ColorPickerDialog(
        initialColor: initialColor,
        onPreviewChanged: (color) {
          if (!mounted) return;
          setState(() => _seedColor = color);
          widget.onSeedColorChanged?.call(color);
        },
      ),
    );
    if (!mounted) return;
    if (selectedColor == null) {
      setState(() => _seedColor = initialColor);
      widget.onSeedColorChanged?.call(initialColor);
      return;
    }
    try {
      await widget.repository.saveSeedColor(selectedColor);
      if (!mounted) return;
      setState(() => _seedColor = selectedColor);
      widget.onSeedColorChanged?.call(selectedColor);
    } catch (_) {
      setState(() => _seedColor = initialColor);
      widget.onSeedColorChanged?.call(initialColor);
      _message('Не удалось сохранить цвет рамок и элементов');
    }
  }

  Future<void> _changeTheme(ThemeMode mode) async {
    try {
      await widget.repository.saveTheme(mode);
      if (!mounted) return;
      setState(() => _themeMode = mode);
      widget.onThemeChanged(mode);
    } catch (_) {
      _message('Не удалось сохранить тему оформления');
    }
  }

  Future<void> _saveEmployeeNumber([String? value]) async {
    if (_savingEmployeeNumber) return;
    final number = (value ?? _employeeNumberController.text).trim();
    setState(() => _savingEmployeeNumber = true);
    try {
      await widget.repository.saveEmployeeNumber(number);
      if (!mounted) return;
      _employeeNumberController.text = number;
      setState(() => _employeeNumberDirty = false);
      _message(
        number.isEmpty ? 'Номер работника очищен' : 'Номер работника сохранён',
      );
    } catch (_) {
      if (mounted) _message('Не удалось сохранить номер работника');
    } finally {
      if (mounted) setState(() => _savingEmployeeNumber = false);
    }
  }

  Future<void> _pickDefaultSmsSim() async {
    if (_loadingSmsSubscriptions) return;
    setState(() => _loadingSmsSubscriptions = true);
    try {
      final subscriptions =
          await const MethodChannel('lerua_zakup/platform')
              .invokeMethod<List<dynamic>>('getActiveSmsSubscriptions') ??
          const <dynamic>[];
      if (!mounted) return;
      if (subscriptions.isEmpty) {
        _message('Активные SIM-карты не найдены');
        return;
      }
      final options = subscriptions
          .map((value) => Map<Object?, Object?>.from(value as Map))
          .toList();
      final selected = await showDialog<Map<Object?, Object?>>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
          title: const Text('SIM-карта по умолчанию'),
          children: options.map((sim) {
            final slotIndex = sim['slotIndex'] as int;
            final carrier = (sim['carrierName'] as String?)?.trim();
            final label = carrier == null || carrier.isEmpty
                ? 'SIM ' + (slotIndex + 1).toString()
                : 'SIM ' + (slotIndex + 1).toString() + ' — ' + carrier;
            return SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, sim),
              child: Row(
                children: [
                  const Icon(Icons.sim_card_outlined),
                  const SizedBox(width: 12),
                  Expanded(child: Text(label)),
                  if (sim['subscriptionId'] == _defaultSmsSubscriptionId)
                    const Icon(Icons.check, color: Colors.green),
                ],
              ),
            );
          }).toList(),
        ),
      );
      if (selected == null || !mounted) return;
      final subscriptionId = selected['subscriptionId'] as int;
      final slotIndex = selected['slotIndex'] as int;
      final carrier = (selected['carrierName'] as String?)?.trim();
      final label = carrier == null || carrier.isEmpty
          ? 'SIM ' + (slotIndex + 1).toString()
          : 'SIM ' + (slotIndex + 1).toString() + ' — ' + carrier;
      await widget.repository.saveDefaultSmsSubscription(
        subscriptionId: subscriptionId,
        slotIndex: slotIndex,
        label: label,
      );
      if (!mounted) return;
      setState(() {
        _defaultSmsSubscriptionId = subscriptionId;
        _defaultSmsLabel = label;
      });
      _message('SIM по умолчанию сохранена');
    } on PlatformException catch (error) {
      if (mounted) {
        _message(
          error.code == 'sms_permission_denied'
              ? 'Разрешите доступ к сведениям о SIM-картах'
              : 'Не удалось получить список SIM-карт',
        );
      }
    } catch (_) {
      if (mounted) _message('Не удалось сохранить SIM-карту по умолчанию');
    } finally {
      if (mounted) setState(() => _loadingSmsSubscriptions = false);
    }
  }

  Future<void> _pickEmployeeNumber() async {
    try {
      final permission = await FlutterContacts.permissions.request(
        PermissionType.read,
      );
      if (permission != PermissionStatus.granted &&
          permission != PermissionStatus.limited) {
        if (mounted) {
          _message(
            'Разрешите доступ к контактам, чтобы выбрать номер телефона.',
          );
        }
        return;
      }
      final contact = await FlutterContacts.native.showPicker(
        properties: {ContactProperty.phone},
      );
      if (!mounted || contact == null) return;
      final numbers = contact.phones
          .map((phone) => phone.number.trim())
          .where((number) => number.isNotEmpty)
          .toSet()
          .toList();
      if (numbers.isEmpty) {
        _message('В выбранном контакте нет номера телефона.');
        return;
      }
      String? selectedNumber = numbers.first;
      if (numbers.length > 1) {
        selectedNumber = await showDialog<String>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(contact.displayName ?? 'Выберите номер'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: numbers
                  .map(
                    (number) => Card(
                      child: ListTile(
                        title: Text(number),
                        onTap: () => Navigator.pop(dialogContext, number),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
        );
      }
      if (selectedNumber != null && mounted) {
        await _saveEmployeeNumber(selectedNumber);
      }
    } catch (_) {
      if (mounted) _message('Не удалось открыть телефонную книгу');
    }
  }

  Future<void> _saveToken() async {
    if (_saving || _hasToken) return;
    setState(() => _saving = true);
    final result = await widget.repository.saveToken(_tokenController.text);
    if (!mounted) return;
    setState(() => _saving = false);
    switch (result) {
      case SaveTokenResult.saved:
        setState(() {
          _hasToken = true;
          _tokenDirty = false;
          _obscureToken = true;
          _tokenController.text = '••••••••';
        });
        widget.onTokenSaved?.call();
      case SaveTokenResult.emptyInput:
        _message('Введите API-токен');
      case SaveTokenResult.tokenAlreadyExists:
        setState(() {
          _hasToken = true;
          _tokenController.text = '••••••••';
          _tokenDirty = false;
        });
      case SaveTokenResult.storageError:
        _message('Не удалось сохранить API-токен');
    }
  }

  Future<bool> _confirm(
    String title,
    String message, {
    required String confirmLabel,
    String cancelLabel = 'Отмена',
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(cancelLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _deleteToken() async {
    if (!_hasToken) return;
    final confirmed = await _confirm(
      'Удалить API-токен?',
      'Сохранённый токен будет удалён с устройства.',
      confirmLabel: 'Удалить',
    );
    if (!confirmed || !mounted) return;
    try {
      await widget.repository.deleteToken();
      if (!mounted) return;
      setState(() {
        _hasToken = false;
        _tokenDirty = false;
        _tokenController.clear();
      });
      widget.onTokenDeleted?.call();
    } catch (_) {
      _message('Не удалось удалить API-токен');
    }
  }

  Future<void> _resetSettings() async {
    final confirmed = await _confirm(
      'Сбросить настройки?',
      'Тема оформления, основной цвет и другие пользовательские настройки будут сброшены.',
      confirmLabel: 'Сбросить',
    );
    if (!confirmed || !mounted) return;

    var deleteToken = false;
    if (_hasToken) {
      deleteToken = await _confirm(
        'Удалить сохранённый API-токен?',
        'Подтвердите удаление токена отдельно от сброса настроек.',
        confirmLabel: 'Удалить',
        cancelLabel: 'Оставить токен',
      );
      if (!mounted) return;
    }

    try {
      await widget.repository.resetSettings(confirmTokenDeletion: deleteToken);
      if (!mounted) return;
      setState(() {
        _themeMode = ThemeMode.light;
        _seedColor = AppTheme.defaultSeedColor;
        _employeeNumberController.clear();
        _employeeNumberDirty = false;
        _defaultSmsSubscriptionId = null;
        _defaultSmsLabel = null;
        if (deleteToken) {
          _hasToken = false;
          _tokenController.clear();
        } else if (_hasToken) {
          _tokenController.text = '••••••••';
        }
        _tokenDirty = false;
      });
      widget.onThemeChanged(ThemeMode.light);
      widget.onSeedColorChanged?.call(AppTheme.defaultSeedColor);
      if (deleteToken) widget.onTokenDeleted?.call();
      _message('Настройки сброшены');
    } catch (_) {
      _message('Не удалось сбросить настройки');
    }
  }

  Future<bool> _handleBack() async {
    if (!_tokenDirty && !_employeeNumberDirty) return true;
    return _confirm(
      'Несохранённые изменения',
      'Номер работника или API-токен не сохранён. Покинуть настройки?',
      confirmLabel: 'Покинуть',
    );
  }

  Widget _sectionHeading(BuildContext context, String label) => Padding(
    padding: const EdgeInsets.only(top: 6, bottom: 3),
    child: Text(
      label,
      style: Theme.of(context).textTheme.titleMedium
          ?.copyWith(fontWeight: FontWeight.w700),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_tokenDirty && !_employeeNumberDirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || (!_tokenDirty && !_employeeNumberDirty)) return;
        final leave = await _handleBack();
        if (!mounted) return;
        if (leave) {
          Navigator.of(this.context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Настройки')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppTheme.pageHorizontalPadding,
                  8,
                  AppTheme.pageHorizontalPadding,
                  16,
                ),
                children: [
                  _sectionHeading(context, 'Интерфейс'),
                  Text(
                    'Тема оформления',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 10),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final baseStyle =
                          Theme.of(context).textTheme.labelLarge ??
                          const TextStyle(fontSize: 14);
                      final optionStyle = baseStyle.copyWith(
                        fontWeight: FontWeight.w600,
                      );
                      final options = [
                        _themeButton(
                          ThemeMode.light,
                          'Светлая',
                          textStyle: optionStyle,
                        ),
                        _themeButton(
                          ThemeMode.dark,
                          'Тёмная',
                          textStyle: optionStyle,
                        ),
                        _themeButton(
                          ThemeMode.system,
                          'Системная',
                          textStyle: optionStyle,
                        ),
                      ];
                      final wide =
                          constraints.maxWidth >=
                          MediaQuery.textScalerOf(context).scale(14) * 22;
                      if (wide)
                        return Row(
                          children: [
                            for (final option in options)
                              Expanded(child: option),
                          ],
                        );
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final option in options)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: option,
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: AppTheme.sectionSpacing),
                  ListTile(
                    key: const ValueKey('primary-color-setting'),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: AppTheme.pageHorizontalPadding,
                    ),
                    title: const Text('Цвет рамок и элементов'),
                    subtitle: Text(
                      'Контуры, подложки и акценты · '
                      '#${_seedColor.toARGB32().toRadixString(16).substring(2).toUpperCase()}',
                    ),
                    trailing: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: _seedColor,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Theme.of(context).colorScheme.outline,
                        ),
                      ),
                    ),
                    onTap: _pickSeedColor,
                  ),
                  _sectionHeading(context, 'Подключение'),
                  Text(
                    'Номер работника исполнителя',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const ValueKey('employee-number-field'),
                    controller: _employeeNumberController,
                    keyboardType: TextInputType.phone,
                    onChanged: (_) =>
                        setState(() => _employeeNumberDirty = true),
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      hintText: 'Введите номер',
                      suffixIcon: IconButton(
                        key: const ValueKey('pick-employee-number-contact'),
                        tooltip: 'Выбрать из телефонной книги',
                        icon: const Icon(Icons.contacts_outlined),
                        onPressed: _pickEmployeeNumber,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.tonal(
                      onPressed: _savingEmployeeNumber
                          ? null
                          : () => _saveEmployeeNumber(),
                      child: Text(
                        _savingEmployeeNumber
                            ? 'Сохранение…'
                            : 'Сохранить номер',
                      ),
                    ),
                  ),
                  const SizedBox(height: AppTheme.sectionSpacing),
                  Text(
                    'API-токен',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const ValueKey('api-token-field'),
                    controller: _tokenController,
                    obscureText: _obscureToken,
                    autocorrect: false,
                    enableSuggestions: false,
                    readOnly: _hasToken,
                    onChanged: (_) => setState(() => _tokenDirty = true),
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      hintText: 'Введите API-токен',
                      suffixIcon: _hasToken
                          ? null
                          : IconButton(
                              key: const ValueKey(
                                'toggle-api-token-visibility',
                              ),
                              tooltip: _obscureToken
                                  ? 'Показать токен'
                                  : 'Скрыть токен',
                              icon: Icon(
                                _obscureToken
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                              ),
                              onPressed: () => setState(
                                () => _obscureToken = !_obscureToken,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_hasToken)
                    OutlinedButton(
                      onPressed: _deleteToken,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Theme.of(context).colorScheme.error,
                        side: BorderSide(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                      child: const Text('Удалить токен'),
                    )
                  else
                    FilledButton(
                      onPressed: _saving ? null : _saveToken,
                      child: Text(_saving ? 'Сохранение…' : 'Сохранить токен'),
                    ),
                  const SizedBox(height: 8),
                  ListTile(
                    key: const ValueKey('default-sms-sim-setting'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                    leading: const Icon(Icons.sim_card_outlined),
                    title: const Text('SIM-карта по умолчанию'),
                    subtitle: Text(
                      _loadingSmsSubscriptions
                          ? 'Загрузка SIM-карт…'
                          : _defaultSmsLabel ?? 'Не выбрана',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _loadingSmsSubscriptions ? null : _pickDefaultSmsSim,
                  ),
                  _sectionHeading(context, 'Данные и синхронизация'),
                  ListTile(
                    key: const ValueKey('storage-usage-setting'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                    leading: const Icon(Icons.storage_outlined),
                    title: const Text('Занимаемое место'),
                    subtitle: const Text(
                      'Подробно о размере данных приложения',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => StorageUsageScreen(api: widget.api),
                      ),
                    ),
                  ),
                  _sectionHeading(context, 'Голос и диагностика'),
                  const Text(
                    'Голосовые команды включаются значком микрофона. Подробности и копирование диагностики доступны в голосовой панели.',
                  ),
                  _sectionHeading(context, 'Опасные действия'),
                  OutlinedButton(
                    onPressed: _resetSettings,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Theme.of(context).colorScheme.error,
                      side: BorderSide(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                    child: const Text('Сбросить настройки'),
                  ),
                  const SizedBox(height: 18),
                  const Divider(height: 24),
                  Center(
                    child: Text(
                      'Версия приложения: ${widget.appVersion}',
                      key: const ValueKey('app-version-label'),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
