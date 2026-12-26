import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';
import '../../../core/formatting/display_format.dart';
import '../../../core/widgets/screen_notice.dart';

import '../data/backup_service.dart';
import '../../connectivity/data/api_task_dispatcher.dart';

class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key, required this.service, required this.api});
  final BackupService service;
  final ApiTaskDispatcher api;
  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  String? folder;
  DateTime? last;
  int count = 0;
  List<Map<String, dynamic>> backups = [];
  int retentionDays = 30;
  bool busy = false;
  bool loading = true;
  bool loaded = false;
  bool loadFailed = false;
  String table = 'products', format = 'json';
  DateTime? from, to;

  Future<void> pickDate(bool start) async {
    final value = await showDatePicker(
      context: context,
      initialDate: (start ? from : to) ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (value != null && mounted) {
      setState(() {
        if (start) {
          from = value;
        } else {
          to = value;
        }
      });
    }
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (!mounted) return;
    setState(() {
      loading = true;
      loadFailed = false;
    });
    try {
      final f = await widget.service.folderUri(),
          l = await widget.service.lastBackupAt(),
          b = await widget.service.backups(),
          retention = await widget.service.journalRetentionDays();
      if (mounted) {
        setState(() {
          folder = f;
          last = l;
          count = b.length;
          backups = b;
          retentionDays = retention;
          loaded = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => loadFailed = true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void message(String s) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
    }
  }

  Future<void> run(Future<void> Function() action, String? success) async {
    if (busy || !mounted) return;
    setState(() => busy = true);
    try {
      await action();
      await load();
      if (success != null) message(success);
    } catch (error) {
      message('Операция не выполнена: $error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> restore({String? uri, String? name, DateTime? modified}) async {
    if (busy || loading || !mounted) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        title: const Text('Восстановить резервную копию?'),
        content: Text(
          [
            if (name != null) 'Копия: $name',
            if (name != null)
              modified == null
                  ? 'Дата неизвестна'
                  : 'Дата: ${compactDateTime(modified)}',
            'Текущая локальная база будет заменена данными копии. '
                'Изменения после даты копии будут потеряны. '
                'Перед повторной отправкой документов проверьте их в МойСклад.',
            'Токен доступа и настройки телефона не входят в копию.',
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(c).colorScheme.error,
              foregroundColor: Theme.of(c).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Восстановить'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await run(() async {
      final result = await widget.service.restoreSelectedBackup(uri: uri);
      switch (result) {
        case BackupRestoreResult.cancelled:
          break;
        case BackupRestoreResult.restored:
          message('База восстановлена. Перезапустите приложение.');
          break;
        case BackupRestoreResult.restoredWithWarnings:
          message(
            'База восстановлена, но не удалось завершить обслуживание. '
            'Перезапустите приложение.',
          );
          break;
      }
    }, null);
  }

  @override
  Widget build(BuildContext c) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Копии и экспорт'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            onPressed: busy || loading ? null : load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: !loaded && loading
          ? const Center(child: CircularProgressIndicator())
          : !loaded && loadFailed
          ? ScreenNotice(
              title: 'Не удалось загрузить резервные копии',
              description: 'Проверьте доступ к локальному хранилищу и повторите попытку.',
              icon: Icons.error_outline,
              onRetry: load,
            )
          : ListView(
              padding: const EdgeInsets.all(AppTheme.pageHorizontalPadding),
              children: [
                if (busy || loading) const LinearProgressIndicator(),
                if (loadFailed)
                  ListTile(
                    title: const Text('Не удалось обновить сведения'),
                    subtitle: const Text(
                      'Показаны данные последней успешной загрузки.',
                    ),
                    trailing: TextButton(
                      onPressed: load,
                      child: const Text('Повторить'),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: const Text('Папка резервного копирования'),
                    subtitle: Text(
                      folder == null
                          ? 'Папка не выбрана. Всего: $count'
                          : folder == 'app://backups'
                          ? 'Внутреннее хранилище приложения. Всего: $count'
                          : 'Выбрана внешняя папка. Всего: $count',
                    ),
                  ),
                ),
                if (folder == 'app://backups')
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text(
                      'Внутренние копии удаляются вместе с приложением. Для защиты выберите внешнюю папку или сохраните копию отдельно.',
                    ),
                  ),
                OutlinedButton.icon(
                  onPressed: busy || loading
                      ? null
                      : () => run(
                          widget.service.chooseFolder,
                          'Папка резервного копирования выбрана',
                        ),
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Выбрать папку'),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: const Icon(Icons.history),
                    title: const Text('Последняя успешная копия'),
                    subtitle: Text(
                      last == null
                          ? 'Ещё не создавалась'
                          : compactDateTime(last!),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: busy || loading || folder == null
                      ? null
                      : () => run(() async {
                          await widget.service.createBackup();
                        }, 'Резервная копия создана'),
                  icon: const Icon(Icons.backup),
                  label: const Text('Создать резервную копию'),
                ),
                OutlinedButton.icon(
                  onPressed: busy || loading ? null : () => restore(),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Theme.of(c).colorScheme.error,
                    side: BorderSide(color: Theme.of(c).colorScheme.error),
                  ),
                  icon: const Icon(Icons.settings_backup_restore),
                  label: const Text('Восстановить из файла'),
                ),
                if (backups.isNotEmpty) ...[
                  const SizedBox(height: AppTheme.sectionSpacing),
                  Text(
                    'Сохранённые копии',
                    style: Theme.of(c).textTheme.titleMedium,
                  ),
                  ...backups.map((backup) {
                    final name = backup['name'] as String;
                    final timestamp = backup['modified'] as int? ?? 0;
                    final modified = timestamp > 0
                        ? DateTime.fromMillisecondsSinceEpoch(timestamp)
                              .toLocal()
                        : null;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        leading: const Icon(Icons.insert_drive_file_outlined),
                        title: Text(name, softWrap: true),
                        subtitle: Text(
                          modified == null
                              ? 'Дата неизвестна'
                              : compactDateTime(modified),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Восстановить эту копию',
                              onPressed:
                                  busy || loading || backup['uri'] == null
                                  ? null
                                  : () => restore(
                                      uri: backup['uri'] as String,
                                      name: name,
                                      modified: modified,
                                    ),
                              icon: const Icon(Icons.settings_backup_restore),
                            ),
                            IconButton(
                              tooltip: 'Поделиться',
                              onPressed: busy || loading
                                  ? null
                                  : () => run(
                                      () => widget.service.shareBackup(
                                        name,
                                        uri: backup['uri'] as String?,
                                      ),
                                      'Открыто меню отправки резервной копии',
                                    ),
                              icon: const Icon(Icons.share_outlined),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
                if (backups.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text('Резервных копий пока нет'),
                  ),
                const Divider(height: 16),
                Text(
                  'Хранение журнала операций',
                  style: Theme.of(c).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<int>(
                  itemHeight: null,
                  isExpanded: true,
                  initialValue: retentionDays,
                  decoration: const InputDecoration(labelText: 'Срок хранения'),
                  items: const [
                    DropdownMenuItem(value: 7, child: Text('7 дней')),
                    DropdownMenuItem(value: 30, child: Text('1 месяц')),
                    DropdownMenuItem(value: 60, child: Text('2 месяца')),
                    DropdownMenuItem(value: 90, child: Text('3 месяца')),
                    DropdownMenuItem(value: 180, child: Text('6 месяцев')),
                    DropdownMenuItem(value: 365, child: Text('1 год')),
                  ],
                  onChanged: busy || loading
                      ? null
                      : (value) async {
                          if (value == null) return;
                          await widget.service.setJournalRetentionDays(value);
                          if (mounted) setState(() => retentionDays = value);
                        },
                ),
                const Divider(height: 16),
                Text(
                  'Экспорт данных',
                  style: Theme.of(c).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  itemHeight: null,
                  isExpanded: true,
                  initialValue: table,
                  decoration: const InputDecoration(labelText: 'Раздел'),
                  items: const [
                    DropdownMenuItem(value: 'products', child: Text('Товары')),
                    DropdownMenuItem(
                      value: 'warehouses',
                      child: Text('Склады'),
                    ),
                    DropdownMenuItem(
                      value: 'organizations',
                      child: Text('Организации'),
                    ),
                    DropdownMenuItem(
                      value: 'suppliers',
                      child: Text('Поставщики'),
                    ),
                    DropdownMenuItem(
                      value: 'payment_methods',
                      child: Text('Способы оплаты'),
                    ),
                    DropdownMenuItem(
                      value: 'warehouse_journal_entries',
                      child: Text('Журнал операций'),
                    ),
                    DropdownMenuItem(
                      value: 'api_tasks',
                      child: Text('Задачи API'),
                    ),
                    DropdownMenuItem(
                      value: 'warehouse_log',
                      child: Text('Диагностический журнал'),
                    ),
                  ],
                  onChanged: (v) => setState(() => table = v ?? 'products'),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    title: const Text('Начало периода'),
                    subtitle: Text(
                      from?.toLocal().toString().split(' ').first ??
                          'Без ограничения',
                    ),
                    trailing: IconButton(
                      onPressed: busy || loading ? null : () => pickDate(true),
                      icon: const Icon(Icons.calendar_today),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    title: const Text('Конец периода'),
                    subtitle: Text(
                      to?.toLocal().toString().split(' ').first ??
                          'Без ограничения',
                    ),
                    trailing: IconButton(
                      onPressed: busy || loading ? null : () => pickDate(false),
                      icon: const Icon(Icons.calendar_today),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'json', label: Text('JSON')),
                    ButtonSegment(value: 'csv', label: Text('CSV')),
                  ],
                  selected: {format},
                  onSelectionChanged: (v) => setState(() => format = v.first),
                ),
                FilledButton(
                  onPressed: busy || loading || folder == null
                      ? null
                      : () => run(
                          () => widget.service.exportData(
                            table: table,
                            format: format,
                            from: from,
                            to: to,
                          ),
                          'Экспорт сохранён в выбранной папке',
                        ),
                  child: const Text('Экспортировать'),
                ),
              ],
            ),
    ),
  );
}
