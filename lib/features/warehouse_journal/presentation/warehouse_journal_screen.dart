import 'package:material_ui/material_ui.dart';

import '../data/warehouse_journal_repository.dart';

class WarehouseJournalScreen extends StatefulWidget {
  const WarehouseJournalScreen({super.key, required this.repository});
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
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          row['summary'] as String,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        content: SizedBox(
          width: 400,
          child: ListView(
            shrinkWrap: true,
            children: events
                .map(
                  (e) => Card(
                    child: ListTile(
                      title: Text(
                        e['message'] as String,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${journalEventLabel(e['event_type'])} • ${DateTime.fromMillisecondsSinceEpoch(e['created_at'] as int).toLocal()}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                )
                .toList(),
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
                      title: Text(
                        r['summary'] as String,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${journalEntryTypeLabel(r['entry_type'])} • ${journalStateLabel(r['state'])}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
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
