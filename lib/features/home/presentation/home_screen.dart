import '../../../core/voice.dart';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';
import '../../../core/widgets/app_menu_item.dart';

import '../../calendar/presentation/week_strip.dart';
import '../domain/dashboard_summary.dart';
import 'dashboard_panel.dart';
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
    this.onOpenCalendarDate,
    this.loadDashboard,
    this.routeObserver,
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
  final ValueChanged<DateTime>? onOpenCalendarDate;
  final Future<DashboardSummary> Function(DateTime)? loadDashboard;
  final RouteObserver<ModalRoute<dynamic>>? routeObserver;
  final Stream<ApiConnectionState>? connectivityStatuses;
  final VoidCallback? onOpenOtherActions;
  final VoidCallback? onOpenInventory;
  final VoidCallback? onOpenPurchase;
  final VoidCallback? onOpenOrder;
  final VoidCallback? onOpenTransfer;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with RestorationMixin, RouteAware {
  Future<DashboardSummary?>? _dashboard;
  ModalRoute<dynamic>? _route;

  void _reloadDashboard() {
    final loader = widget.loadDashboard;
    if (loader == null) return;
    // Convert an asynchronous read failure into an explicit unavailable state.
    // The future may complete before the nested LayoutBuilder subscribes, or
    // be superseded when another date is selected; neither should crash Home.
    _dashboard = _loadSafely(loader, _selectedDate);
  }

  Future<DashboardSummary?> _loadSafely(
    Future<DashboardSummary> Function(DateTime) loader,
    DateTime date,
  ) async {
    try {
      return await loader(date);
    } catch (_) {
      return null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (_route != route) {
      widget.routeObserver?.unsubscribe(this);
      _route = route;
      if (route != null) widget.routeObserver?.subscribe(this, route);
    }
  }

  @override
  void didPopNext() {
    if (mounted) setState(_reloadDashboard);
  }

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
    _reloadDashboard();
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
    // RestorationMixin initializes the date and starts the load once.
  }

  DateTime get _today =>
      DateTime(widget.now.year, widget.now.month, widget.now.day);

  void _selectDate(DateTime date) {
    setState(() {
      _selectedDate = date;
      _restoredSelectedDate.value = date.toIso8601String();
      _reloadDashboard();
    });
    widget.onDateSelected?.call(date);
  }

  void _openCalendar() {
    if (widget.onOpenCalendarDate != null) {
      widget.onOpenCalendarDate!(_selectedDate);
      return;
    }
    setState(() {
      _selectedDate = _today;
      _restoredSelectedDate.value = _today.toIso8601String();
    });
    widget.onOpenCalendar();
  }

  void _openSettings() {
    if (widget.loadDashboard != null) {
      widget.onOpenSettings();
      return;
    }
    setState(() {
      _selectedDate = _today;
      _restoredSelectedDate.value = _today.toIso8601String();
    });
    widget.onOpenSettings();
  }

  @override
  void dispose() {
    widget.routeObserver?.unsubscribe(this);
    _restoredSelectedDate.dispose();
    super.dispose();
  }

  Widget _dashboardActions(BuildContext context, double width) {
    final colors = Theme.of(context).colorScheme;
    final single =
        width < 300 || MediaQuery.textScalerOf(context).scale(14) > 20;
    final actions = <({String label, IconData icon, VoidCallback? callback})>[
      (
        label: 'Закупка',
        icon: Icons.shopping_cart_outlined,
        callback: widget.onOpenPurchase,
      ),
      (
        label: 'Заказ',
        icon: Icons.assignment_outlined,
        callback: widget.onOpenOrder,
      ),
      (
        label: 'Перемещение',
        icon: Icons.swap_horiz,
        callback: widget.onOpenTransfer,
      ),
      (
        label: 'Инвентаризация',
        icon: Icons.inventory_2_outlined,
        callback: widget.onOpenInventory,
      ),
    ];
    VoidCallback action(VoidCallback? callback) =>
        callback ??
        () => widget.onShowPlaceholder('Функция находится в разработке');
    return Column(
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final item in actions)
              SizedBox(
                width: single ? width : (width - 8) / 2,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 74),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 10,
                    ),
                    backgroundColor: colors.primary,
                    foregroundColor: colors.onPrimary,
                    shape: RoundedRectangleBorder(
                      borderRadius: AppTheme.controlBorderRadius,
                    ),
                  ),
                  onPressed: action(item.callback),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(item.icon),
                      const SizedBox(height: 4),
                      Text(
                        item.label,
                        textAlign: TextAlign.center,
                        softWrap: true,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final item in [
              (label: 'Прочие действия', callback: widget.onOpenOtherActions),
              (label: 'Настройки', callback: _openSettings),
            ])
              SizedBox(
                width: single ? width : (width - 8) / 2,
                child: OutlinedButton(
                  onPressed: action(item.callback),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.all(8),
                  ),
                  child: Text(item.label, textAlign: TextAlign.center),
                ),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          if (widget.loadDashboard != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text(
                'Леруа Закуп',
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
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
                    Command.calendar: widget.onOpenCalendar,
                    Command.settings: widget.onOpenSettings,
                    Command.otherActions: widget.onOpenOtherActions,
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
                        if (widget.loadDashboard != null) ...[
                          FutureBuilder<DashboardSummary?>(
                            key: ValueKey(_selectedDate),
                            future: _dashboard,
                            builder: (context, snapshot) {
                              if (snapshot.connectionState !=
                                  ConnectionState.done) {
                                return const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: Text('Загрузка плана…'),
                                );
                              }
                              if (snapshot.hasError || !snapshot.hasData) {
                                return TextButton(
                                  onPressed: () => setState(_reloadDashboard),
                                  child: const Text(
                                    'План не загружен. Повторить',
                                  ),
                                );
                              }
                              return DashboardPanel(
                                summary: snapshot.data!,
                                date: _selectedDate,
                                today: _today,
                                onOpenDate: (date) =>
                                    widget.onOpenCalendarDate?.call(date),
                              );
                            },
                          ),
                          const SizedBox(height: 8),
                        ],
                        if (widget.loadDashboard != null)
                          _dashboardActions(context, constraints.maxWidth),
                        if (widget.loadDashboard == null)
                          for (final label in _businessActions)
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight: label == 'Прочие действия'
                                    ? secondarySlot
                                    : primarySlot,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 3,
                                ),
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
                        if (widget.loadDashboard == null)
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
