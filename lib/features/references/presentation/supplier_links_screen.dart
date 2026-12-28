import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../../app/app_theme.dart';
import '../data/supplier_links_service.dart';

class SupplierLinksScreen extends StatefulWidget {
  const SupplierLinksScreen({
    super.key,
    required this.service,
    this.pickWorkbook,
    this.shareWorkbook,
  });
  final SupplierLinksService service;
  final Future<List<int>?> Function()? pickWorkbook;
  final Future<void> Function(List<int>)? shareWorkbook;
  @override
  State<SupplierLinksScreen> createState() => _SupplierLinksScreenState();
}

class _SupplierLinksScreenState extends State<SupplierLinksScreen> {
  static const _channel = MethodChannel('lerua_zakup/platform');
  SupplierLinksPreview? _preview;
  String? _result, _error;
  bool _busy = false;

  Future<List<int>?> _pick() async {
    final uri = await _channel.invokeMethod<String>('chooseSupplierLinksFile');
    if (uri == null) return null;
    final bytes = await _channel.invokeMethod<Uint8List>(
      'readSupplierLinksFile',
      {'uri': uri},
    );
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException('Не удалось прочитать файл Excel.');
    }
    return bytes;
  }

  Future<void> _share(List<int> bytes) async {
    final dir = await Directory.systemTemp.createTemp('supplier_links_');
    final file = File('${dir.path}/lerua_supplier_links.xlsx');
    await file.writeAsBytes(bytes, flush: true);
    // The Android share provider may stream this file after the chooser closes.
    // Keep it in the platform's temporary directory, not permanent storage.
    await Share.shareXFiles([
      XFile(
        file.path,
        mimeType:
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      ),
    ], text: 'Связи товаров и поставщиков');
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _error = 'Операция не выполнена: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export() => _run(() async {
    final bytes = await widget.service.exportWorkbook();
    await (widget.shareWorkbook ?? _share)(bytes);
  });
  Future<void> _import() => _run(() async {
    setState(() {
      _preview = null;
      _result = null;
    });
    final bytes = await (widget.pickWorkbook ?? _pick)();
    if (bytes == null || !mounted) return;
    final result = await widget.service.previewWorkbook(bytes);
    if (mounted) setState(() => _preview = result);
  });
  Future<void> _apply() async {
    final preview = _preview;
    if (_busy || preview == null || !preview.canApply) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: const Text('Подтвердить импорт?'),
        content: Text(
          'Изменятся поставщики у ${preview.changes.length} товаров и ${preview.eligibleLineCount} безопасных строк заявок. Пропущено строк: ${preview.blockedLineCount}. Отправленные и принятые заявки останутся без изменений. Данные в МойСклад не передаются.',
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
    if (confirmed != true || !mounted || !identical(preview, _preview)) return;
    await _run(() async {
      final result = await widget.service.applyPreview(preview);
      if (mounted) {
        setState(() {
          _preview = null;
          _result =
              'Изменено товаров: ${result.changedProducts}\nСтрок заявок: ${result.changedLines}\nПропущено строк: ${result.skippedLines}';
        });
      }
    });
  }

  Widget _notice(String text, {bool error = false}) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Text(
        text,
        style: TextStyle(
          color: error ? Theme.of(context).colorScheme.error : null,
        ),
      ),
    ),
  );
  Widget _change(SupplierLinkChange change) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            change.productName,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text('Было: ${change.oldSupplierName}'),
          Text(
            'Будет: ${change.newSupplierName}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            'Строк заявок: ${change.eligibleLineCount} • Пропущено: ${change.blockedLineCount}',
          ),
          if (change.blockedReasons.isNotEmpty)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              title: const Text('Причины пропуска'),
              children: [
                for (final reason in change.blockedReasons)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(reason),
                    ),
                  ),
              ],
            ),
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final issues = preview?.issues ?? const <String>[];
    final changes = preview?.changes ?? const <SupplierLinkChange>[];
    final header = <Widget>[
      OutlinedButton.icon(
        onPressed: _busy ? null : _export,
        icon: const Icon(Icons.file_upload_outlined),
        label: const Text('Выгрузить Excel'),
      ),
      const SizedBox(height: 6),
      FilledButton.icon(
        onPressed: _busy ? null : _import,
        icon: const Icon(Icons.file_open_outlined),
        label: const Text('Импортировать Excel'),
      ),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('Как подготовить файл'),
        children: const [
          Text(
            'Изменяйте только столбцы нового поставщика в Excel. Для выбора используйте лист «Поставщики». Пустые поля сохраняют текущую связь; «БЕЗ ПОСТАВЩИКА» убирает её.',
          ),
        ],
      ),
      if (_busy)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: LinearProgressIndicator(),
        ),
      if (_error != null) _notice(_error!, error: true),
      if (_result != null) _notice(_result!),
      if (preview != null) ...[
        const SizedBox(height: 8),
        Text(
          'Предпросмотр импорта',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        _notice(
          'Изменения товаров: ${changes.length}\nБез изменений: ${preview.unchangedCount}${preview.alreadyAssignedCount > 0 ? ' (уже назначено: ${preview.alreadyAssignedCount})' : ''}\nСтрок заявок к изменению: ${preview.eligibleLineCount}\nПропущено строк: ${preview.blockedLineCount}\nОшибки: ${issues.length}',
        ),
        if (issues.isNotEmpty)
          _notice(
            'Исправьте ошибки в Excel и загрузите файл повторно. Ничего не изменено.',
            error: true,
          ),
        if (preview.canApply)
          FilledButton(
            onPressed: _busy ? null : _apply,
            child: const Text('Применить изменения'),
          ),
        const SizedBox(height: 8),
      ],
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Товары и поставщики')),
      body: ListView.builder(
        padding: const EdgeInsets.symmetric(
          horizontal: AppTheme.pageHorizontalPadding,
          vertical: AppTheme.itemSpacing,
        ),
        itemCount: header.length + issues.length + changes.length,
        itemBuilder: (c, index) {
          if (index < header.length) return header[index];
          final row = index - header.length;
          if (row < issues.length) return _notice(issues[row], error: true);
          return _change(changes[row - issues.length]);
        },
      ),
    );
  }
}
