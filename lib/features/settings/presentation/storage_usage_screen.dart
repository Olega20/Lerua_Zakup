import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

class StorageUsageScreen extends StatefulWidget {
  const StorageUsageScreen({super.key});

  @override
  State<StorageUsageScreen> createState() => _StorageUsageScreenState();
}

class _StorageUsageScreenState extends State<StorageUsageScreen> {
  static const _channel = MethodChannel('lerua_zakup/platform');
  Map<String, dynamic>? _report;
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'getStorageBreakdown',
      );
      if (!mounted) return;
      setState(() => _report = result);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _buildReport() {
    final categories = (_report?['categories'] as List<dynamic>?) ?? const [];
    final buffer = StringBuffer()
      ..writeln('ОТЧЁТ ПО ЗАНИМАЕМОМУ МЕСТУ')
      ..writeln('Дата проверки: ${DateTime.now().toLocal()}')
      ..writeln('Общий объём: ${_formatBytes(_report?['totalBytes'])}')
      ..writeln()
      ..writeln('РАЗБИВКА ПО КАТЕГОРИЯМ');
    for (final item in categories) {
      buffer.writeln(
        '${item['name']}: ${_formatBytes(item['bytes'])}'
        '${(item['description'] as String?)?.isNotEmpty == true ? ' — ${item['description']}' : ''}',
      );
      final tables = (item['tables'] as List<dynamic>?) ?? const [];
      if (tables.isNotEmpty) {
        buffer.writeln('  Состав базы по таблицам:');
        for (final table in tables) {
          final accuracy = table['isExact'] == true
              ? 'точный размер'
              : 'оценка данных';
          buffer.writeln(
            '  • ${table['name']}: ${_formatBytes(table['bytes'])}; '
            'записей: ${table['rows']}; $accuracy',
          );
        }
      }
    }
    buffer
      ..writeln()
      ..writeln(
        'Примечание: учитываются файлы во внутреннем хранилище приложения.',
      )
      ..writeln(
        'Отчёт показывает размеры файлов, а не объём полезных записей внутри базы.',
      );
    return buffer.toString();
  }

  Future<void> _copyReport() async {
    if (_report == null) return;
    await Clipboard.setData(ClipboardData(text: _buildReport()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Отчёт скопирован в буфер обмена')),
    );
  }

  String _formatBytes(Object? value) {
    final bytes = (value as num?)?.toInt() ?? 0;
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} МБ';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} ГБ';
  }

  @override
  Widget build(BuildContext context) {
    final categories = (_report?['categories'] as List<dynamic>?) ?? const [];
    final total = _report?['totalBytes'];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Занимаемое место'),
        actions: [
          IconButton(
            tooltip: 'Скопировать отчёт',
            onPressed: _report == null || _loading ? null : _copyReport,
            icon: const Icon(Icons.copy),
          ),
          IconButton(
            tooltip: 'Обновить',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading && _report == null
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline, size: 40),
                    const SizedBox(height: 12),
                    const Text('Не удалось определить занимаемое место'),
                    const SizedBox(height: 8),
                    Text(
                      _error.toString(),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _refresh,
                      child: const Text('Повторить'),
                    ),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Всего данных приложения',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _formatBytes(total),
                          style: Theme.of(context).textTheme.headlineMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Фактический размер файлов во внутреннем хранилище приложения',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _report == null || _loading ? null : _copyReport,
                  icon: const Icon(Icons.copy),
                  label: const Text('Скопировать отчёт'),
                ),
                const SizedBox(height: 16),
                Text(
                  'По разделам',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                for (final item in categories)
                  _StorageCategoryTile(
                    name: item['name'] as String? ?? 'Другое',
                    description: item['description'] as String? ?? '',
                    bytes: item['bytes'],
                    tables: (item['tables'] as List<dynamic>?) ?? const [],
                    formatBytes: _formatBytes,
                  ),
                const SizedBox(height: 16),
                Text(
                  'Здесь отображаются файлы приложения: база данных вместе с WAL/SHM, резервные копии, настройки, служебные файлы и кэш. Внешние папки, выбранные для резервного копирования, не входят в объём данных приложения.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Center(child: CircularProgressIndicator()),
                  ),
              ],
            ),
    );
  }
}

class _StorageCategoryTile extends StatelessWidget {
  const _StorageCategoryTile({
    required this.name,
    required this.description,
    required this.bytes,
    required this.tables,
    required this.formatBytes,
  });

  final String name;
  final String description;
  final Object? bytes;
  final List<dynamic> tables;
  final String Function(Object?) formatBytes;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        leading: const Icon(Icons.folder_outlined),
        title: Text(name),
        subtitle: description.isEmpty ? null : Text(description),
        trailing: Text(
          formatBytes(bytes),
          style: Theme.of(context).textTheme.titleSmall,
        ),
      ),
      if (tables.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(left: 44, right: 8, bottom: 8),
          child: Column(
            children: [
              for (final table in tables)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              table['name'] as String? ?? 'Таблица',
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            Text(
                              'Записей: ${table['rows'] ?? 0}'
                              ' · ${table['isExact'] == true ? 'размер с индексами' : 'оценка объёма данных'}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      Text(
                        formatBytes(table['bytes']),
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
    ],
  );
}
