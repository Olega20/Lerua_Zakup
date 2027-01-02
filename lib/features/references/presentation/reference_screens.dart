import '../../../core/voice.dart';
import '../../../core/search/prefix_search.dart';

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:flutter/services.dart';

import '../../../app/app_theme.dart';
import '../../../core/widgets/info_tag.dart';
import '../../../core/widgets/screen_notice.dart';
import '../../../core/formatting/display_format.dart';
import '../../../core/widgets/app_menu_item.dart';

import '../../connectivity/data/api_task_dispatcher.dart';
import '../../connectivity/data/api_task_repository.dart'
    show isPhysicalInvoiceTask, isInventoryWriteTask;
import '../../connectivity/domain/api_task.dart';
import '../../warehouse_journal/data/warehouse_journal_repository.dart';
import '../../warehouse_journal/presentation/warehouse_journal_screen.dart';
import '../../warehouse_log/data/warehouse_log_repository.dart';
import '../../warehouse_log/presentation/warehouse_log_screen.dart';
import '../../backup/data/backup_service.dart';
import '../../backup/presentation/backup_screen.dart';
import '../data/reference_data_repository.dart';
import '../data/supplier_links_service.dart';
import 'supplier_links_screen.dart';
import 'product_inventory_screens.dart';
import 'reference_card_link.dart';
import 'negative_stock_screen.dart';

class OtherActionsScreen extends StatelessWidget {
  const OtherActionsScreen({
    super.key,
    required this.repository,
    required this.api,
    required this.journal,
    required this.backupService,
    required this.warehouseLogRepository,
    this.onResumeConfirmed,
  });
  final ReferenceDataRepository repository;
  final ApiTaskDispatcher api;
  final WarehouseJournalRepository journal;
  final BackupService backupService;
  final WarehouseLogRepository warehouseLogRepository;
  final Future<void> Function()? onResumeConfirmed;
  @override
  Widget build(BuildContext c) => Scaffold(
    appBar: AppBar(title: const Text('Прочие действия')),
    body: LayoutBuilder(
      builder: (context, constraints) {
        final menuFontSize = AppMenuItem.fitFontSize(
          context,
          availableWidth: constraints.maxWidth - 116,
          titles: const [
            'Актуальные товары МойСклад',
            'Товары в минусе',
            'Склады и места хранения',
            'Организации и способы оплаты',
            'Поставщики',
            'Товары и поставщики (Excel)',
            'Резервные копии и экспорт',
            'Журнал склада',
            'Журнал операций',
            'Менеджер API',
          ],
          baseFontSize: AppTheme.secondaryMenuFontSize,
        );
        return ListView(
          padding: const EdgeInsets.symmetric(
            horizontal: AppTheme.pageHorizontalPadding,
            vertical: AppTheme.itemSpacing,
          ),
          children: [
            _entry(
              c,
              Icons.inventory_2_outlined,
              'Актуальные товары МойСклад',
              InventoryCatalogScreen(repository: repository),
              menuFontSize,
            ),
            _entry(
              c,
              Icons.warning_amber_outlined,
              'Товары в минусе',
              NegativeStockScreen(repository: repository),
              menuFontSize,
            ),
            _entry(
              c,
              Icons.warehouse_outlined,
              'Склады и места хранения',
              WarehousesScreen(repository: repository),
              menuFontSize,
            ),
            _entry(
              c,
              Icons.business_outlined,
              'Организации и способы оплаты',
              OrganizationsScreen(repository: repository),
              menuFontSize,
            ),
            _entry(
              c,
              Icons.local_shipping_outlined,
              'Поставщики',
              SuppliersScreen(repository: repository),
              menuFontSize,
            ),
            _entry(
              c,
              Icons.import_export_outlined,
              'Товары и поставщики (Excel)',
              SupplierLinksScreen(
                service: SupplierLinksService(repository.database),
              ),
              menuFontSize,
            ),
            _ActionListTile(
              icon: Icons.backup_outlined,
              title: 'Резервные копии и экспорт',
              subtitle:
                  'Автоматические и ручные копии, восстановление, CSV/JSON',
              fontSize: menuFontSize,
              onTap: () => Navigator.push(
                c,
                MaterialPageRoute<void>(
                  builder: (_) =>
                      BackupScreen(service: backupService, api: api),
                ),
              ),
            ),
            _ActionListTile(
              icon: Icons.article_outlined,
              title: 'Журнал склада',
              subtitle: 'Диагностика API, синхронизации и ошибок',
              fontSize: menuFontSize,
              onTap: () => Navigator.push(
                c,
                MaterialPageRoute<void>(
                  builder: (_) =>
                      WarehouseLogScreen(repository: warehouseLogRepository),
                ),
              ),
            ),
            _ActionListTile(
              icon: Icons.menu_book_outlined,
              title: 'Журнал операций',
              subtitle: 'История локально сохранённых операций и событий',
              fontSize: menuFontSize,
              onTap: () => Navigator.push(
                c,
                MaterialPageRoute<void>(
                  builder: (_) => WarehouseJournalScreen(
                    repository: journal,
                    referenceRepository: repository,
                  ),
                ),
              ),
            ),
            _ActionListTile(
              icon: Icons.sync_alt,
              title: 'Менеджер API',
              subtitle: 'Очереди и состояние задач',
              fontSize: menuFontSize,
              onTap: () => Navigator.push(
                c,
                MaterialPageRoute<void>(
                  builder: (_) => ApiTasksScreen(
                    api: api,
                    onResumeConfirmed: onResumeConfirmed,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  Widget _entry(
    BuildContext c,
    IconData icon,
    String title,
    Widget page,
    double fontSize,
  ) => _ActionListTile(
    icon: icon,
    title: title,
    fontSize: fontSize,
    onTap: () =>
        Navigator.push(c, MaterialPageRoute<void>(builder: (_) => page)),
  );
}

class _ActionListTile extends StatelessWidget {
  const _ActionListTile({
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    required this.fontSize,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final double fontSize;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final command = switch (title) {
      'Актуальные товары МойСклад' => Command.catalog,
      'Товары в минусе' => Command.negativeStock,
      'Склады и места хранения' => Command.warehouses,
      'Организации и способы оплаты' => Command.organizations,
      'Поставщики' => Command.suppliers,
      'Товары и поставщики (Excel)' => Command.supplierLinks,
      'Резервные копии и экспорт' => Command.backup,
      'Журнал склада' => Command.warehouseLog,
      'Журнал операций' => Command.operationLog,
      'Менеджер API' => Command.apiManager,
      _ => null,
    };
    return VoiceTarget(
      actions: {if (command != null) command: onTap},
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        child: AppMenuItem(
          icon: icon,
          title: title,
          subtitle: subtitle,
          fontSize: fontSize,
          onTap: onTap,
        ),
      ),
    );
  }
}

String _catalogStatusLabel(String status) => switch (status) {
  'relevant' => 'Актуальные',
  'irrelevant' => 'Не актуальные',
  _ => 'Нераспределённые',
};

Widget _catalogStatusChip(String label) => InfoTag(label);

class ProductCatalogScreen extends StatefulWidget {
  const ProductCatalogScreen({
    super.key,
    required this.repository,
    this.archived = false,
  });
  final ReferenceDataRepository repository;
  final bool archived;
  @override
  State<ProductCatalogScreen> createState() => _ProductCatalogScreenState();
}

class _ProductCatalogScreenState extends State<ProductCatalogScreen> {
  List<Map<String, Object?>> rows = [];
  final Map<int, List<Map<String, Object?>>> warehouseOverview = {};
  Map<String, int> counts = {};
  final Set<int> selected = {};
  String search = '';
  String? filter;
  String? operationFilter;
  int _loadGeneration = 0;
  bool loading = true;
  bool loadFailed = false;
  DateTime? last;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final generation = ++_loadGeneration;
    if (mounted) {
      setState(() {
        loading = true;
        loadFailed = false;
      });
    }
    try {
      final r = await widget.repository.products(
        search: search,
        status: filter,
        operationFilter: operationFilter,
        archived: widget.archived,
      );
      final overviewRows = await widget.repository.productWarehouseOverview(
        r.map((row) => row['id'] as int),
      );
      final groupedOverview = <int, List<Map<String, Object?>>>{};
      for (final row in overviewRows) {
        (groupedOverview[row['product_id'] as int] ??= []).add(row);
      }
      final c = await widget.repository.productCounts();
      final l = await widget.repository.lastProductSync();
      if (mounted && generation == _loadGeneration) {
        setState(() {
          rows = r;
          selected.retainAll(r.map((row) => row['id'] as int));
          warehouseOverview
            ..clear()
            ..addAll(groupedOverview);
          counts = c;
          last = l;
          loading = false;
        });
        final restored = await widget.repository
            .consumeUnarchivedProductCount();
        if (restored > 0 && mounted && generation == _loadGeneration) {
          await showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Товары разархивированы'),
              content: Text(
                '$restored товар(ов) вернулись из архива. Их статус сброшен в «Нераспределённые» — проверьте актуальность.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Понятно'),
                ),
              ],
            ),
          );
        }
      }
    } catch (_) {
      if (mounted && generation == _loadGeneration) {
        setState(() {
          loading = false;
          loadFailed = true;
        });
      }
    }
  }

  Future<void> sync() async {
    setState(() => loading = true);
    try {
      await widget.repository.syncProducts();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Полное обновление не удалось. Локальные данные сохранены.',
            ),
          ),
        );
      }
    }
    await load();
  }

  String label(String s) => _catalogStatusLabel(s);
  Future<void> change(List<int> ids, String status) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Изменить статус?'),
        content: Text(
          'Будет изменено товаров: ${ids.length}. Новый статус: ${label(status)}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Подтвердить'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await widget.repository.setProductStatus(ids, status);
    selected.clear();
    await load();
  }

  Widget section(String status) {
    final items = rows.where((r) => r['relevance_status'] == status).toList();
    return ExpansionTile(
      title: Text(
        label(status),
        softWrap: true,
        style: Theme.of(context).textTheme.titleSmall,
      ),
      trailing: Text('${counts[status] ?? 0}'),
      initiallyExpanded: status == 'unassigned',
      children: items.map((r) {
        final id = r['id'] as int;
        return Card(
          child: ListTile(
            leading: selected.isEmpty
                ? null
                : Checkbox(
                    value: selected.contains(id),
                    onChanged: (v) => setState(
                      () => v == true ? selected.add(id) : selected.remove(id),
                    ),
                  ),
            title: ReferenceCardLink(
              r['name'] as String,
              onTap: selected.isNotEmpty
                  ? null
                  : () async {
                      await openProductDetails(context, widget.repository, id);
                      await load();
                    },
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (r['is_purchase'] == 1) _catalogStatusChip('Закупка'),
                    if (r['is_order'] == 1) _catalogStatusChip('Заказ'),
                    if (r['is_transfer'] == 1)
                      _catalogStatusChip('Перемещение'),
                  ],
                ),
                const SizedBox(height: 6),
                ReferenceCardLink(
                  'Поставщик: ${r['supplier_name'] ?? 'Не назначен'}',
                  onTap: selected.isNotEmpty || r['supplier_id'] == null
                      ? null
                      : () async {
                          await openSupplierDetails(
                            context,
                            widget.repository,
                            r['supplier_id'],
                          );
                          await load();
                        },
                ),
                const SizedBox(height: 4),
                ProductWarehouseOverview(
                  rows: warehouseOverview[id] ?? const [],
                  unit: r['uom_name']?.toString() ?? '',
                ),
              ],
            ),
            onLongPress: () => setState(() => selected.add(id)),
            onTap: () {
              if (selected.isNotEmpty) {
                setState(
                  () => selected.contains(id)
                      ? selected.remove(id)
                      : selected.add(id),
                );
              } else {
                Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => ProductReviewScreen(
                      repository: widget.repository,
                      items: rows,
                      warehouseOverview: warehouseOverview,
                      index: rows.indexOf(r),
                    ),
                  ),
                );
              }
            },
          ),
        );
      }).toList(),
    );
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    appBar: AppBar(
      title: Text(widget.archived ? 'Архив' : 'Товары'),
      actions: [
        if (!widget.archived)
          IconButton(
            tooltip: 'Архив',
            icon: const Icon(Icons.archive_outlined),
            onPressed: () => Navigator.push(
              c,
              MaterialPageRoute<void>(
                builder: (_) => ProductCatalogScreen(
                  repository: widget.repository,
                  archived: true,
                ),
              ),
            ),
          ),
        IconButton(
          tooltip: 'Обновить',
          onPressed: loading ? null : sync,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: Column(
      children: [
        if (last != null && !widget.archived)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              'Обновлено: ${compactDateTime(last!)}',
              style: Theme.of(c).textTheme.bodySmall,
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: Column(
            children: [
              TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Название товара',
                ),
                onChanged: (v) {
                  search = v;
                  load();
                },
              ),
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, constraints) {
                  final vertical =
                      constraints.maxWidth < 380 &&
                      MediaQuery.textScalerOf(context).scale(14) > 17;
                  return Flex(
                    direction: vertical ? Axis.vertical : Axis.horizontal,
                    crossAxisAlignment: vertical
                        ? CrossAxisAlignment.stretch
                        : CrossAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        flex: vertical ? 0 : 1,
                        fit: FlexFit.tight,
                        child: DropdownButtonFormField<String?>(
                          itemHeight: null,
                          initialValue: filter,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Статус',
                          ),
                          items: const [
                            DropdownMenuItem(value: null, child: Text('Все')),
                            DropdownMenuItem(
                              value: 'unassigned',
                              child: Text('Не распределено'),
                            ),
                            DropdownMenuItem(
                              value: 'relevant',
                              child: Text('Актуальные'),
                            ),
                            DropdownMenuItem(
                              value: 'irrelevant',
                              child: Text('Не актуальные'),
                            ),
                          ],
                          onChanged: (v) {
                            setState(() => filter = v);
                            load();
                          },
                        ),
                      ),
                      const SizedBox(width: 8, height: 6),
                      Flexible(
                        flex: vertical ? 0 : 1,
                        fit: FlexFit.tight,
                        child: DropdownButtonFormField<String?>(
                          itemHeight: null,
                          initialValue: operationFilter,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Операция',
                          ),
                          items: const [
                            DropdownMenuItem(value: null, child: Text('Все')),
                            DropdownMenuItem(
                              value: 'purchase',
                              child: Text('Закупка'),
                            ),
                            DropdownMenuItem(
                              value: 'order',
                              child: Text('Заказ'),
                            ),
                            DropdownMenuItem(
                              value: 'transfer',
                              child: Text('Перемещение'),
                            ),
                          ],
                          onChanged: (v) {
                            setState(() => operationFilter = v);
                            load();
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
        if (loading) const LinearProgressIndicator(),
        if (loadFailed && rows.isNotEmpty)
          ListTile(
            title: const Text('Не удалось обновить товары'),
            subtitle: const Text(
              'Показаны данные последней успешной загрузки.',
            ),
            trailing: TextButton(
              onPressed: load,
              child: const Text('Повторить'),
            ),
          ),
        Expanded(
          child: loadFailed && rows.isEmpty
              ? ScreenNotice(
                  title: 'Не удалось загрузить товары',
                  icon: Icons.error_outline,
                  onRetry: load,
                )
              : rows.isEmpty && !loading
              ? const Center(child: Text('Товаров нет'))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(
                    AppTheme.pageHorizontalPadding,
                    8,
                    AppTheme.pageHorizontalPadding,
                    12,
                  ),
                  children: widget.archived
                      ? rows
                            .map(
                              (r) => Card(
                                child: ListTile(
                                  title: Text(r['name'] as String),
                                  subtitle: Text('Архив • ${r['uom_name']}'),
                                ),
                              ),
                            )
                            .toList()
                      : [
                          section('unassigned'),
                          section('relevant'),
                          section('irrelevant'),
                        ],
                ),
        ),
      ],
    ),
    bottomNavigationBar: selected.isEmpty
        ? null
        : SafeArea(
            child: Wrap(
              alignment: WrapAlignment.spaceEvenly,
              children: [
                Text('Выбрано: ${selected.length}'),
                TextButton(
                  onPressed: () => change(selected.toList(), 'relevant'),
                  child: const Text('Актуальные'),
                ),
                TextButton(
                  onPressed: () => change(selected.toList(), 'irrelevant'),
                  child: const Text('Не актуальные'),
                ),
                TextButton(
                  onPressed: () => change(selected.toList(), 'unassigned'),
                  child: const Text('Сбросить'),
                ),
              ],
            ),
          ),
  );
}

class ProductReviewScreen extends StatefulWidget {
  const ProductReviewScreen({
    super.key,
    required this.repository,
    required this.items,
    required this.warehouseOverview,
    required this.index,
  });
  final ReferenceDataRepository repository;
  final List<Map<String, Object?>> items;
  final Map<int, List<Map<String, Object?>>> warehouseOverview;
  final int index;
  @override
  State<ProductReviewScreen> createState() => _ProductReviewScreenState();
}

class _ProductReviewScreenState extends State<ProductReviewScreen> {
  late int i = widget.index;
  bool saving = false;
  final _refreshed = <int, Map<String, Object?>>{};
  Map<String, Object?> get r => _refreshed[i] ?? widget.items[i];

  Future<void> _openCard() async {
    final index = i;
    final id = r['id'] as int;
    await openProductDetails(context, widget.repository, id);
    final product = await widget.repository.productById(id);
    final supplier = await widget.repository.productSupplier(id);
    if (!mounted || product == null) return;
    setState(() {
      _refreshed[index] = {
        ...product,
        'supplier_id': supplier?['id'],
        'supplier_name': supplier?['name'],
      };
    });
  }

  Future<void> assign(String status) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await widget.repository.setProductStatus([r['id'] as int], status);
      if (!mounted) return;
      if (i < widget.items.length - 1) {
        setState(() => i++);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              '\u0421\u043f\u0438\u0441\u043e\u043a \u043e\u0431\u0440\u0430\u0431\u043e\u0442\u0430\u043d',
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              '\u041d\u0435 \u0443\u0434\u0430\u043b\u043e\u0441\u044c \u0441\u043e\u0445\u0440\u0430\u043d\u0438\u0442\u044c \u0430\u043a\u0442\u0443\u0430\u043b\u044c\u043d\u043e\u0441\u0442\u044c \u0442\u043e\u0432\u0430\u0440\u0430',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    appBar: AppBar(
      title: Text(
        '\u0422\u043e\u0432\u0430\u0440 ${i + 1} \u0438\u0437 ${widget.items.length}',
      ),
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          ReferenceCardLink(
            r['name']?.toString() ?? '\u0422\u043e\u0432\u0430\u0440 \u0431\u0435\u0437 \u043d\u0430\u0437\u0432\u0430\u043d\u0438\u044f',
            style: Theme.of(c).textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.w600),
            onTap: saving ? null : _openCard,
          ),
          const SizedBox(height: 8),
          Text('Поставщик: ${r['supplier_name'] ?? 'Не назначен'}'),
          ProductWarehouseOverview(
            rows: widget.warehouseOverview[r['id'] as int] ?? const [],
            unit: r['uom_name']?.toString() ?? '',
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _catalogStatusChip(
                _catalogStatusLabel(
                  r['relevance_status']?.toString() ?? 'unassigned',
                ),
              ),
              if (r['is_purchase'] == 1) _catalogStatusChip('Закупка'),
              if (r['is_order'] == 1) _catalogStatusChip('Заказ'),
              if (r['is_transfer'] == 1) _catalogStatusChip('Перемещение'),
            ],
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: saving ? null : () => assign('relevant'),
            child: const Text(
              '\u0410\u043a\u0442\u0443\u0430\u043b\u044c\u043d\u044b\u0439',
            ),
          ),
          OutlinedButton(
            onPressed: saving ? null : () => assign('irrelevant'),
            child: const Text(
              '\u041d\u0435 \u0430\u043a\u0442\u0443\u0430\u043b\u044c\u043d\u044b\u0439',
            ),
          ),
          TextButton(
            onPressed: saving ? null : () => assign('unassigned'),
            child: const Text(
              '\u041d\u0435\u0440\u0430\u0441\u043f\u0440\u0435\u0434\u0435\u043b\u0451\u043d\u043d\u044b\u0439',
            ),
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: i == 0 || saving
                      ? null
                      : () => setState(() => i--),
                  child: const Text('\u041d\u0430\u0437\u0430\u0434'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: saving
                      ? null
                      : () {
                          if (i == widget.items.length - 1) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  '\u041e\u0431\u0440\u0430\u0431\u043e\u0442\u043a\u0430 \u0441\u043f\u0438\u0441\u043a\u0430 \u0437\u0430\u0432\u0435\u0440\u0448\u0435\u043d\u0430',
                                ),
                              ),
                            );
                          } else {
                            setState(() => i++);
                          }
                        },
                  child: const Text('\u0412\u043f\u0435\u0440\u0451\u0434'),
                ),
              ),
            ],
          ),
          if (saving)
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: LinearProgressIndicator(),
            ),
        ],
      ),
    ),
  );
}

class WarehousesScreen extends StatefulWidget {
  const WarehousesScreen({super.key, required this.repository});
  final ReferenceDataRepository repository;
  @override
  State<WarehousesScreen> createState() => _WarehousesScreenState();
}

class _WarehousesScreenState extends State<WarehousesScreen> {
  List<Map<String, Object?>> rows = [];
  bool loading = true;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final r = await widget.repository.warehouses();
    if (mounted) {
      setState(() {
        rows = r;
        loading = false;
      });
    }
  }

  Future<void> sync() async {
    setState(() => loading = true);
    try {
      await widget.repository.syncWarehouses();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось обновить склады')),
        );
      }
    }
    await load();
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    appBar: AppBar(
      title: const Text('Склады и места хранения'),
      actions: [
        IconButton(
          onPressed: loading ? null : sync,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: loading
        ? const Center(child: CircularProgressIndicator())
        : ListView(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            children: rows
                .map(
                  (r) => Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    child: Card(
                      child: ListTile(
                        title: Text(r['name'] as String),
                        subtitle: const Text('Локальные места хранения'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.push(
                          c,
                          MaterialPageRoute<void>(
                            builder: (_) => StorageLocationsScreen(
                              repository: widget.repository,
                              warehouse: r,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
  );
}

class StorageLocationsScreen extends StatefulWidget {
  const StorageLocationsScreen({
    super.key,
    required this.repository,
    required this.warehouse,
  });
  final ReferenceDataRepository repository;
  final Map<String, Object?> warehouse;
  @override
  State<StorageLocationsScreen> createState() => _StorageLocationsScreenState();
}

class _StorageLocationsScreenState extends State<StorageLocationsScreen> {
  List<Map<String, Object?>> rows = [];
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final r = await widget.repository.storageLocations(
      widget.warehouse['id'] as int,
    );
    if (mounted) setState(() => rows = r);
  }

  Future<void> edit([Map<String, Object?>? row]) async {
    final ctl = TextEditingController(text: row?['name'] as String? ?? '');
    final value = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(row == null ? 'Новое место' : 'Переименовать'),
        content: TextField(controller: ctl, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, ctl.text),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    if (value == null) return;
    try {
      await widget.repository.saveStorageLocation(
        widget.warehouse['id'] as int,
        value,
        id: row?['id'] as int?,
      );
      await load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Не удалось сохранить: проверьте уникальность названия',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    appBar: AppBar(
      title: Text(widget.warehouse['name'] as String),
      actions: [
        IconButton(onPressed: () => edit(), icon: const Icon(Icons.add)),
      ],
    ),
    body: ReorderableListView.builder(
      itemCount: rows.length,
      onReorderItem: (oldIndex, newIndex) async {
        setState(() {
          final item = rows.removeAt(oldIndex);
          rows.insert(newIndex, item);
        });
        try {
          await widget.repository.reorderStorageLocations(
            widget.warehouse['id'] as int,
            rows.map((r) => r['id'] as int).toList(),
          );
        } catch (_) {
          await load();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Не удалось сохранить порядок мест'),
              ),
            );
          }
        }
      },
      itemBuilder: (context, index) {
        final r = rows[index];
        return Card(
          key: ValueKey(r['id']),
          margin: const EdgeInsets.symmetric(
            horizontal: AppTheme.itemSpacing,
            vertical: AppTheme.compactSpacing,
          ),
          child: ListTile(
            leading: const Icon(Icons.drag_handle),
            title: Text(r['name'] as String),
            onTap: () => edit(r),
            trailing: IconButton(
              icon: const Icon(Icons.archive_outlined),
              onPressed: () async {
                await widget.repository.archiveStorageLocation(r['id'] as int);
                await load();
              },
            ),
          ),
        );
      },
    ),
  );
}

class OrganizationsScreen extends StatefulWidget {
  const OrganizationsScreen({super.key, required this.repository});
  final ReferenceDataRepository repository;
  @override
  State<OrganizationsScreen> createState() => _OrganizationsScreenState();
}

class _OrganizationsScreenState extends State<OrganizationsScreen> {
  List<Map<String, Object?>> orgs = [], methods = [];
  bool loading = true;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final o = await widget.repository.organizations(),
        m = await widget.repository.paymentMethods();
    if (mounted) {
      setState(() {
        orgs = o;
        methods = m;
        loading = false;
      });
    }
  }

  Future<void> sync() async {
    setState(() => loading = true);
    try {
      await widget.repository.syncOrganizations();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось обновить организации')),
        );
      }
    }
    await load();
  }

  Future<void> addMethod() async {
    final ctl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Способ оплаты'),
        content: TextField(controller: ctl),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, ctl.text),
            child: const Text('Создать'),
          ),
        ],
      ),
    );
    if (name == null) return;
    try {
      await widget.repository.savePaymentMethod(name);
      await load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось создать способ оплаты')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    appBar: AppBar(
      title: const Text('Организации и оплата'),
      actions: [
        IconButton(onPressed: addMethod, icon: const Icon(Icons.add_card)),
        IconButton(
          onPressed: loading ? null : sync,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: loading
        ? const Center(child: CircularProgressIndicator())
        : ListView(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 8, 8, 4),
                child: Text(
                  'Способы оплаты',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              ...methods.map(
                (m) => Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  child: Card(
                    child: ListTile(
                      title: Text(m['name'] as String),
                      subtitle: Text(
                        m['organization_id'] == null
                            ? 'Не назначен организации'
                            : 'Назначен организации',
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          try {
                            await widget.repository.deletePaymentMethod(
                              m['id'] as int,
                            );
                            await load();
                          } catch (_) {
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Способ оплаты используется'),
                                ),
                              );
                            }
                          }
                        },
                      ),
                    ),
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 18, 8, 4),
                child: Text(
                  'Организации МойСклад',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              ...orgs.map((o) {
                final matches = methods.where(
                  (m) => m['organization_id'] == o['id'],
                );
                final assigned = matches.isEmpty ? null : matches.first;
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  child: Card(
                    child: ListTile(
                      title: Text(o['name'] as String),
                      subtitle: Text(
                        assigned == null
                            ? 'Способ оплаты не назначен'
                            : assigned['name'] as String,
                      ),
                      trailing: DropdownButton<int?>(
                        value: assigned?['id'] as int?,
                        hint: const Text('Оплата'),
                        items: [
                          const DropdownMenuItem<int?>(
                            value: null,
                            child: Text('Не назначено'),
                          ),
                          ...methods.map(
                            (m) => DropdownMenuItem<int?>(
                              value: m['id'] as int,
                              child: Text(m['name'] as String),
                            ),
                          ),
                        ],
                        onChanged: (v) async {
                          await widget.repository.assignPaymentMethod(
                            o['id'] as int,
                            v,
                          );
                          await load();
                        },
                      ),
                    ),
                  ),
                );
              }),
            ],
          ),
  );
}

class SuppliersScreen extends StatefulWidget {
  const SuppliersScreen({super.key, required this.repository});
  final ReferenceDataRepository repository;
  @override
  State<SuppliersScreen> createState() => _SuppliersScreenState();
}

class _SuppliersScreenState extends State<SuppliersScreen> {
  final ctl = TextEditingController();
  List<Map<String, dynamic>> remote = [];
  List<Map<String, Object?>> local = [];
  Map<String, Map<String, Object?>> _localByMoyskladId = {};
  bool current = true, busy = false;
  bool localLoading = true, localFailed = false, searchFailed = false;
  Timer? _searchTimer;
  int _searchGeneration = 0;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final selectedStatus = current;
    if (mounted) {
      setState(() {
        localLoading = true;
        localFailed = false;
      });
    }
    try {
      final currentRows = await widget.repository.suppliers(status: 'current');
      final otherRows = await widget.repository.suppliers(status: 'other');
      if (!mounted || selectedStatus != current) return;
      setState(() {
        local = current ? currentRows : otherRows;
        _localByMoyskladId = {
          for (final supplier in [...currentRows, ...otherRows])
            supplier['moysklad_id'].toString(): supplier,
        };
        localLoading = false;
      });
    } catch (_) {
      if (mounted && selectedStatus == current) {
        setState(() {
          localFailed = true;
          localLoading = false;
        });
      }
    }
  }

  void search(String q) {
    _searchTimer?.cancel();
    final generation = ++_searchGeneration;
    if (q.trim().length < 2) {
      setState(() {
        remote = [];
        busy = false;
        searchFailed = false;
      });
      return;
    }
    setState(() {
      remote = [];
      busy = true;
      searchFailed = false;
    });
    _searchTimer = Timer(const Duration(milliseconds: 500), () async {
      try {
        final r = await widget.repository.searchSuppliers(q);
        if (mounted && generation == _searchGeneration) {
          setState(() => remote = r);
        }
      } catch (_) {
        if (mounted && generation == _searchGeneration) {
          setState(() => searchFailed = true);
        }
      } finally {
        if (mounted && generation == _searchGeneration) {
          setState(() => busy = false);
        }
      }
    });
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    ctl.dispose();
    super.dispose();
  }

  Future<void> openLocal(Map<String, Object?> supplier) async {
    await openSupplierDetails(context, widget.repository, supplier['id']);
    await load();
  }

  Future<void> open(Map<String, dynamic> r) async {
    try {
      await widget.repository.openSupplierCard(r);
      final supplier = await widget.repository.supplierByMoyskladId(
        r['id'].toString(),
      );
      if (mounted && supplier != null) {
        await openSupplierDetails(context, widget.repository, supplier['id']);
      }
      await load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось открыть поставщика')),
        );
      }
    }
  }

  Future<void> _callSupplier(String? rawPhone) async {
    final phone = rawPhone?.trim() ?? '';
    if (phone.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('У поставщика не указан номер телефона')),
      );
      return;
    }
    try {
      await const MethodChannel('lerua_zakup/platform')
          .invokeMethod<bool>('openSupplierDialer', {'phone': phone});
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось открыть звонилку')),
        );
      }
    }
  }

  Widget _supplierInfo(Map r) {
    final phone = r['phone']?.toString().trim() ?? '';
    final organization = r['organization_name']?.toString().trim() ?? '';
    final method = switch (r['preferred_contact_method']?.toString()) {
      'telegram' => 'Telegram',
      'sms' => 'SMS',
      'share' => 'Поделиться',
      _ => '',
    };
    final phoneSummary = phone.isEmpty
        ? 'Номер не указан'
        : method.isEmpty
        ? phone
        : '$phone • $method';
    final missingColor = Theme.of(context).colorScheme.error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          phoneSummary,
          style: phone.isEmpty ? TextStyle(color: missingColor) : null,
        ),
        Text(
          organization.isEmpty ? 'Организация не указана' : organization,
          style: organization.isEmpty ? TextStyle(color: missingColor) : null,
        ),
      ],
    );
  }

  Widget _supplierTile(Map<String, Object?> supplier, VoidCallback onTap) {
    final phone = supplier['phone']?.toString();
    return Card(
      margin: const EdgeInsets.symmetric(
        horizontal: 0,
        vertical: AppTheme.compactSpacing,
      ),
      child: ListTile(
        title: Text(supplier['name']?.toString() ?? ''),
        subtitle: _supplierInfo(supplier),
        trailing: IconButton(
          tooltip: 'Позвонить поставщику',
          onPressed: phone == null || phone.trim().isEmpty
              ? null
              : () => _callSupplier(phone),
          icon: const Icon(Icons.call_outlined),
        ),
        onTap: onTap,
      ),
    );
  }

  Widget _searchResults() {
    final matcher = PrefixSearch(ctl.text);
    final cached = {
      for (final supplier in _localByMoyskladId.values)
        if (matcher.matchesReference(supplier))
          supplier['moysklad_id'].toString(): supplier,
    };
    final discovered = {
      for (final supplier in remote) supplier['id'].toString(): supplier,
    };
    if (cached.isEmpty && discovered.isEmpty) {
      if (busy) return const Center(child: CircularProgressIndicator());
      if (searchFailed) {
        return ScreenNotice(
          title: 'Не удалось выполнить поиск',
          icon: Icons.error_outline,
          onRetry: () => search(ctl.text),
        );
      }
      return const Center(child: Text('Поставщики не найдены'));
    }
    return Column(
      children: [
        if (busy) const LinearProgressIndicator(),
        if (searchFailed)
          ListTile(
            title: const Text('Не удалось выполнить поиск'),
            subtitle: const Text('Показаны сохранённые поставщики'),
            trailing: TextButton(
              onPressed: () => search(ctl.text),
              child: const Text('Повторить'),
            ),
          ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            children: [
              for (final supplier in cached.values)
                _supplierTile(supplier, () => openLocal(supplier)),
              for (final entry in discovered.entries)
                if (!cached.containsKey(entry.key))
                  _supplierTile(
                    _localByMoyskladId[entry.key] ?? entry.value,
                    () => open(entry.value),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    appBar: AppBar(title: const Text('Поставщики')),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            controller: ctl,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: MediaQuery.textScalerOf(c).scale(14) > 17
                  ? 'Поиск'
                  : 'Поиск: 2+ символа',
              helperText:
                  MediaQuery.textScalerOf(c).scale(14) > 17 &&
                      ctl.text.trim().length < 2
                  ? 'От 2 символов'
                  : null,
            ),
            onChanged: search,
          ),
        ),
        if (ctl.text.trim().length >= 2)
          Expanded(child: _searchResults())
        else ...[
          Padding(
            padding: const EdgeInsets.all(8),
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: true, label: Text('Актуальные')),
                ButtonSegment(value: false, label: Text('Прочие')),
              ],
              selected: {current},
              onSelectionChanged: (v) {
                setState(() {
                  current = v.first;
                  local = [];
                });
                load();
              },
            ),
          ),
          if (localLoading && local.isNotEmpty) const LinearProgressIndicator(),
          if (localFailed && local.isNotEmpty)
            ListTile(
              title: const Text('Не удалось обновить поставщиков'),
              trailing: TextButton(
                onPressed: load,
                child: const Text('Повторить'),
              ),
            ),
          Expanded(
            child: localLoading && local.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : localFailed && local.isEmpty
                ? ScreenNotice(
                    title: 'Не удалось загрузить поставщиков',
                    icon: Icons.error_outline,
                    onRetry: load,
                  )
                : local.isEmpty
                ? Center(
                    child: Text(
                      current
                          ? 'Нет актуальных поставщиков'
                          : 'Нет прочих поставщиков',
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                    children: [
                      for (final supplier in local)
                        _supplierTile(supplier, () => openLocal(supplier)),
                    ],
                  ),
          ),
        ],
      ],
    ),
  );
}

Future<void> openSupplierDetails(
  BuildContext context,
  ReferenceDataRepository repository,
  Object? supplierId,
) async {
  if (supplierId is! int) return;
  final rows = await repository.supplierPaymentDetails(supplierId);
  if (!context.mounted || rows.isEmpty) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          SupplierCardScreen(repository: repository, supplier: rows.first),
    ),
  );
}

class SupplierCardScreen extends StatefulWidget {
  const SupplierCardScreen({
    super.key,
    required this.repository,
    required this.supplier,
  });
  final ReferenceDataRepository repository;
  final Map<String, Object?> supplier;
  @override
  State<SupplierCardScreen> createState() => _SupplierCardScreenState();
}

class _SupplierCardScreenState extends State<SupplierCardScreen> {
  List<Map<String, Object?>> methods = [], details = [];
  late String relevanceStatus;
  late final TextEditingController phoneController;
  String preferredContactMethod = 'share';
  bool includeRequestOrganization = true;
  bool includeRequestWarehouse = true;
  Future<void> _pendingSave = Future<void>.value();
  int _pendingWrites = 0;
  bool _returning = false;
  bool _allowPop = false;
  bool loadFailed = false;

  Future<void> _save(Future<void> Function() write) {
    if (_pendingWrites++ == 0) setState(() {});
    final save = _pendingSave.then((_) async {
      try {
        await write();
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Не удалось сохранить поставщика: $error')),
          );
        }
      } finally {
        if (--_pendingWrites == 0 && mounted) setState(() {});
      }
    });
    _pendingSave = save;
    return save;
  }

  Future<void> _finish() async {
    if (_returning) return;
    setState(() => _returning = true);
    await _pendingSave;
    if (!mounted) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  @override
  void initState() {
    super.initState();
    relevanceStatus = widget.supplier['relevance_status'] as String;
    phoneController = TextEditingController(
      text: widget.supplier['phone'] as String? ?? '',
    );
    preferredContactMethod =
        widget.supplier['preferred_contact_method'] as String? ?? 'share';
    includeRequestOrganization =
        (widget.supplier['include_request_organization'] as int? ?? 1) == 1;
    includeRequestWarehouse =
        (widget.supplier['include_request_warehouse'] as int? ?? 1) == 1;
    load();
  }

  Future<void> load() async {
    try {
      final m = await widget.repository.paymentMethods(),
          d = await widget.repository.supplierPaymentDetails(
            widget.supplier['id'] as int,
          );
      if (mounted) {
        setState(() {
          methods = m;
          details = d;
          loadFailed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => loadFailed = true);
    }
  }

  Future<void> _saveContact({String? phone, String? method}) {
    final savedPhone = phone ?? phoneController.text;
    final savedMethod = method ?? preferredContactMethod;
    return _save(
      () => widget.repository.updateSupplierContact(
        supplierId: widget.supplier['id'] as int,
        phone: savedPhone,
        method: savedMethod,
      ),
    );
  }

  Future<void> _saveRequestOptions({
    bool? includeOrganization,
    bool? includeWarehouse,
  }) {
    final organization = includeOrganization ?? includeRequestOrganization;
    final warehouse = includeWarehouse ?? includeRequestWarehouse;
    return _save(
      () => widget.repository.updateSupplierRequestOptions(
        supplierId: widget.supplier['id'] as int,
        includeOrganization: organization,
        includeWarehouse: warehouse,
      ),
    );
  }

  Future<void> pickPhoneFromContacts() async {
    try {
      final permission = await FlutterContacts.permissions.request(
        PermissionType.read,
      );
      if (permission != PermissionStatus.granted &&
          permission != PermissionStatus.limited) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Разрешите доступ к контактам, чтобы выбрать номер телефона.',
              ),
            ),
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
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('В выбранном контакте нет номера телефона.'),
          ),
        );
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
                    (number) => ListTile(
                      leading: const Icon(Icons.phone_outlined),
                      title: Text(number),
                      onTap: () => Navigator.pop(dialogContext, number),
                    ),
                  )
                  .toList(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Отмена'),
              ),
            ],
          ),
        );
      }

      if (mounted && selectedNumber != null) {
        phoneController.text = selectedNumber;
        await _saveContact(phone: selectedNumber);
      }
    } catch (error, stackTrace) {
      debugPrint('Supplier contact picker failed: $error\\n$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Не удалось открыть контакты телефона.'),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    phoneController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final d = details.isEmpty ? <String, Object?>{} : details.first;
    return PopScope<void>(
      canPop: _allowPop || _pendingWrites == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_finish());
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(c).scale(16) > 20 ? 80 : 56,
          title: Text(
            'Карточка поставщика',
            softWrap: true,
            maxLines: 2,
            style: Theme.of(c).textTheme.titleMedium,
          ),
        ),
        body: IgnorePointer(
          ignoring: _returning,
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              primary: true,
              physics: const ClampingScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Padding(
                  padding: const EdgeInsets.all(AppTheme.pageHorizontalPadding),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (loadFailed)
                        ListTile(
                          title: const Text(
                            'Не удалось загрузить данные поставщика',
                          ),
                          trailing: TextButton(
                            onPressed: load,
                            child: const Text('Повторить'),
                          ),
                        ),
                      Text(
                        widget.supplier['name'] as String,
                        style: Theme.of(c).textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: phoneController,
                        keyboardType: TextInputType.phone,
                        onChanged: (value) => _saveContact(phone: value),
                        decoration: InputDecoration(
                          labelText: 'Номер телефона',
                          suffixIcon: IconButton(
                            tooltip: 'Выбрать из контактов',
                            onPressed: pickPhoneFromContacts,
                            icon: const Icon(Icons.contacts_outlined),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        itemHeight: null,
                        isExpanded: true,
                        initialValue: preferredContactMethod,
                        decoration: const InputDecoration(
                          labelText: 'Способ связи',
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 'telegram',
                            child: Text('Telegram'),
                          ),
                          DropdownMenuItem(value: 'sms', child: Text('SMS')),
                          DropdownMenuItem(
                            value: 'share',
                            child: Text('Системное меню «Поделиться»'),
                          ),
                        ],
                        onChanged: (value) async {
                          if (value == null) return;
                          setState(() => preferredContactMethod = value);
                          await _saveContact(method: value);
                        },
                      ),
                      const SizedBox(height: AppTheme.sectionSpacing),
                      Text(
                        'Указывать в заявке',
                        style: Theme.of(c).textTheme.titleMedium,
                      ),
                      Card(
                        margin: EdgeInsets.zero,
                        clipBehavior: Clip.antiAlias,
                        child: CheckboxListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                          ),
                          title: const Text('Организация'),
                          value: includeRequestOrganization,
                          onChanged: (value) async {
                            final enabled = value ?? false;
                            setState(
                              () => includeRequestOrganization = enabled,
                            );
                            await _saveRequestOptions(
                              includeOrganization: enabled,
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                      Card(
                        margin: EdgeInsets.zero,
                        clipBehavior: Clip.antiAlias,
                        child: CheckboxListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                          ),
                          title: const Text('Склад'),
                          value: includeRequestWarehouse,
                          onChanged: (value) async {
                            final enabled = value ?? false;
                            setState(() => includeRequestWarehouse = enabled);
                            await _saveRequestOptions(
                              includeWarehouse: enabled,
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: AppTheme.sectionSpacing),
                      DropdownButtonFormField<String>(
                        itemHeight: null,
                        isExpanded: true,
                        initialValue: relevanceStatus,
                        decoration: const InputDecoration(labelText: 'Статус'),
                        items: const [
                          DropdownMenuItem(
                            value: 'current',
                            child: Text('Актуальный'),
                          ),
                          DropdownMenuItem(
                            value: 'other',
                            child: Text('Прочие'),
                          ),
                        ],
                        onChanged: (v) async {
                          if (v != null) {
                            await _save(() async {
                              await widget.repository.setSupplierStatus(
                                widget.supplier['id'] as int,
                                v,
                              );
                              if (mounted) setState(() => relevanceStatus = v);
                            });
                          }
                        },
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int?>(
                        itemHeight: null,
                        isExpanded: true,
                        initialValue: d['payment_method_id'] as int?,
                        decoration: const InputDecoration(
                          labelText: 'Способ оплаты',
                        ),
                        items: [
                          const DropdownMenuItem<int?>(
                            value: null,
                            child: Text('Не назначен'),
                          ),
                          ...methods.map(
                            (m) => DropdownMenuItem<int?>(
                              value: m['id'] as int,
                              child: Text(m['name'] as String),
                            ),
                          ),
                        ],
                        onChanged: (v) async {
                          await _save(() async {
                            await widget.repository.setSupplierPaymentMethod(
                              widget.supplier['id'] as int,
                              v,
                            );
                            await load();
                          });
                        },
                      ),
                      const SizedBox(height: 12),
                      Card(
                        margin: EdgeInsets.zero,
                        clipBehavior: Clip.antiAlias,
                        child: d['organization_name'] == null
                            ? const ListTile(
                                leading: Icon(Icons.warning_amber),
                                title: Text('Организация не определена'),
                                subtitle: Text(
                                  'Назначьте способ оплаты организации.',
                                ),
                              )
                            : ListTile(
                                title: const Text('Организация'),
                                subtitle: Text(
                                  d['organization_name'] as String,
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ApiTasksScreen extends StatefulWidget {
  const ApiTasksScreen({super.key, required this.api, this.onResumeConfirmed});
  final ApiTaskDispatcher api;
  final Future<void> Function()? onResumeConfirmed;
  @override
  State<ApiTasksScreen> createState() => _ApiTasksScreenState();
}

class _ApiTasksScreenState extends State<ApiTasksScreen> {
  List<ApiTask> tasks = [];
  int _limit = 200;
  bool loading = true, paused = false, confirmation = false;
  String? loadError;
  Map<String, bool> queuePauses = {};
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (mounted) {
      setState(() {
        loading = true;
        loadError = null;
      });
    }
    try {
      final t = await widget.api.repository.listTaskSummaries(limit: _limit);
      final c = await widget.api.repository.requiresResumeConfirmation();
      final isPaused = await widget.api.isGloballyPaused();
      final queues = t.map((task) => task.logicalQueue).toSet();
      final queueState = <String, bool>{};
      for (final queue in queues) {
        queueState[queue] = await widget.api.isQueuePaused(queue);
      }
      if (mounted) {
        setState(() {
          tasks = t;
          queuePauses = queueState;
          paused = isPaused;
          confirmation = c;
          loading = false;
          loadError = null;
        });
      }
    } catch (error, stackTrace) {
      debugPrint('ApiTasksScreen.load failed: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          loading = false;
          loadError = error.toString();
        });
      }
    }
  }

  Future<void> showTaskDetails(ApiTask task) async {
    final fullTask = await widget.api.taskById(task.id) ?? task;
    final history = await widget.api.taskHistory(task.id);
    if (!mounted) return;
    final attempts = history['attempts'] ?? [];
    final events = history['events'] ?? [];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Задача ${task.uid}'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Статус: ${task.status.name} • Попытки: ${task.attemptsCount}',
                ),
                const SizedBox(height: 12),
                const Text(
                  'Запрос',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                SelectableText(
                  const JsonEncoder.withIndent('  ').convert(fullTask.request),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Ответ',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                SelectableText(
                  const JsonEncoder.withIndent('  ')
                      .convert(fullTask.response ?? {}),
                ),
                const SizedBox(height: 12),
                const Text(
                  'История попыток',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                ...attempts.map(
                  (a) => ListTile(
                    dense: true,
                    title: Text(
                      'Попытка ${a['attempt_number']} • ${a['outcome']}',
                    ),
                    subtitle: Text(
                      'HTTP ${a['http_status_code'] ?? '—'} • ${a['safe_error_code'] ?? ''} ${a['safe_error_message'] ?? ''}',
                    ),
                  ),
                ),
                const Text(
                  'События',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                ...events.map(
                  (e) => ListTile(
                    dense: true,
                    title: Text(e['message'] as String),
                    subtitle: Text(
                      '${e['from_state'] ?? ''} → ${e['to_state'] ?? ''}',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  String _taskStatusLabel(ApiTask task) {
    if ((paused || queuePauses[task.logicalQueue] == true) &&
        (task.status == ApiTaskStatus.pending ||
            task.status == ApiTaskStatus.retryWait)) {
      return 'Остановлена';
    }
    return switch (task.status) {
      ApiTaskStatus.pending => 'В очереди',
      ApiTaskStatus.running => 'Выполняется',
      ApiTaskStatus.retryWait => 'Ожидает повтора',
      ApiTaskStatus.succeeded => 'Успешно',
      ApiTaskStatus.failed => 'Ошибка',
      ApiTaskStatus.uncertain => 'Результат не подтверждён',
      ApiTaskStatus.cancelled => 'Остановлена',
    };
  }

  Color _taskStatusColor(ApiTask task) {
    if ((paused || queuePauses[task.logicalQueue] == true) &&
        (task.status == ApiTaskStatus.pending ||
            task.status == ApiTaskStatus.retryWait)) {
      return Colors.red;
    }
    return switch (task.status) {
      ApiTaskStatus.succeeded => Colors.green,
      ApiTaskStatus.failed ||
      ApiTaskStatus.uncertain ||
      ApiTaskStatus.cancelled => Colors.red,
      ApiTaskStatus.pending ||
      ApiTaskStatus.running ||
      ApiTaskStatus.retryWait => Colors.blue,
    };
  }

  Future<void> pause(bool v) async {
    await widget.api.setGlobalPaused(v);
    await load();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(v ? 'Все очереди остановлены' : 'Все очереди запущены'),
        ),
      );
  }

  Future<void> deleteAllTasks() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить все задачи?'),
        content: const Text(
          'Будут удалены все задачи Менеджера API, включая историю попыток и событий. Это действие нельзя отменить.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Удалить все'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final deleted = await widget.api.deleteAllTasks();
      await load();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Удалено задач: $deleted')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось удалить задачи: $error')),
      );
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    appBar: AppBar(
      title: const Text('Менеджер API'),
      actions: [
        IconButton(
          tooltip: 'Удалить все задачи',
          onPressed: loading || tasks.isEmpty ? null : deleteAllTasks,
          icon: const Icon(Icons.delete_sweep_outlined),
        ),
        IconButton(onPressed: load, icon: const Icon(Icons.refresh)),
      ],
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
                  const Text(
                    'Не удалось загрузить данные менеджера API',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    loadError!,
                    textAlign: TextAlign.center,
                    style: Theme.of(c).textTheme.bodySmall,
                  ),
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
        : Column(
            children: [
              if (confirmation)
                MaterialBanner(
                  content: const Text(
                    'После перезапуска требуется подтверждение продолжения очереди.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () async {
                        await widget.api.confirmResumeAfterRestart();
                        await widget.onResumeConfirmed?.call();
                        await load();
                      },
                      child: const Text('Подтвердить'),
                    ),
                  ],
                ),
              SwitchListTile(
                title: const Text('Пауза всех очередей'),
                value: paused,
                onChanged: pause,
              ),
              if (queuePauses.isNotEmpty)
                ExpansionTile(
                  title: const Text('Логические очереди'),
                  children: queuePauses.entries
                      .map(
                        (entry) => SwitchListTile(
                          title: Text(entry.key),
                          value: entry.value,
                          onChanged: (value) async {
                            await widget.api.setQueuePaused(entry.key, value);
                            await load();
                          },
                        ),
                      )
                      .toList(),
                ),
              ListTile(
                title: const Text('Ожидающие задачи'),
                trailing: TextButton(
                  onPressed: () async {
                    await widget.api.cancelPending();
                    await load();
                  },
                  child: const Text('Отменить все'),
                ),
              ),
              Expanded(
                child: ListView.separated(
                  itemCount: tasks.length + (tasks.length == _limit ? 1 : 0),
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    if (index == tasks.length)
                      return TextButton(
                        onPressed: () {
                          _limit += 200;
                          load();
                        },
                        child: const Text('Показать ещё'),
                      );
                    final t = tasks[index];
                    return ListTile(
                      title: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(t.type),
                          Text(
                            _taskStatusLabel(t),
                            style: TextStyle(
                              color: _taskStatusColor(t),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      subtitle: Text(
                        '${t.uid}\nПопытки: ${t.attemptsCount} • FIFO: ${t.fifoSequence}',
                      ),
                      isThreeLine: true,
                      trailing: PopupMenuButton<String>(
                        tooltip: 'Действия с задачей',
                        onSelected: (action) async {
                          if (action == 'details') {
                            await showTaskDetails(t);
                          } else if (action == 'inventory_reconcile' &&
                              isInventoryWriteTask(t.type)) {
                            await showDialog<void>(
                              context: context,
                              builder: (context) => AlertDialog(
                                scrollable: true,
                                title: const Text('Проверка инвентаризации'),
                                content: const Text(
                                  'Откройте раздел «Инвентаризация» и выберите нужную запись. Для местного черновика нажмите «Проверить отправку»; для изменённой позиции откройте документ МойСклад и сверяйте её факт. Принудительный повтор или подтверждение задачи может создать дубль и заблокировано.',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: const Text('Понятно'),
                                  ),
                                ],
                              ),
                            );
                          } else if (action == 'retry') {
                            await widget.api.retryFailed(t.id);
                          } else if (action == 'success' ||
                              action == 'failed') {
                            final confirmed = await showDialog<bool>(
                              context: context,
                              builder: (c) => AlertDialog(
                                title: const Text('Подтвердить результат'),
                                content: const Text(
                                  'Вы проверили состояние операции непосредственно в МойСклад?',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(c, false),
                                    child: const Text('Нет'),
                                  ),
                                  FilledButton(
                                    onPressed: () => Navigator.pop(c, true),
                                    child: const Text('Да, проверил'),
                                  ),
                                ],
                              ),
                            );
                            if (confirmed == true) {
                              await widget.api.resolveUncertain(
                                t.id,
                                confirmedSucceeded: action == 'success',
                              );
                            }
                          }
                          await load();
                        },
                        itemBuilder: (c) => [
                          const PopupMenuItem(
                            value: 'details',
                            child: Text('Детали и история'),
                          ),
                          if (t.status == ApiTaskStatus.failed &&
                              !isPhysicalInvoiceTask(t.type) &&
                              !isInventoryWriteTask(t.type))
                            const PopupMenuItem(
                              value: 'retry',
                              child: Text('Повторить вручную'),
                            ),
                          if (isInventoryWriteTask(t.type) &&
                              (t.status == ApiTaskStatus.uncertain ||
                                  t.status == ApiTaskStatus.failed ||
                                  t.status == ApiTaskStatus.cancelled))
                            const PopupMenuItem(
                              value: 'inventory_reconcile',
                              child: Text('Сверить в разделе «Инвентаризация»'),
                            ),
                          if (isPhysicalInvoiceTask(t.type) &&
                              (t.status == ApiTaskStatus.uncertain ||
                                  t.status == ApiTaskStatus.failed ||
                                  t.status == ApiTaskStatus.cancelled))
                            const PopupMenuItem(
                              enabled: false,
                              child: Text('Проверить накладную в календаре'),
                            ),
                          if (t.status == ApiTaskStatus.uncertain &&
                              !isPhysicalInvoiceTask(t.type) &&
                              !isInventoryWriteTask(t.type)) ...[
                            const PopupMenuItem(
                              value: 'success',
                              child: Text('Подтвердить выполнение'),
                            ),
                            const PopupMenuItem(
                              value: 'failed',
                              child: Text('Подтвердить отсутствие'),
                            ),
                          ],
                          PopupMenuItem(
                            value: 'status',
                            enabled: false,
                            child: Text(t.status.name),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
  );
}
