import 'package:material_ui/material_ui.dart';

import '../data/warehouse_journal_repository.dart';
import '../../references/data/reference_data_repository.dart';
import '../../references/presentation/product_inventory_screens.dart';
import '../../references/presentation/reference_screens.dart';

class WarehouseJournalScreen extends StatefulWidget {
  const WarehouseJournalScreen({
    super.key,
    required this.repository,
    this.referenceRepository,
  });
  final ReferenceDataRepository? referenceRepository;
  final WarehouseJournalRepository repository;
  @override
  State<WarehouseJournalScreen> createState() => _WarehouseJournalScreenState();
}

class _WarehouseJournalScreenState extends State<WarehouseJournalScreen> {
  List<Map<String, Object?>> rows = [];
  bool loading = true;
  Object? loadError;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (mounted && !loading) {
      setState(() {
        loading = true;
        loadError = null;
      });
    }
    try {
      final r = await widget.repository.latestEntries();
      if (mounted) {
        setState(() {
          rows = r;
          loadError = null;
          loading = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          loadError = error;
          loading = false;
        });
      }
    }
  }

  Future<void> details(Map<String, Object?> row) async {
    final events = await widget.repository.events(row['id'] as int);
    final references = widget.referenceRepository;
    final operationId = row['operation_id'];
    final items = references != null && operationId is int
        ? await widget.repository.operationReferences(operationId)
        : <Map<String, Object?>>[];
    final suppliers = {
      for (final item in items)
        if (item['supplier_id'] is int)
          item['supplier_id']: item['supplier_name'],
    };
    final products = {
      for (final item in items)
        if (item['product_id'] is int)
          item['product_id']: item['product_name_snapshot'],
    };
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        title: Text(row['summary'] as String, softWrap: true),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (references != null) ...[
                for (final supplier in suppliers.entries)
                  ListTile(
                    leading: const Icon(Icons.local_shipping_outlined),
                    title: Text(supplier.value?.toString() ?? 'Поставщик'),
                    onTap: () =>
                        openSupplierDetails(c, references, supplier.key),
                  ),
                for (final product in products.entries)
                  ListTile(
                    leading: const Icon(Icons.inventory_2_outlined),
                    title: Text(product.value?.toString() ?? 'Товар'),
                    onTap: () => openProductDetails(c, references, product.key),
                  ),
              ],
              for (final event in events)
                Card(
                  child: ListTile(
                    title: Text(event['message'] as String, softWrap: true),
                    subtitle: Text(
                      '${journalEventLabel(event['event_type'])} • ${DateTime.fromMillisecondsSinceEpoch(event['created_at'] as int).toLocal()}',
                      softWrap: true,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    appBar: AppBar(
      title: const Text('Журнал операций'),
      actions: [IconButton(onPressed: load, icon: const Icon(Icons.refresh))],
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
                  const Text('Не удалось загрузить журнал операций'),
                  const SizedBox(height: 8),
                  const Text(
                    'Не удалось прочитать локальный журнал. Повторите попытку.',
                    textAlign: TextAlign.center,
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
        : rows.isEmpty
        ? const Center(child: Text('Операций пока нет'))
        : ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            children: rows
                .map(
                  (r) => Card(
                    child: ListTile(
                      title: Text(r['summary'] as String, softWrap: true),
                      subtitle: Text(
                        '${journalEntryTypeLabel(r['entry_type'])} • ${journalStateLabel(r['state'])}',
                        softWrap: true,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => details(r),
                    ),
                  ),
                )
                .toList(),
          ),
  );
}

String journalEntryTypeLabel(Object? value) => switch (value?.toString()) {
  'inventory' => 'Инвентаризация',
  'purchase' => 'Закупка',
  'order' => 'Заказ',
  'transfer' => 'Перемещение',
  _ => value?.toString() ?? 'Операция',
};

String journalStateLabel(Object? value) => switch (value?.toString()) {
  'draft' => 'Локальный черновик',
  'prepared' => 'Подготовлена',
  'queued' => 'Ожидает отправки',
  'sending' => 'Отправляется',
  'in_moysklad' => 'Создана в МойСклад',
  'updated' => 'Изменена',
  'sync_failed' => 'Ошибка синхронизации',
  'failed' => 'Ошибка',
  'cancelled' => 'Отменена',
  'succeeded' => 'Выполнена',
  'deleted' => 'Удалена',
  _ => value?.toString() ?? 'Неизвестно',
};

String journalEventLabel(Object? value) => switch (value?.toString()) {
  'draft_created' => 'Создан локальный черновик',
  'draft_deleted' => 'Черновик удалён',
  'sent_to_moysklad' => 'Отправлена в МойСклад',
  'position_updated' => 'Изменена позиция',
  'sync_failed' => 'Ошибка отправки',
  'operation_deleted' => 'Операция удалена',
  _ => value?.toString() ?? 'Событие',
};
