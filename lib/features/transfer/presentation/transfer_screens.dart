import '../../../core/voice.dart';
import '../../../core/voice_data.dart';

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../core/widgets/quantity_keyboard.dart';
import '../../../core/widgets/custom_units.dart';

import '../data/transfer_repository.dart';

import '../../references/data/reference_data_repository.dart';
import '../../references/presentation/product_inventory_screens.dart';
import '../../references/presentation/reference_card_link.dart';

class TransferHomeScreen extends StatefulWidget {
  const TransferHomeScreen({
    super.key,
    required this.repository,
    this.referenceRepository,
  });

  final TransferRepository repository;
  final ReferenceDataRepository? referenceRepository;

  @override
  State<TransferHomeScreen> createState() => _TransferHomeScreenState();
}

class _TransferHomeScreenState extends State<TransferHomeScreen> {
  List<Map<String, Object?>> drafts = [];
  List<Map<String, Object?>> completed = [];
  bool loading = true;
  Object? loadError;
  bool creating = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final values = await Future.wait([
        widget.repository.drafts(),
        widget.repository.completedTransfers(),
      ]);
      if (!mounted) return;
      setState(() {
        drafts = values[0];
        completed = values[1];
        loadError = null;
        loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        loadError = error;
        loading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось загрузить перемещения: $error')),
      );
    }
  }

  Future<void> createDraft([VoiceRequest? request]) async {
    if (creating || drafts.length >= 3) return;
    setState(() => creating = true);
    try {
      final organizations = await widget.repository.organizations();
      final warehouses = await widget.repository.warehouses();
      if (!mounted) return;
      if (request != null &&
          (!request.valid || ModalRoute.of(context)?.isCurrent != true)) {
        return;
      }
      if (organizations.isEmpty) {
        throw StateError('Нет доступных организаций МойСклад.');
      }
      if (warehouses.length < 2) {
        throw StateError(
          'Для перемещения нужны как минимум два доступных склада.',
        );
      }
      int? organizationId = organizations.first['id'] as int;
      int? destinationWarehouseId = warehouses.first['id'] as int;
      final selection = await showDialog<Map<String, int>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: WarehouseTitle(
              title: 'Параметры перемещения',
              initial: request,
              rows: warehouses,
              select: (ids) {
                setDialogState(() => destinationWarehouseId = ids.single);
                return true;
              },
            ),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DropdownButtonFormField<int>(
                      itemHeight: null,
                      isDense: false,
                      isExpanded: true,
                      value: organizationId,
                      decoration: const InputDecoration(
                        labelText: 'Организация',
                        border: OutlineInputBorder(),
                      ),
                      items: organizations.map((organization) {
                        return DropdownMenuItem<int>(
                          value: organization['id'] as int,
                          child: Text(
                            organization['name'] as String,
                            softWrap: true,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      }).toList(),
                      onChanged: (value) =>
                          setDialogState(() => organizationId = value),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int>(
                      itemHeight: null,
                      isDense: false,
                      isExpanded: true,
                      key: ValueKey(destinationWarehouseId),
                      value: destinationWarehouseId,
                      decoration: const InputDecoration(
                        labelText: 'Склад назначения',
                        border: OutlineInputBorder(),
                      ),
                      items: warehouses.map((warehouse) {
                        return DropdownMenuItem<int>(
                          value: warehouse['id'] as int,
                          child: Text(
                            warehouse['name'] as String,
                            softWrap: true,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      }).toList(),
                      onChanged: (value) =>
                          setDialogState(() => destinationWarehouseId = value),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed:
                    organizationId == null || destinationWarehouseId == null
                    ? null
                    : () => Navigator.pop(dialogContext, {
                        'organization_id': organizationId!,
                        'destination_warehouse_id': destinationWarehouseId!,
                      }),
                child: const Text('Продолжить'),
              ),
            ],
          ),
        ),
      );
      if (selection == null || !mounted) return;
      final organization = organizations.firstWhere(
        (item) => item['id'] == selection['organization_id'],
      );
      final id = await widget.repository.createDraft(
        destinationWarehouseId: selection['destination_warehouse_id']!,
        organizationMoyskladId: organization['moysklad_id'] as String,
        organizationName: organization['name'] as String,
      );
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => TransferDraftScreen(
            repository: widget.repository,
            referenceRepository: widget.referenceRepository,
            operationId: id,
          ),
        ),
      );
      await load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось создать перемещение: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => creating = false);
    }
  }

  Future<void> openDraft(int id) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => TransferDraftScreen(
          repository: widget.repository,
          referenceRepository: widget.referenceRepository,
          operationId: id,
        ),
      ),
    );
    await load();
  }

  Future<void> deleteDraft(int id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить черновик перемещения?'),
        content: const Text(
          'Все введённые в этом черновике количества будут удалены.',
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
      await widget.repository.deleteTransfer(id);
      await load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить черновик: $error')),
        );
      }
    }
  }

  Future<void> openCompleted(Map<String, Object?> operation) async {
    final id = operation['id'] as int;
    final action = await showDialog<String>(
      context: context,
      builder: (_) => TransferRecordDialog(
        repository: widget.repository,
        referenceRepository: widget.referenceRepository,
        operation: operation,
      ),
    );
    if (action == 'edit' && mounted) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => TransferDraftScreen(
            repository: widget.repository,
            referenceRepository: widget.referenceRepository,
            operationId: id,
            isCompletedRecord: true,
          ),
        ),
      );
      await load();
      return;
    }
    if (action != 'delete' || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить перемещение?'),
        content: const Text(
          'Запись и все сохранённые в ней позиции будут удалены без возможности восстановления.',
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
      await widget.repository.deleteTransfer(id);
      await load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить перемещение: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Перемещение'),
      actions: [
        IconButton(
          tooltip: 'Обновить список',
          onPressed: loading ? null : load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    floatingActionButton: WarehouseStart(
      newAction: Command.transfer,
      open: creating || drafts.length >= 3 ? null : createDraft,
      child: FloatingActionButton.extended(
        onPressed: creating || drafts.length >= 3 ? null : createDraft,
        icon: creating
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.add),
        label: const Text('Новое перемещение'),
      ),
    ),
    body: loading
        ? const Center(child: CircularProgressIndicator())
        : loadError != null
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline, size: 40),
                  const SizedBox(height: 12),
                  Text('Не удалось загрузить перемещения'),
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
          )
        : ListView(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 72),
            children: [
              if (drafts.isNotEmpty) ...[
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 8, 4, 8),
                  child: Text(
                    'Черновики',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                ...drafts.map((draft) {
                  final id = draft['id'] as int;
                  return Card(
                    child: ListTile(
                      leading: const Icon(Icons.edit_note),
                      title: Text(
                        'Черновик перемещения ${_transferDate(draft['created_at'])}',
                      ),
                      subtitle: Text(
                        'Сохранён ${_transferDateTime(draft['updated_at'])}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Удалить черновик',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => deleteDraft(id),
                      ),
                      onTap: () => openDraft(id),
                    ),
                  );
                }),
              ],
              if (drafts.length >= 3)
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text(
                    'Достигнут лимит: одновременно можно хранить не более трёх черновиков.',
                  ),
                ),
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 18, 4, 8),
                child: Text(
                  'Завершённые перемещения',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              if (completed.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('Завершённых перемещений пока нет'),
                ),
              ...completed.map(
                (operation) => Card(
                  child: ListTile(
                    leading: const Icon(Icons.shopping_cart_outlined),
                    title: Text(
                      'Перемещение ${_transferDate(operation['updated_at'])}',
                    ),
                    subtitle: Text(
                      'Завершена ${_transferDateTime(operation['updated_at'])}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => openCompleted(operation),
                  ),
                ),
              ),
            ],
          ),
  );
}

class TransferDraftScreen extends StatefulWidget {
  const TransferDraftScreen({
    super.key,
    required this.repository,
    this.referenceRepository,
    required this.operationId,
    this.isCompletedRecord = false,
  });

  final TransferRepository repository;
  final ReferenceDataRepository? referenceRepository;
  final int operationId;
  final bool isCompletedRecord;

  @override
  State<TransferDraftScreen> createState() => _TransferDraftScreenState();
}

class _TransferDraftScreenState extends State<TransferDraftScreen> {
  final TextEditingController quantityController = TextEditingController();
  final FocusNode quantityFocus = FocusNode();
  final _listAnchor = DraftListAnchor();
  late final CustomUnitsRepository customUnitsRepository =
      CustomUnitsRepository(database: widget.repository.database);
  Map<String, Object?>? selectedCustomUnit;
  double selectedConversionFactor = 1;
  List<Map<String, Object?>> lines = [];
  List<Map<String, Object?>> sourceWarehouses = [];
  final Map<int, List<Map<String, Object?>>> warehouseOverview = {};
  Map<String, Object?>? operation;
  Future<void> saveQueue = Future<void>.value();
  bool loading = true;
  Object? loadError;
  bool saving = false;
  bool voiceWriting = false;
  int _manualPending = 0;
  int _viewRevision = 0;
  bool _unitLoading = false;
  bool leaving = false;
  bool allowPop = false;
  bool listMode = false;
  int index = 0;

  Map<String, Object?>? get current => lines.isEmpty ? null : lines[index];

  @override
  void initState() {
    super.initState();
    load();
  }

  String _formatQuantity(double value) => value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toString();

  String _stockValue(Object? value) {
    if (value is! num) return '—';
    final number = value.toDouble();
    return number == number.roundToDouble()
        ? number.toInt().toString()
        : number.toString();
  }

  List<Widget> _warehouseStockWidgets(
    int? productId,
    String unit, {
    TextStyle? style,
  }) {
    final rows = productId == null
        ? const <Map<String, Object?>>[]
        : warehouseOverview[productId] ?? const <Map<String, Object?>>[];
    if (rows.isEmpty) {
      return [
        Text(
          'Склады, места и остатки не загружены',
          style: style ?? Theme.of(context).textTheme.bodySmall,
        ),
      ];
    }
    return rows.map((row) {
      final warehouse = row['warehouse_name']?.toString() ?? 'Склад';
      final location = row['location_name']?.toString() ?? 'Место не указано';
      final stock = row['stock'];
      final stockText = stock == null
          ? '—'
          : '${_stockValue(stock)} $unit'.trim();
      return Text(
        '$warehouse, $location, $stockText',
        style: style ?? Theme.of(context).textTheme.bodySmall,
      );
    }).toList();
  }

  int _referenceRevision = 0;

  Future<void> _openProductCard(Map<String, Object?> line) =>
      _manualAction(() => _openProductCardImpl(line));

  Future<void> _openProductCardImpl(Map<String, Object?> line) async {
    final references = widget.referenceRepository;
    final productId = line['product_id'];
    if (references == null || productId is! int) return;
    await openProductDetails(context, references, productId);
    if (!mounted || widget.isCompletedRecord) return;
    final product = await references.productById(productId);
    final stock = await widget.repository.productWarehouseOverview([productId]);
    if (!mounted) return;
    setState(() {
      _referenceRevision++;
      warehouseOverview[productId] = stock;
      for (final item in lines.where((row) => row['product_id'] == productId)) {
        if (product != null) item['product_name_snapshot'] = product['name'];
      }
    });
  }

  Widget _productLink(
    Map<String, Object?> line, {
    TextStyle? style,
    TextAlign? textAlign,
  }) => ReferenceCardLink(
    line['product_name_snapshot'] as String,
    style: style,
    textAlign: textAlign,
    onTap: widget.referenceRepository == null || line['product_id'] is! int
        ? null
        : () => _openProductCard(line),
  );

  Future<void> load() async {
    try {
      final values = await Future.wait([
        widget.repository.lines(widget.operationId),
        widget.repository.warehouses(),
        widget.repository.operation(widget.operationId),
      ]);
      final loadedLines = (values[0] as List<Map<String, Object?>>)
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      final productIds = loadedLines
          .map((row) => row['product_id'])
          .whereType<int>()
          .toSet();
      final stockRows = await widget.repository.productWarehouseOverview(
        productIds,
      );
      final stockByProduct = <int, List<Map<String, Object?>>>{};
      for (final row in stockRows) {
        final productId = row['product_id'] as int;
        stockByProduct.putIfAbsent(productId, () => []).add(row);
      }
      if (!mounted) return;
      setState(() {
        lines = loadedLines;
        warehouseOverview
          ..clear()
          ..addAll(stockByProduct);
        sourceWarehouses = values[1] as List<Map<String, Object?>>;
        operation = values[2] as Map<String, Object?>?;
        loadError = null;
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

  int? get _destinationWarehouseId {
    final raw = operation?['payload_json'];
    if (raw is! String) return null;
    final payload = jsonDecode(raw) as Map<String, dynamic>;
    return (payload['destination_warehouse_id'] as num?)?.toInt();
  }

  String get _organizationName =>
      operation?['organization_name_snapshot'] as String? ?? 'Не выбрана';

  String get _destinationWarehouseName {
    final raw = operation?['payload_json'];
    if (raw is! String) return 'Не выбран';
    final payload = jsonDecode(raw) as Map<String, dynamic>;
    return payload['destination_warehouse_name'] as String? ?? 'Не выбран';
  }

  String _sourceStockLabel(
    Map<String, Object?> line,
    Map<String, Object?> warehouse,
  ) {
    final warehouseId = warehouse['moysklad_id'];
    final rows = (warehouseOverview[line['product_id']] ?? [])
        .where(
          (row) =>
              warehouseId != null &&
              row['warehouse_moysklad_id'] == warehouseId,
        )
        .toList();
    final stock = rows.length == 1 ? rows.single['stock'] : null;
    return 'Учётный остаток: ${stock == null ? '—' : '${_stockValue(stock)} ${line['uom_name_snapshot'] ?? ''}'}';
  }

  Future<void> _chooseSourceWarehouse(int lineIndex) =>
      _manualAction(() => _chooseSourceWarehouseImpl(lineIndex));

  Future<void> _chooseSourceWarehouseImpl(int lineIndex) async {
    final line = lines[lineIndex];
    final destinationId = _destinationWarehouseId;
    final choices = sourceWarehouses
        .where((warehouse) => warehouse['id'] != destinationId)
        .toList();
    if (choices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Нет доступных складов-источников.')),
      );
      return;
    }
    final selectedId = await showDialog<int>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: WarehouseTitle(
          title: 'Склад-источник',
          rows: choices,
          select: (ids) {
            Navigator.pop(dialogContext, ids.single);
            return true;
          },
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              line['product_name_snapshot'] as String,
              style: Theme.of(dialogContext).textTheme.bodyMedium,
            ),
          ),
          for (final warehouse in choices)
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.pop(dialogContext, warehouse['id'] as int),
              child: Row(
                children: [
                  Icon(
                    line['warehouse_id'] == warehouse['id']
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(warehouse['name'] as String),
                        Text(
                          _sourceStockLabel(line, warehouse),
                          style: Theme.of(dialogContext).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    if (selectedId == null || !mounted) return;
    try {
      await widget.repository.updateSourceWarehouse(
        operationId: widget.operationId,
        lineId: line['id'] as int,
        productId: line['product_id'] as int,
        warehouseId: selectedId,
      );
      final warehouse = choices.firstWhere((item) => item['id'] == selectedId);
      if (!mounted) return;
      setState(() {
        lines[lineIndex] = {
          ...lines[lineIndex],
          'warehouse_id': selectedId,
          'warehouse_name_snapshot': warehouse['name'],
          'storage_location_id': null,
          'storage_location_name_snapshot': null,
        };
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось выбрать склад-источник: $error')),
        );
      }
    }
  }

  Future<void> _manualAction(Future<void> Function() action) async {
    if (voiceWriting || saving || leaving || _manualPending > 0) return;
    setState(() => _manualPending++);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _manualPending--);
    }
  }

  Future<void> _showCurrentValue() async {
    final line = current;
    if (line == null) return;
    final revision = ++_viewRevision;
    _unitLoading = true;
    final productId = line['product_id'] as int?;
    Map<String, Object?>? unit;
    final savedUnitId = line['custom_unit_id_snapshot'] as int?;
    if (savedUnitId != null && productId != null) {
      final available = await customUnitsRepository.unitsForProduct(productId);
      for (final candidate in available) {
        if (candidate['id'] == savedUnitId) {
          unit = candidate;
          break;
        }
      }
      final snapshotFactor = (line['conversion_factor_snapshot'] as num?)
          ?.toDouble();
      unit ??= {
        'id': savedUnitId,
        'name': line['display_uom_name_snapshot'] as String? ?? '\u0415\u0434.',
        'base_quantity': snapshotFactor ?? 1,
      };
      if (snapshotFactor != null)
        unit = {...unit, 'base_quantity': snapshotFactor};
    } else {
      if (productId != null && line['display_uom_name_snapshot'] == null) {
        unit = await customUnitsRepository.favoriteForProduct(productId);
      }
    }
    if (!mounted || revision != _viewRevision || current?['id'] != line['id'])
      return;
    final factor = (unit?['base_quantity'] as num?)?.toDouble() ?? 1;
    final rawDisplay =
        (line['display_quantity'] as num?)?.toDouble() ??
        ((line['quantity'] as num?)?.toDouble() ?? 0) / factor;
    setState(() {
      _unitLoading = false;
      selectedCustomUnit = unit;
      selectedConversionFactor = factor;
      quantityController.text = rawDisplay <= 0
          ? ''
          : _formatQuantity(rawDisplay);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && current != null) quantityFocus.requestFocus();
    });
  }

  Future<void> _changeSelectedUnit(Map<String, Object?>? unit) =>
      _manualAction(() => _changeSelectedUnitImpl(unit));

  Future<void> _changeSelectedUnitImpl(Map<String, Object?>? unit) async {
    if (voiceWriting) return;
    await saveQueue;
    final raw = quantityController.text.trim().replaceAll(',', '.');
    final entered = double.tryParse(raw);
    final oldBaseQuantity = entered == null
        ? null
        : entered * selectedConversionFactor;
    final nextFactor = (unit?['base_quantity'] as num?)?.toDouble() ?? 1;
    final displayQuantity = oldBaseQuantity == null
        ? null
        : oldBaseQuantity / nextFactor;
    final line = current;
    if (line == null) return;
    setState(() {
      selectedCustomUnit = unit;
      selectedConversionFactor = nextFactor;
      quantityController.text = displayQuantity == null || displayQuantity <= 0
          ? ''
          : _formatQuantity(displayQuantity);
    });
    if (oldBaseQuantity == null || oldBaseQuantity <= 0) return;
    final displayUnit =
        unit?['name'] as String? ??
        line['uom_name_snapshot'] as String? ??
        '\u041d\u0435 \u0443\u043a\u0430\u0437\u0430\u043d\u043e';
    await widget.repository.updateQuantity(
      operationId: widget.operationId,
      lineId: line['id'] as int,
      quantity: oldBaseQuantity,
      displayQuantity: displayQuantity,
      displayUomName: displayUnit,
      customUnitId: unit?['id'] as int?,
      conversionFactor: nextFactor,
    );
    final lineIndex = lines.indexWhere((item) => item['id'] == line['id']);
    if (mounted && lineIndex >= 0)
      setState(() {
        lines[lineIndex] = {
          ...lines[lineIndex],
          'quantity': oldBaseQuantity,
          'display_quantity': displayQuantity,
          'display_uom_name_snapshot': displayUnit,
          'custom_unit_id_snapshot': unit?['id'],
          'conversion_factor_snapshot': nextFactor,
        };
      });
  }

  void quantityChanged(int lineId, String value) {
    if (voiceWriting || _manualPending > 0 || _unitLoading) return;
    final raw = value.trim().replaceAll(',', '.');
    final quantity = double.tryParse(raw);
    if (raw.isEmpty || quantity == null || !quantity.isFinite || quantity < 0) {
      return;
    }
    saveQueue = saveQueue
        .then((_) async {
          final lineIndex = lines.indexWhere((line) => line['id'] == lineId);
          if (lineIndex < 0) return;
          final line = lines[lineIndex];
          final baseQuantity = quantity * selectedConversionFactor;
          final displayUnit =
              selectedCustomUnit?['name'] as String? ??
              line['uom_name_snapshot'] as String? ??
              '\u041d\u0435 \u0443\u043a\u0430\u0437\u0430\u043d\u043e';
          await widget.repository.updateQuantity(
            operationId: widget.operationId,
            lineId: lineId,
            quantity: baseQuantity,
            displayQuantity: quantity,
            displayUomName: displayUnit,
            customUnitId: selectedCustomUnit?['id'] as int?,
            conversionFactor: selectedConversionFactor,
          );
          if (mounted)
            setState(() {
              lines[lineIndex] = {
                ...lines[lineIndex],
                'quantity': baseQuantity,
                'display_quantity': quantity,
                'display_uom_name_snapshot': displayUnit,
                'custom_unit_id_snapshot': selectedCustomUnit?['id'],
                'conversion_factor_snapshot': selectedConversionFactor,
              };
            });
        })
        .catchError((Object error) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Не удалось сохранить количество: $error'),
              ),
            );
          }
        });
  }

  bool get _voiceDraftReady =>
      !widget.isCompletedRecord &&
      operation?['business_status'] == 'draft' &&
      !loading &&
      !saving &&
      !leaving &&
      !voiceWriting &&
      _manualPending == 0 &&
      !_unitLoading;

  Future<String?> _voiceData(String text, bool Function() stillValid) async {
    final destination = _destinationWarehouseId;
    if (!_voiceDraftReady || destination == null || !stillValid())
      return 'Откройте черновик перемещения и выберите склад назначения.';
    setState(() => voiceWriting = true);
    bool active() => mounted && !saving && !leaving && stillValid();
    try {
      await saveQueue;
      if (!active()) return 'Команда отменена.';
      final units = <int, List<Map<String, Object?>>>{};
      for (final unit in await widget.repository.voiceDraftUnits(
        widget.operationId,
      )) {
        units.putIfAbsent(unit['product_id'] as int, () => []).add(unit);
      }
      if (!active()) return 'Команда отменена.';
      final names = <String>{
        ...lines.map((row) => row['uom_name_snapshot']?.toString() ?? ''),
        ...units.values
            .expand((rows) => rows)
            .map((row) => row['name']?.toString() ?? ''),
      }..remove('');
      final parsed = parseVoiceLines(text, unitNames: names.toList());
      if (parsed == null || parsed.isEmpty)
        return 'Назовите товар, количество и единицу.';
      final seen = <int>{};
      final values =
          <
            ({
              int lineId,
              int sourceWarehouseId,
              double quantity,
              double displayQuantity,
              String displayUomName,
              int? customUnitId,
              double conversionFactor,
            })
          >[];
      final descriptions = <String>[];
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
          input.product.trim().isEmpty && current != null ? [current!] : lines,
        );
        if (candidates.length != 1)
          return candidates.isEmpty
              ? 'Товар «${input.product}» не найден в перемещении.'
              : 'Уточните товар: ${candidates.take(4).map((row) => row['product_name_snapshot']).join(', ')}.';
        final row = candidates.single;
        final id = row['id'] as int;
        if (!seen.add(id))
          return 'Повтор товара «${row['product_name_snapshot']}». Уточните количество.';
        final source = row['warehouse_id'] as int?;
        if (source == null ||
            source == destination ||
            !sourceWarehouses.any((w) => w['id'] == source))
          return 'Выберите склад-источник для «${row['product_name_snapshot']}».';
        final baseName = row['uom_name_snapshot']?.toString() ?? '';
        if (baseName.isEmpty ||
            baseName.trim().toLowerCase() == 'не указано' ||
            !input.quantity.isFinite ||
            input.quantity < 0)
          return 'Некорректное количество или единица.';
        final desiredUnit =
            input.unit ??
            (input.product.trim().isEmpty
                ? (selectedCustomUnit?['name']?.toString())
                : null) ??
            baseName;
        final matches = [
          if (normalizeVoiceUnit(desiredUnit) == normalizeVoiceUnit(baseName))
            <String, Object?>{'name': baseName, 'base_quantity': 1},
          ...?units[row['product_id'] as int?]?.where(
            (unit) =>
                normalizeVoiceUnit(unit['name'].toString()) ==
                normalizeVoiceUnit(desiredUnit),
          ),
        ];
        if (matches.length != 1)
          return 'Уточните единицу для «${row['product_name_snapshot']}»: $baseName${(units[row['product_id'] as int?] ?? []).map((u) => ', ${u['name']}').join()}.';
        final unit = matches.single;
        final factor = (unit['base_quantity'] as num?)?.toDouble() ?? 0;
        final quantity = input.quantity * factor;
        if (!factor.isFinite || factor <= 0 || !quantity.isFinite)
          return 'Некорректная кратность единицы.';
        values.add((
          lineId: id,
          sourceWarehouseId: source,
          quantity: quantity,
          displayQuantity: input.quantity,
          displayUomName: unit['name'].toString(),
          customUnitId: unit['id'] as int?,
          conversionFactor: factor,
        ));
        descriptions.add(
          '${row['product_name_snapshot']} ${_formatQuantity(input.quantity)} ${unit['name']}',
        );
      }
      if (!active()) return 'Команда отменена.';
      await widget.repository.updateVoiceDraftQuantities(
        operationId: widget.operationId,
        destinationWarehouseId: destination,
        values: values,
        stillValid: active,
      );
      if (mounted) {
        final lastId = values.last.lineId;
        setState(() {
          for (final value in values) {
            final rowIndex = lines.indexWhere((r) => r['id'] == value.lineId);
            if (rowIndex < 0) continue;
            lines[rowIndex] = {
              ...lines[rowIndex],
              'quantity': value.quantity,
              'display_quantity': value.displayQuantity,
              'display_uom_name_snapshot': value.displayUomName,
              'custom_unit_id_snapshot': value.customUnitId,
              'conversion_factor_snapshot': value.conversionFactor,
            };
            if (value.lineId == lastId) {
              index = rowIndex;
              selectedCustomUnit = value.customUnitId == null
                  ? null
                  : {
                      'id': value.customUnitId,
                      'name': value.displayUomName,
                      'base_quantity': value.conversionFactor,
                    };
              selectedConversionFactor = value.conversionFactor;
              quantityController.text = value.displayQuantity <= 0
                  ? ''
                  : _formatQuantity(value.displayQuantity);
            }
          }
        });
        if (listMode) _listAnchor.reveal(index, lines.length);
      }
      return 'В черновике: ${descriptions.join('; ')}.';
    } catch (_) {
      return 'Не удалось сохранить черновик перемещения. Проверьте склады и единицы.';
    } finally {
      if (mounted) setState(() => voiceWriting = false);
    }
  }

  Future<void> _persistCurrent() async {
    final line = current;
    if (line == null) return;
    final raw = quantityController.text.trim().replaceAll(',', '.');
    final quantity = raw.isEmpty ? 0.0 : double.tryParse(raw);
    if (quantity == null || !quantity.isFinite || quantity < 0) {
      throw StateError(
        'Проверьте количество товара «${line['product_name_snapshot']}».',
      );
    }
    final baseQuantity = quantity * selectedConversionFactor;
    final displayUnit =
        selectedCustomUnit?['name'] as String? ??
        line['uom_name_snapshot'] as String? ??
        '\u041d\u0435 \u0443\u043a\u0430\u0437\u0430\u043d\u043e';
    await widget.repository.updateQuantity(
      operationId: widget.operationId,
      lineId: line['id'] as int,
      quantity: baseQuantity,
      displayQuantity: quantity,
      displayUomName: displayUnit,
      customUnitId: selectedCustomUnit?['id'] as int?,
      conversionFactor: selectedConversionFactor,
    );
    final lineIndex = lines.indexWhere((item) => item['id'] == line['id']);
    if (mounted && lineIndex >= 0)
      setState(() {
        lines[lineIndex] = {
          ...lines[lineIndex],
          'quantity': baseQuantity,
          'display_quantity': quantity,
          'display_uom_name_snapshot': displayUnit,
          'custom_unit_id_snapshot': selectedCustomUnit?['id'],
          'conversion_factor_snapshot': selectedConversionFactor,
        };
      });
  }

  Future<void> persistAll() async {
    await saveQueue;
    await _persistCurrent();
  }

  Future<void> _move(int delta) => _manualAction(() => _moveImpl(delta));

  Future<void> _moveImpl(int delta) async {
    if (voiceWriting) return;
    try {
      await saveQueue;
      await _persistCurrent();
      if (index + delta < 0 || index + delta >= lines.length) return;
      setState(() => index += delta);
      _showCurrentValue();
      if (listMode) _listAnchor.reveal(index, lines.length);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.toString())));
    }
  }

  Future<void> _toggleListMode() => _manualAction(() => _toggleListModeImpl());

  Future<void> _toggleListModeImpl() async {
    if (voiceWriting) return;
    await saveQueue;
    await _persistCurrent();
    if (!mounted) return;
    setState(() => listMode = !listMode);
    if (listMode) {
      _listAnchor.reveal(index, lines.length);
    } else {
      _listAnchor.cancel();
      _showCurrentValue();
    }
  }

  Future<void> _selectListItem(int selected) =>
      _manualAction(() => _selectListItemImpl(selected));

  Future<void> _selectListItemImpl(int selected) async {
    if (voiceWriting) return;
    await saveQueue;
    await _persistCurrent();
    if (!mounted) return;
    setState(() => index = selected);
    _showCurrentValue();
  }

  Future<void> leave() async {
    if (leaving || voiceWriting || _manualPending > 0) return;
    leaving = true;
    try {
      await persistAll();
      if (mounted) {
        setState(() => allowPop = true);
        await Future<void>.delayed(Duration.zero);
        if (mounted) Navigator.pop(context);
      }
    } catch (error) {
      leaving = false;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Черновик не удалось сохранить: $error')),
        );
      }
    }
  }

  Future<void> complete() async {
    if (saving || leaving || voiceWriting || _manualPending > 0) return;
    setState(() => saving = true);
    try {
      await persistAll();
      final positiveLines = lines.where((item) {
        final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
        return quantity > 0;
      }).toList();
      if (positiveLines.isEmpty) {
        throw StateError('Укажите количество хотя бы для одного товара.');
      }
      final missingSource = positiveLines.where(
        (item) => item['warehouse_id'] == null,
      );
      if (missingSource.isNotEmpty) {
        throw StateError(
          'Выберите склад-источник для товара «${missingSource.first['product_name_snapshot']}».',
        );
      }
      if (!mounted) return;
      if (widget.isCompletedRecord) {
        setState(() => allowPop = true);
        await Future<void>.delayed(Duration.zero);
        if (mounted) Navigator.pop(context);
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Проверка перемещения'),
          content: SizedBox(
            width: 480,
            height: 360,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Организация: $_organizationName'),
                Text('Куда: $_destinationWarehouseName'),
                const Divider(),
                Expanded(
                  child: ListView.separated(
                    itemCount: positiveLines.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, itemIndex) {
                      final item = positiveLines[itemIndex];
                      final quantity =
                          (item['display_quantity'] as num?)?.toDouble() ??
                          (item['quantity'] as num).toDouble();
                      final unit =
                          item['display_uom_name_snapshot'] ??
                          item['uom_name_snapshot'];
                      return ListTile(
                        dense: true,
                        title: _productLink(item),
                        subtitle: Text(
                          'Источник: ${item['warehouse_name_snapshot']}',
                        ),
                        trailing: Text('${_formatQuantity(quantity)} $unit'),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
                const Text('После подтверждения запись появится в календаре.'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Вернуться к списку'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Отправить в календарь'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await widget.repository.completeDraft(widget.operationId);
      if (mounted) {
        setState(() => allowPop = true);
        await Future<void>.delayed(Duration.zero);
        if (mounted) Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось завершить перемещение: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    quantityController.dispose();
    quantityFocus.dispose();
    _listAnchor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (loadError != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Перемещение')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 40),
                const SizedBox(height: 12),
                const Text('Не удалось открыть черновик'),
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
    if (lines.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Перемещение')),
        body: const Center(child: Text('В черновике нет товаров')),
      );
    }
    final line = current!;
    final fieldUnit = line['uom_name_snapshot']?.toString() ?? '';
    final inlineBaseUnit =
        line['product_id'] is! int &&
        fieldUnit.isNotEmpty &&
        fieldUnit.length <= 6;
    final editor = PopScope(
      canPop: allowPop,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) unawaited(leave());
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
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
                    'Перемещение',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(
                    '${index + 1} из ${lines.length}',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ],
              ),
              Tooltip(
                message: '$_organizationName → $_destinationWarehouseName',
                child: Text(
                  '$_organizationName → $_destinationWarehouseName',
                  style: Theme.of(context).textTheme.labelSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          leading: IconButton(
            tooltip: 'Сохранить и выйти',
            onPressed: leaving ? null : leave,
            icon: const Icon(Icons.arrow_back),
          ),
          actions: [
            IconButton(
              tooltip: listMode ? 'Поштучный режим' : 'Список товаров',
              onPressed: lines.isEmpty ? null : _toggleListMode,
              icon: Icon(
                listMode ? Icons.view_agenda_outlined : Icons.list_alt,
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: listMode
                  ? Material(
                      color: Theme.of(context).colorScheme.surface,
                      clipBehavior: Clip.hardEdge,
                      child: ListView.separated(
                        controller: _listAnchor.controller,
                        padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                        itemCount: lines.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, itemIndex) {
                          final item = lines[itemIndex];
                          final quantity =
                              item['display_quantity'] ?? item['quantity'];
                          final displayUnit =
                              item['display_uom_name_snapshot'] ??
                              item['uom_name_snapshot'];
                          return ListTile(
                            key: _listAnchor.keyFor(itemIndex),
                            selected: itemIndex == index,
                            minVerticalPadding: 10,
                            isThreeLine: true,
                            leading: CircleAvatar(
                              child: Text('${itemIndex + 1}'),
                            ),
                            title: _productLink(item),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Количество: ${quantity == null || (quantity as num) <= 0 ? '—' : _formatQuantity(quantity.toDouble())} $displayUnit',
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Источник: ${item['warehouse_name_snapshot'] ?? 'Не выбран'}',
                                ),
                                Text('Куда: $_destinationWarehouseName'),
                                const SizedBox(height: 4),
                                ..._warehouseStockWidgets(
                                  item['product_id'] as int?,
                                  item['uom_name_snapshot'] as String? ?? '',
                                ),
                              ],
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Выбрать склад-источник',
                                  onPressed: () =>
                                      _chooseSourceWarehouse(itemIndex),
                                  icon: const Icon(Icons.warehouse_outlined),
                                ),
                                if (itemIndex == index)
                                  const Icon(Icons.edit)
                                else if (quantity == null ||
                                    (quantity as num) <= 0)
                                  const Icon(Icons.radio_button_unchecked)
                                else
                                  const Icon(
                                    Icons.check_circle_outline,
                                    color: Colors.green,
                                  ),
                              ],
                            ),
                            onTap: () => _selectListItem(itemIndex),
                          );
                        },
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
                          'Куда: $_destinationWarehouseName',
                          textAlign: TextAlign.center,
                        ),
                        if (widget.isCompletedRecord) ...[
                          const SizedBox(height: 6),
                          Text(
                            '\u0422\u0435\u043a\u0443\u0449\u0435\u0435 \u043a\u043e\u043b\u0438\u0447\u0435\u0441\u0442\u0432\u043e: ${(line['display_quantity'] ?? line['quantity']) == null || ((line['display_quantity'] ?? line['quantity']) as num) <= 0 ? '\u2014' : _formatQuantity(((line['display_quantity'] ?? line['quantity']) as num).toDouble())} ${line['display_uom_name_snapshot'] ?? line['uom_name_snapshot']}',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ],
                        const SizedBox(height: 6),
                        OutlinedButton.icon(
                          onPressed: saving || leaving
                              ? null
                              : () => _chooseSourceWarehouse(index),
                          icon: const Icon(Icons.warehouse_outlined),
                          label: Text(
                            line['warehouse_name_snapshot'] == null
                                ? 'Выбрать склад-источник'
                                : 'Источник: ${line['warehouse_name_snapshot']}',
                          ),
                        ),
                        const SizedBox(height: 6),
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
                            labelText: 'Количество',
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
                        const SizedBox(height: 8),
                        if (line['product_id'] is int)
                          CustomUnitSelector(
                            key: ValueKey((
                              line['product_id'],
                              _referenceRevision,
                            )),
                            repository: customUnitsRepository,
                            productId: line['product_id'] as int,
                            baseUnit: line['uom_name_snapshot'] as String,
                            selectedUnit: selectedCustomUnit,
                            onChanged: _changeSelectedUnit,
                          )
                        else if (!inlineBaseUnit)
                          Text(
                            line['uom_name_snapshot'] as String? ?? '',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        const SizedBox(height: 6),
                        ..._warehouseStockWidgets(
                          line['product_id'] as int?,
                          line['uom_name_snapshot'] as String? ?? '',
                        ),
                        const SizedBox(height: 6),
                      ],
                    ),
            ),
            if (listMode)
              ListQuantityInput(
                controller: quantityController,
                focusNode: quantityFocus,
                unit:
                    (selectedCustomUnit?['name'] ??
                            line['display_uom_name_snapshot'] ??
                            line['uom_name_snapshot'])
                        ?.toString() ??
                    '',
              ),
            QuantityKeyboard(
              controller: quantityController,
              enabled:
                  !saving &&
                  !leaving &&
                  !voiceWriting &&
                  !_unitLoading &&
                  _manualPending == 0,
              onChanged: () =>
                  quantityChanged(line['id'] as int, quantityController.text),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
                child: VoiceTarget(
                  actions: {
                    Command.previous:
                        index > 0 &&
                            !saving &&
                            !leaving &&
                            !voiceWriting &&
                            !_unitLoading &&
                            _manualPending == 0
                        ? () => _move(-1)
                        : null,
                  },
                  child: Row(
                    children: [
                      if (index > 0)
                        Expanded(
                          child: OutlinedButton(
                            onPressed: saving || leaving
                                ? null
                                : () => _move(-1),
                            child: const Text('Назад'),
                          ),
                        ),
                      if (index > 0) const SizedBox(width: 6),
                      Expanded(
                        flex: 2,
                        child: VoiceNextButton(
                          disabled: saving || leaving,
                          last: index == lines.length - 1,
                          next: () => _move(1),
                          finish: complete,
                          child: Text(
                            index == lines.length - 1
                                ? widget.isCompletedRecord
                                      ? 'Сохранить'
                                      : 'Завершить'
                                : 'Далее',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (saving) const LinearProgressIndicator(),
          ],
        ),
      ),
    );
    return VoiceTarget(
      actions: const {},
      dataCommand: Command.transfer,
      dataReady: _voiceDraftReady,
      onData: _voiceData,
      child: AbsorbPointer(absorbing: voiceWriting, child: editor),
    );
  }
}

class TransferRecordDialog extends StatelessWidget {
  const TransferRecordDialog({
    super.key,
    required this.repository,
    this.referenceRepository,
    required this.operation,
  });

  final TransferRepository repository;
  final ReferenceDataRepository? referenceRepository;
  final Map<String, Object?> operation;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      'Перемещение ${_transferDate(operation['updated_at'])} • ${_transferDestinationName(operation)}',
    ),
    content: SizedBox(
      width: 480,
      height: 420,
      child: FutureBuilder<List<Map<String, Object?>>>(
        future: repository.lines(operation['id'] as int),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Text('Не удалось открыть запись: ${snapshot.error}');
          }
          final rows = snapshot.data ?? const <Map<String, Object?>>[];
          if (rows.isEmpty) {
            return const Center(child: Text('В записи нет товаров'));
          }
          return ListView.separated(
            itemCount: rows.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final line = rows[index];
              final quantity = (line['quantity'] as num).toString();
              return ListTile(
                title: ReferenceCardLink(
                  line['product_name_snapshot'] as String,
                  onTap:
                      referenceRepository == null || line['product_id'] is! int
                      ? null
                      : () => openProductDetails(
                          context,
                          referenceRepository!,
                          line['product_id'],
                        ),
                ),
                subtitle: Text(
                  'Количество: ${quantity.endsWith('.0') ? quantity.substring(0, quantity.length - 2) : quantity} ${line['uom_name_snapshot']}'
                  '\nИсточник: ${line['warehouse_name_snapshot'] ?? 'Не выбран'}',
                ),
              );
            },
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, 'close'),
        child: const Text('Закрыть'),
      ),
      TextButton.icon(
        onPressed: () => Navigator.pop(context, 'edit'),
        icon: const Icon(Icons.edit_outlined),
        label: const Text('Редактировать'),
      ),
      TextButton.icon(
        onPressed: () => Navigator.pop(context, 'delete'),
        icon: const Icon(Icons.delete_outline),
        label: const Text('Удалить'),
      ),
    ],
  );
}

String _transferDestinationName(Map<String, Object?> operation) {
  final raw = operation['payload_json'];
  if (raw is! String) return 'Склад назначения не указан';
  try {
    final payload = jsonDecode(raw) as Map<String, dynamic>;
    return payload['destination_warehouse_name'] as String? ??
        'Склад назначения не указан';
  } catch (_) {
    return 'Склад назначения не указан';
  }
}

String _transferDate(Object? timestamp) {
  final date = DateTime.fromMillisecondsSinceEpoch(
    (timestamp as num?)?.toInt() ?? 0,
  );
  return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
}

String _transferDateTime(Object? timestamp) {
  final date = DateTime.fromMillisecondsSinceEpoch(
    (timestamp as num?)?.toInt() ?? 0,
  );
  return '${_transferDate(timestamp)} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}
