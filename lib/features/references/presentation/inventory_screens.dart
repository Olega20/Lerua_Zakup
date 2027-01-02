import '../../../core/search/prefix_search.dart';
import '../../../core/voice.dart';
import '../../../core/voice_data.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/widgets/quantity_keyboard.dart';

import '../data/reference_data_repository.dart';

import 'product_inventory_screens.dart';
import 'reference_card_link.dart';

class InventoryHomeScreen extends StatefulWidget {
  const InventoryHomeScreen({super.key, required this.repository});
  final ReferenceDataRepository repository;

  @override
  State<InventoryHomeScreen> createState() => _InventoryHomeScreenState();
}

class _InventoryHomeScreenState extends State<InventoryHomeScreen> {
  List<Map<String, Object?>> sessions = [];
  List<Map<String, dynamic>> remoteInventories = [];
  String? remoteLoadError;
  List<Map<String, Object?>> organizations = [];
  List<Map<String, Object?>> warehouses = [];
  bool loading = true;
  Object? localLoadError;
  bool refreshing = false;
  bool remoteLoaded = false;
  Future<void>? _initialLocalLoad;

  @override
  void initState() {
    super.initState();
    _initialLocalLoad = _loadLocalData();
    unawaited(_initialLocalLoad!.then((_) => _refreshInBackground()));
  }

  /// Reads only SQLite data. The screen and draft creation never wait for
  /// network requests to MoySklad.
  Future<void> _loadLocalData() async {
    try {
      final values = await Future.wait([
        widget.repository.inventorySessions(),
        widget.repository.organizations(),
        widget.repository.warehouses(),
      ]);
      if (!mounted) return;
      setState(() {
        localLoadError = null;
        sessions = values[0]
            .where((session) => session['status'] != 'completed')
            .toList();
        organizations = values[1];
        warehouses = values[2];
        loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        localLoadError = error;
        loading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось загрузить локальные данные: $error'),
        ),
      );
    }
  }

  /// Refreshes reference data and MoySklad documents independently of the UI.
  Future<void> _refreshInBackground() async {
    if (!mounted || refreshing) return;
    setState(() => refreshing = true);

    List<Map<String, dynamic>>? remote;
    String? remoteError;
    final remoteFuture = widget.repository
        .moySkladInventories()
        .then((rows) {
          remote = rows;
        })
        .catchError((Object error) {
          remoteError = error.toString();
        });

    String? referenceError;
    try {
      await Future.wait<void>([
        widget.repository.syncOrganizations(),
        widget.repository.syncWarehouses(),
      ]);
    } catch (error) {
      referenceError = error.toString();
    }

    try {
      final values = await Future.wait([
        widget.repository.inventorySessions(),
        widget.repository.organizations(),
        widget.repository.warehouses(),
      ]);
      await remoteFuture;
      if (!mounted) return;
      setState(() {
        sessions = values[0]
            .where((session) => session['status'] != 'completed')
            .toList();
        organizations = values[1];
        warehouses = values[2];
        if (remote != null) remoteInventories = remote!;
        remoteLoaded = true;
        remoteLoadError = remoteError;
      });
      if (referenceError != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Не удалось обновить организации и склады: $referenceError',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось обновить локальные данные: $error'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => refreshing = false);
    }
  }

  Future<void> load() async {
    await _loadLocalData();
    if (mounted) unawaited(_refreshInBackground());
  }

  Future<void> createDraft([VoiceRequest? request]) async {
    // The local database is the only prerequisite. A background MoySklad
    // refresh must not disable creating a draft from cached references.
    await _initialLocalLoad;
    if (request != null &&
        (!request.valid ||
            !mounted ||
            ModalRoute.of(context)?.isCurrent != true)) {
      return;
    }
    if (!mounted) return;
    if (organizations.isEmpty || warehouses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Сначала синхронизируйте организации и склады'),
        ),
      );
      return;
    }
    final setup = await showDialog<_InventorySetupResult>(
      context: context,
      builder: (_) => InventorySetupDialog(
        initial: request,
        repository: widget.repository,
        organizations: organizations,
        warehouses: warehouses,
      ),
    );
    if (setup == null || !mounted) return;
    try {
      final id = await widget.repository.createInventoryDraft(
        organizationId: setup.organizationId,
        warehouseId: setup.warehouseId,
        storageLocationIds: setup.locationIds,
      );
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => InventorySessionScreen(
            repository: widget.repository,
            sessionId: id,
          ),
        ),
      );
      await load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось создать инвентаризацию: $error')),
        );
      }
    }
  }

  Future<void> deleteDraft(int id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить черновик?'),
        content: const Text(
          'Локальная инвентаризация и все введённые количества будут удалены. Документ в МойСклад не создавался.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.repository.deleteInventoryDraft(id);
      await load();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось удалить черновик: $error')),
      );
    }
  }

  Future<void> openMoySkladInventory(Map<String, dynamic> inventory) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => MoySkladInventoryScreen(
          repository: widget.repository,
          inventory: inventory,
        ),
      ),
    );
    await load();
  }

  Future<void> openSession(int id) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => InventorySessionScreen(
          repository: widget.repository,
          sessionId: id,
        ),
      ),
    );
    await load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Инвентаризация'),
      actions: [
        IconButton(
          tooltip: refreshing ? 'Обновление данных…' : 'Обновить',
          onPressed: refreshing ? null : load,
          icon: refreshing
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh),
        ),
      ],
    ),
    floatingActionButton: WarehouseStart(
      newAction: Command.inventory,
      open: createDraft,
      child: FloatingActionButton.extended(
        onPressed: createDraft,
        icon: const Icon(Icons.add),
        label: const Text('Новая'),
      ),
    ),
    body: loading
        ? const Center(child: CircularProgressIndicator())
        : localLoadError != null
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline, size: 40),
                  const SizedBox(height: 12),
                  const Text('Не удалось загрузить локальные данные'),
                  const SizedBox(height: 8),
                  Text(localLoadError.toString(), textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: load,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Повторить'),
                  ),
                ],
              ),
            ),
          )
        : ListView(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 72),
            children: [
              if (remoteLoadError != null)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.cloud_off_outlined),
                    title: const Text(
                      'Не удалось загрузить документы МойСклад',
                    ),
                    subtitle: Text(remoteLoadError!),
                    trailing: IconButton(
                      tooltip: 'Повторить',
                      onPressed: load,
                      icon: const Icon(Icons.refresh),
                    ),
                  ),
                ),
              if (sessions.isNotEmpty) ...[
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 12, 4, 8),
                  child: Text(
                    'Локальные черновики',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                ...sessions.map((session) {
                  final status = session['status'] as String;
                  final completed = status == 'completed';
                  final failed = status == 'sync_failed';
                  return Card(
                    child: ListTile(
                      leading: Icon(
                        completed
                            ? Icons.check_circle_outline
                            : failed
                            ? Icons.error_outline
                            : Icons.inventory_2_outlined,
                        color: completed
                            ? Colors.green
                            : failed
                            ? Theme.of(context).colorScheme.error
                            : null,
                      ),
                      title: Text(session['warehouse_name_snapshot'] as String),
                      subtitle: Text(
                        '${session['organization_name_snapshot']} • ${_inventoryStatus(status)}',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (status == 'draft')
                            IconButton(
                              tooltip: 'Удалить черновик',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () =>
                                  deleteDraft(session['id'] as int),
                            ),
                          const Icon(Icons.chevron_right),
                        ],
                      ),
                      onTap: () => openSession(session['id'] as int),
                    ),
                  );
                }),
              ],
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 18, 4, 8),
                child: Text(
                  'Инвентаризации МойСклад',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              if (!remoteLoaded && remoteInventories.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (remoteInventories.isEmpty && remoteLoadError == null)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('В МойСклад инвентаризаций не найдено'),
                ),
              ...remoteInventories.map((inventory) {
                final name = inventory['name']?.toString() ?? 'Инвентаризация';
                final store = _inventoryRelatedName(inventory['store']);
                final organization = _inventoryRelatedName(
                  inventory['organization'],
                );
                final moment =
                    inventory['moment']?.toString() ??
                    inventory['created']?.toString() ??
                    '';
                final state = _inventoryRelatedName(inventory['state']);
                final comment =
                    inventory['description']?.toString().trim() ?? '';
                return Card(
                  child: ListTile(
                    leading: const Icon(Icons.cloud_done_outlined),
                    title: Text(name),
                    subtitle: Text(
                      [
                        if (store.isNotEmpty) store,
                        if (organization.isNotEmpty) organization,
                        if (moment.isNotEmpty) moment.replaceFirst('T', ' '),
                        if (state.isNotEmpty) state,
                        if (comment.isNotEmpty) comment,
                      ].join(' • '),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => openMoySkladInventory(inventory),
                  ),
                );
              }),
            ],
          ),
  );
}

String _inventoryRelatedName(Object? value) {
  if (value is Map) {
    return value['name']?.toString() ?? '';
  }
  return '';
}

String _inventoryStatus(String status) => switch (status) {
  'completed' => 'Отправлена в МойСклад',
  'sync_failed' => 'Ошибка отправки — можно повторить',
  'syncing' => 'Отправка',
  _ => 'Черновик',
};

class _InventorySetupResult {
  const _InventorySetupResult({
    required this.organizationId,
    required this.warehouseId,
    required this.locationIds,
  });
  final int organizationId;
  final int warehouseId;
  final List<int> locationIds;
}

class InventorySetupDialog extends StatefulWidget {
  final VoiceRequest? initial;
  const InventorySetupDialog({
    this.initial,
    super.key,
    required this.repository,
    required this.organizations,
    required this.warehouses,
  });

  final ReferenceDataRepository repository;
  final List<Map<String, Object?>> organizations;
  final List<Map<String, Object?>> warehouses;

  @override
  State<InventorySetupDialog> createState() => _InventorySetupDialogState();
}

class _InventorySetupDialogState extends State<InventorySetupDialog> {
  int? organizationId;
  int? warehouseId;
  List<Map<String, Object?>> locations = [];
  final Set<int> selectedLocations = {};
  bool loadingLocations = false;
  Object? locationsError;
  int _locationGeneration = 0;

  @override
  void initState() {
    super.initState();
    organizationId = widget.organizations.first['id'] as int;
    warehouseId = widget.warehouses.first['id'] as int;
    loadLocations();
  }

  Future<void> loadLocations({bool all = true}) async {
    final id = warehouseId;
    if (id == null) return;
    final generation = ++_locationGeneration;
    setState(() {
      loadingLocations = true;
      locationsError = null;
    });
    try {
      final rows = await widget.repository.storageLocations(id);
      if (!mounted || warehouseId != id || generation != _locationGeneration)
        return;
      setState(() {
        locations = rows;
        selectedLocations
          ..clear()
          ..addAll(all ? rows.map((row) => row['id'] as int) : const <int>[]);
        loadingLocations = false;
      });
    } catch (error) {
      if (mounted && warehouseId == id && generation == _locationGeneration)
        setState(() {
          loadingLocations = false;
          locationsError = error;
          locations = [];
          selectedLocations.clear();
        });
    }
  }

  bool get canCreate =>
      !loadingLocations &&
      locationsError == null &&
      organizationId != null &&
      warehouseId != null &&
      selectedLocations.isNotEmpty;
  void create() {
    if (!canCreate) return;
    Navigator.pop(
      context,
      _InventorySetupResult(
        organizationId: organizationId!,
        warehouseId: warehouseId!,
        locationIds: selectedLocations.toList(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final surface =
        theme.dialogTheme.backgroundColor ??
        theme.colorScheme.surfaceContainerHigh;
    final title = WarehouseTitle(
      title: 'Новая инвентаризация',
      initial: widget.initial,
      rows: widget.warehouses,
      select: (ids) async {
        setState(() {
          warehouseId = ids.single;
          locations = [];
          selectedLocations.clear();
        });
        await loadLocations(all: false);
        return mounted &&
            warehouseId == ids.single &&
            locations.isNotEmpty &&
            locationsError == null;
      },
      confirm: (ids) {
        if (warehouseId != ids.single ||
            loadingLocations ||
            locationsError != null) {
          return;
        }
        selectedLocations
          ..clear()
          ..addAll(locations.map((row) => row['id'] as int));
        create();
      },
    );
    final form = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownButtonFormField<int>(
          itemHeight: null,
          isDense: false,
          initialValue: organizationId,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Организация'),
          items: widget.organizations
              .map(
                (row) => DropdownMenuItem(
                  value: row['id'] as int,
                  child: Text(
                    row['name'] as String,
                    softWrap: true,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              )
              .toList(),
          onChanged: (value) => setState(() => organizationId = value),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          itemHeight: null,
          isDense: false,
          key: ValueKey(warehouseId),
          initialValue: warehouseId,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Склад'),
          items: widget.warehouses
              .map(
                (row) => DropdownMenuItem(
                  value: row['id'] as int,
                  child: Text(
                    row['name'] as String,
                    softWrap: true,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              )
              .toList(),
          onChanged: (value) {
            setState(() {
              warehouseId = value;
              locations = [];
              selectedLocations.clear();
            });
            loadLocations();
          },
        ),
        const SizedBox(height: 16),
        const Text(
          'Места хранения',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        Text(
          selectedLocations.isEmpty
              ? 'Выберите места хранения.'
              : 'Можно изменить выбор мест.',
        ),
        if (loadingLocations)
          const LinearProgressIndicator()
        else if (locationsError != null) ...[
          Text('Не удалось загрузить места хранения: $locationsError'),
          TextButton(onPressed: loadLocations, child: const Text('Повторить')),
        ] else if (locations.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('Для этого склада не настроены места хранения'),
          )
        else ...[
          CheckboxListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 8,
            ),
            value: selectedLocations.length == locations.length,
            title: const Text('Все места хранения'),
            onChanged: (value) => setState(() {
              selectedLocations
                ..clear()
                ..addAll(
                  value == true
                      ? locations.map((row) => row['id'] as int)
                      : const <int>[],
                );
            }),
          ),
          ...locations.map((row) {
            final id = row['id'] as int;
            return CheckboxListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 8,
              ),
              value: selectedLocations.contains(id),
              title: Text(row['name'] as String),
              onChanged: (value) => setState(() {
                if (value == true) {
                  selectedLocations.add(id);
                } else {
                  selectedLocations.remove(id);
                }
              }),
            );
          }),
        ],
      ],
    );
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      backgroundColor: surface,
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              child: DefaultTextStyle(
                style: theme.textTheme.titleMedium!.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                child: title,
              ),
            ),
            Flexible(
              // List tiles paint their ink on the nearest Material. Keep
              // that Material inside the clip so it cannot draw over the
              // title or footer when the tiles scroll.
              child: ClipRect(
                child: Material(
                  color: surface,
                  child: SingleChildScrollView(
                    clipBehavior: Clip.hardEdge,
                    // The dropdown label floats above the field. Leave room
                    // for it inside the clipped scrolling viewport.
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                    child: form,
                  ),
                ),
              ),
            ),
            // A separate, opaque footer occupies its own layout space.
            // Scrolling checkboxes cannot paint or receive taps underneath it.
            ColoredBox(
              color: surface,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    child: OverflowBar(
                      alignment: MainAxisAlignment.end,
                      spacing: 8,
                      overflowSpacing: 4,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Отмена'),
                        ),
                        FilledButton(
                          onPressed: canCreate ? create : null,
                          child: const Text('Создать'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class InventorySessionScreen extends StatefulWidget {
  const InventorySessionScreen({
    super.key,
    required this.repository,
    required this.sessionId,
  });

  final ReferenceDataRepository repository;
  final int sessionId;

  @override
  State<InventorySessionScreen> createState() => _InventorySessionScreenState();
}

class _InventorySessionScreenState extends State<InventorySessionScreen> {
  final TextEditingController quantityController = TextEditingController();
  final FocusNode quantityFocus = FocusNode();
  final TextEditingController listSearchController = TextEditingController();
  final ScrollController listScrollController = ScrollController(
    keepScrollOffset: false,
  );

  List<int> get visibleLineIndices {
    final query = PrefixSearch(listSearchController.text);
    return List.generate(
      lines.length,
      (i) => i,
    ).where((i) => query.matches(lines[i]['product_name_snapshot'])).toList();
  }

  String _locationLabel(Map<String, Object?> item) {
    final name = item['storage_location_name']?.toString().trim() ?? '';
    return 'Место хранения: ${name.isEmpty ? '—' : name}';
  }

  String _countSummary(Map<String, Object?> item) {
    final actual = item['actual_quantity'] as num?;
    final book = item['expected_stock'] as num?;
    final unit = item['uom_name_snapshot'] ?? '';
    final status = actual == null
        ? 'Не посчитано'
        : book != null && (actual - book).abs() > 0.00000001
        ? 'Расхождение'
        : 'Посчитано';
    return '${_locationLabel(item)}\nУчёт: ${book == null ? '—' : _formatQuantity(book.toDouble())} • '
        'Факт: ${actual == null ? 'не внесён' : _formatQuantity(actual.toDouble())} $unit\n$status';
  }

  double _listRowExtent(int itemIndex) {
    final theme = Theme.of(context);
    final width = (MediaQuery.sizeOf(context).width - 152).clamp(
      72.0,
      double.infinity,
    );
    double measure(String text, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: width);
      final result = painter.height;
      painter.dispose();
      return result;
    }

    final item = lines[itemIndex];
    return (measure(
                  item['product_name_snapshot'] as String,
                  theme.listTileTheme.titleTextStyle ??
                      theme.textTheme.titleMedium,
                ) +
                measure(
                  _countSummary(item),
                  theme.listTileTheme.subtitleTextStyle ??
                      theme.textTheme.bodyMedium,
                ) +
                24)
            .clamp(64.0, double.infinity) +
        4;
  }

  void _anchorCurrentListRow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !listMode || !listScrollController.hasClients) return;
      final visibleIndex = visibleLineIndices.indexOf(index);
      if (visibleIndex < 0) return;
      final extent = listScrollController.position.maxScrollExtent;
      listScrollController.jumpTo(
        visibleLineIndices
            .take(visibleIndex)
            .fold<double>(0, (sum, i) => sum + _listRowExtent(i))
            .clamp(0.0, extent)
            .toDouble(),
      );
    });
  }

  List<Map<String, Object?>> lines = [];
  Map<String, Object?>? session;
  int index = 0;
  bool loading = true;
  Object? loadError;
  bool listMode = false;
  bool syncing = false;
  bool actionBusy = false;
  bool allowPop = false;
  String? saveError;
  int saveRevision = 0;
  bool get editable => session?['status'] == 'draft';
  bool get busy => actionBusy || syncing;
  Future<void> _saveQueue = Future<void>.value();

  Map<String, Object?>? get current => lines.isEmpty ? null : lines[index];

  @override
  void initState() {
    super.initState();
    load();
  }

  Widget _productLink(
    Map<String, Object?> line, {
    TextStyle? style,
    TextAlign? textAlign,
    int? maxLines,
  }) => ReferenceCardLink(
    line['product_name_snapshot'] as String,
    style: style,
    textAlign: textAlign,
    maxLines: maxLines,
    onTap: busy || line['product_id'] is! int
        ? null
        : () async {
            final productId = line['product_id'] as int;
            await openProductDetails(context, widget.repository, productId);
            final product = await widget.repository.productById(productId);
            if (!mounted ||
                product == null ||
                session?['status'] == 'completed')
              return;
            setState(() {
              for (final item in lines.where(
                (row) => row['product_id'] == productId,
              )) {
                item['product_name_snapshot'] = product['name'];
              }
            });
          },
  );

  Future<void> load() async {
    setState(() {
      loading = true;
      loadError = null;
    });
    try {
      final values = await Future.wait([
        widget.repository.inventoryLines(widget.sessionId),
        widget.repository.inventorySessions(),
      ]);
      if (!mounted) return;
      final allSessions = values[1];
      final found = allSessions.cast<Map<String, Object?>>().where(
        (row) => row['id'] == widget.sessionId,
      );
      setState(() {
        lines = values[0]
            .map((line) => Map<String, Object?>.from(line))
            .toList();
        session = found.isEmpty ? null : found.first;
        index = lines.isEmpty ? 0 : index.clamp(0, lines.length - 1);
        if (!editable) listMode = true;
        loading = false;
      });
      _showCurrentValue();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        loadError = error;
        loading = false;
      });
    }
  }

  void _showCurrentValue() {
    final value = current?['actual_quantity'];
    quantityController.text = value == null
        ? ''
        : _formatQuantity((value as num).toDouble());
    if (mounted) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && editable && !listMode && current != null)
        quantityFocus.requestFocus();
    });
  }

  String _formatQuantity(double value) => value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toString();

  double? _parseCurrent() {
    final text = quantityController.text.trim().replaceAll(',', '.');
    final value = text.isEmpty ? null : double.tryParse(text);
    if (text.isNotEmpty && (value == null || !value.isFinite || value < 0)) {
      throw const FormatException('Введите корректное количество');
    }
    return value;
  }

  Future<void> _persistCount(int id, double? value) async {
    await widget.repository.saveInventoryCount(id, value);
    final lineIndex = lines.indexWhere((item) => item['id'] == id);
    if (mounted && lineIndex >= 0)
      setState(() {
        lines[lineIndex] = {
          ...lines[lineIndex],
          'actual_quantity': value,
          if (value != null) 'include_in_inventory': 1,
        };
      });
  }

  void _persistCurrentQuietly() {
    if (!editable || busy || listMode || current == null) return;
    final id = current!['id'] as int;
    final revision = ++saveRevision;
    double? value;
    try {
      value = _parseCurrent();
      if (mounted) setState(() => saveError = null);
    } catch (error) {
      if (mounted) setState(() => saveError = error.toString());
      return;
    }
    _saveQueue = _saveQueue.then((_) => _persistCount(id, value)).catchError((
      Object error,
    ) {
      if (mounted && saveRevision == revision)
        setState(() => saveError = 'Не сохранено: $error');
    });
  }

  Future<void> _flushCurrent() async {
    await _saveQueue;
    if (!editable || current == null || listMode) return;
    final value = _parseCurrent();
    final line = current!;
    if (line['actual_quantity'] != value ||
        saveError != null ||
        value != null && line['include_in_inventory'] != 1) {
      await _persistCount(line['id'] as int, value);
    }
    if (mounted) setState(() => saveError = null);
  }

  // Voice writes only local count values. Never finish, reopen, or sync a session.
  Future<String?> _voiceData(String text, bool Function() stillValid) async {
    if (!editable || busy || !mounted || !stillValid()) {
      return 'Откройте черновик инвентаризации.';
    }
    final rows = lines
        .map(
          (row) => <String, Object?>{
            ...row,
            'warehouse_name_snapshot': session?['warehouse_name_snapshot'],
            'storage_location_name_snapshot': row['storage_location_name'],
          },
        )
        .toList();
    final parsed = parseVoiceLines(
      text,
      unitNames: rows
          .map((row) => row['uom_name_snapshot']?.toString() ?? '')
          .where((unit) => unit.isNotEmpty)
          .toList(),
    );
    if (parsed == null || parsed.isEmpty)
      return 'Назовите товар, количество и единицу.';
    final values = <(int, double, String, String)>[];
    final seen = <int>{};
    for (final input in parsed) {
      final candidates = matchVoiceRows(
        input.product.trim().isEmpty && current != null
            ? VoiceLineInput(
                product: current!['product_name_snapshot'].toString(),
                quantity: input.quantity,
                unit: input.unit,
                warehouse: input.warehouse,
                location: input.location,
                supplier: input.supplier,
              )
            : input,
        input.product.trim().isEmpty && current != null
            ? rows.where((row) => row['id'] == current!['id']).toList()
            : rows,
      );
      if (candidates.length != 1) {
        return candidates.isEmpty
            ? 'Товар «${input.product}» не найден в этой инвентаризации.'
            : 'Уточните товар: ${candidates.take(4).map((row) => row['product_name_snapshot']).join(', ')}.';
      }
      final row = candidates.single;
      final unit = row['uom_name_snapshot']?.toString() ?? '';
      if (unit.isEmpty ||
          (input.unit != null &&
              normalizeVoiceUnit(input.unit!) != normalizeVoiceUnit(unit))) {
        return 'Для «${row['product_name_snapshot']}» используется $unit.';
      }
      final id = row['id'] as int;
      if (!seen.add(id))
        return 'Повтор товара «${row['product_name_snapshot']}». Уточните количество.';
      if (!input.quantity.isFinite || input.quantity < 0)
        return 'Некорректное количество.';
      values.add((
        id,
        input.quantity,
        row['product_name_snapshot'].toString(),
        unit,
      ));
    }
    if (!stillValid()) return 'Команда отменена.';
    setState(() => actionBusy = true);
    try {
      await _saveQueue;
      if (!mounted || !editable || !stillValid()) return 'Команда отменена.';
      await widget.repository.saveVoiceInventoryCounts(
        sessionId: widget.sessionId,
        values: values
            .map(
              (value) => (lineId: value.$1, quantity: value.$2, unit: value.$4),
            )
            .toList(),
        stillValid: () => mounted && editable && stillValid(),
      );
      if (mounted) {
        final lastId = values.last.$1;
        setState(() {
          for (final value in values) {
            final rowIndex = lines.indexWhere((row) => row['id'] == value.$1);
            if (rowIndex < 0) continue;
            lines[rowIndex] = {
              ...lines[rowIndex],
              'actual_quantity': value.$2,
              'include_in_inventory': 1,
            };
            // Do not discard an unrelated, manually entered value whose save failed.
            if (index == rowIndex) saveError = null;
            if (value.$1 == lastId && saveError == null) index = rowIndex;
          }
          if (saveError == null &&
              listMode &&
              !visibleLineIndices.contains(index))
            listSearchController.clear();
        });
        if (saveError == null) {
          _showCurrentValue();
          if (listMode) _anchorCurrentListRow();
        }
      }
      return 'Учтено: ${values.map((v) => '${v.$3} ${_formatQuantity(v.$2)} ${v.$4}').join('; ')}.';
    } catch (_) {
      return 'Не удалось сохранить инвентаризацию. Проверьте черновик.';
    } finally {
      if (mounted) setState(() => actionBusy = false);
    }
  }

  Future<void> _draftAction(Future<void> Function() action) async {
    if (!editable || busy) return;
    setState(() => actionBusy = true);
    try {
      await _flushCurrent();
      if (mounted) await action();
    } catch (error) {
      if (!mounted) return;
      setState(() => saveError = error.toString());
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.toString())));
    } finally {
      if (mounted) setState(() => actionBusy = false);
    }
  }

  Future<void> _move(int delta) => _draftAction(() async {
    if (index + delta < 0 || index + delta >= lines.length) return;
    setState(() => index += delta);
    _showCurrentValue();
  });
  Future<void> _toggleListMode() async {
    if (busy) return;
    if (!editable) {
      setState(() {
        listMode = !listMode;
        if (listMode && !visibleLineIndices.contains(index))
          listSearchController.clear();
      });
      if (listMode) _anchorCurrentListRow();
      return;
    }
    await _draftAction(() async {
      setState(() {
        listMode = !listMode;
        if (listMode && !visibleLineIndices.contains(index))
          listSearchController.clear();
      });
      if (listMode) {
        quantityFocus.unfocus();
        _anchorCurrentListRow();
      } else {
        _showCurrentValue();
      }
    });
  }

  Future<void> _selectListItem(int selected) => _draftAction(() async {
    setState(() {
      index = selected;
      listMode = false;
    });
    _showCurrentValue();
  });
  Future<void> _exitDraft() => _draftAction(() async {
    allowPop = true;
    Navigator.pop(context);
  });
  Future<void> _finish() => _draftAction(() async {
    final skipped = lines
        .where(
          (line) =>
              line['actual_quantity'] == null &&
              line['include_in_inventory'] == 1,
        )
        .toList();
    Set<int> zeroLineIds = {};
    if (skipped.isNotEmpty) {
      final selected = skipped.map((line) => line['id'] as int).toSet();
      final selectedZeros = await showDialog<Set<int>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 12,
            ),
            title: Text('Пропущено товаров: ${skipped.length}'),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Отмеченные позиции будут переданы с фактическим количеством 0. Снимите отметки с товаров, которых вы не считали: они не попадут в документ.',
                  ),
                  Text(
                    'Выбрано к обнулению: ${selected.length} из ${skipped.length}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: (MediaQuery.sizeOf(context).height * 0.35)
                        .clamp(100, 260)
                        .toDouble(),
                    child: ListView(
                      children: skipped.map((line) {
                        final id = line['id'] as int;
                        return CheckboxListTile(
                          dense: true,
                          value: selected.contains(id),
                          title: Text(line['product_name_snapshot'].toString()),
                          onChanged: (value) => update(() {
                            if (value == true) {
                              selected.add(id);
                            } else {
                              selected.remove(id);
                            }
                          }),
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Отмена'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, <int>{}),
                child: const Text('Нет, не учитывать'),
              ),
              FilledButton(
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.pop(dialogContext, Set<int>.of(selected)),
                child: const Text('Да, обнулить отмеченные'),
              ),
            ],
          ),
        ),
      );
      if (selectedZeros == null || !mounted) return;
      zeroLineIds = selectedZeros;
    }
    if (!mounted) return;
    final included =
        lines
            .where(
              (line) =>
                  line['include_in_inventory'] == 1 &&
                  line['actual_quantity'] != null,
            )
            .length +
        zeroLineIds.length;
    if (included == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Нет позиций для отправки. Введите фактическое количество или отметьте нулевые.',
          ),
        ),
      );
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('Отправить инвентаризацию?'),
        content: Text(
          'Будет создан документ в МойСклад для склада «${session?['warehouse_name_snapshot']}». В документ попадёт $included позиций. Нулевых из пропущенных: ${zeroLineIds.length}; исключено пропущенных: ${skipped.length - zeroLineIds.length}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Продолжить позже'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Отправить'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    await _syncInventory(
      zeroLineIds: zeroLineIds,
      expectedSkippedLineIds: skipped.map((line) => line['id'] as int).toSet(),
    );
  });

  Future<void> _syncInventory({
    Set<int>? zeroLineIds,
    Set<int>? expectedSkippedLineIds,
  }) async {
    if (syncing) return;
    setState(() => syncing = true);
    try {
      await widget.repository.syncInventorySession(
        widget.sessionId,
        zeroLineIds: zeroLineIds,
        expectedSkippedLineIds: expectedSkippedLineIds,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Инвентаризация подтверждена в МойСклад')),
      );
      allowPop = true;
      Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        await load();
        if (mounted)
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Не удалось подтвердить отправку. Проверьте статус: $error',
              ),
            ),
          );
      }
    } finally {
      if (mounted) setState(() => syncing = false);
    }
  }

  @override
  void dispose() {
    quantityController.dispose();
    quantityFocus.dispose();
    listSearchController.dispose();
    listScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (loadError != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Инвентаризация')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 40),
                const SizedBox(height: 12),
                const Text('Не удалось загрузить инвентаризацию'),
                const SizedBox(height: 8),
                Text(loadError.toString(), textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: load,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Повторить'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (session == null || lines.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Инвентаризация')),
        body: const Center(child: Text('В инвентаризации нет товаров')),
      );
    }
    final completed = session!['status'] == 'completed';
    final line = current!;
    final fieldUnit = line['uom_name_snapshot']?.toString() ?? '';
    final inlineBaseUnit = fieldUnit.isNotEmpty && fieldUnit.length <= 6;
    final expected = line['expected_stock'];
    final visible = listMode ? visibleLineIndices : const <int>[];
    final editor = PopScope(
      canPop: allowPop || !editable && !busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !busy && editable) _exitDraft();
      },
      child: Scaffold(
        resizeToAvoidBottomInset: listMode,
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context).scale(16) > 20
              ? 88
              : 60,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Инвентаризация',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(
                    '${index + 1} из ${lines.length}',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ],
              ),
              Tooltip(
                message:
                    '${session?['warehouse_name_snapshot']} • ${session?['organization_name_snapshot']}',
                child: Text(
                  '${session?['warehouse_name_snapshot']} • ${session?['organization_name_snapshot']}',
                  style: Theme.of(context).textTheme.labelSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: listMode ? 'Поштучный режим' : 'Список товаров',
              onPressed: busy ? null : _toggleListMode,
              icon: Icon(
                listMode ? Icons.view_agenda_outlined : Icons.list_alt,
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            if (listMode)
              ColoredBox(
                color: Theme.of(context).colorScheme.surface,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                      child: Text(
                        'Склад: ${session?['warehouse_name_snapshot'] ?? '—'}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                      child: TextField(
                        key: const ValueKey('inventory-list-search'),
                        controller: listSearchController,
                        decoration: InputDecoration(
                          prefixIcon: const Icon(Icons.search),
                          hintText: 'Поиск товара',
                          suffixIcon: listSearchController.text.isEmpty
                              ? null
                              : IconButton(
                                  icon: const Icon(Icons.clear),
                                  onPressed: () {
                                    listSearchController.clear();
                                    setState(() {});
                                    _anchorCurrentListRow();
                                  },
                                ),
                        ),
                        onChanged: (_) {
                          setState(() {});
                          if (listScrollController.hasClients)
                            listScrollController.jumpTo(0);
                        },
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: listMode
                  ? visible.isEmpty
                        ? const Center(child: Text('Товары не найдены'))
                        : ClipRect(
                            child: Material(
                              color: Theme.of(context).colorScheme.surface,
                              child: ListView.builder(
                                clipBehavior: Clip.hardEdge,
                                padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                                controller: listScrollController,
                                itemExtentBuilder: (visibleIndex, _) =>
                                    _listRowExtent(visible[visibleIndex]),
                                itemCount: visible.length,
                                itemBuilder: (context, visibleIndex) {
                                  final itemIndex = visible[visibleIndex];
                                  final item = lines[itemIndex];
                                  final actual = item['actual_quantity'];
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: ListTile(
                                      selected: itemIndex == index,
                                      leading: CircleAvatar(
                                        child: Text('${itemIndex + 1}'),
                                      ),
                                      title: _productLink(item),
                                      subtitle: Text(_countSummary(item)),
                                      trailing: itemIndex == index
                                          ? const Icon(Icons.edit)
                                          : actual == null
                                          ? const Icon(
                                              Icons.radio_button_unchecked,
                                            )
                                          : const Icon(
                                              Icons.check_circle_outline,
                                              color: Colors.green,
                                            ),
                                      onTap: !editable || busy
                                          ? null
                                          : () => _selectListItem(itemIndex),
                                    ),
                                  );
                                },
                              ),
                            ),
                          )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                      children: [
                        _productLink(
                          line,
                          style: Theme.of(context).textTheme.headlineSmall,
                          textAlign: TextAlign.center,
                        ),
                        Text(
                          'Склад: ${session?['warehouse_name_snapshot'] ?? '—'}',
                          textAlign: TextAlign.center,
                        ),
                        Text(_locationLabel(line), textAlign: TextAlign.center),
                        const SizedBox(height: 6),
                        Text(
                          'Остаток по учёту: ${expected == null ? '—' : '${_formatQuantity((expected as num).toDouble())} ${line['uom_name_snapshot']}'}',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: quantityController,
                          focusNode: quantityFocus,
                          readOnly: true,
                          showCursor: true,
                          maxLines: 3,
                          minLines: 1,
                          textAlignVertical: TextAlignVertical.center,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineMedium,
                          decoration: InputDecoration(
                            labelText: 'Фактическое количество',
                            errorText: saveError,
                            errorMaxLines: 3,
                            border: const OutlineInputBorder(),
                            suffix: inlineBaseUnit
                                ? Text(
                                    fieldUnit,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  )
                                : null,
                          ),
                        ),
                        if (!inlineBaseUnit) ...[
                          const SizedBox(height: 8),
                          Text(
                            fieldUnit,
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                        if (completed)
                          const Padding(
                            padding: EdgeInsets.only(top: 20),
                            child: Text('Документ уже отправлен в МойСклад'),
                          ),
                      ],
                    ),
            ),
            if (editable && !listMode)
              QuantityKeyboard(
                controller: quantityController,
                enabled: !busy,
                onChanged: _persistCurrentQuietly,
              ),
            if (editable && !listMode)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
                  child: VoiceTarget(
                    actions: {
                      Command.previous: index > 0 && !busy
                          ? () => _move(-1)
                          : null,
                    },
                    child: Row(
                      children: [
                        if (index > 0)
                          Expanded(
                            child: OutlinedButton(
                              onPressed: busy ? null : () => _move(-1),
                              child: const Text('Назад'),
                            ),
                          ),
                        if (index > 0) const SizedBox(width: 6),
                        Expanded(
                          flex: 2,
                          child: VoiceNextButton(
                            disabled: busy,
                            last: index == lines.length - 1,
                            next: () => _move(1),
                            finish: _finish,
                            child: Text(
                              index == lines.length - 1
                                  ? 'Синхронизировать'
                                  : 'Далее',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (!editable && !completed)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        session?['sync_error']?.toString() ?? 'Отправка не завершена. Количество заблокировано до сверки.',
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                      ),
                      FilledButton(
                        onPressed: busy ? null : () => _syncInventory(),
                        child: const Text('Проверить отправку'),
                      ),
                    ],
                  ),
                ),
              ),
            if (syncing) const LinearProgressIndicator(),
          ],
        ),
      ),
    );
    return VoiceTarget(
      actions: const {},
      dataCommand: Command.inventory,
      dataReady: editable && !busy,
      onData: _voiceData,
      child: editor,
    );
  }
}

class MoySkladInventoryScreen extends StatefulWidget {
  const MoySkladInventoryScreen({
    super.key,
    required this.repository,
    required this.inventory,
  });

  final ReferenceDataRepository repository;
  final Map<String, dynamic> inventory;

  @override
  State<MoySkladInventoryScreen> createState() =>
      _MoySkladInventoryScreenState();
}

class _MoySkladInventoryScreenState extends State<MoySkladInventoryScreen> {
  List<Map<String, dynamic>> positions = [];
  bool loading = true;
  bool saving = false;
  String? error;

  String get inventoryId => widget.inventory['id']?.toString() ?? '';
  String get inventoryName =>
      widget.inventory['name']?.toString() ?? 'Инвентаризация';

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      if (inventoryId.isEmpty) {
        throw StateError('МойСклад не вернул идентификатор документа.');
      }
      final rows = await widget.repository.moySkladInventoryPositions(
        inventoryId,
      );
      if (!mounted) return;
      setState(() {
        positions = rows;
        loading = false;
      });
    } catch (exception) {
      if (!mounted) return;
      setState(() {
        error = exception.toString();
        loading = false;
      });
    }
  }

  Future<void> _openLocalProduct(String moyskladId) async {
    final id = await widget.repository.localProductId(moyskladId);
    if (!mounted) return;
    if (id == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Товар отсутствует в локальном справочнике'),
        ),
      );
      return;
    }
    await openProductDetails(context, widget.repository, id);
  }

  Future<void> editPosition(Map<String, dynamic> position) async {
    if (saving || loading) return;
    final positionId = position['id']?.toString();
    final actual = position['quantity'];
    if (positionId == null ||
        positionId.isEmpty ||
        actual is! num ||
        !actual.isFinite ||
        actual < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Не удалось подтвердить фактическое количество позиции. Обновите документ.',
          ),
        ),
      );
      return;
    }
    final assortment = position['assortment'];
    final meta = assortment is Map ? assortment['meta'] : null;
    final href = meta is Map ? meta['href']?.toString() : null;
    final parts = href == null
        ? <String>[]
        : Uri.tryParse(href)?.pathSegments ?? <String>[];
    if (parts.length < 3 ||
        parts[parts.length - 3] != 'entity' ||
        parts[parts.length - 2] != 'product' ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(parts.last)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Не удалось подтвердить товар позиции. Обновите документ.',
          ),
        ),
      );
      return;
    }
    final expectedProductId = parts.last;
    final productName = assortment is Map
        ? assortment['name']?.toString() ?? 'Товар'
        : 'Товар';
    final uom = assortment is Map ? assortment['uom'] : null;
    final unit = uom is Map ? uom['name']?.toString() ?? '' : '';
    setState(() => saving = true);
    try {
      final quantity = await showDialog<double>(
        context: context,
        builder: (_) => _InventoryPositionEditDialog(
          productName: productName,
          quantity: actual.toDouble(),
          unit: unit,
        ),
      );
      if (quantity == null || !mounted) return;
      await widget.repository.updateMoySkladInventoryPosition(
        inventoryId: inventoryId,
        positionId: positionId,
        productName: productName,
        quantity: quantity,
        documentName: inventoryName,
        expectedQuantity: actual.toDouble(),
        expectedProductId: expectedProductId,
      );
      await load();
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Изменение подтверждено в МойСклад')),
        );
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось подтвердить изменение: $error')),
        );
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = _inventoryRelatedName(widget.inventory['store']);
    final organization = _inventoryRelatedName(
      widget.inventory['organization'],
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(inventoryName),
        actions: [
          IconButton(
            tooltip: 'Обновить из МойСклад',
            onPressed: loading || saving ? null : load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: load,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Повторить'),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                if (saving) const LinearProgressIndicator(),
                ListTile(
                  title: Text(store.isEmpty ? 'Склад не указан' : store),
                  subtitle: Text(
                    organization.isEmpty
                        ? 'Документ загружен непосредственно из МойСклад'
                        : organization,
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: positions.isEmpty
                      ? const Center(child: Text('В документе нет позиций'))
                      : ListView.separated(
                          itemCount: positions.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final position = positions[index];
                            final assortment = position['assortment'];
                            final moyskladProductId = assortment is Map
                                ? assortment['id']?.toString()
                                : null;
                            final productName = assortment is Map
                                ? assortment['name']?.toString() ?? 'Товар'
                                : 'Товар';
                            final quantity =
                                (position['quantity'] as num?)?.toString() ??
                                '—';
                            final calculated =
                                (position['calculatedQuantity'] as num?)
                                    ?.toString();
                            return ListTile(
                              title: ReferenceCardLink(
                                productName,
                                onTap:
                                    saving ||
                                        moyskladProductId == null ||
                                        moyskladProductId.isEmpty
                                    ? null
                                    : () =>
                                          _openLocalProduct(moyskladProductId),
                              ),
                              subtitle: Text(
                                'Учётное количество: $quantity'
                                '${calculated == null ? '' : ' • Расчётный остаток: $calculated'}',
                              ),
                              trailing: const Icon(Icons.edit_outlined),
                              onTap: saving
                                  ? null
                                  : () => editPosition(position),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}

class _InventoryPositionEditDialog extends StatefulWidget {
  const _InventoryPositionEditDialog({
    required this.productName,
    required this.quantity,
    required this.unit,
  });
  final String productName, unit;
  final double quantity;
  @override
  State<_InventoryPositionEditDialog> createState() =>
      _InventoryPositionEditDialogState();
}

class _InventoryPositionEditDialogState
    extends State<_InventoryPositionEditDialog> {
  late final TextEditingController controller;
  bool submitted = false;
  double? get value =>
      double.tryParse(controller.text.trim().replaceAll(',', '.'));
  bool get valid => value != null && value!.isFinite && value! >= 0;
  @override
  void initState() {
    super.initState();
    controller = TextEditingController(text: widget.quantity.toString());
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    contentPadding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
    title: Text(widget.productName),
    content: SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Было: ${widget.quantity} ${widget.unit}'.trim()),
          TextField(
            controller: controller,
            readOnly: true,
            showCursor: true,
            decoration: InputDecoration(
              labelText: 'Факт${widget.unit.isEmpty ? '' : ', ${widget.unit}'}',
              errorText: valid ? null : 'Введите число не меньше нуля',
            ),
          ),
          const SizedBox(height: 8),
          QuantityKeyboard(
            allowWideCalculator: false,
            controller: controller,
            onChanged: () => setState(() {}),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: !valid || submitted
            ? null
            : () {
                if (submitted) return;
                submitted = true;
                Navigator.pop(context, value);
              },
        child: const Text('Сохранить'),
      ),
    ],
  );
}
