import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';

import '../data/reference_data_repository.dart';
import 'product_inventory_screens.dart';
import 'reference_card_link.dart';

class NegativeStockScreen extends StatefulWidget {
  const NegativeStockScreen({super.key, required this.repository});
  final ReferenceDataRepository repository;
  @override
  State<NegativeStockScreen> createState() => _NegativeStockScreenState();
}

class _NegativeStockScreenState extends State<NegativeStockScreen> {
  List<Map<String, Object?>> negative = [];
  List<Map<String, Object?>> misplaced = [];
  List<Map<String, Object?>> organizations = [];
  final Set<String> selected = {};
  final Set<String> selectedMisplaced = {};
  String search = '';
  int _loadGeneration = 0;
  bool loading = true;
  bool posting = false;
  bool showAllProducts = false;

  String keyOf(Map<String, Object?> row) =>
      row['product_id'].toString() +
      ':' +
      row['warehouse_moysklad_id'].toString();

  int get selectedCount =>
      selected.isNotEmpty ? selected.length : selectedMisplaced.length;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({bool synchronize = false}) async {
    final generation = ++_loadGeneration;
    if (mounted) setState(() => loading = true);
    try {
      if (synchronize) await widget.repository.syncProducts();
      final result = await Future.wait([
        widget.repository.negativeStockItems(
          search: search,
          includeOther: showAllProducts,
        ),
        widget.repository.misplacedStockItems(search: search),
        widget.repository.organizations(),
      ]);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        negative = result[0];
        misplaced = result[1];
        organizations = result[2];
        selected.removeWhere(
          (key) => !negative.any((row) => keyOf(row) == key),
        );
        selectedMisplaced.removeWhere(
          (key) => !misplaced.any((row) => keyOf(row) == key),
        );
        loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось загрузить остатки: ' + error.toString()),
        ),
      );
    }
  }

  Future<void> correct(
    List<Map<String, Object?>> items, {
    bool allowPositiveStock = false,
  }) async {
    if (items.isEmpty || posting) return;
    if (organizations.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Нет доступных организаций. Обновите справочники.'),
        ),
      );
      return;
    }
    final organization = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Организация для корректировки остатков'),
        children: organizations
            .map(
              (row) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, row),
                child: Text(row['name'] as String),
              ),
            )
            .toList(),
      ),
    );
    if (organization == null || !mounted) return;
    final storeCount = items
        .map((row) => row['warehouse_moysklad_id'])
        .toSet()
        .length;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          items.length == 1 ? 'Свести остаток к 0?' : 'Свести остатки к 0?',
        ),
        content: Text(
          'Будут созданы документы корректировки в МойСклад для ' +
              items.length.toString() +
              ' складских позиций на ' +
              storeCount.toString() +
              ' складах.' +
              (allowPositiveStock
                  ? '\nБудут созданы отдельные документы оприходования и списания для каждого склада.'
                  : '') +
              '\nОрганизация: ' +
              organization['name'].toString() +
              '.\nОстатки будут проверены повторно перед созданием.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Свести к нулю'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => posting = true);
    try {
      final count = await widget.repository.enterNegativeStockToZero(
        organizationMoyskladId: organization['moysklad_id'] as String,
        items: items,
        allowPositiveStock: allowPositiveStock,
      );
      if (!mounted) return;
      setState(() {
        selected.clear();
        selectedMisplaced.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Создано документов корректировки: ' + count.toString(),
          ),
        ),
      );
      await load(synchronize: true);
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Не удалось выполнить корректировку: ' + error.toString(),
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => posting = false);
    }
  }

  String quantity(Object? value) {
    if (value is! num) return '—';
    return value.toStringAsFixed(value % 1 == 0 ? 0 : 3);
  }

  Widget negativeTile(Map<String, Object?> row) {
    final key = keyOf(row);
    final checked = selected.contains(key);
    final location = row['location_name']?.toString();
    return Card(
      child: ListTile(
        selected: checked,
        leading: selected.isEmpty && selectedMisplaced.isEmpty
            ? const Icon(Icons.inventory_2_outlined)
            : Checkbox(
                value: checked,
                onChanged: (v) => setState(() {
                  selectedMisplaced.clear();
                  if (v == true) {
                    selected.add(key);
                  } else {
                    selected.remove(key);
                  }
                }),
              ),
        title: ReferenceCardLink(
          row['name'] as String,
          onTap: posting || row['product_id'] is! int
              ? null
              : () async {
                  await openProductDetails(
                    context,
                    widget.repository,
                    row['product_id'],
                  );
                  if (mounted) await load();
                },
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              row['warehouse_name'].toString() +
                  ' • Остаток: ' +
                  quantity(row['stock']) +
                  ' ' +
                  (row['uom_name']?.toString() ?? ''),
            ),
            if (location != null) Text('Место хранения: ' + location),
          ],
        ),
        onLongPress: posting
            ? null
            : () => setState(() {
                selectedMisplaced.clear();
                selected.add(key);
              }),
        onTap: posting
            ? null
            : () {
                if (selected.isNotEmpty || selectedMisplaced.isNotEmpty) {
                  setState(() {
                    selectedMisplaced.clear();
                    if (checked) {
                      selected.remove(key);
                    } else {
                      selected.add(key);
                    }
                  });
                } else {
                  correct([row]);
                }
              },
      ),
    );
  }

  Widget misplacedTile(Map<String, Object?> row) {
    final key = keyOf(row);
    final checked = selectedMisplaced.contains(key);
    return Card(
      child: Container(
        color: Theme.of(context).colorScheme.errorContainer
            .withValues(alpha: 0.35),
        child: ListTile(
          selected: checked,
          leading: Checkbox(
            value: checked,
            onChanged: posting
                ? null
                : (value) => setState(() {
                    selected.clear();
                    if (value == true) {
                      selectedMisplaced.add(key);
                    } else {
                      selectedMisplaced.remove(key);
                    }
                  }),
          ),
          title: ReferenceCardLink(
            row['name'] as String,
            onTap: posting || row['product_id'] is! int
                ? null
                : () async {
                    await openProductDetails(
                      context,
                      widget.repository,
                      row['product_id'],
                    );
                    if (mounted) await load();
                  },
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                row['warehouse_name'].toString() +
                    ' • Остаток: ' +
                    quantity(row['stock']) +
                    ' ' +
                    (row['uom_name']?.toString() ?? ''),
              ),
              Text(
                'Назначено на: ' +
                    row['assigned_warehouse_name'].toString() +
                    ' • Места: ' +
                    row['location_name'].toString(),
              ),
              const SizedBox(height: 4),
              Text(
                'Выберите товар для массовой корректировки остатка',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ),
          onLongPress: posting
              ? null
              : () => setState(() {
                  selected.clear();
                  selectedMisplaced.add(key);
                }),
          onTap: posting
              ? null
              : () => setState(() {
                  selected.clear();
                  if (checked) {
                    selectedMisplaced.remove(key);
                  } else {
                    selectedMisplaced.add(key);
                  }
                }),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        selectedCount == 0
            ? 'Товары в минусе'
            : 'Выбрано: ' + selectedCount.toString(),
      ),
      actions: [
        if (selectedCount > 0)
          IconButton(
            tooltip: 'Снять выделение',
            onPressed: () => setState(() {
              selected.clear();
              selectedMisplaced.clear();
            }),
            icon: const Icon(Icons.close),
          ),
        IconButton(
          tooltip: 'Обновить из МойСклад',
          onPressed: loading || posting ? null : () => load(synchronize: true),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Поиск по названию',
            ),
            onChanged: (value) {
              search = value;
              load();
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Актуальные')),
              ButtonSegment(value: true, label: Text('Все товары')),
            ],
            selected: {showAllProducts},
            onSelectionChanged: (value) {
              setState(() => showAllProducts = value.first);
              load();
            },
          ),
        ),
        if (loading || posting) const LinearProgressIndicator(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTheme.pageHorizontalPadding,
              vertical: AppTheme.itemSpacing,
            ),
            children: [
              ExpansionTile(
                initiallyExpanded: negative.isNotEmpty,
                leading: const Icon(Icons.warning_amber_rounded),
                title: Text(
                  'Отрицательные остатки (' + negative.length.toString() + ')',
                ),
                children: negative.isEmpty
                    ? [
                        if (!loading)
                          const ListTile(
                            title: Text('Товаров с отрицательным остатком нет'),
                          ),
                      ]
                    : negative.map(negativeTile).toList(),
              ),
              const Divider(height: 24),
              ExpansionTile(
                initiallyExpanded: misplaced.isNotEmpty,
                leading: Icon(
                  Icons.location_off_outlined,
                  color: Theme.of(context).colorScheme.error,
                ),
                title: Text(
                  'Товары не на своих местах (' +
                      misplaced.length.toString() +
                      ')',
                ),
                children: misplaced.isEmpty
                    ? [const ListTile(title: Text('Таких товаров нет'))]
                    : [
                        CheckboxListTile(
                          dense: true,
                          value: selectedMisplaced.length == misplaced.length,
                          title: const Text('Выбрать все товары'),
                          onChanged: posting
                              ? null
                              : (value) => setState(() {
                                  selected.clear();
                                  selectedMisplaced
                                    ..clear()
                                    ..addAll(
                                      value == true
                                          ? misplaced.map(keyOf)
                                          : const <String>[],
                                    );
                                }),
                        ),
                        ...misplaced.map(misplacedTile),
                      ],
              ),
            ],
          ),
        ),
      ],
    ),
    bottomNavigationBar: selectedCount == 0
        ? null
        : SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton.icon(
                onPressed: posting
                    ? null
                    : () => selectedMisplaced.isNotEmpty
                          ? correct(
                              misplaced
                                  .where(
                                    (row) =>
                                        selectedMisplaced.contains(keyOf(row)),
                                  )
                                  .toList(),
                              allowPositiveStock: true,
                            )
                          : correct(
                              negative
                                  .where((row) => selected.contains(keyOf(row)))
                                  .toList(),
                            ),
                icon: const Icon(Icons.playlist_add_check),
                label: Text(
                  selectedMisplaced.isNotEmpty
                      ? 'Исправить выбранные (${selectedMisplaced.length})'
                      : 'Оприходовать в 0 (${selected.length})',
                ),
              ),
            ),
          ),
  );
}
