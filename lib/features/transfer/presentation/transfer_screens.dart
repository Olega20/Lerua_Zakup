import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/transfer_repository.dart';
import '../../business_operations/presentation/operation_scope_picker.dart';

class TransferHomeScreen extends StatefulWidget {
  const TransferHomeScreen({super.key, required this.repository});

  final TransferRepository repository;

  @override
  State<TransferHomeScreen> createState() => _TransferHomeScreenState();
}

class _TransferHomeScreenState extends State<TransferHomeScreen> {
  List<Map<String, Object?>> drafts = [];
  List<Map<String, Object?>> completed = [];
  bool loading = true;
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
        loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось загрузить перемещения: $error')),
      );
    }
  }

  Future<void> createDraft() async {
    if (creating || drafts.length >= 3) return;
    setState(() => creating = true);
    try {
      final selection = await OperationScopePicker.show(
        context,
        database: widget.repository.database,
      );
      if (selection == null || !mounted) return;
      final id = await widget.repository.createDraft(
        selectedLocationsByWarehouse: selection,
      );
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => TransferDraftScreen(
            repository: widget.repository,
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
        builder: (_) =>
            TransferDraftScreen(repository: widget.repository, operationId: id),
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
        operation: operation,
      ),
    );
    if (action == 'edit' && mounted) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => TransferDraftScreen(
            repository: widget.repository,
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
    floatingActionButton: FloatingActionButton.extended(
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
    body: loading
        ? const Center(child: CircularProgressIndicator())
        : ListView(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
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
    required this.operationId,
    this.isCompletedRecord = false,
  });

  final TransferRepository repository;
  final int operationId;
  final bool isCompletedRecord;

  @override
  State<TransferDraftScreen> createState() => _TransferDraftScreenState();
}

class _TransferDraftScreenState extends State<TransferDraftScreen> {
  List<Map<String, Object?>> lines = [];
  final Map<int, TextEditingController> controllers = {};
  Future<void> saveQueue = Future<void>.value();
  bool loading = true;
  bool saving = false;
  bool leaving = false;
  bool allowPop = false;
  bool listMode = true;
  int index = 0;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final rows = await widget.repository.lines(widget.operationId);
      if (!mounted) return;
      for (final controller in controllers.values) {
        controller.dispose();
      }
      controllers.clear();
      for (final line in rows) {
        final id = line['id'] as int;
        final quantity = (line['quantity'] as num).toString();
        controllers[id] = TextEditingController(
          text: quantity == '0.0' ? '0' : quantity,
        );
      }
      setState(() {
        lines = rows;
        loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось открыть черновик: $error')),
      );
    }
  }

  void quantityChanged(int lineId, String value) {
    final quantity = double.tryParse(value.trim().replaceAll(',', '.'));
    if (quantity == null || !quantity.isFinite || quantity < 0) return;
    saveQueue = saveQueue
        .then((_) async {
          await widget.repository.updateQuantity(
            operationId: widget.operationId,
            lineId: lineId,
            quantity: quantity,
          );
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

  Future<void> persistAll() async {
    await saveQueue;
    for (final line in lines) {
      final id = line['id'] as int;
      final raw = controllers[id]?.text.trim().replaceAll(',', '.') ?? '';
      if (raw.isEmpty) continue;
      final quantity = double.tryParse(raw);
      if (quantity == null || !quantity.isFinite || quantity < 0) {
        throw StateError(
          'Проверьте количество товара «${line['product_name_snapshot']}».',
        );
      }
      await widget.repository.updateQuantity(
        operationId: widget.operationId,
        lineId: id,
        quantity: quantity,
      );
    }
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
          title: const Text('Завершить перемещение?'),
          content: const Text(
            'После завершения перемещение появится в сохранённых записях и календаре. Позже его можно будет открыть и отредактировать.',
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
          SnackBar(content: Text('Не удалось завершить перемещение: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    for (final controller in controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget _quantityField(Map<String, Object?> line) {
    final id = line['id'] as int;
    return SizedBox(
      width: 124,
      child: TextField(
        key: ValueKey('transfer-quantity-$id'),
        controller: controllers[id],
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        textAlign: TextAlign.end,
        decoration: const InputDecoration(
          labelText: 'Количество',
          isDense: true,
          border: OutlineInputBorder(),
        ),
        onChanged: (value) => quantityChanged(id, value),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: allowPop,
    onPopInvokedWithResult: (didPop, result) {
      if (!didPop) unawaited(leave());
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          widget.isCompletedRecord
              ? 'Редактирование перемещения'
              : 'Перемещение',
        ),
        leading: IconButton(
          tooltip: 'Сохранить и выйти',
          onPressed: leaving ? null : leave,
          icon: const Icon(Icons.arrow_back),
        ),
        actions: [
          IconButton(
            tooltip: listMode ? 'Поштучный режим' : 'Список товаров',
            onPressed: lines.isEmpty
                ? null
                : () => setState(() => listMode = !listMode),
            icon: Icon(listMode ? Icons.view_agenda_outlined : Icons.list_alt),
          ),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Text(
                    'Актуальные товары с маркером «Перемещение». Введённые количества сохраняются автоматически.',
                  ),
                ),
                Expanded(
                  child: lines.isEmpty
                      ? const Center(child: Text('В черновике нет товаров'))
                      : listMode
                      ? ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                          itemCount: lines.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, itemIndex) {
                            final line = lines[itemIndex];
                            return ListTile(
                              title: Text(
                                line['product_name_snapshot'] as String,
                              ),
                              subtitle: Text(
                                line['uom_name_snapshot'] as String,
                              ),
                              trailing: _quantityField(line),
                              onTap: () => setState(() {
                                index = itemIndex;
                                listMode = false;
                              }),
                            );
                          },
                        )
                      : Column(
                          children: [
                            Expanded(
                              child: Center(
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(20),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '${index + 1} из ${lines.length}',
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelLarge,
                                      ),
                                      const SizedBox(height: 16),
                                      Text(
                                        lines[index]['product_name_snapshot']
                                            as String,
                                        textAlign: TextAlign.center,
                                        style: Theme.of(context)
                                            .textTheme
                                            .headlineSmall,
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        lines[index]['uom_name_snapshot']
                                            as String,
                                      ),
                                      const SizedBox(height: 24),
                                      _quantityField(lines[index]),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: OutlinedButton(
                                      onPressed: index == 0
                                          ? null
                                          : () => setState(() => index--),
                                      child: const Text('Назад'),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: FilledButton(
                                      onPressed: index >= lines.length - 1
                                          ? () =>
                                                setState(() => listMode = true)
                                          : () => setState(() => index++),
                                      child: Text(
                                        index >= lines.length - 1
                                            ? 'К списку'
                                            : 'Далее',
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: saving || leaving ? null : complete,
                        icon: const Icon(Icons.check),
                        label: Text(
                          widget.isCompletedRecord
                              ? 'Сохранить изменения'
                              : 'Завершить перемещение',
                        ),
                      ),
                    ),
                  ),
                ),
                if (saving) const LinearProgressIndicator(),
              ],
            ),
    ),
  );
}

class TransferRecordDialog extends StatelessWidget {
  const TransferRecordDialog({
    super.key,
    required this.repository,
    required this.operation,
  });

  final TransferRepository repository;
  final Map<String, Object?> operation;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Перемещение ${_transferDate(operation['updated_at'])}'),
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
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final line = rows[index];
              final quantity = (line['quantity'] as num).toString();
              return ListTile(
                title: Text(line['product_name_snapshot'] as String),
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
