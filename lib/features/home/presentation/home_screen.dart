import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';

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
          SizedBox(
            key: const ValueKey('connectivity-indicator-slot'),
            height: 4,
            width: double.infinity,
            child: ConnectivityIndicator(
              statuses:
                  widget.connectivityStatuses ??
                  const Stream<ApiConnectionState>.empty(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: WeekStrip(
              now: widget.now,
              selectedDate: _selectedDate,
              onDateSelected: _selectDate,
            ),
          ),
          IconButton(
            key: const ValueKey('expand-calendar'),
            tooltip: 'Открыть календарь',
            visualDensity: VisualDensity.compact,
            onPressed: _openCalendar,
            icon: const Icon(Icons.expand_more),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
              child: Column(
                children: [
                  for (final label in _businessActions)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: _HomeActionButton(
                          label: label,
                          onPressed: () {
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
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: _HomeActionButton(
                        label: 'Настройки',
                        onPressed: _openSettings,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeActionButton extends StatelessWidget {
  const _HomeActionButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textStyle = Theme.of(context).textTheme.titleLarge?.copyWith(
      color: colors.primary,
      fontWeight: FontWeight.w600,
    );
    return SizedBox.expand(
      child: FilledButton.tonal(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: colors.primary.withOpacity(AppTheme.surfaceOpacity),
          foregroundColor: colors.primary,
          side: BorderSide(
            color: colors.primary.withOpacity(AppTheme.borderOpacity),
            width: 1,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.controlRadius),
          ),
          minimumSize: Size.zero,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          textStyle: textStyle,
        ),
        child: Text(
          label,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: textStyle,
        ),
      ),
    );
  }
}
