import '../../../core/voice.dart';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';
import '../../../core/widgets/app_menu_item.dart';

import '../../calendar/presentation/week_strip.dart';
import '../../connectivity/domain/api_connection_state.dart';
import '../../connectivity/presentation/connectivity_indicator.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.now,
    required this.onOpenCalendar,
    required this.onOpenSettings,
    required this.onShowPlaceholder,
    this.onDateSelected,
    this.connectivityStatuses,
    this.onOpenOtherActions,
    this.onOpenInventory,
    this.onOpenPurchase,
    this.onOpenOrder,
    this.onOpenTransfer,
  });

  final DateTime now;
  final VoidCallback onOpenCalendar;
  final VoidCallback onOpenSettings;
  final ValueChanged<String> onShowPlaceholder;
  final ValueChanged<DateTime>? onDateSelected;
  final Stream<ApiConnectionState>? connectivityStatuses;
  final VoidCallback? onOpenOtherActions;
  final VoidCallback? onOpenInventory;
  final VoidCallback? onOpenPurchase;
  final VoidCallback? onOpenOrder;
  final VoidCallback? onOpenTransfer;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with RestorationMixin {
  late DateTime _selectedDate;
  late final RestorableString _restoredSelectedDate = RestorableString(
    _today.toIso8601String(),
  );

  @override
  String? get restorationId => 'home_screen';

  @override
  void restoreState(RestorationBucket? oldBucket, bool initialRestore) {
    registerForRestoration(_restoredSelectedDate, 'selected_date');
    _selectedDate = DateTime.tryParse(_restoredSelectedDate.value) ?? _today;
  }

  static const _businessActions = [
    'Закупка',
    'Заказ',
    'Перемещение',
    'Инвентаризация',
    'Прочие действия',
  ];

  @override
  void initState() {
    super.initState();
    _selectedDate = _today;
  }

  DateTime get _today =>
      DateTime(widget.now.year, widget.now.month, widget.now.day);

  void _selectDate(DateTime date) {
    setState(() {
      _selectedDate = date;
      _restoredSelectedDate.value = date.toIso8601String();
    });
    widget.onDateSelected?.call(date);
  }

  void _openCalendar() {
    setState(() {
      _selectedDate = _today;
      _restoredSelectedDate.value = _today.toIso8601String();
    });
    widget.onOpenCalendar();
  }

  void _openSettings() {
    setState(() {
      _selectedDate = _today;
      _restoredSelectedDate.value = _today.toIso8601String();
    });
    widget.onOpenSettings();
  }

  @override
  void dispose() {
    _restoredSelectedDate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          ConnectivityIndicator(
            showLabel: true,
            statuses:
                widget.connectivityStatuses ??
                const Stream<ApiConnectionState>.empty(),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTheme.pageHorizontalPadding,
            ),
            child: WeekStrip(
              now: widget.now,
              selectedDate: _selectedDate,
              onDateSelected: _selectDate,
            ),
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTheme.pageHorizontalPadding,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                VoiceTarget(
                  actions: {
                    Command.purchase: widget.onOpenPurchase,
                    Command.order: widget.onOpenOrder,
                    Command.transfer: widget.onOpenTransfer,
                    Command.inventory: widget.onOpenInventory,
                  },
                  child: const VoiceButton(),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Tooltip(
                      message: 'Открыть календарь',
                      child: TextButton.icon(
                        key: const ValueKey('expand-calendar'),
                        onPressed: _openCalendar,
                        icon: const Icon(Icons.expand_more),
                        iconAlignment: IconAlignment.end,
                        label: const Text('Календарь'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppTheme.pageHorizontalPadding,
                2,
                AppTheme.pageHorizontalPadding,
                8,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final menuFontSize = AppMenuItem.fitFontSize(
                    context,
                    availableWidth: constraints.maxWidth - 32,
                    titles: [..._businessActions, 'Настройки'],
                    baseFontSize: AppTheme.mainMenuFontSize,
                    minimumFontSize: 16,
                  );
                  const primarySlot = 64.0;
                  const secondarySlot = 54.0;
                  return SingleChildScrollView(
                    child: Column(
                      children: [
                        for (final label in _businessActions)
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: label == 'Прочие действия'
                                  ? secondarySlot
                                  : primarySlot,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: AppMenuItem(
                                title: label,
                                fontSize: label == 'Прочие действия'
                                    ? AppTheme.secondaryMenuFontSize
                                    : menuFontSize,
                                secondary: label == 'Прочие действия',
                                alignment: Alignment.center,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 4,
                                ),
                                onTap: () {
                                  if (label == 'Прочие действия' &&
                                      widget.onOpenOtherActions != null) {
                                    widget.onOpenOtherActions!.call();
                                  } else if (label == 'Закупка' &&
                                      widget.onOpenPurchase != null) {
                                    widget.onOpenPurchase!.call();
                                  } else if (label == 'Заказ' &&
                                      widget.onOpenOrder != null) {
                                    widget.onOpenOrder!.call();
                                  } else if (label == 'Перемещение' &&
                                      widget.onOpenTransfer != null) {
                                    widget.onOpenTransfer!.call();
                                  } else if (label == 'Инвентаризация' &&
                                      widget.onOpenInventory != null) {
                                    widget.onOpenInventory!.call();
                                  } else {
                                    widget.onShowPlaceholder(
                                      'Функция находится в разработке',
                                    );
                                  }
                                },
                              ),
                            ),
                          ),
                        ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: secondarySlot,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3),
                            child: AppMenuItem(
                              title: 'Настройки',
                              fontSize: AppTheme.secondaryMenuFontSize,
                              secondary: true,
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 4,
                              ),
                              onTap: _openSettings,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
