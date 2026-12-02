import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/widgets/quantity_keyboard.dart';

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
  final TextEditingController quantityController = TextEditingController();
  final FocusNode quantityFocus = FocusNode();
  List<Map<String, Object?>> lines = [];
  Future<void> saveQueue = Future<void>.value();
  bool loading = true;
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

  Future<void> load() async {
    try {
      final rows = await widget.repository.lines(widget.operationId);
      if (!mounted) return;
      setState(() {
        lines = rows.map((row) => Map<String, Object?>.from(row)).toList();
        loading = false;
      });
      _showCurrentValue();
    } catch (error) {
      if (!mounted) return;
      setState(() => loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось открыть черновик: $error')),
      );
    }
  }

  void _showCurrentValue() {
    final value = current?['quantity'];
    quantityController.text = value == null || (value as num) <= 0
        ? ''
        : _formatQuantity((value as num).toDouble());
    if (mounted) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && current != null) quantityFocus.requestFocus();
    });
  }

  void quantityChanged(int lineId, String value) {
    final raw = value.trim().replaceAll(',', '.');
    final quantity = double.tryParse(raw);
    if (raw.isEmpty || quantity == null || !quantity.isFinite || quantity < 0) {
      return;
    }
    saveQueue = saveQueue
        .then((_) async {
          await widget.repository.updateQuantity(
            operationId: widget.operationId,
            lineId: lineId,
            quantity: quantity,
          );
          final lineIndex = lines.indexWhere((line) => line['id'] == lineId);
          if (mounted && lineIndex >= 0) {
            setState(() {
              lines[lineIndex] = {...lines[lineIndex], 'quantity': quantity};
            });
          }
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

  Future<void> _persistCurrent() async {
    final line = current;
    if (line == null) return;
    final raw = quantityController.text.trim().replaceAll(',', '.');
    if (raw.isEmpty) return;
    final quantity = double.tryParse(raw);
    if (quantity == null || !quantity.isFinite || quantity < 0) {
      throw StateError(
        'Проверьте количество товара «${line['product_name_snapshot']}».',
      );
    }
    await widget.repository.updateQuantity(
      operationId: widget.operationId,
      lineId: line['id'] as int,
      quantity: quantity,
    );
    final lineIndex = lines.indexWhere((item) => item['id'] == line['id']);
    if (mounted && lineIndex >= 0) {
      setState(() {
        lines[lineIndex] = {...lines[lineIndex], 'quantity': quantity};
      });
    }
  }

  Future<void> persistAll() async {
    await saveQueue;
    await _persistCurrent();
  }

  Future<void> _move(int delta) async {
    try {
      await saveQueue;
      await _persistCurrent();
      if (index + delta < 0 || index + delta >= lines.length) return;
      setState(() => index += delta);
      _showCurrentValue();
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
    if (!listMode) _showCurrentValue();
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
          title: const Text('Завершить перемещение?'),
          content: const Text(
            'После завершения перемещение появится в сохранённых записях и календаре. Позже её можно будет открыть и отредактировать.',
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
    quantityController.dispose();
    quantityFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (lines.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Перемещение')),
        body: const Center(child: Text('В черновике нет товаров')),
      );
    }
    final line = current!;
    return PopScope(
      canPop: allowPop,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) unawaited(leave());
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text('${index + 1} из ${lines.length}'),
              Text(
                widget.isCompletedRecord
                    ? 'Редактирование перемещение'
                    : 'Перемещение • Ввод количества',
                style: Theme.of(context).textTheme.labelSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
          leading: IconButton(
            tooltip: 'Сохранить и выйти',
            onPressed: leaving ? null : leave,
            icon: const Icon(Icons.arrow_back),
          ),
          actions: [
            IconButton(
              tooltip: listMode ? 'Поштучный режим' : 'Список товаров',
              onPressed: lines.isEmpty ? null : _toggleListMode,
              icon: Icon(
                listMode ? Icons.view_agenda_outlined : Icons.list_alt,
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: listMode
                  ? ListView.separated(
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                      itemCount: lines.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, itemIndex) {
                        final item = lines[itemIndex];
                        final quantity = item['quantity'];
                        return ListTile(
                          selected: itemIndex == index,
                          leading: CircleAvatar(
                            child: Text('${itemIndex + 1}'),
                          ),
                          title: Text(item['product_name_snapshot'] as String),
                          subtitle: Text(
                            'Количество: ${quantity == null || (quantity as num) <= 0 ? '—' : _formatQuantity((quantity as num).toDouble())} ${item['uom_name_snapshot']}',
                          ),
                          trailing: itemIndex == index
                              ? const Icon(Icons.edit)
                              : quantity == null || (quantity as num) <= 0
                              ? const Icon(Icons.radio_button_unchecked)
                              : const Icon(
                                  Icons.check_circle_outline,
                                  color: Colors.green,
                                ),
                          onTap: () => _selectListItem(itemIndex),
                        );
                      },
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
                      children: [
                        Text(
                          line['product_name_snapshot'] as String,
                          style: Theme.of(context).textTheme.headlineSmall,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Текущее количество: ${line['quantity'] == null || (line['quantity'] as num) <= 0 ? '—' : _formatQuantity((line['quantity'] as num).toDouble())} ${line['uom_name_snapshot']}',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 28),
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
                          decoration: const InputDecoration(
                            labelText: 'Количество',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          line['uom_name_snapshot'] as String,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
            ),
            QuantityKeyboard(
              controller: quantityController,
              enabled: !saving && !leaving,
              onChanged: () =>
                  quantityChanged(line['id'] as int, quantityController.text),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                child: Row(
                  children: [
                    if (index > 0)
                      Expanded(
                        child: OutlinedButton(
                          onPressed: saving || leaving ? null : () => _move(-1),
                          child: const Text('Назад'),
                        ),
                      ),
                    if (index > 0) const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton(
                        onPressed: saving || leaving
                            ? null
                            : index == lines.length - 1
                            ? complete
                            : () => _move(1),
                        child: Text(
                          index == lines.length - 1
                              ? widget.isCompletedRecord
                                    ? 'Сохранить изменения'
                                    : 'Завершить перемещение'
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
  }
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
