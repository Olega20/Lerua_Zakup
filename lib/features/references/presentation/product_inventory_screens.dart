import '../../../core/search/prefix_search.dart';
import '../../../core/voice.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';
import '../../../core/widgets/info_tag.dart';

import '../data/reference_data_repository.dart';
import 'reference_card_link.dart';
import 'reference_screens.dart' show openSupplierDetails;
import '../../../core/widgets/custom_units.dart';

Widget _productMarkerChip(String label) => InfoTag(label);

/// Compact warehouse breakdown shared by product lists and review screens.
/// The stock value belongs to the warehouse, not to the local storage location.
class ProductWarehouseOverview extends StatelessWidget {
  const ProductWarehouseOverview({
    super.key,
    required this.rows,
    required this.unit,
  });

  final List<Map<String, Object?>> rows;
  final String unit;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          'Остатки по складам не загружены',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );
    }
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: rows.map((row) {
          final stock = row['stock'];
          final stockText = stock == null ? '—' : '$stock $unit'.trim();
          return ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 112, maxWidth: 190),
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: theme.dividerColor),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      row['warehouse_name']?.toString() ?? 'Склад',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      softWrap: true,
                    ),
                    Text(
                      'Место: ${row['location_name'] ?? '—'}',
                      style: theme.textTheme.bodySmall,
                      softWrap: true,
                    ),
                    Text(
                      'Остаток: $stockText',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

class InventoryCatalogScreen extends StatefulWidget {
  const InventoryCatalogScreen({super.key, required this.repository});
  final ReferenceDataRepository repository;
  @override
  State<InventoryCatalogScreen> createState() => _InventoryCatalogScreenState();
}

class _InventoryCatalogScreenState extends State<InventoryCatalogScreen> {
  List<Map<String, Object?>> products = [];
  final Set<int> selected = {};
  String search = '';
  String? status;
  bool loading = true, sequential = false;
  Object? loadError;
  List<Map<String, Object?>> warehouseRows = [];
  final Map<int, List<Map<String, Object?>>> warehouseOverview = {};
  String? warehouseFilter;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    loadWarehouses();
    load();
  }

  Future<void> loadWarehouses() async {
    final result = await widget.repository.warehouses();
    if (mounted) setState(() => warehouseRows = result);
  }

  Future<void> load() async {
    final request = ++_loadGeneration;
    if (mounted) setState(() => loading = true);
    try {
      final result = await widget.repository.products(
        search: search,
        status: status,
        warehouseMoyskladId: warehouseFilter,
      );
      final overview = await widget.repository.productWarehouseOverview(
        result.map((row) => row['id'] as int),
      );
      final grouped = <int, List<Map<String, Object?>>>{};
      for (final row in overview) {
        (grouped[row['product_id'] as int] ??= []).add(row);
      }
      if (mounted && request == _loadGeneration) {
        setState(() {
          products = result;
          selected.retainAll(result.map((row) => row['id'] as int));
          loadError = null;
          warehouseOverview
            ..clear()
            ..addAll(grouped);
          loading = false;
        });
      }
    } catch (error) {
      if (mounted && request == _loadGeneration) {
        setState(() {
          loadError = error;
          loading = false;
        });
      }
    }
  }

  String statusName(String? value) => switch (value) {
    'relevant' => 'Актуален',
    'irrelevant' => 'Не актуален',
    _ => 'Нераспределён',
  };

  Future<void> changeStatus(List<int> ids, String value) async {
    await widget.repository.setProductStatus(ids, value);
    if (!mounted) return;
    setState(() => selected.clear());
    await load();
  }

  Future<void> chooseSupplier(List<int> ids) async {
    final supplier = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => SupplierPickerDialog(repository: widget.repository),
    );
    if (supplier == null || !mounted) return;
    try {
      await widget.repository.assignSupplierToProducts(ids, supplier);
      if (!mounted) return;
      setState(() => selected.clear());
      await load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Поставщик «${supplier['name']}» назначен ${ids.length} товарам',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось назначить поставщика: $error')),
        );
      }
    }
  }

  Future<void> chooseStorage(List<int> ids) async {
    final warehouses = await widget.repository.warehouses();
    if (!mounted) return;
    if (warehouses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Сначала обновите список складов')),
      );
      return;
    }
    final warehouse = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Выберите склад'),
        children: warehouses
            .map(
              (w) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, w),
                child: Text(w['name'] as String),
              ),
            )
            .toList(),
      ),
    );
    if (warehouse == null || !mounted) return;
    final locations = await widget.repository.storageLocations(
      warehouse['id'] as int,
    );
    if (!mounted) return;
    if (locations.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('На этом складе пока нет мест хранения')),
      );
      return;
    }
    final location = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(warehouse['name'] as String),
        children: locations
            .map(
              (l) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, l),
                child: Text(l['name'] as String),
              ),
            )
            .toList(),
      ),
    );
    if (location == null) return;
    await widget.repository.assignProductsToStorageLocation(
      ids,
      warehouse['id'] as int,
      location['id'] as int,
    );
    if (!mounted) return;
    setState(() => selected.clear());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Место назначено ${ids.length} товарам')),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        selected.isNotEmpty
            ? 'Выбрано: ${selected.length}'
            : sequential
            ? 'Последовательная актуализация'
            : 'Каталог товаров',
      ),
      actions: [
        if (selected.isNotEmpty) ...[
          PopupMenuButton<String>(
            tooltip: 'Действия',
            icon: const Icon(Icons.more_vert),
            enabled: !loading,
            onSelected: (action) {
              if (loading) return;
              final ids = selected.toList();
              switch (action) {
                case 'relevant':
                  changeStatus(ids, 'relevant');
                  break;
                case 'irrelevant':
                  changeStatus(ids, 'irrelevant');
                  break;
                case 'unassigned':
                  changeStatus(ids, 'unassigned');
                  break;
                case 'storage':
                  chooseStorage(ids);
                  break;
                case 'supplier':
                  chooseSupplier(ids);
                  break;
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'relevant', child: Text('Актуален')),
              PopupMenuItem(value: 'irrelevant', child: Text('Не актуален')),
              PopupMenuItem(value: 'unassigned', child: Text('Нераспределён')),
              PopupMenuDivider(),
              PopupMenuItem(
                value: 'storage',
                child: Text('Выбрать склад и место хранения'),
              ),
              PopupMenuItem(
                value: 'supplier',
                child: Text('Назначить поставщика'),
              ),
            ],
          ),
          IconButton(
            tooltip: 'Снять выделение',
            onPressed: () => setState(() => selected.clear()),
            icon: const Icon(Icons.close),
          ),
        ] else ...[
          IconButton(
            tooltip: sequential ? 'Обычный режим' : 'Последовательный ввод',
            icon: Icon(sequential ? Icons.list_alt : Icons.playlist_play),
            onPressed: () => setState(() {
              sequential = !sequential;
              selected.clear();
            }),
          ),
          IconButton(icon: const Icon(Icons.refresh), onPressed: load),
        ],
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
            onChanged: (v) {
              search = v;
              load();
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: DropdownButtonFormField<String?>(
            itemHeight: null,
            isExpanded: true,
            initialValue: status,
            decoration: const InputDecoration(labelText: 'Статус'),
            items: const [
              DropdownMenuItem(value: null, child: Text('Все товары')),
              DropdownMenuItem(
                value: 'unassigned',
                child: Text('Нераспределённые'),
              ),
              DropdownMenuItem(value: 'relevant', child: Text('Актуальные')),
              DropdownMenuItem(
                value: 'irrelevant',
                child: Text('Не актуальные'),
              ),
            ],
            onChanged: (v) {
              status = v;
              load();
            },
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: DropdownButtonFormField<String?>(
            itemHeight: null,
            isExpanded: true,
            initialValue: warehouseFilter,
            decoration: const InputDecoration(labelText: 'Склад'),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Все склады'),
              ),
              ...warehouseRows.map(
                (w) => DropdownMenuItem<String?>(
                  value: w['moysklad_id'] as String,
                  child: Text(w['name'] as String, softWrap: true),
                ),
              ),
            ],
            onChanged: (value) {
              setState(() => warehouseFilter = value);
              load();
            },
          ),
        ),
        if (loading) const LinearProgressIndicator(),
        const SizedBox(height: 8),
        Expanded(
          child: loadError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline, size: 40),
                        const SizedBox(height: 12),
                        const Text('Не удалось загрузить каталог товаров'),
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
              : products.isEmpty && !loading
              ? const Center(child: Text('Товары не найдены'))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  itemCount: products.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final p = products[index], id = p['id'] as int;
                    final isSelected = selected.contains(id);
                    return ListTile(
                      selected: isSelected,
                      leading: sequential
                          ? CircleAvatar(child: Text('${index + 1}'))
                          : selected.isNotEmpty
                          ? Checkbox(
                              value: isSelected,
                              onChanged: loading
                                  ? null
                                  : (v) => setState(() {
                                      if (v == true) {
                                        selected.add(id);
                                      } else {
                                        selected.remove(id);
                                      }
                                    }),
                            )
                          : const Icon(Icons.inventory_2_outlined),
                      title: Text(p['name'] as String),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              _productMarkerChip(
                                statusName(p['relevance_status'] as String?),
                              ),
                              if (p['is_purchase'] == 1)
                                _productMarkerChip('Закупка'),
                              if (p['is_order'] == 1)
                                _productMarkerChip('Заказ'),
                              if (p['is_transfer'] == 1)
                                _productMarkerChip('Перемещение'),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Поставщик: ${p['supplier_name'] ?? 'Не назначен'}',
                            style:
                                p['supplier_name'] == null ||
                                    (p['supplier_name'] as String)
                                        .trim()
                                        .isEmpty
                                ? TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  )
                                : null,
                          ),
                          ProductWarehouseOverview(
                            rows: warehouseOverview[id] ?? const [],
                            unit: p['uom_name']?.toString() ?? '',
                          ),
                        ],
                      ),
                      onLongPress: sequential || loading
                          ? null
                          : () => setState(() => selected.add(id)),
                      onTap: () {
                        if (loading) return;
                        if (selected.isNotEmpty) {
                          setState(() {
                            if (isSelected) {
                              selected.remove(id);
                            } else {
                              selected.add(id);
                            }
                          });
                        } else if (sequential) {
                          Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => ProductSequenceScreen(
                                repository: widget.repository,
                                items: products,
                                index: index,
                              ),
                            ),
                          ).then((_) => load());
                        } else {
                          Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => ProductDetailScreen(
                                repository: widget.repository,
                                product: p,
                              ),
                            ),
                          ).then((_) => load());
                        }
                      },
                    );
                  },
                ),
        ),
      ],
    ),
  );
}

Future<void> openProductDetails(
  BuildContext context,
  ReferenceDataRepository repository,
  Object? productId,
) async {
  if (productId is! int) return;
  final product = await repository.productById(productId);
  if (!context.mounted || product == null) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          ProductDetailScreen(repository: repository, product: product),
    ),
  );
}

class ProductDetailScreen extends StatefulWidget {
  const ProductDetailScreen({
    super.key,
    required this.repository,
    required this.product,
  });
  final ReferenceDataRepository repository;
  final Map<String, Object?> product;
  @override
  State<ProductDetailScreen> createState() => _ProductDetailScreenState();
}

class _ProductDetailScreenState extends State<ProductDetailScreen> {
  List<Map<String, Object?>> assignments = [];
  List<Map<String, Object?>> warehouseOverview = [];
  Map<String, Object?>? supplier;
  bool loading = true;
  bool loadFailed = false;
  late String currentStatus;
  late bool purchaseMarked;
  late bool orderMarked;
  late bool transferMarked;
  bool operationMarkersSaving = false;
  @override
  void initState() {
    super.initState();
    purchaseMarked = widget.product['is_purchase'] == 1;
    orderMarked = widget.product['is_order'] == 1;
    transferMarked = widget.product['is_transfer'] == 1;
    currentStatus =
        widget.product['relevance_status'] as String? ?? 'unassigned';
    load();
  }

  Future<void> load() async {
    try {
      final rows = await widget.repository.productStorageAssignments(
        widget.product['id'] as int,
      );
      final selectedSupplier = await widget.repository.productSupplier(
        widget.product['id'] as int,
      );
      final stockOverview = await widget.repository.productWarehouseOverview([
        widget.product['id'] as int,
      ]);
      if (mounted) {
        setState(() {
          assignments = rows;
          warehouseOverview = stockOverview;
          supplier = selectedSupplier;
          loading = false;
          loadFailed = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          loading = false;
          loadFailed = true;
        });
      }
    }
  }

  Future<void> updateOperationMarkers({
    bool? purchase,
    bool? order,
    bool? transfer,
  }) async {
    if (operationMarkersSaving) return;
    final nextPurchase = purchase ?? purchaseMarked;
    final nextOrder = order ?? orderMarked;
    final nextTransfer = transfer ?? transferMarked;
    setState(() => operationMarkersSaving = true);
    try {
      await widget.repository.setProductOperationFlags(
        widget.product['id'] as int,
        purchase: nextPurchase,
        order: nextOrder,
        transfer: nextTransfer,
      );
      if (mounted) {
        setState(() {
          purchaseMarked = nextPurchase;
          orderMarked = nextOrder;
          transferMarked = nextTransfer;
        });
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить маркеры: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => operationMarkersSaving = false);
    }
  }

  Future<void> chooseSupplier() async {
    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => SupplierPickerDialog(repository: widget.repository),
    );
    if (selected == null || !mounted) return;
    try {
      await widget.repository.assignSupplierToProducts([
        widget.product['id'] as int,
      ], selected);
      await load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось назначить поставщика: $error')),
        );
      }
    }
  }

  Future<void> addLocation() async {
    final warehouses = await widget.repository.warehouses();
    if (!mounted || warehouses.isEmpty) return;
    final warehouse = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Выберите склад'),
        children: warehouses
            .map(
              (w) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, w),
                child: Text(w['name'] as String),
              ),
            )
            .toList(),
      ),
    );
    if (warehouse == null) return;
    final locations = await widget.repository.storageLocations(
      warehouse['id'] as int,
    );
    if (!mounted || locations.isEmpty) return;
    final location = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(warehouse['name'] as String),
        children: locations
            .map(
              (l) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, l),
                child: Text(l['name'] as String),
              ),
            )
            .toList(),
      ),
    );
    if (location == null) return;
    await widget.repository.assignProductsToStorageLocation(
      [widget.product['id'] as int],
      warehouse['id'] as int,
      location['id'] as int,
    );
    await load();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: MediaQuery.textScalerOf(context).scale(16) > 20
            ? 80
            : 56,
        title: Text(
          'Карточка товара',
          softWrap: true,
          maxLines: 2,
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.pageHorizontalPadding),
        children: [
          Text(
            p['name'] as String,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            p['stock'] == null
                ? 'Общий остаток не загружен'
                : 'Общий остаток: ${p['stock']} ${p['uom_name'] ?? ''}',
          ),
          if (loadFailed)
            ListTile(
              title: const Text('Не удалось загрузить данные товара'),
              trailing: TextButton(
                onPressed: load,
                child: const Text('Повторить'),
              ),
            ),
          ProductWarehouseOverview(
            rows: warehouseOverview,
            unit: p['uom_name']?.toString() ?? '',
          ),
          const SizedBox(height: 16),
          ProductCustomUnitsEditor(
            repository: CustomUnitsRepository(
              database: widget.repository.database,
            ),
            productId: p['id'] as int,
            baseUnit: p['uom_name']?.toString() ?? '\u0448\u0442',
          ),
          const SizedBox(height: AppTheme.sectionSpacing),
          const Text(
            'Поставщик',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AppTheme.pageHorizontalPadding,
            ),
            title: ReferenceCardLink(
              supplier?['name'] as String? ?? 'Не назначен',
              style: !loading && supplier == null
                  ? TextStyle(color: Theme.of(context).colorScheme.error)
                  : null,
              onTap: supplier == null
                  ? null
                  : () async {
                      await openSupplierDetails(
                        context,
                        widget.repository,
                        supplier?['id'],
                      );
                      await load();
                    },
            ),
            subtitle: Text(supplier?['phone'] as String? ?? ''),
            trailing: const Icon(Icons.search),
            onTap: chooseSupplier,
          ),
          const Text('Статус', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: const Text('Актуально'),
                selected: currentStatus == 'relevant',
                onSelected: (value) async {
                  if (!value) return;
                  await widget.repository.setProductStatus([
                    p['id'] as int,
                  ], 'relevant');
                  if (mounted) setState(() => currentStatus = 'relevant');
                },
              ),
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: const Text('Не актуально'),
                selected: currentStatus == 'irrelevant',
                onSelected: (value) async {
                  if (!value) return;
                  await widget.repository.setProductStatus([
                    p['id'] as int,
                  ], 'irrelevant');
                  if (mounted) setState(() => currentStatus = 'irrelevant');
                },
              ),
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: const Text('Не распределено'),
                selected: currentStatus == 'unassigned',
                onSelected: (value) async {
                  if (!value) return;
                  await widget.repository.setProductStatus([
                    p['id'] as int,
                  ], 'unassigned');
                  if (mounted) setState(() => currentStatus = 'unassigned');
                },
              ),
            ],
          ),
          const SizedBox(height: 24),
          const Text(
            'Маркеры операций',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: const Text('Закупка'),
                selected: purchaseMarked,
                onSelected: operationMarkersSaving
                    ? null
                    : (value) => updateOperationMarkers(purchase: value),
              ),
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: const Text('Заказ'),
                selected: orderMarked,
                onSelected: operationMarkersSaving
                    ? null
                    : (value) => updateOperationMarkers(order: value),
              ),
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: const Text('Перемещение'),
                selected: transferMarked,
                onSelected: operationMarkersSaving
                    ? null
                    : (value) => updateOperationMarkers(transfer: value),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Места хранения',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              IconButton(
                onPressed: addLocation,
                icon: const Icon(Icons.add_location_alt_outlined),
              ),
            ],
          ),
          if (loading) const LinearProgressIndicator(),
          if (!loading && assignments.isEmpty)
            const Text('Места хранения не назначены'),
          ...assignments.map(
            (a) => ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 14),
              title: Text(a['warehouse_name'] as String),
              subtitle: Text(a['location_name'] as String),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  await widget.repository.removeProductStorageAssignment(
                    a['id'] as int,
                  );
                  await load();
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ProductSequenceScreen extends StatefulWidget {
  const ProductSequenceScreen({
    super.key,
    required this.repository,
    required this.items,
    required this.index,
  });
  final ReferenceDataRepository repository;
  final List<Map<String, Object?>> items;
  final int index;
  @override
  State<ProductSequenceScreen> createState() => _ProductSequenceScreenState();
}

class _ProductSequenceScreenState extends State<ProductSequenceScreen> {
  late int index = widget.index;
  bool saving = false;
  bool purchaseMarked = false;
  bool orderMarked = false;
  bool transferMarked = false;
  List<Map<String, Object?>> assignments = [];
  List<Map<String, Object?>> warehouseOverview = [];
  Map<String, Object?>? supplier;
  bool supplierLoaded = false;
  String? detailsError;
  Map<String, Object?> get product => widget.items[index];

  void syncOperationMarkersFromProduct() {
    purchaseMarked = product['is_purchase'] == 1;
    orderMarked = product['is_order'] == 1;
    transferMarked = product['is_transfer'] == 1;
  }

  @override
  void initState() {
    super.initState();
    syncOperationMarkersFromProduct();
    loadProductDetails();
  }

  Future<void> loadProductDetails() async {
    final id = product['id'] as int;
    try {
      final nextAssignments = await widget.repository.productStorageAssignments(
        id,
      );
      final nextOverview = await widget.repository.productWarehouseOverview([
        id,
      ]);
      final nextSupplier = await widget.repository.productSupplier(id);
      if (mounted && (product['id'] as int) == id) {
        setState(() {
          assignments = nextAssignments;
          warehouseOverview = nextOverview;
          supplier = nextSupplier;
          supplierLoaded = true;
          detailsError = null;
        });
      }
    } catch (error) {
      if (mounted && (product['id'] as int) == id) {
        setState(() => detailsError = error.toString());
      }
    }
  }

  Future<void> moveTo(int nextIndex) async {
    if (nextIndex < 0 || nextIndex >= widget.items.length) return;
    setState(() {
      index = nextIndex;
      syncOperationMarkersFromProduct();
      assignments = [];
      warehouseOverview = [];
      supplier = null;
      supplierLoaded = false;
      detailsError = null;
    });
    await loadProductDetails();
  }

  Future<void> assign(String status) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await widget.repository.setProductStatus([product['id'] as int], status);
      if (mounted && index < widget.items.length - 1) {
        await moveTo(index + 1);
      } else if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Актуализация завершена')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить статус: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> updateOperationMarkers({
    bool? purchase,
    bool? order,
    bool? transfer,
  }) async {
    if (saving) return;
    final nextPurchase = purchase ?? purchaseMarked;
    final nextOrder = order ?? orderMarked;
    final nextTransfer = transfer ?? transferMarked;
    setState(() => saving = true);
    try {
      await widget.repository.setProductOperationFlags(
        product['id'] as int,
        purchase: nextPurchase,
        order: nextOrder,
        transfer: nextTransfer,
      );
      if (mounted) {
        setState(() {
          purchaseMarked = nextPurchase;
          orderMarked = nextOrder;
          transferMarked = nextTransfer;
        });
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить маркеры: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> chooseSupplier() async {
    if (saving) return;
    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => SupplierPickerDialog(repository: widget.repository),
    );
    if (selected == null || !mounted) return;
    setState(() => saving = true);
    try {
      await widget.repository.assignSupplierToProducts([
        product['id'] as int,
      ], selected);
      await loadProductDetails();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось назначить поставщика: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> chooseStorage() async {
    if (saving) return;
    final warehouses = await widget.repository.warehouses();
    if (!mounted) return;
    if (warehouses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Сначала обновите список складов')),
      );
      return;
    }
    final warehouse = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Выберите склад'),
        children: warehouses
            .map(
              (w) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, w),
                child: Text(w['name'] as String),
              ),
            )
            .toList(),
      ),
    );
    if (warehouse == null || !mounted) return;
    final locations = await widget.repository.storageLocations(
      warehouse['id'] as int,
    );
    if (!mounted) return;
    if (locations.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('На этом складе пока нет мест хранения')),
      );
      return;
    }
    final location = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(warehouse['name'] as String),
        children: locations
            .map(
              (l) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, l),
                child: Text(l['name'] as String),
              ),
            )
            .toList(),
      ),
    );
    if (location == null || !mounted) return;
    setState(() => saving = true);
    try {
      await widget.repository.assignProductsToStorageLocation(
        [product['id'] as int],
        warehouse['id'] as int,
        location['id'] as int,
      );
      await loadProductDetails();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Назначено: ${warehouse['name']} • ${location['name']}',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось назначить место: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Товар ${index + 1} из ${widget.items.length}')),
    body: Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            children: [
              Text(
                product['name'] as String,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 10),
              const Text(
                'Склады и места хранения',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              if (detailsError != null)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Не удалось загрузить данные товара: $detailsError'),
                    TextButton.icon(
                      onPressed: loadProductDetails,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Повторить загрузку'),
                    ),
                  ],
                ),
              if (warehouseOverview.isEmpty)
                const Text('Детализация по складам пока не загружена')
              else
                ProductWarehouseOverview(
                  rows: warehouseOverview,
                  unit: product['uom_name']?.toString() ?? '',
                ),
              if (assignments.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text('Места хранения не назначены'),
                )
              else
                ...assignments.map(
                  (row) => ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    minVerticalPadding: 6,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                    title: Text(row['warehouse_name'] as String),
                    subtitle: Text(row['location_name'] as String),
                    trailing: IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Убрать место хранения',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: saving
                          ? null
                          : () async {
                              setState(() => saving = true);
                              try {
                                await widget.repository
                                    .removeProductStorageAssignment(
                                      row['id'] as int,
                                    );
                                await loadProductDetails();
                              } catch (error) {
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Не удалось убрать место: $error',
                                    ),
                                  ),
                                );
                              } finally {
                                if (mounted) setState(() => saving = false);
                              }
                            },
                    ),
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: saving ? null : chooseStorage,
                  icon: const Icon(Icons.add_location_alt_outlined, size: 18),
                  label: const Text('Назначить склад и место хранения'),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Поставщик',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                minVerticalPadding: 6,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                title: Text(
                  supplier?['name'] as String? ?? 'Не назначен',
                  style: supplierLoaded && supplier == null
                      ? TextStyle(color: Theme.of(context).colorScheme.error)
                      : null,
                ),
                subtitle: (supplier?['phone'] as String?)?.isNotEmpty == true
                    ? Text(supplier!['phone'] as String)
                    : null,
                trailing: const Icon(Icons.search),
                onTap: saving ? null : chooseSupplier,
              ),
              const SizedBox(height: 8),
              const Text(
                'Актуальность',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('Актуально'),
                    selected: false,
                    onSelected: saving
                        ? null
                        : (value) {
                            if (value) assign('relevant');
                          },
                  ),
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('Не актуально'),
                    selected: false,
                    onSelected: saving
                        ? null
                        : (value) {
                            if (value) assign('irrelevant');
                          },
                  ),
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('Не распределено'),
                    selected: false,
                    onSelected: saving
                        ? null
                        : (value) {
                            if (value) assign('unassigned');
                          },
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text(
                'Маркеры операций',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 0,
                children: [
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('Закупка'),
                    selected: purchaseMarked,
                    onSelected: saving
                        ? null
                        : (value) => updateOperationMarkers(purchase: value),
                  ),
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('Заказ'),
                    selected: orderMarked,
                    onSelected: saving
                        ? null
                        : (value) => updateOperationMarkers(order: value),
                  ),
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('Перемещение'),
                    selected: transferMarked,
                    onSelected: saving
                        ? null
                        : (value) => updateOperationMarkers(transfer: value),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    ),
    bottomNavigationBar: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (saving) const LinearProgressIndicator(),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            child: VoiceTarget(
              actions: {
                Command.previous: index > 0 && !saving
                    ? () => moveTo(index - 1)
                    : null,
              },
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: index == 0 || saving
                          ? null
                          : () => moveTo(index - 1),
                      child: const Text('Назад'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: VoiceNextButton(
                      disabled: saving,
                      last: index == widget.items.length - 1,
                      next: () => moveTo(index + 1),
                      child: const Text('Далее'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class SupplierPickerDialog extends StatefulWidget {
  const SupplierPickerDialog({
    super.key,
    required this.repository,
    this.showLocalSuppliers = false,
  });
  final bool showLocalSuppliers;
  final ReferenceDataRepository repository;

  @override
  State<SupplierPickerDialog> createState() => _SupplierPickerDialogState();
}

class _SupplierPickerDialogState extends State<SupplierPickerDialog> {
  final controller = TextEditingController();
  Timer? timer;
  List<Map<String, dynamic>> results = [];
  bool loading = false;
  String? searchError;
  int generation = 0;

  List<Map<String, dynamic>> _localSuppliers = [];

  @override
  void initState() {
    super.initState();
    if (widget.showLocalSuppliers) unawaited(_loadLocalSuppliers());
  }

  Future<void> _loadLocalSuppliers() async {
    final current = await widget.repository.suppliers(status: 'current');
    final other = await widget.repository.suppliers(status: 'other');
    if (!mounted) return;
    setState(() {
      _localSuppliers = [
        for (final supplier in [...current, ...other])
          {
            ...supplier,
            '_local_id': supplier['id'],
            'id': supplier['moysklad_id'],
          },
      ];
    });
  }

  void search(String value) {
    timer?.cancel();
    final request = ++generation;
    if (value.trim().length < 2) {
      setState(() {
        results = [];
        searchError = null;
        loading = false;
      });
      return;
    }
    setState(() {
      results = [];
      searchError = null;
      loading = true;
    });
    timer = Timer(const Duration(milliseconds: 500), () async {
      try {
        final found = await widget.repository.searchSuppliers(value);
        if (mounted && request == generation) {
          setState(() => results = found);
        }
      } catch (error) {
        if (mounted && request == generation) {
          setState(() => searchError = error.toString());
        }
      } finally {
        if (mounted && request == generation) {
          setState(() => loading = false);
        }
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = PrefixSearch(controller.text);
    final matches = {
      for (final supplier in results) supplier['id']: supplier,
      for (final supplier in _localSuppliers)
        if (query.matchesReference(supplier)) supplier['id']: supplier,
    }.values.toList();
    return AlertDialog(
      title: const Text(
        '\u0412\u044b\u0431\u0435\u0440\u0438\u0442\u0435 \u043f\u043e\u0441\u0442\u0430\u0432\u0449\u0438\u043a',
      ),
      content: SizedBox(
        width: 480,
        height: 420,
        child: Column(
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: '\u041f\u043e\u0438\u0441\u043a \u043e\u0442 \u0434\u0432\u0443\u0445 \u0441\u0438\u043c\u0432\u043e\u043b\u043e\u0432',
              ),
              onChanged: search,
            ),
            if (loading) const LinearProgressIndicator(),
            Expanded(
              child: matches.isEmpty && controller.text.trim().length < 2
                  ? const Center(
                      child: Text(
                        '\u0412\u0432\u0435\u0434\u0438\u0442\u0435 \u043d\u0435 \u043c\u0435\u043d\u0435\u0435 \u0434\u0432\u0443\u0445 \u0441\u0438\u043c\u0432\u043e\u043b\u043e\u0432',
                      ),
                    )
                  : matches.isEmpty && searchError != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Не удалось выполнить поиск поставщиков'),
                          Text(searchError!, textAlign: TextAlign.center),
                          TextButton.icon(
                            onPressed: () => search(controller.text),
                            icon: const Icon(Icons.refresh),
                            label: const Text('Повторить'),
                          ),
                        ],
                      ),
                    )
                  : matches.isEmpty && !loading
                  ? const Center(
                      child: Text(
                        '\u041f\u043e\u0441\u0442\u0430\u0432\u0449\u0438\u043a\u0438 \u043d\u0435 \u043d\u0430\u0439\u0434\u0435\u043d\u044b',
                      ),
                    )
                  : ListView.separated(
                      itemCount: matches.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final supplier = matches[index];
                        return ListTile(
                          title: Text(supplier['name']?.toString() ?? ''),
                          subtitle: Text(supplier['phone']?.toString() ?? ''),
                          onTap: () => Navigator.pop(context, supplier),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('\u041e\u0442\u043c\u0435\u043d\u0430'),
        ),
      ],
    );
  }
}
