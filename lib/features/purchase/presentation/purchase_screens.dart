import '../../../core/voice.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/widgets/quantity_keyboard.dart';
import '../../../core/widgets/custom_units.dart';

import '../data/purchase_repository.dart';
import '../../business_operations/domain/operation_unit.dart';
import '../../business_operations/domain/voice_draft_entry.dart';
import '../../business_operations/presentation/operation_scope_picker.dart';

import '../../references/data/reference_data_repository.dart';
import '../../references/presentation/product_inventory_screens.dart';
import '../../references/presentation/reference_card_link.dart';
import '../../references/presentation/reference_screens.dart';

class PurchaseHomeScreen extends StatefulWidget {
  const PurchaseHomeScreen({
    super.key,
    required this.repository,
    this.referenceRepository,
  });

  final PurchaseRepository repository;
  final ReferenceDataRepository? referenceRepository;

  @override
  State<PurchaseHomeScreen> createState() => _PurchaseHomeScreenState();
}

class _PurchaseHomeScreenState extends State<PurchaseHomeScreen> {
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
        widget.repository.completedPurchases(),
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
        SnackBar(content: Text('Не удалось загрузить закупки: $error')),
      );
    }
  }

  Future<void> createDraft([VoiceRequest? request]) async {
    if (creating || drafts.length >= 3) return;
    setState(() => creating = true);
    try {
      final selection = await OperationScopePicker.show(
        context,
        initial: request,
        database: widget.repository.database,
      );
      if (selection == null || !mounted) return;
      final compound = request?.autoSelectedScope == true;
      bool valid() =>
          mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          (request?.autoScopeStillValid ?? false);
      if (compound && !valid()) return;
      final id = compound
          ? await widget.repository.createVoiceDraft(
              selectedLocationsByWarehouse: selection,
              stillValid: valid,
            )
          : await widget.repository.createDraft(
              selectedLocationsByWarehouse: selection,
            );
      if (!mounted) return;
      if (compound && !valid()) {
        // If cancellation arrives during SQLite commit, leave an empty local
        // draft available for review; do not navigate or apply its data.
        await load();
        return;
      }
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => PurchaseDraftScreen(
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
          SnackBar(content: Text('Не удалось создать закупку: $error')),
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
        builder: (_) => PurchaseDraftScreen(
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
        title: const Text('Удалить черновик закупки?'),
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
      await widget.repository.deletePurchase(id);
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
      builder: (_) => PurchaseRecordDialog(
        repository: widget.repository,
        referenceRepository: widget.referenceRepository,
        operation: operation,
      ),
    );
    if (action == 'edit' && mounted) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => PurchaseDraftScreen(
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
        title: const Text('Удалить закупку?'),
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
      await widget.repository.deletePurchase(id);
      await load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить закупку: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Закупка'),
      actions: [
        IconButton(
          tooltip: 'Обновить список',
          onPressed: loading ? null : load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    floatingActionButton: WarehouseStart(
      newAction: Command.purchase,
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
        label: const Text('Новая закупка'),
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
                  Text('Не удалось загрузить закупки'),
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
                        'Черновик закупки ${_purchaseDate(draft['created_at'])}',
                      ),
                      subtitle: Text(
                        'Сохранён ${_purchaseDateTime(draft['updated_at'])}',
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
                  'Завершённые закупки',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              if (completed.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('Завершённых закупок пока нет'),
                ),
              ...completed.map(
                (operation) => Card(
                  child: ListTile(
                    leading: const Icon(Icons.shopping_cart_outlined),
                    title: Text(
                      'Закупка ${_purchaseDate(operation['updated_at'])}',
                    ),
                    subtitle: Text(
                      'Завершена ${_purchaseDateTime(operation['updated_at'])}',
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

class PurchaseDraftScreen extends StatefulWidget {
  const PurchaseDraftScreen({
    super.key,
    required this.repository,
    this.referenceRepository,
    required this.operationId,
    this.isCompletedRecord = false,
  });

  final PurchaseRepository repository;
  final ReferenceDataRepository? referenceRepository;
  final int operationId;
  final bool isCompletedRecord;

  @override
  State<PurchaseDraftScreen> createState() => _PurchaseDraftScreenState();
}

class _PurchaseDraftScreenState extends State<PurchaseDraftScreen> {
  final TextEditingController quantityController = TextEditingController();
  final FocusNode quantityFocus = FocusNode();
  final _listAnchor = DraftListAnchor();
  Map<String, Object?>? selectedCustomUnit;
  double selectedConversionFactor = 1;
  bool useBaseUnit = false;
  List<Map<String, Object?>> lines = [];
  Future<void> saveQueue = Future<void>.value();
  bool loading = true;
  Object? loadError;
  bool saving = false;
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

  int _referenceRevision = 0;

  Future<void> _openProductCard(Map<String, Object?> line) async {
    final references = widget.referenceRepository;
    final productId = line['product_id'];
    if (references == null || productId is! int) return;
    await openProductDetails(context, references, productId);
    if (!mounted || widget.isCompletedRecord) return;
    final product = await references.productById(productId);
    final supplier = await references.productSupplier(productId);
    if (!mounted) return;
    setState(() {
      _referenceRevision++;
      for (final item in lines.where((row) => row['product_id'] == productId)) {
        if (product != null) item['product_name_snapshot'] = product['name'];
        item['supplier_id'] = supplier?['id'];
        item['supplier_name_snapshot'] = supplier?['name'];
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

  Widget _supplierLink(Map<String, Object?> line, {TextAlign? textAlign}) {
    final references = widget.referenceRepository;
    final supplier = line['supplier_id'];
    final name = line['supplier_name_snapshot']?.toString() ?? 'Не назначен';
    return ReferenceCardLink(
      'Поставщик: $name',
      textAlign: textAlign,
      onTap: references == null || supplier is! int
          ? null
          : () => openSupplierDetails(context, references, supplier),
    );
  }

  Future<void> load() async {
    try {
      final rows = await widget.repository.lines(widget.operationId);
      final unitsRepository = CustomUnitsRepository(
        database: widget.repository.database,
      );
      final preparedRows = <Map<String, Object?>>[];
      for (final row in rows) {
        final line = Map<String, Object?>.from(row);
        final savedUnitId = line['custom_unit_id_snapshot'] as int?;
        Map<String, Object?>? unit;
        if (savedUnitId != null) {
          unit = await resolveOperationUnit(
            line,
            savedUnitId,
            unitsRepository.unitById,
          );
        } else if (line['product_id'] is int &&
            line['use_base_unit_snapshot'] != 1) {
          unit = await unitsRepository.favoriteForProduct(
            line['product_id'] as int,
          );
        }
        if (savedUnitId != null && unit == null) {
          line['display_quantity'] = line['quantity'];
          line['display_uom_name_snapshot'] = line['uom_name_snapshot'];
        }
        line['_resolved_custom_unit'] = unit;
        line['_resolved_factor'] =
            (unit?['base_quantity'] as num?)?.toDouble() ?? 1.0;
        line['_use_base_unit'] = line['use_base_unit_snapshot'] == 1;
        preparedRows.add(line);
      }
      if (!mounted) return;
      setState(() {
        lines = preparedRows;
        loadError = null;
        loading = false;
        if (widget.isCompletedRecord) listMode = true;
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

  Future<void> _showCurrentValue() async {
    final line = current;
    if (line == null) return;
    final unit = line['_resolved_custom_unit'] as Map<String, Object?>?;
    final factor = (unit?['base_quantity'] as num?)?.toDouble() ?? 1;
    final baseMode =
        widget.isCompletedRecord && line['use_base_unit_snapshot'] == 1;
    final baseQuantity = (line['quantity'] as num?)?.toDouble() ?? 0;
    final savedDisplayQuantity = (line['display_quantity'] as num?)?.toDouble();
    final displayMatchesUnit =
        line['display_uom_name_snapshot'] == unit?['name'];
    final displayQuantity = baseMode
        ? baseQuantity
        : displayMatchesUnit && savedDisplayQuantity != null
        ? savedDisplayQuantity
        : baseQuantity / factor;
    setState(() {
      selectedCustomUnit = unit;
      selectedConversionFactor = factor;
      useBaseUnit =
          line['_use_base_unit'] == true ||
          baseMode ||
          (widget.isCompletedRecord && unit == null);
      quantityController.text = displayQuantity <= 0
          ? ''
          : _formatQuantity(displayQuantity);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && current != null) quantityFocus.requestFocus();
    });
  }

  Future<void> _changeSelectedUnit(Map<String, Object?>? unit) async {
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
      line['_resolved_custom_unit'] = unit;
      line['_resolved_factor'] = nextFactor;
      line['_use_base_unit'] = false;
      useBaseUnit = false;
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
      customUnitName: unit?['name'] as String?,
      useBaseUnit: false,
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
          'custom_uom_name_snapshot': unit?['name'],
          'use_base_unit_snapshot': 0,
        };
      });
  }

  Future<void> _toggleLineBaseUnit(int lineIndex, bool value) async {
    if (lineIndex < 0 || lineIndex >= lines.length) return;
    final line = lines[lineIndex];
    final unit = line['_resolved_custom_unit'] as Map<String, Object?>?;
    if (unit == null) return;
    final factor = (line['_resolved_factor'] as num?)?.toDouble() ?? 1.0;
    final isCurrent = lineIndex == index;
    final oldBaseMode = line['_use_base_unit'] == true;
    final baseUnit = line['uom_name_snapshot'] as String? ?? 'Не указано';
    final storedDisplayQuantity = (line['display_quantity'] as num?)
        ?.toDouble();
    final expectedDisplayUnit = oldBaseMode ? baseUnit : unit['name'];
    final displayMatchesMode =
        line['display_uom_name_snapshot'] == expectedDisplayUnit;
    final existingBase = (line['quantity'] as num?)?.toDouble() ?? 0;
    final raw = isCurrent
        ? quantityController.text.trim().replaceAll(',', '.')
        : displayMatchesMode && storedDisplayQuantity != null
        ? storedDisplayQuantity.toString()
        : (existingBase / (oldBaseMode ? 1.0 : factor)).toString();
    final entered = double.tryParse(raw);
    final baseQuantity = entered == null
        ? existingBase
        : entered * (oldBaseMode ? 1.0 : factor);
    final nextQuantity = baseQuantity / (value ? 1.0 : factor);
    final displayUnit = value ? baseUnit : unit['name'] as String;
    await widget.repository.updateQuantity(
      operationId: widget.operationId,
      lineId: line['id'] as int,
      quantity: baseQuantity,
      displayQuantity: nextQuantity,
      displayUomName: displayUnit,
      customUnitId: unit['id'] as int?,
      conversionFactor: factor,
      customUnitName: unit['name'] as String?,
      useBaseUnit: value,
    );
    if (!mounted) return;
    setState(() {
      lines[lineIndex] = {
        ...lines[lineIndex],
        'quantity': baseQuantity,
        'display_quantity': nextQuantity,
        'display_uom_name_snapshot': displayUnit,
        'custom_unit_id_snapshot': unit['id'],
        'conversion_factor_snapshot': factor,
        'custom_uom_name_snapshot': unit['name'],
        'use_base_unit_snapshot': value ? 1 : 0,
        '_use_base_unit': value,
      };
      if (isCurrent) {
        useBaseUnit = value;
        selectedCustomUnit = unit;
        selectedConversionFactor = factor;
        if (raw.isNotEmpty) {
          quantityController.text = baseQuantity <= 0
              ? ''
              : _formatQuantity(nextQuantity);
        }
      }
    });
  }

  Future<void> _toggleBaseUnit(bool value) async {
    await saveQueue;
    await _toggleLineBaseUnit(index, value);
  }

  void quantityChanged(int lineId, String value) {
    if (saving || leaving) return;
    final raw = value.trim().replaceAll(',', '.');
    final quantity = double.tryParse(raw);
    if (raw.isEmpty || quantity == null || !quantity.isFinite || quantity < 0) {
      return;
    }
    final inputUnit = selectedCustomUnit;
    final inputFactor = selectedConversionFactor;
    final inputBaseMode = useBaseUnit;
    saveQueue = saveQueue
        .then((_) async {
          final lineIndex = lines.indexWhere((line) => line['id'] == lineId);
          if (lineIndex < 0) return;
          final line = lines[lineIndex];
          final baseMode = widget.isCompletedRecord && inputBaseMode;
          final factor = baseMode ? 1.0 : inputFactor;
          final baseQuantity = quantity * factor;
          final displayUnit = baseMode
              ? (line['uom_name_snapshot'] as String? ?? 'Не указано')
              : inputUnit?['name'] as String? ??
                    line['uom_name_snapshot'] as String? ??
                    'Не указано';
          final savedCustomUnitId = inputUnit?['id'] as int?;
          final savedFactor = inputFactor;
          await widget.repository.updateQuantity(
            operationId: widget.operationId,
            lineId: lineId,
            quantity: baseQuantity,
            displayQuantity: quantity,
            displayUomName: displayUnit,
            customUnitId: savedCustomUnitId,
            conversionFactor: savedFactor,
            customUnitName: inputUnit?['name'] as String?,
            useBaseUnit: inputBaseMode,
          );
          if (mounted)
            setState(() {
              lines[lineIndex] = {
                ...lines[lineIndex],
                'quantity': baseQuantity,
                'display_quantity': quantity,
                'display_uom_name_snapshot': displayUnit,
                'custom_unit_id_snapshot': savedCustomUnitId,
                'conversion_factor_snapshot': savedFactor,
                'custom_uom_name_snapshot': inputUnit?['name'],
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

  Future<String?> _voiceData(String words, bool Function() stillValid) async {
    if (!mounted ||
        loading ||
        saving ||
        leaving ||
        widget.isCompletedRecord ||
        lines.isEmpty ||
        !stillValid())
      return null;

    setState(() => saving = true);
    final operation = saveQueue.then((_) async {
      if (!mounted || leaving || !stillValid()) return null;
      final originalLine = current?['id'] as int?;
      final updates = await applyVoiceDraftEntries(
        database: widget.repository.database,
        operationId: widget.operationId,
        operationType: 'purchase',
        text: words,
        rows: lines.map(Map<String, Object?>.from).toList(),
        currentLineId: originalLine,
        stillValid: () => mounted && !leaving && stillValid(),
      );
      if (!mounted) return null;
      // The transaction has committed. Reflect those same snapshots even if
      // the session ended just after commit, so leaving never persists stale
      // controller values over the saved quantity.
      final mayNavigate = stillValid() && !leaving;
      setState(() {
        for (final update in updates) {
          final rowIndex = lines.indexWhere((r) => r['id'] == update.lineId);
          if (rowIndex >= 0) {
            lines[rowIndex] = {...lines[rowIndex], ...update.visibleValues};
          }
        }
        if (mayNavigate) {
          final lastIndex = lines.indexWhere(
            (r) => r['id'] == updates.last.lineId,
          );
          if (lastIndex >= 0) index = lastIndex;
        }
      });
      if (mayNavigate || updates.any((u) => u.lineId == current?['id'])) {
        await _showCurrentValue();
        if (listMode && mayNavigate) _listAnchor.reveal(index, lines.length);
      }
      return 'Записано: ${updates.map((u) => u.label).join('; ')}';
    });
    saveQueue = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    try {
      return await operation;
    } on VoiceDraftRejection catch (error) {
      return error.message;
    } catch (_) {
      return 'Не удалось подтвердить голосовой ввод. Проверьте черновик.';
    } finally {
      if (mounted) setState(() => saving = false);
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
    final baseMode = widget.isCompletedRecord && useBaseUnit;
    final factor = baseMode ? 1.0 : selectedConversionFactor;
    final baseQuantity = quantity * factor;
    final displayUnit = baseMode
        ? (line['uom_name_snapshot'] as String? ?? 'Не указано')
        : selectedCustomUnit?['name'] as String? ??
              line['uom_name_snapshot'] as String? ??
              'Не указано';
    final savedCustomUnitId = selectedCustomUnit?['id'] as int?;
    final savedFactor = selectedConversionFactor;
    await widget.repository.updateQuantity(
      operationId: widget.operationId,
      lineId: line['id'] as int,
      quantity: baseQuantity,
      displayQuantity: quantity,
      displayUomName: displayUnit,
      customUnitId: savedCustomUnitId,
      conversionFactor: savedFactor,
      customUnitName: selectedCustomUnit?['name'] as String?,
      useBaseUnit: useBaseUnit,
    );
    final lineIndex = lines.indexWhere((item) => item['id'] == line['id']);
    if (mounted && lineIndex >= 0)
      setState(() {
        lines[lineIndex] = {
          ...lines[lineIndex],
          'quantity': baseQuantity,
          'display_quantity': quantity,
          'display_uom_name_snapshot': displayUnit,
          'custom_unit_id_snapshot': savedCustomUnitId,
          'conversion_factor_snapshot': savedFactor,
          'custom_uom_name_snapshot': selectedCustomUnit?['name'],
        };
      });
  }

  Future<void> persistAll() async {
    await saveQueue;
    await _persistCurrent();
  }

  Future<void> _voicePrevious() async {
    // Voice events can arrive again before the widget's next build. Check
    // the live index so a stale action cannot persist the first item.
    if (!mounted ||
        index == 0 ||
        saving ||
        leaving ||
        listMode ||
        widget.isCompletedRecord)
      return;
    await _move(-1);
  }

  Future<void> _move(int delta) async {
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

  Future<void> _toggleListMode() async {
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

  Future<void> _selectListItem(int selected) async {
    await saveQueue;
    await _persistCurrent();
    if (!mounted) return;
    setState(() => index = selected);
    _showCurrentValue();
  }

  Future<void> leave() async {
    if (leaving) return;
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
    if (saving || leaving) return;
    setState(() => saving = true);
    try {
      await persistAll();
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
          title: const Text('Завершить закупку?'),
          content: const Text(
            'После завершения закупку появится в сохранённых записях и календаре. Позже её можно будет открыть и отредактировать.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Продолжить позже'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Завершить'),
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
          SnackBar(content: Text('Не удалось завершить закупку: $error')),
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
        appBar: AppBar(title: const Text('Закупка')),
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
        appBar: AppBar(title: const Text('Закупка')),
        body: const Center(child: Text('В черновике нет товаров')),
      );
    }
    final line = current!;
    final fieldUnit = line['uom_name_snapshot']?.toString() ?? '';
    final inlineBaseUnit =
        line['product_id'] is! int &&
        fieldUnit.isNotEmpty &&
        fieldUnit.length <= 6;
    final currentBaseQuantity = (line['quantity'] as num?)?.toDouble() ?? 0;
    final currentSavedDisplayQuantity = (line['display_quantity'] as num?)
        ?.toDouble();
    final currentDisplayMatchesCustom =
        line['display_uom_name_snapshot'] == selectedCustomUnit?['name'];
    final currentDisplayQuantity = useBaseUnit
        ? currentBaseQuantity
        : selectedCustomUnit != null
        ? currentDisplayMatchesCustom && currentSavedDisplayQuantity != null
              ? currentSavedDisplayQuantity
              : currentBaseQuantity / selectedConversionFactor
        : currentSavedDisplayQuantity ?? currentBaseQuantity;
    final currentDisplayUnit = useBaseUnit
        ? line['uom_name_snapshot']
        : selectedCustomUnit?['name'] ??
              line['display_uom_name_snapshot'] ??
              line['uom_name_snapshot'];
    final screen = PopScope(
      canPop: allowPop,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) unawaited(leave());
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context).scale(16) > 20
              ? 80
              : 60,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                widget.isCompletedRecord ? 'Редактирование закупки' : 'Закупка',
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 2,
                softWrap: true,
              ),
              Text(
                '${index + 1} из ${lines.length}',
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ],
          ),
          leading: IconButton(
            tooltip: 'Сохранить и выйти',
            onPressed: leaving ? null : leave,
            icon: const Icon(Icons.arrow_back),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: IconButton(
                tooltip: listMode ? 'Поштучный режим' : 'Список товаров',
                onPressed: lines.isEmpty ? null : _toggleListMode,
                icon: Icon(
                  listMode ? Icons.view_agenda_outlined : Icons.list_alt,
                ),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: listMode
                  ? Column(
                      children: [
                        Expanded(
                          child: Material(
                            color: Theme.of(context).colorScheme.surface,
                            clipBehavior: Clip.hardEdge,
                            child: ListView.separated(
                              controller: _listAnchor.controller,
                              padding: const EdgeInsets.all(8),
                              itemCount: lines.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, itemIndex) {
                                final item = lines[itemIndex];
                                final baseQuantity =
                                    (item['quantity'] as num?)?.toDouble() ?? 0;
                                final customUnit =
                                    item['_resolved_custom_unit']
                                        as Map<String, Object?>?;
                                final factor =
                                    (item['_resolved_factor'] as num?)
                                        ?.toDouble() ??
                                    1;
                                final baseMode =
                                    widget.isCompletedRecord &&
                                    item['_use_base_unit'] == true;
                                final savedDisplayQuantity =
                                    (item['display_quantity'] as num?)
                                        ?.toDouble();
                                final displayMatchesCustom =
                                    item['display_uom_name_snapshot'] ==
                                    customUnit?['name'];
                                final quantity = baseMode
                                    ? baseQuantity
                                    : customUnit != null
                                    ? displayMatchesCustom &&
                                              savedDisplayQuantity != null
                                          ? savedDisplayQuantity
                                          : baseQuantity / factor
                                    : savedDisplayQuantity ?? baseQuantity;
                                final displayUnit = baseMode
                                    ? item['uom_name_snapshot']
                                    : customUnit?['name'] ??
                                          item['display_uom_name_snapshot'] ??
                                          item['uom_name_snapshot'];
                                return ListTile(
                                  key: _listAnchor.keyFor(itemIndex),
                                  selected: itemIndex == index,
                                  leading: CircleAvatar(
                                    child: Text('${itemIndex + 1}'),
                                  ),
                                  title: _productLink(item),
                                  subtitle: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '\u041a\u043e\u043b\u0438\u0447\u0435\u0441\u0442\u0432\u043e: ${quantity <= 0 ? 'не заполнено' : '${_formatQuantity(quantity)} $displayUnit'}',
                                      ),
                                      if (draftWarehouseContext(item)
                                          .isNotEmpty)
                                        Text(draftWarehouseContext(item)),
                                      _supplierLink(item),
                                    ],
                                  ),
                                  trailing:
                                      widget.isCompletedRecord &&
                                          item['_resolved_custom_unit'] != null
                                      ? Checkbox(
                                          value: item['_use_base_unit'] == true,
                                          onChanged: saving || leaving
                                              ? null
                                              : (value) => _toggleLineBaseUnit(
                                                  itemIndex,
                                                  value ?? false,
                                                ),
                                        )
                                      : itemIndex == index
                                      ? const Icon(Icons.edit)
                                      : quantity <= 0
                                      ? const Icon(Icons.radio_button_unchecked)
                                      : const Icon(
                                          Icons.check_circle_outline,
                                          color: Colors.green,
                                        ),
                                  onTap: () => _selectListItem(itemIndex),
                                );
                              },
                            ),
                          ),
                        ),
                        if (!widget.isCompletedRecord)
                          Material(
                            color: Theme.of(context).scaffoldBackgroundColor,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ListQuantityInput(
                                  controller: quantityController,
                                  focusNode: quantityFocus,
                                  unit: currentDisplayUnit?.toString() ?? '',
                                ),
                                QuantityKeyboard(
                                  controller: quantityController,
                                  enabled: !saving && !leaving,
                                  onChanged: () => quantityChanged(
                                    current!['id'] as int,
                                    quantityController.text,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                      children: [
                        _productLink(
                          line,
                          style: Theme.of(context).textTheme.headlineSmall,
                          textAlign: TextAlign.center,
                        ),
                        if (draftWarehouseContext(line).isNotEmpty)
                          Text(
                            draftWarehouseContext(line),
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        _supplierLink(line, textAlign: TextAlign.center),
                        if (widget.isCompletedRecord) ...[
                          const SizedBox(height: 6),
                          Text(
                            'Текущее количество: ${currentDisplayQuantity <= 0 ? '—' : _formatQuantity(currentDisplayQuantity)} $currentDisplayUnit',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ],
                        if (widget.isCompletedRecord &&
                            selectedCustomUnit != null)
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            controlAffinity: ListTileControlAffinity.leading,
                            title: Text(
                              'Основные единицы (${line['uom_name_snapshot']})',
                            ),
                            value: useBaseUnit,
                            onChanged: saving || leaving
                                ? null
                                : (value) => _toggleBaseUnit(value ?? false),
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
                        if (!widget.isCompletedRecord) ...[
                          const SizedBox(height: 8),
                          if (line['product_id'] is int)
                            CustomUnitSelector(
                              key: ValueKey((
                                line['product_id'],
                                _referenceRevision,
                              )),
                              repository: CustomUnitsRepository(
                                database: widget.repository.database,
                              ),
                              productId: line['product_id'] as int,
                              baseUnit: line['uom_name_snapshot'] as String,
                              selectedUnit: selectedCustomUnit,
                              onChanged: _changeSelectedUnit,
                              buttonSpacing: 4,
                            )
                          else if (!inlineBaseUnit)
                            Text(
                              line['uom_name_snapshot'] as String? ?? '',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ],
                    ),
            ),
            if (!listMode)
              QuantityKeyboard(
                controller: quantityController,
                enabled: !saving && !leaving,
                onChanged: () =>
                    quantityChanged(line['id'] as int, quantityController.text),
              ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
                child: Row(
                  children: [
                    if (index > 0)
                      Expanded(
                        child: OutlinedButton(
                          onPressed: saving || leaving ? null : () => _move(-1),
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
            if (saving) const LinearProgressIndicator(),
          ],
        ),
      ),
    );
    return VoiceTarget(
      actions: {
        Command.previous:
            index > 0 &&
                !saving &&
                !leaving &&
                !listMode &&
                !widget.isCompletedRecord
            ? _voicePrevious
            : null,
      },
      dataCommand: Command.purchase,
      dataReady: !saving && !leaving && !widget.isCompletedRecord,
      onData: _voiceData,
      child: screen,
    );
  }
}

class PurchaseRecordDialog extends StatelessWidget {
  const PurchaseRecordDialog({
    super.key,
    required this.repository,
    this.referenceRepository,
    required this.operation,
  });

  final PurchaseRepository repository;
  final ReferenceDataRepository? referenceRepository;
  final Map<String, Object?> operation;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Закупка ${_purchaseDate(operation['updated_at'])}'),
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
                  'Количество: ${quantity.endsWith('.0') ? quantity.substring(0, quantity.length - 2) : quantity} ${line['uom_name_snapshot']}',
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

String _purchaseDate(Object? timestamp) {
  final date = DateTime.fromMillisecondsSinceEpoch(
    (timestamp as num?)?.toInt() ?? 0,
  );
  return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
}

String _purchaseDateTime(Object? timestamp) {
  final date = DateTime.fromMillisecondsSinceEpoch(
    (timestamp as num?)?.toInt() ?? 0,
  );
  return '${_purchaseDate(timestamp)} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}
