import 'dart:convert';
import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:excel/excel.dart' as xls;
import 'package:share_plus/share_plus.dart';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../references/data/reference_data_repository.dart';
import '../../references/presentation/product_inventory_screens.dart';
import '../../references/presentation/reference_screens.dart';
import '../../references/presentation/reference_card_link.dart';
import '../../../core/widgets/quantity_keyboard.dart';
import '../../../app/app_theme.dart';
import '../../../core/formatting/display_format.dart';
import '../../../core/widgets/screen_notice.dart';

import '../domain/calendar_date.dart';
import '../domain/supplier_request_lines.dart';
import '../domain/supplier_invoice_plan.dart';
import 'supplier_invoice_split_dialog.dart';
import '../data/calendar_repository.dart';

class FullCalendarScreen extends StatefulWidget {
  const FullCalendarScreen({
    super.key,
    required this.now,
    required this.repository,
    this.referenceRepository,
    this.initialDate,
  });
  final DateTime now;
  final DateTime? initialDate;
  final CalendarRepository repository;
  final ReferenceDataRepository? referenceRepository;
  @override
  State<FullCalendarScreen> createState() => _FullCalendarScreenState();
}

class _FullCalendarScreenState extends State<FullCalendarScreen>
    with RestorationMixin {
  late DateTime _selectedDate;
  late DateTime _visibleMonth;
  bool _showMonth = false;
  double _horizontalDrag = 0;
  late Future<List<Map<String, Object?>>> _operations;
  final Set<int> _selectedSupplierCardIds = <int>{};
  final Set<int> _selectedLineIds = <int>{};
  bool _editingLines = false;
  late final RestorableString _restoredSelectedDate = RestorableString(
    (widget.initialDate ?? widget.now).toIso8601String(),
  );
  late final RestorableString _restoredVisibleMonth = RestorableString(
    DateTime(
      (widget.initialDate ?? widget.now).year,
      (widget.initialDate ?? widget.now).month,
      1,
    ).toIso8601String(),
  );
  late final RestorableBool _restoredShowMonth = RestorableBool(false);

  @override
  String? get restorationId => 'full_calendar_screen';

  @override
  void restoreState(RestorationBucket? oldBucket, bool initialRestore) {
    registerForRestoration(_restoredSelectedDate, 'selected_date');
    registerForRestoration(_restoredVisibleMonth, 'visible_month');
    registerForRestoration(_restoredShowMonth, 'show_month');
    _selectedDate = CalendarDate.dateOnly(
      DateTime.tryParse(_restoredSelectedDate.value) ?? widget.now,
    );
    final restoredMonth =
        DateTime.tryParse(_restoredVisibleMonth.value) ?? widget.now;
    _visibleMonth = DateTime(restoredMonth.year, restoredMonth.month, 1);
    _showMonth = _restoredShowMonth.value;
    _operations = widget.repository.operationsForDate(_selectedDate);
  }

  @override
  void initState() {
    super.initState();
    _selectedDate = CalendarDate.dateOnly(widget.initialDate ?? widget.now);
    _visibleMonth = DateTime(_selectedDate.year, _selectedDate.month, 1);
    _operations = Future.value([]);
  }

  void _changeMonth(int amount) => setState(() {
    _visibleMonth = CalendarDate.addMonths(_visibleMonth, amount);
    _restoredVisibleMonth.value = _visibleMonth.toIso8601String();
  });

  void _changeWeek(int amount) {
    final nextDate = _selectedDate.add(Duration(days: amount * 7));
    setState(() {
      _selectedSupplierCardIds.clear();
      _selectedLineIds.clear();
      _selectedDate = nextDate;
      _visibleMonth = DateTime(nextDate.year, nextDate.month, 1);
      _restoredSelectedDate.value = _selectedDate.toIso8601String();
      _restoredVisibleMonth.value = _visibleMonth.toIso8601String();
      _operations = widget.repository.operationsForDate(_selectedDate);
    });
  }

  void _toggleCalendarView() => setState(() {
    _showMonth = !_showMonth;
    _restoredShowMonth.value = _showMonth;
    if (_showMonth) {
      _visibleMonth = DateTime(_selectedDate.year, _selectedDate.month, 1);
      _restoredVisibleMonth.value = _visibleMonth.toIso8601String();
    }
  });

  void _selectDate(DateTime date) {
    if (CalendarDate.sameDay(date, _selectedDate)) return;
    setState(() {
      _selectedSupplierCardIds.clear();
      _selectedLineIds.clear();
      _selectedDate = CalendarDate.dateOnly(date);
      _operations = widget.repository.operationsForDate(_selectedDate);
      _restoredSelectedDate.value = _selectedDate.toIso8601String();
      if (_selectedDate.month != _visibleMonth.month ||
          _selectedDate.year != _visibleMonth.year) {
        _visibleMonth = DateTime(_selectedDate.year, _selectedDate.month, 1);
        _restoredVisibleMonth.value = _visibleMonth.toIso8601String();
      }
    });
  }

  Future<void> _reloadOperations() async {
    if (!mounted) return;
    setState(() {
      _operations = widget.repository.operationsForDate(_selectedDate);
    });
  }

  Future<void> _addQuickRequest() async {
    final references = widget.referenceRepository;
    if (references == null) return;
    final draft = await showDialog<_QuickRequestDraft>(
      context: context,
      builder: (_) => _QuickCalendarRequestDialog(references: references),
    );
    if (draft == null || !mounted) return;
    try {
      await widget.repository.createQuickRequest(
        date: _selectedDate,
        operationType: draft.operationType,
        warehouseId: draft.warehouseId,
        items: draft.items,
      );
      await _reloadOperations();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось добавить заявку: $error')),
      );
    }
  }

  Future<DateTime?> _pickCalendarDate(DateTime initial) => showDialog<DateTime>(
    context: context,
    builder: (_) => _CalendarDateDialog(
      initialDate: initial,
      today: CalendarDate.today(widget.now),
    ),
  );

  Future<void> _changeSupplierCardDate(int cardId, DateTime current) async {
    final chosen = await _pickCalendarDate(current);
    if (chosen == null || !mounted || CalendarDate.sameDay(chosen, current)) {
      return;
    }
    await widget.repository.updateSupplierCardDate(cardId, chosen);
    if (mounted) _selectDate(chosen);
  }

  Future<void> _changeSupplierCardStatus(int cardId, String status) async {
    await widget.repository.updateSupplierCardStatus(cardId, status);
    await _reloadOperations();
  }

  void _toggleSupplierCardSelection(int cardId) {
    setState(() {
      _selectedLineIds.clear();
      if (!_selectedSupplierCardIds.add(cardId)) {
        _selectedSupplierCardIds.remove(cardId);
      }
    });
  }

  Future<void> _mergeSelectedSupplierCards() async {
    if (_selectedSupplierCardIds.length < 2) return;
    try {
      await widget.repository.mergeSupplierCards(
        _selectedSupplierCardIds.toList(),
      );
      setState(() => _selectedSupplierCardIds.clear());
      await _reloadOperations();
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось объединить записи: $error')),
        );
    }
  }

  Future<void> _deleteSupplierCard(
    int cardId,
    List<Map<String, Object?>> lines,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить запись поставщика?'),
        content: Text(
          'Из календаря будут удалены непринятые позиции (${lines.length}).',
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
    if (confirmed != true) return;
    try {
      await widget.repository.deleteSupplierCard(
        cardId,
        visibleLineIds: lines.map((l) => l['line_id'] as int).toSet(),
      );
      if (!mounted) return;
      setState(() => _selectedSupplierCardIds.remove(cardId));
      await _reloadOperations();
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить запись: $error')),
        );
    }
  }

  Future<void> _restoreAcceptedLine(int lineId) async {
    try {
      await widget.repository.restoreAcceptedLine(lineId);
      await _reloadOperations();
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось вернуть позицию: $error')),
        );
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

  Future<void> _exportSelectedDateToExcel(String scope) async {
    try {
      final exportDate = CalendarDate.dateOnly(_selectedDate);
      final rows = await widget.repository.exportRowsForDate(
        exportDate,
        operationType: scope == 'all' ? null : scope,
      );
      if (rows.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('На выбранную дату нет записей для выгрузки'),
            ),
          );
        }
        return;
      }

      final workbook = xls.Excel.createExcel();
      final defaultSheet = workbook.getDefaultSheet();
      if (defaultSheet != null && defaultSheet != 'Заявки') {
        workbook.rename(defaultSheet, 'Заявки');
      }
      final sheet = workbook['Заявки'];
      sheet.appendRow([
        xls.TextCellValue('Склад'),
        xls.TextCellValue('Место хранения'),
        xls.TextCellValue('Поставщик'),
        xls.TextCellValue('Товар'),
        xls.TextCellValue('Количество'),
        xls.TextCellValue('Единица измерения'),
      ]);
      for (final row in rows) {
        final quantity =
            row['calendar_quantity'] ??
            row['display_quantity'] ??
            row['quantity'];
        sheet.appendRow([
          xls.TextCellValue(row['warehouse_name_snapshot']?.toString() ?? ''),
          xls.TextCellValue(row['storage_location_name']?.toString() ?? ''),
          xls.TextCellValue(row['supplier_name_snapshot']?.toString() ?? ''),
          xls.TextCellValue(row['product_name_snapshot']?.toString() ?? ''),
          quantity is num
              ? xls.DoubleCellValue(quantity.toDouble())
              : xls.TextCellValue(quantity?.toString() ?? ''),
          xls.TextCellValue(
            row['calendar_uom_name_snapshot']?.toString() ??
                row['display_uom_name_snapshot']?.toString() ??
                row['uom_name_snapshot']?.toString() ??
                '',
          ),
        ]);
      }
      final bytes = workbook.encode();
      if (bytes == null || bytes.isEmpty) {
        throw StateError('Не удалось сформировать xls.Excel-файл.');
      }
      final dateText =
          '${exportDate.year}-${exportDate.month.toString().padLeft(2, '0')}-${exportDate.day.toString().padLeft(2, '0')}';
      final scopeSuffix = scope == 'all' ? '' : '_$scope';
      final file = File(
        '${Directory.systemTemp.path}/lerua_zakup_calendar_$dateText$scopeSuffix.xlsx',
      );
      await file.writeAsBytes(bytes, flush: true);
      await Share.shareXFiles([
        XFile(
          file.path,
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        ),
      ], text: 'Заявки на $dateText');
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось выгрузить Excel: $error')),
        );
      }
    }
  }

  Future<void> _shareSupplierCard(
    Map<String, Object?> card,
    List<Map<String, Object?>> visible,
  ) async {
    final cardId = card['supplier_card_id'] as int;
    final lines = collapseEquivalentSupplierRequestLines(
      card['operation_uid'].toString().startsWith('calendar-split-')
          ? await widget.repository.linesForSupplierCard(cardId)
          : [
              for (final row in visible)
                {...row, 'calendar_date': row['supplier_calendar_date']},
            ],
    );
    if (lines.isEmpty) return;
    final date =
        DateTime.tryParse(lines.first['calendar_date'] as String? ?? '') ??
        _selectedDate;
    final today = DateTime(widget.now.year, widget.now.month, widget.now.day);
    final target = DateTime(date.year, date.month, date.day);
    final dateText = target == today
        ? 'сегодня'
        : target == today.add(const Duration(days: 1))
        ? 'завтра'
        : _dateLabel(date);
    final includeOrganization =
        (lines.first['include_request_organization'] as int? ?? 1) == 1;
    final includeWarehouse =
        (lines.first['include_request_warehouse'] as int? ?? 1) == 1;
    final organization = lines.first['organization_name'] as String?;
    if (includeOrganization &&
        (organization == null || organization.trim().isEmpty)) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Организация поставщику не назначена. Назначьте организацию в карточке поставщика перед отправкой заявки.',
            ),
          ),
        );
      return;
    }
    final warehouseGroups = <String, List<Map<String, Object?>>>{};
    for (final line in lines) {
      final warehouse =
          line['warehouse_name_snapshot'] as String? ?? 'Без склада';
      warehouseGroups.putIfAbsent(warehouse, () => []).add(line);
    }
    final greeting = includeOrganization
        ? 'Здравствуйте.\n\nНа $dateText на $organization\n\n'
        : 'Здравствуйте.\n\nНа $dateText\n\n';
    final message = StringBuffer(greeting);
    if (includeWarehouse) {
      for (final group in warehouseGroups.entries) {
        message.writeln('На ${group.key}');
        for (final line in group.value) {
          final quantity =
              line['calendar_quantity'] ??
              line['display_quantity'] ??
              line['quantity'];
          final unit =
              line['calendar_uom_name_snapshot'] ??
              line['display_uom_name_snapshot'] ??
              line['uom_name_snapshot'] ??
              '';
          message.writeln(
            '${line['product_name_snapshot']} — ${_formatRequestQuantity(quantity)} $unit',
          );
        }
        message.writeln();
      }
    } else {
      for (final line in lines) {
        final quantity =
            line['calendar_quantity'] ??
            line['display_quantity'] ??
            line['quantity'];
        final unit =
            line['calendar_uom_name_snapshot'] ??
            line['display_uom_name_snapshot'] ??
            line['uom_name_snapshot'] ??
            '';
        message.writeln(
          '${line['product_name_snapshot']} — ${_formatRequestQuantity(quantity)} $unit',
        );
      }
    }
    final method = card['preferred_contact_method'] as String? ?? 'share';
    final phone = card['supplier_phone'] as String? ?? '';
    if (method != 'share' && phone.trim().isEmpty) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Сначала укажите номер телефона в карточке поставщика',
            ),
          ),
        );
      return;
    }
    final arguments = <String, Object?>{
      'method': method,
      'phone': phone,
      'message': message.toString().trim(),
    };
    if (method == 'sms') {
      final preferences = await SharedPreferences.getInstance();
      final subscriptionId = preferences.getInt('default_sms_subscription_id');
      final slotIndex = preferences.getInt('default_sms_slot_index');
      if (subscriptionId == null || slotIndex == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Сначала выберите SIM-карту по умолчанию в настройках',
              ),
            ),
          );
        }
        return;
      }
      arguments['subscriptionId'] = subscriptionId;
      arguments['slotIndex'] = slotIndex;
    }
    try {
      await const MethodChannel('lerua_zakup/platform')
          .invokeMethod<bool>('sendSupplierMessage', arguments);
    } on PlatformException catch (error) {
      if (mounted) {
        final errorMessage = switch (error.code) {
          'sms_sim_unavailable' =>
            'Выбранная SIM-карта недоступна. Проверьте SIM-карту в настройках.',
          'sms_sim_not_configured' =>
            'Сначала выберите SIM-карту по умолчанию в настройках.',
          'sms_permission_denied' =>
            'Нет доступа к SIM-картам. Повторно выберите SIM в настройках.',
          _ => 'Не удалось открыть приложение SMS',
        };
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errorMessage)));
      }
    }
  }

  Future<void> _splitSupplierCard(
    Map<String, Object?> card,
    List<Map<String, Object?>> lines,
  ) async {
    final supplierId = card['supplier_id'] as int?;
    final date = DateTime.tryParse(
      card['supplier_calendar_date']?.toString() ?? '',
    );
    if (supplierId == null ||
        date == null ||
        lines.isEmpty ||
        !lines.every(_canEditRequestLine))
      return;
    final selected = await showDialog<Map<int, double>>(
      context: context,
      builder: (_) => SupplierInvoiceSplitDialog(lines: lines),
    );
    if (selected == null || !mounted) return;
    try {
      await widget.repository.splitSupplierInvoice(
        supplierId: supplierId,
        date: date,
        groupLineIds: lines.map((l) => l['line_id'] as int).toList(),
        selectedDisplayQuantities: selected,
        expectedDisplayQuantities: {
          for (final line in lines)
            line['line_id'] as int: SupplierInvoiceSplitDialog.displayQuantity(
              line,
            ),
        },
        expectedLines: lines,
      );
      if (!mounted) return;
      setState(() {
        _selectedLineIds.clear();
        _selectedSupplierCardIds.clear();
      });
      await _reloadOperations();
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Созданы две отдельные заявки для накладных. Ничего не отправлено.',
            ),
          ),
        );
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось разделить заявку: $error')),
        );
    }
  }

  bool _isPhysicalInvoiceUid(Object? value) =>
      value?.toString().startsWith('physical-invoice-') == true;
  bool _isReceiptLocked(Map<String, Object?> line) =>
      line['receipt_task_uid'] != null ||
      line['receipt_status'] == 'uncertain' ||
      line['receipt_status'] == 'accepted' ||
      line['receipt_moysklad_id'] != null;
  final Set<String> _invoiceActionRunning = {};

  Future<void> _openInvoiceStatus(String uid) async {
    final references = widget.referenceRepository;
    if (references == null || !_invoiceActionRunning.add(uid)) return;
    try {
      while (mounted) {
        final snapshot = await references.supplierInvoiceStatus(uid);
        if (!mounted) return;
        if (snapshot == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('План накладной не найден. Проверьте очередь API.'),
            ),
          );
          return;
        }
        final steps = (snapshot['steps'] as List? ?? const [])
            .whereType<Map>()
            .toList();
        final next = steps
            .where((step) => step['state'] != 'succeeded')
            .firstOrNull;
        final state = next?['state']?.toString();
        final action = await showDialog<String>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 16,
            ),
            title: const Text('Статус накладной'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Документы: ${snapshot['accepted_documents']} из ${snapshot['total_documents']}',
                ),
                const SizedBox(height: 8),
                for (final step in steps) ...[
                  Text(
                    '${step['kind'] == 'supply' ? 'Приёмка' : 'Перемещение'}: ${step['destination'] ?? ''}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(switch (step['state']) {
                    'succeeded' => 'Подтверждён',
                    'failed' => 'Отклонён',
                    'cancelled' => 'Не отправлен',
                    'abandoned' => 'Отменён до создания',
                    'uncertain' => 'Нужна сверка',
                    'running' => 'Отправляется',
                    'pending' => 'В очереди',
                    _ => 'Ожидает предыдущий шаг',
                  }),
                  if (step['error_message'] != null ||
                      step['error_code'] != null)
                    Text(
                      (step['error_message'] ?? step['error_code']).toString(),
                      style: TextStyle(
                        color: Theme.of(dialogContext).colorScheme.error,
                        fontSize: 13,
                      ),
                    ),
                  if (step['external_code']?.toString().isNotEmpty == true)
                    Row(
                      children: [
                        Expanded(
                          child: SelectableText(
                            'Внешний код: ${step['external_code']}',
                            style: Theme.of(dialogContext).textTheme.bodySmall,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Копировать внешний код',
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(
                                text: step['external_code'].toString(),
                              ),
                            );
                            if (dialogContext.mounted)
                              ScaffoldMessenger.of(dialogContext).showSnackBar(
                                const SnackBar(
                                  content: Text('Внешний код скопирован'),
                                ),
                              );
                          },
                          icon: const Icon(Icons.copy, size: 18),
                        ),
                      ],
                    ),
                  if (step['remote_id'] != null)
                    Text(
                      'ID: ${step['remote_id']}',
                      style: Theme.of(dialogContext).textTheme.bodySmall,
                    ),
                  const Divider(),
                ],
                if (state == 'uncertain')
                  const Text(
                    'Проверьте точный внешний код. Повторная отправка неопределённого документа запрещена.',
                  ),
                if (state == 'failed' || state == 'cancelled')
                  const Text(
                    'Созданные документы не будут повторяться. Можно повторить только этот неуспешный шаг.',
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, 'close'),
                child: const Text('Закрыть'),
              ),
              if (state == 'pending' ||
                  state == 'running' ||
                  state == 'planned')
                OutlinedButton(
                  onPressed: () => Navigator.pop(dialogContext, 'refresh'),
                  child: const Text('Обновить статус'),
                ),
              if (state == 'uncertain')
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, 'reconcile'),
                  child: const Text('Сверить в МС'),
                ),
              if (snapshot['can_abandon'] == true)
                OutlinedButton(
                  onPressed: () => Navigator.pop(dialogContext, 'abandon'),
                  child: const Text('Вернуть к редактированию'),
                ),
              if (state == 'failed' || state == 'cancelled')
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, 'retry'),
                  child: const Text('Повторить шаг'),
                ),
            ],
          ),
        );
        if (!mounted || action == null || action == 'close') break;
        if (action == 'abandon') {
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('Вернуть накладную к редактированию?'),
              content: const Text(
                'По подтверждённым данным ни один документ не создан. Текущий план будет отменён, исходные позиции снова доступны для проверки.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('Вернуть'),
                ),
              ],
            ),
          );
          if (confirmed != true || !mounted) continue;
          await references.abandonSupplierInvoice(uid);
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Накладная возвращена к редактированию'),
              ),
            );
          break;
        } else if (action == 'retry') {
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('Повторить только этот шаг?'),
              content: const Text(
                'Приёмка и остальные подтверждённые документы не будут созданы повторно.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('Повторить'),
                ),
              ],
            ),
          );
          if (confirmed != true || !mounted) continue;
          await references.retrySupplierInvoiceStep(uid);
        } else if (action == 'reconcile') {
          final result = await references.reconcileSupplierInvoiceStep(uid);
          final message =
              result['reconciliation_message'] ?? result['reconcile_message'];
          if (message != null && mounted)
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(message.toString())));
        }
        if (!mounted) return;
        await _reloadOperations();
      }
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось проверить накладную: $error')),
        );
    } finally {
      _invoiceActionRunning.remove(uid);
      if (mounted) await _reloadOperations();
    }
  }

  Future<void> _openReceivingScreen(List<Map<String, Object?>> lines) async {
    final references = widget.referenceRepository;
    if (references == null || lines.isEmpty) return;
    if (lines.any(_isReceiptLocked)) {
      final uid = lines
          .map((l) => l['receipt_task_uid'])
          .where(_isPhysicalInvoiceUid)
          .firstOrNull;
      if (uid != null) {
        await _openInvoiceStatus(uid.toString());
        return;
      }
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'По этой записи уже отправлялась приёмка. Проверьте её результат в очереди API.',
            ),
          ),
        );
      return;
    }
    final eligible = lines
        .where(_canEditRequestLine)
        .map((line) => {...line, 'id': line['line_id']})
        .toList();
    if (eligible.isEmpty) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReceiveGoodsScreen(
          lines: eligible,
          onConfirm: references.createSupplierReceipts,
          onUnitModeChanged: references.updateReceiptUnitMode,
          referenceRepository: references,
        ),
      ),
    );
    await _reloadOperations();
  }

  Future<void> _openCalendarProduct(Map<String, Object?> line) async {
    final references = widget.referenceRepository;
    if (references == null) return;
    await openProductDetails(context, references, line['product_id']);
    await _reloadOperations();
  }

  Future<void> _openCalendarSupplier(Map<String, Object?> line) async {
    final references = widget.referenceRepository;
    if (references == null) return;
    await openSupplierDetails(context, references, line['supplier_id']);
    await _reloadOperations();
  }

  bool _canEditRequestLine(Map<String, Object?> line) =>
      (line['operation_type'] == 'purchase' ||
          line['operation_type'] == 'order') &&
      line['received_at'] == null &&
      line['receipt_status'] != 'accepted' &&
      line['receipt_status'] != 'uncertain' &&
      line['receipt_task_uid'] == null &&
      line['receipt_moysklad_id'] == null;

  bool _quantityLocked(Map<String, Object?> line) =>
      !_canEditRequestLine(line) ||
      line['receipt_status'] != 'not_accepted' ||
      line['receipt_quantity'] != null ||
      line['receipt_amount'] != null;

  bool _canEditQuantity(
    Map<String, Object?> line,
    List<Map<String, Object?>> visibleLines,
  ) {
    if (_quantityLocked(line) || _selectedSupplierCardIds.isNotEmpty)
      return false;
    final physicalGroup = physicalInvoiceGroupId(
      line['operation_uid']?.toString(),
    );
    return physicalGroup == null ||
        !visibleLines.any(
          (sibling) =>
              physicalInvoiceGroupId(sibling['operation_uid']?.toString()) ==
                  physicalGroup &&
              _quantityLocked(sibling),
        );
  }

  Future<void> _editRequestQuantity(Map<String, Object?> line) async {
    if (_editingLines || _quantityLocked(line)) return;
    final snapshot = Map<String, Object?>.unmodifiable(line);
    final date = _selectedDate;
    final sent =
        snapshot['request_status'] != null &&
        snapshot['request_status'] != 'not_sent';
    setState(() => _editingLines = true);
    try {
      final quantity = await showDialog<double>(
        context: context,
        builder: (_) => _RequestQuantityDialog(line: snapshot, sent: sent),
      );
      if (quantity == null || !mounted) return;
      await widget.repository.changeRequestLineQuantity(
        expectedLine: snapshot,
        displayQuantity: quantity,
        expectedDate: date,
        acknowledgeSent: sent,
      );
      if (!mounted) return;
      await _reloadOperations();
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              sent
                  ? 'Количество сохранено. Сообщите поставщику об изменении вручную.'
                  : 'Количество сохранено.',
            ),
          ),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось изменить количество: $error')),
      );
      await _reloadOperations();
    } finally {
      if (mounted) setState(() => _editingLines = false);
    }
  }

  void _toggleLineSelection(int lineId) => setState(() {
    _selectedSupplierCardIds.clear();
    if (!_selectedLineIds.add(lineId)) _selectedLineIds.remove(lineId);
  });

  Future<void> _editRequestLines(Set<int> lineIds, String action) async {
    if (_editingLines) return;
    setState(() => _editingLines = true);
    final sourceDate = _selectedDate;
    try {
      DateTime? date;
      int? supplierId;
      if (action == 'delete') {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(
              lineIds.length == 1
                  ? 'Удалить товар из записи?'
                  : 'Удалить выбранные товары из заявок?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Удалить'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
      } else if (action == 'date') {
        date = await _pickCalendarDate(sourceDate);
        if (date == null) return;
      } else {
        final references = widget.referenceRepository;
        if (references == null) return;
        final chosen = await showDialog<Map<String, dynamic>>(
          context: context,
          builder: (_) => SupplierPickerDialog(
            repository: references,
            showLocalSuppliers: true,
          ),
        );
        if (chosen == null) return;
        supplierId = chosen['_local_id'] as int?;
        if (supplierId == null) {
          await references.openSupplierCard(chosen);
          final saved = await references.supplierByMoyskladId(
            chosen['id'].toString(),
          );
          supplierId = saved?['id'] as int?;
        }
        if (supplierId == null) throw StateError('Поставщик не найден.');
      }
      if (!mounted) return;
      await widget.repository.changeRequestLines(
        lineIds,
        date: date,
        supplierId: supplierId,
        expectedDate: sourceDate,
      );
      if (!mounted) return;
      setState(() => _selectedLineIds.removeAll(lineIds));
      if (date != null && !CalendarDate.sameDay(date, _selectedDate)) {
        _selectDate(date);
      } else {
        await _reloadOperations();
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось изменить товары заявки: $error')),
      );
    } finally {
      if (mounted) setState(() => _editingLines = false);
    }
  }

  Widget _lineSelectionBar() => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Выбрано товаров: ${_selectedLineIds.length}'),
          TextButton(
            onPressed: _editingLines
                ? null
                : () => _editRequestLines({..._selectedLineIds}, 'date'),
            child: const Text('Изменить дату'),
          ),
          TextButton(
            onPressed: _editingLines || widget.referenceRepository == null
                ? null
                : () => _editRequestLines({..._selectedLineIds}, 'supplier'),
            child: const Text('Сменить поставщика'),
          ),
          TextButton(
            onPressed: _editingLines
                ? null
                : () => _editRequestLines({..._selectedLineIds}, 'delete'),
            child: const Text('Удалить'),
          ),
          IconButton(
            tooltip: 'Снять выбор товаров',
            onPressed: _editingLines
                ? null
                : () => setState(_selectedLineIds.clear),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    ),
  );

  @override
  void dispose() {
    _restoredSelectedDate.dispose();
    _restoredVisibleMonth.dispose();
    _restoredShowMonth.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _showMonth
        ? CalendarDate.monthGrid(_visibleMonth.year, _visibleMonth.month)
        : [CalendarDate.weekDays(_selectedDate)];
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Назад',
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            _showMonth
                ? CalendarDate.monthTitle(
                    _visibleMonth.year,
                    _visibleMonth.month,
                    currentYear: widget.now.year,
                  )
                : _weekTitle(CalendarDate.weekDays(_selectedDate)),
          ),
        ),
        centerTitle: true,
        actions: [
          IconButton(
            key: const ValueKey('calendar-view-toggle'),
            tooltip: _showMonth ? 'Показать неделю' : 'Показать месяц',
            onPressed: _toggleCalendarView,
            icon: Icon(_showMonth ? Icons.view_week : Icons.calendar_month),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: _CalendarWeekdays(colors: colors),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                key: ValueKey(
                  _showMonth ? 'calendar-month-grid' : 'calendar-week-grid',
                ),
                onHorizontalDragStart: (_) => _horizontalDrag = 0,
                onHorizontalDragUpdate: (details) =>
                    _horizontalDrag += details.delta.dx,
                onHorizontalDragEnd: (_) {
                  if (_horizontalDrag.abs() >= 50) {
                    final direction = _horizontalDrag < 0 ? 1 : -1;
                    if (_showMonth) {
                      _changeMonth(direction);
                    } else {
                      _changeWeek(direction);
                    }
                  }
                  _horizontalDrag = 0;
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var rowIndex = 0; rowIndex < rows.length; rowIndex++)
                        Row(
                          key: ValueKey('calendar-week-row-$rowIndex'),
                          children: [
                            for (final day in rows[rowIndex])
                              Expanded(
                                child: _CalendarDay(
                                  date: day,
                                  selectedDate: _selectedDate,
                                  today: CalendarDate.today(widget.now),
                                  visibleMonth: _visibleMonth,
                                  dimOutsideMonth: _showMonth,
                                  onTap: () => _selectDate(day),
                                ),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const Divider(height: 1),
            if (_selectedLineIds.isNotEmpty) _lineSelectionBar(),
            Expanded(
              child: FutureBuilder<List<Map<String, Object?>>>(
                key: ValueKey(_selectedDate),
                future: _operations,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done &&
                      !snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return ScreenNotice(
                      title: 'Не удалось загрузить календарь',
                      description: 'Записи не изменены. Повторите загрузку.',
                      icon: Icons.error_outline,
                      onRetry: _reloadOperations,
                    );
                  }
                  final allLines =
                      snapshot.data ?? const <Map<String, Object?>>[];
                  final pendingLines = allLines
                      .where((line) => line['received_at'] == null)
                      .toList();
                  final receivedLines = allLines
                      .where((line) => line['received_at'] != null)
                      .toList();
                  final groups = <String, List<Map<String, Object?>>>{};
                  final transferGroups = <String, List<Map<String, Object?>>>{};
                  for (final line in pendingLines) {
                    if (line['operation_type'] == 'transfer') {
                      final transferKey = line['operation_id'].toString();
                      transferGroups
                          .putIfAbsent(transferKey, () => [])
                          .add(line);
                    } else {
                      final operationUid =
                          line['operation_uid']?.toString() ?? '';
                      final physicalGroupId = physicalInvoiceGroupId(
                        operationUid,
                      );
                      final splitCardKey = physicalGroupId != null
                          ? ':invoice-$physicalGroupId'
                          : operationUid.startsWith('calendar-split-')
                          ? ':${line['operation_id']}'
                          : '';
                      final cardKey =
                          '${line['supplier_id']}:${line['supplier_calendar_date']}$splitCardKey';
                      groups.putIfAbsent(cardKey, () => []).add(line);
                    }
                  }
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 16),
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final enlarged =
                                MediaQuery.textScalerOf(context).scale(14) > 17;
                            final fullDate = _dateLabel(_selectedDate);
                            final heading = Tooltip(
                              message: 'План на $fullDate',
                              child: Text(
                                !enlarged && constraints.maxWidth < 380
                                    ? 'План на ${fullDate.substring(0, 5)}'
                                    : 'План на $fullDate',
                                softWrap: true,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            );
                            final export = SizedBox(
                              width: 48,
                              height: 48,
                              child: PopupMenuButton<String>(
                                key: const ValueKey('calendar-export-excel'),
                                tooltip: 'Выгрузить выбранную дату в Excel',
                                padding: EdgeInsets.zero,
                                onSelected: _exportSelectedDateToExcel,
                                icon: const Icon(Icons.file_download_outlined),
                                itemBuilder: (context) => const [
                                  PopupMenuItem(
                                    value: 'all',
                                    child: Text('Всё'),
                                  ),
                                  PopupMenuItem(
                                    value: 'order',
                                    child: Text('Только заказы'),
                                  ),
                                  PopupMenuItem(
                                    value: 'purchase',
                                    child: Text('Только закупка'),
                                  ),
                                ],
                              ),
                            );
                            final add = FilledButton.icon(
                              key: const ValueKey('calendar-add-request'),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              onPressed: widget.referenceRepository == null
                                  ? null
                                  : _addQuickRequest,
                              icon: const Icon(Icons.add, size: 18),
                              label: const Text('Добавить заявку'),
                            );
                            if (enlarged) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  heading,
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      export,
                                      const SizedBox(width: 6),
                                      Expanded(child: add),
                                    ],
                                  ),
                                ],
                              );
                            }
                            return Row(
                              children: [
                                Expanded(child: heading),
                                export,
                                const SizedBox(width: 4),
                                Expanded(flex: 2, child: add),
                              ],
                            );
                          },
                        ),
                      ),
                      if (_selectedSupplierCardIds.isNotEmpty)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  'Выбрано записей: ${_selectedSupplierCardIds.length}',
                                ),
                                TextButton(
                                  onPressed: () => setState(
                                    () => _selectedSupplierCardIds.clear(),
                                  ),
                                  child: const Text('Отмена'),
                                ),
                                FilledButton.icon(
                                  onPressed: _selectedSupplierCardIds.length < 2
                                      ? null
                                      : _mergeSelectedSupplierCards,
                                  icon: const Icon(Icons.merge_type),
                                  label: const Text('Объединить'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (groups.isEmpty &&
                          transferGroups.isEmpty &&
                          receivedLines.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(20),
                          child: Center(
                            child: Text(
                              'Нет операций за этот день',
                              style: TextStyle(color: colors.onSurfaceVariant),
                            ),
                          ),
                        ),
                      if (allLines.any(
                            (line) => line['operation_type'] == 'purchase',
                          ) ||
                          allLines.any(
                            (line) => line['operation_type'] == 'order',
                          ))
                        _CalendarTotals(
                          lines: allLines
                              .where(
                                (line) =>
                                    line['operation_type'] == 'purchase' ||
                                    line['operation_type'] == 'order',
                              )
                              .toList(),
                        ),
                      for (final entry in transferGroups.entries)
                        Builder(
                          builder: (context) {
                            final transferLines = entry.value;
                            final first = transferLines.first;
                            final destination = _calendarTransferDestination(
                              first,
                            );
                            final organization =
                                first['organization_name'] as String? ?? '';
                            final sourceGroups =
                                <String, List<Map<String, Object?>>>{};
                            for (final line in transferLines) {
                              final sourceKey =
                                  '${line['warehouse_id'] ?? 'none'}:${line['warehouse_name_snapshot'] ?? 'Склад-источник не указан'}';
                              sourceGroups
                                  .putIfAbsent(sourceKey, () => [])
                                  .add(line);
                            }
                            return Card(
                              clipBehavior: Clip.antiAlias,
                              child: ExpansionTile(
                                dense: true,
                                visualDensity: VisualDensity.compact,
                                tilePadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                initiallyExpanded: false,
                                leading: const Icon(Icons.swap_horiz),
                                title: Text('Перемещение → $destination'),
                                subtitle: Text(
                                  '${transferLines.length} ${_positionWord(transferLines.length)} • ${_dateLabel(DateTime.tryParse(first['calendar_date'] as String? ?? '') ?? _selectedDate)}'
                                  '${organization.isEmpty ? '' : ' • $organization'}',
                                ),
                                children: [
                                  for (final source in sourceGroups.entries)
                                    ExpansionTile(
                                      shape: Border(
                                        bottom: BorderSide(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .outlineVariant,
                                        ),
                                      ),
                                      collapsedShape: Border(
                                        bottom: BorderSide(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .outlineVariant,
                                        ),
                                      ),
                                      backgroundColor: Colors.transparent,
                                      collapsedBackgroundColor:
                                          Colors.transparent,
                                      childrenPadding: EdgeInsets.zero,
                                      tilePadding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                      title: Text(
                                        source.value.first['warehouse_name_snapshot']
                                                as String? ??
                                            'Склад-источник не указан',
                                      ),
                                      subtitle: Text(
                                        '${source.value.length} ${_positionWord(source.value.length)}',
                                      ),
                                      children: [
                                        for (final line in source.value)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              bottom: 8,
                                            ),
                                            child: ListTile(
                                              shape: Border(
                                                bottom: BorderSide(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .outlineVariant,
                                                ),
                                              ),
                                              tileColor: Colors.transparent,
                                              minTileHeight: 48,
                                              onTap:
                                                  widget.referenceRepository ==
                                                      null
                                                  ? null
                                                  : () => _openCalendarProduct(
                                                      line,
                                                    ),
                                              dense: true,
                                              title: Text(
                                                (line['product_name'] ??
                                                        line['product_name_snapshot'])
                                                    as String,
                                              ),
                                              subtitle: Text(
                                                _quantityLabel(
                                                  line['calendar_quantity'],
                                                  line['calendar_uom_name_snapshot'],
                                                ),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                      for (final entry in groups.entries)
                        Builder(
                          builder: (context) {
                            final supplierLines = entry.value;
                            final card = supplierLines.firstWhere(
                              (l) => l['request_status'] == 'not_sent',
                              orElse: () => supplierLines.first,
                            );
                            final hasSupplierCard =
                                card['supplier_card_id'] is int;
                            final supplierName =
                                (card['supplier_name'] ??
                                        card['supplier_name_snapshot'])
                                    as String? ??
                                'Без поставщика';
                            final cardDate =
                                DateTime.tryParse(
                                  card['supplier_calendar_date']?.toString() ??
                                      '',
                                ) ??
                                _selectedDate;
                            final receiptLocked = supplierLines.any(
                              _isReceiptLocked,
                            );
                            final physicalGroup = physicalInvoiceGroupId(
                              card['operation_uid']?.toString(),
                            );

                            final physicalUids = supplierLines
                                .map((l) => l['receipt_task_uid'])
                                .where(_isPhysicalInvoiceUid)
                                .map((v) => v.toString())
                                .toSet();
                            final canReceive =
                                hasSupplierCard &&
                                !receiptLocked &&
                                supplierLines.every(_canEditRequestLine);
                            final phone = card['supplier_phone']?.toString();
                            final canCall =
                                phone != null && phone.trim().isNotEmpty;
                            final canOpenSupplier =
                                widget.referenceRepository != null &&
                                card['supplier_id'] is int;
                            final estimatedCost = _supplierEstimatedCost(
                              supplierLines,
                            );
                            final productsCount = supplierLines
                                .map(
                                  (line) =>
                                      line['product_moysklad_id_snapshot'],
                                )
                                .toSet()
                                .length;
                            final warehouses =
                                <String, List<Map<String, Object?>>>{};
                            for (final line in supplierLines) {
                              final warehouseKey =
                                  '${line['warehouse_id'] ?? 'none'}:${line['warehouse_name_snapshot'] ?? 'Без склада'}';
                              warehouses
                                  .putIfAbsent(warehouseKey, () => [])
                                  .add(line);
                            }
                            final statusLabel =
                                switch (card['request_status']) {
                                  'confirmed' => 'Подтверждена',
                                  'not_confirmed' => 'Не подтверждена',
                                  _ => 'Не отправлена',
                                };
                            final statusColor =
                                switch (card['request_status']) {
                                  'confirmed' => Colors.green,
                                  'not_confirmed' => Colors.amber,
                                  _ => Colors.red,
                                };
                            final statusControl =
                                hasSupplierCard && !receiptLocked
                                ? PopupMenuButton<String>(
                                    tooltip: 'Изменить статус заявки',
                                    onSelected: (value) =>
                                        _changeSupplierCardStatus(
                                          card['supplier_card_id'] as int,
                                          value,
                                        ),
                                    itemBuilder: (context) => const [
                                      PopupMenuItem(
                                        value: 'not_sent',
                                        child: Text('Не отправлена'),
                                      ),
                                      PopupMenuItem(
                                        value: 'not_confirmed',
                                        child: Text('Не подтверждена'),
                                      ),
                                      PopupMenuItem(
                                        value: 'confirmed',
                                        child: Text('Подтверждена'),
                                      ),
                                    ],
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        minHeight: 44,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          CircleAvatar(
                                            radius: 5,
                                            backgroundColor: statusColor,
                                          ),
                                          const SizedBox(width: 6),
                                          Flexible(
                                            child: Text(
                                              statusLabel,
                                              softWrap: true,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodySmall
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                            ),
                                          ),
                                          const Icon(
                                            Icons.arrow_drop_down,
                                            size: 18,
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                : null;
                            return Card(
                              clipBehavior: Clip.antiAlias,
                              child: ExpansionTile(
                                key: PageStorageKey('request-${entry.key}'),
                                initiallyExpanded: false,
                                tilePadding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (hasSupplierCard)
                                      PopupMenuButton<String>(
                                        tooltip: 'Действия с записью',
                                        onSelected: (action) {
                                          if (action == 'share') {
                                            _shareSupplierCard(
                                              card,
                                              supplierLines,
                                            );
                                          }
                                          if (action == 'call')
                                            _callSupplier(phone);
                                          if (action == 'supplier')
                                            _openCalendarSupplier(card);
                                          if (action == 'split') {
                                            _splitSupplierCard(
                                              card,
                                              supplierLines,
                                            );
                                          }
                                          if (action == 'delete')
                                            _deleteSupplierCard(
                                              card['supplier_card_id'] as int,
                                              supplierLines,
                                            );
                                          if (action == 'select')
                                            _toggleSupplierCardSelection(
                                              card['supplier_card_id'] as int,
                                            );
                                        },
                                        itemBuilder: (context) => [
                                          if (canCall)
                                            const PopupMenuItem(
                                              value: 'call',
                                              child: Text(
                                                'Позвонить поставщику',
                                              ),
                                            ),
                                          if (!receiptLocked)
                                            const PopupMenuItem(
                                              value: 'share',
                                              child: Text('Поделиться заявкой'),
                                            ),
                                          if (canOpenSupplier)
                                            const PopupMenuItem(
                                              value: 'supplier',
                                              child: Text(
                                                'Карточка поставщика',
                                              ),
                                            ),
                                          if (!receiptLocked &&
                                              physicalGroup == null)
                                            const PopupMenuItem(
                                              value: 'select',
                                              child: Text(
                                                'Выбрать для объединения',
                                              ),
                                            ),
                                          if (canReceive)
                                            const PopupMenuItem(
                                              value: 'split',
                                              child: Text('Разделить заявку'),
                                            ),
                                          if (!receiptLocked)
                                            const PopupMenuItem(
                                              value: 'delete',
                                              child: Text(
                                                'Удалить запись поставщика',
                                              ),
                                            ),
                                        ],
                                      ),
                                    const Icon(Icons.expand_more),
                                  ],
                                ),
                                title: GestureDetector(
                                  onLongPress:
                                      hasSupplierCard &&
                                          !receiptLocked &&
                                          physicalGroup == null
                                      ? () => _toggleSupplierCardSelection(
                                          card['supplier_card_id'] as int,
                                        )
                                      : null,
                                  child: Row(
                                    children: [
                                      if (hasSupplierCard &&
                                          !receiptLocked &&
                                          physicalGroup == null &&
                                          _selectedSupplierCardIds.isNotEmpty)
                                        Checkbox(
                                          value: _selectedSupplierCardIds
                                              .contains(
                                                card['supplier_card_id'],
                                              ),
                                          onChanged: (_) =>
                                              _toggleSupplierCardSelection(
                                                card['supplier_card_id'] as int,
                                              ),
                                          visualDensity: VisualDensity.compact,
                                        ),
                                      Expanded(
                                        child: Align(
                                          alignment: Alignment.centerLeft,
                                          child: InkWell(
                                            onTap: canOpenSupplier
                                                ? () => _openCalendarSupplier(
                                                    card,
                                                  )
                                                : null,
                                            child: Text(
                                              supplierName,
                                              softWrap: true,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 2,
                                      children: [
                                        Text(
                                          '$productsCount ${_positionWord(productsCount)}',
                                        ),
                                        Text(
                                          '${warehouses.length} ${_warehouseWord(warehouses.length)}',
                                        ),
                                        Text(
                                          estimatedCost == null
                                              ? 'нет оценки'
                                              : '~${moneyDisplay(_formatMoney(estimatedCost))} ₽',
                                        ),
                                      ],
                                    ),
                                    if (physicalGroup != null)
                                      const Text(
                                        'Отдельная накладная',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    if (receiptLocked)
                                      Text(
                                        physicalUids.isNotEmpty &&
                                                supplierLines.any(
                                                  (line) =>
                                                      line['receipt_moysklad_id'] !=
                                                      null,
                                                )
                                            ? 'Приёмка создана · перемещения не завершены'
                                            : 'Приёмка в очереди или на сверке',
                                        style: TextStyle(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .error,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    if (statusControl != null) statusControl,
                                  ],
                                ),
                                children: [
                                  if (!hasSupplierCard)
                                    const Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        16,
                                        0,
                                        16,
                                        8,
                                      ),
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          'Поставщик не назначен. Назначьте его товару, чтобы отправить заявку и принять поставку.',
                                        ),
                                      ),
                                    ),
                                  if (receiptLocked)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        12,
                                        0,
                                        12,
                                        8,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          for (final uid in physicalUids)
                                            OutlinedButton.icon(
                                              onPressed:
                                                  widget.referenceRepository ==
                                                      null
                                                  ? null
                                                  : () =>
                                                        _openInvoiceStatus(uid),
                                              icon: const Icon(Icons.sync),
                                              label: const Text(
                                                'Статус накладной',
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      12,
                                      0,
                                      12,
                                      8,
                                    ),
                                    child: Row(
                                      children: [
                                        Tooltip(
                                          message: 'Изменить дату поставки',
                                          child: TextButton(
                                            key: ValueKey(
                                              'request-date-${card['supplier_card_id']}',
                                            ),
                                            onPressed:
                                                hasSupplierCard &&
                                                    !receiptLocked
                                                ? () => _changeSupplierCardDate(
                                                    card['supplier_card_id']
                                                        as int,
                                                    cardDate,
                                                  )
                                                : null,
                                            child: Text(
                                              '${cardDate.day.toString().padLeft(2, '0')}.${cardDate.month.toString().padLeft(2, '0')}',
                                            ),
                                          ),
                                        ),
                                        if (canReceive) ...[
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: FilledButton.icon(
                                              onPressed: () =>
                                                  _openReceivingScreen(
                                                    supplierLines,
                                                  ),
                                              icon: const Icon(
                                                Icons.inventory_2,
                                              ),
                                              label: const Text(
                                                'Принять запись',
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  for (final warehouse in warehouses.entries)
                                    ExpansionTile(
                                      shape: Border(
                                        bottom: BorderSide(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .outlineVariant,
                                        ),
                                      ),
                                      collapsedShape: Border(
                                        bottom: BorderSide(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .outlineVariant,
                                        ),
                                      ),
                                      backgroundColor: Colors.transparent,
                                      collapsedBackgroundColor:
                                          Colors.transparent,
                                      childrenPadding: EdgeInsets.zero,
                                      key: PageStorageKey(
                                        'request-${entry.key}-${warehouse.key}',
                                      ),
                                      dense: true,
                                      visualDensity: VisualDensity.compact,
                                      tilePadding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                      title: Text(
                                        warehouse
                                                    .value
                                                    .first['warehouse_name_snapshot']
                                                as String? ??
                                            'Без склада',
                                      ),
                                      subtitle: Text(
                                        '${warehouse.value.length} ${_positionWord(warehouse.value.length)}',
                                      ),
                                      children: [
                                        const SizedBox(height: 6),
                                        for (final line in warehouse.value)
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                              vertical: 1,
                                            ),
                                            child: ListTile(
                                              shape: Border(
                                                bottom: BorderSide(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .outlineVariant,
                                                ),
                                              ),
                                              tileColor: Colors.transparent,
                                              minTileHeight: 48,
                                              key: ValueKey(
                                                'request-line-${line['line_id']}',
                                              ),
                                              selected: _selectedLineIds
                                                  .contains(line['line_id']),
                                              onTap: _selectedLineIds.isEmpty
                                                  ? (widget.referenceRepository !=
                                                            null
                                                        ? () =>
                                                              _openCalendarProduct(
                                                                line,
                                                              )
                                                        : null)
                                                  : (!receiptLocked &&
                                                            _canEditRequestLine(
                                                              line,
                                                            ) &&
                                                            !_editingLines
                                                        ? () =>
                                                              _toggleLineSelection(
                                                                line['line_id']
                                                                    as int,
                                                              )
                                                        : null),
                                              onLongPress:
                                                  !receiptLocked &&
                                                      _canEditRequestLine(
                                                        line,
                                                      ) &&
                                                      !_editingLines
                                                  ? () => _toggleLineSelection(
                                                      line['line_id'] as int,
                                                    )
                                                  : null,
                                              dense: true,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              minVerticalPadding: 0,
                                              contentPadding:
                                                  const EdgeInsets.only(
                                                    left: 12,
                                                  ),
                                              title: Row(
                                                children: [
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Text(
                                                          (line['product_name'] ??
                                                                  line['product_name_snapshot'])
                                                              as String,
                                                        ),
                                                        Text(
                                                          _quantityLabel(
                                                            line['calendar_quantity'] ??
                                                                line['display_quantity'] ??
                                                                line['quantity'],
                                                            line['calendar_uom_name_snapshot'] ??
                                                                line['display_uom_name_snapshot'] ??
                                                                line['uom_name_snapshot'],
                                                          ),
                                                          style:
                                                              Theme.of(context)
                                                                  .textTheme
                                                                  .labelLarge,
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  if (_selectedLineIds
                                                          .isEmpty &&
                                                      !receiptLocked &&
                                                      _canEditRequestLine(line))
                                                    PopupMenuButton<String>(
                                                      tooltip:
                                                          'Действия с товаром',
                                                      padding: EdgeInsets.zero,
                                                      constraints:
                                                          const BoxConstraints(
                                                            minWidth: 40,
                                                            minHeight: 40,
                                                          ),
                                                      enabled: !_editingLines,
                                                      onSelected: (value) {
                                                        if (value ==
                                                            'quantity') {
                                                          _editRequestQuantity(
                                                            line,
                                                          );
                                                        } else {
                                                          _editRequestLines({
                                                            line['line_id']
                                                                as int,
                                                          }, value);
                                                        }
                                                      },
                                                      itemBuilder: (context) => [
                                                        if (_canEditQuantity(
                                                          line,
                                                          allLines,
                                                        ))
                                                          const PopupMenuItem(
                                                            value: 'quantity',
                                                            child: Text(
                                                              'Изменить количество',
                                                            ),
                                                          ),
                                                        const PopupMenuItem(
                                                          value: 'date',
                                                          child: Text(
                                                            'Изменить дату',
                                                          ),
                                                        ),
                                                        if (widget
                                                                .referenceRepository !=
                                                            null)
                                                          const PopupMenuItem(
                                                            value: 'supplier',
                                                            child: Text(
                                                              'Сменить поставщика',
                                                            ),
                                                          ),
                                                        const PopupMenuItem(
                                                          value: 'delete',
                                                          child: Text(
                                                            'Удалить товар из записи',
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                ],
                                              ),
                                              trailing:
                                                  line['receipt_status'] ==
                                                      'accepted'
                                                  ? const Icon(
                                                      Icons.check_circle,
                                                      color: Colors.green,
                                                      size: 20,
                                                    )
                                                  : line['receipt_status'] ==
                                                        'uncertain'
                                                  ? const Icon(
                                                      Icons.help_outline,
                                                      color: Colors.orange,
                                                      size: 20,
                                                    )
                                                  : null,
                                            ),
                                          ),
                                      ],
                                    ),
                                ],
                              ),
                            );
                          },
                        ),

                      if (receivedLines.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.fromLTRB(4, 16, 4, 8),
                          child: Text(
                            'Принято',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        for (final receivedGroup in _groupReceivedLines(
                          receivedLines,
                        ).entries)
                          Card(
                            clipBehavior: Clip.antiAlias,
                            child: ExpansionTile(
                              key: PageStorageKey(
                                'received-${receivedGroup.key}',
                              ),
                              initiallyExpanded: false,
                              leading: const Icon(
                                Icons.check_circle,
                                color: Colors.green,
                              ),
                              title: ReferenceCardLink(
                                receivedGroup
                                            .value
                                            .first['supplier_name_snapshot']
                                        as String? ??
                                    'Без контрагента',
                                onTap:
                                    widget.referenceRepository == null ||
                                        receivedGroup
                                                .value
                                                .first['supplier_id'] ==
                                            null
                                    ? null
                                    : () => _openCalendarSupplier(
                                        receivedGroup.value.first,
                                      ),
                              ),
                              subtitle: Text(
                                '${receivedGroup.value.length} принятых товаров',
                              ),
                              children: [
                                if (_isPhysicalInvoiceUid(
                                      receivedGroup
                                          .value
                                          .first['receipt_task_uid'],
                                    ) &&
                                    widget.referenceRepository != null)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 4,
                                    ),
                                    child: OutlinedButton.icon(
                                      onPressed: () => _openInvoiceStatus(
                                        receivedGroup
                                            .value
                                            .first['receipt_task_uid']
                                            .toString(),
                                      ),
                                      icon: const Icon(Icons.receipt_long),
                                      label: const Text('Статус накладной'),
                                    ),
                                  ),
                                for (final line in receivedGroup.value)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: ListTile(
                                      shape: Border(
                                        bottom: BorderSide(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .outlineVariant,
                                        ),
                                      ),
                                      tileColor: Colors.transparent,
                                      minTileHeight: 48,
                                      onTap: widget.referenceRepository == null
                                          ? null
                                          : () => _openCalendarProduct(line),
                                      dense: true,
                                      leading: const Icon(
                                        Icons.check,
                                        color: Colors.green,
                                        size: 18,
                                      ),
                                      title: Text(
                                        line['product_name_snapshot']
                                                as String? ??
                                            '',
                                      ),
                                      subtitle: Text(
                                        '${_operationLabel(line['operation_type'])} • ${_quantityLabel(line['calendar_quantity'] ?? line['display_quantity'] ?? line['quantity'], line['calendar_uom_name_snapshot'] ?? line['display_uom_name_snapshot'] ?? line['uom_name_snapshot'])}',
                                      ),
                                      trailing:
                                          _isPhysicalInvoiceUid(
                                            line['receipt_task_uid'],
                                          )
                                          ? null
                                          : IconButton(
                                              tooltip: 'Вернуть в непринятые',
                                              icon: const Icon(Icons.undo),
                                              onPressed: () =>
                                                  _restoreAcceptedLine(
                                                    line['line_id'] as int,
                                                  ),
                                            ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickRequestDraft {
  const _QuickRequestDraft({
    required this.warehouseId,
    required this.operationType,
    required this.items,
  });

  final int warehouseId;
  final String operationType;
  final List<Map<String, Object?>> items;
}

class _QuickCalendarRequestDialog extends StatefulWidget {
  const _QuickCalendarRequestDialog({required this.references});

  final ReferenceDataRepository references;

  @override
  State<_QuickCalendarRequestDialog> createState() =>
      _QuickCalendarRequestDialogState();
}

class _QuickCalendarRequestDialogState
    extends State<_QuickCalendarRequestDialog> {
  final _searchController = TextEditingController();
  final _selected = <int, Map<String, Object?>>{};
  final _quantities = <int, String>{};
  List<Map<String, Object?>> _warehouses = [];
  List<Map<String, Object?>> _candidates = [];
  int? _warehouseId;
  String _operationType = 'purchase';
  bool _loadingWarehouses = true;
  bool _searching = false;
  String? _error;
  int _searchGeneration = 0;

  @override
  void initState() {
    super.initState();
    _loadWarehouses();
  }

  Future<void> _loadWarehouses() async {
    try {
      final warehouses = await widget.references.warehouses();
      if (!mounted) return;
      setState(() {
        _warehouses = warehouses;
        _warehouseId = warehouses.isEmpty
            ? null
            : warehouses.first['id'] as int;
        _loadingWarehouses = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingWarehouses = false;
        _error = 'Не удалось загрузить склады: ' + error.toString();
      });
    }
  }

  Future<void> _searchProducts(String value) async {
    final generation = ++_searchGeneration;
    final query = value.trim();
    final warehouseId = _warehouseId;
    if (query.length < 2 || warehouseId == null) {
      if (mounted) {
        setState(() {
          _candidates = [];
          _searching = false;
        });
      }
      return;
    }
    final warehouse = _warehouses.firstWhere((row) => row['id'] == warehouseId);
    final warehouseMoyskladId = warehouse['moysklad_id']?.toString();
    if (warehouseMoyskladId == null || warehouseMoyskladId.isEmpty) {
      setState(() {
        _candidates = [];
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    try {
      final found = await widget.references.products(
        search: query,
        operationFilter: _operationType,
        warehouseMoyskladId: warehouseMoyskladId,
      );
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _candidates = found;
        _searching = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _candidates = [];
        _searching = false;
        _error = 'Ошибка поиска товаров: ' + error.toString();
      });
    }
  }

  Future<void> _openQuickRequestProduct(int productId) async {
    await openProductDetails(context, widget.references, productId);
    if (!mounted) return;
    if (_selected.containsKey(productId)) {
      final product = await widget.references.productById(productId);
      final supplier = await widget.references.productSupplier(productId);
      if (!mounted) return;
      final selected = _selected[productId];
      if (selected != null && product != null) {
        setState(() {
          _selected[productId] = {
            ...selected,
            ...product,
            'supplier_name': supplier?['name'],
          };
        });
      }
    }
    await _searchProducts(_searchController.text);
  }

  Widget _quickProductCardButton(int productId) => IconButton(
    tooltip: 'Карточка товара',
    onPressed: () => _openQuickRequestProduct(productId),
    icon: const Icon(Icons.info_outline),
  );

  void _clearSelection() {
    _quantities.clear();
    _selected.clear();
  }

  double? _parseQuantity(String raw) {
    final value = double.tryParse(raw.trim().replaceAll(',', '.'));
    return value != null && value.isFinite && value > 0 ? value : null;
  }

  Future<void> _editProductQuantity(Map<String, Object?> product) async {
    final id = product['id'] as int?;
    if (id == null) return;
    FocusScope.of(context).unfocus();
    final initial = _quantities[id] ?? '';
    final field = GlobalKey<FormFieldState<String>>();
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        void save() {
          if (field.currentState?.validate() == true) {
            Navigator.pop(dialogContext, field.currentState!.value);
          }
        }

        return AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 12,
          ),
          title: Text(product['name']?.toString() ?? 'Товар'),
          content: TextFormField(
            key: field,
            initialValue: initial,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
            ],
            decoration: InputDecoration(
              labelText: 'Количество',
              suffixText: product['uom_name']?.toString(),
            ),
            validator: (value) => _parseQuantity(value ?? '') == null
                ? 'Введите количество больше нуля'
                : null,
            onFieldSubmitted: (_) => save(),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Отмена'),
            ),
            FilledButton(onPressed: save, child: const Text('Сохранить')),
          ],
        );
      },
    );
    if (selected == null || !mounted) return;
    setState(() {
      _selected[id] = product;
      _quantities[id] = selected;
      _error = null;
    });
  }

  void _removeProduct(int id) {
    _quantities.remove(id);
    setState(() => _selected.remove(id));
  }

  void _submit() {
    if (_warehouseId == null || _selected.isEmpty) {
      setState(() => _error = 'Выберите склад и добавьте товары.');
      return;
    }
    final items = <Map<String, Object?>>[];
    for (final id in _selected.keys) {
      final quantity = _parseQuantity(_quantities[id]!);
      if (quantity == null) {
        setState(() {
          _error = 'Укажите корректное количество для каждого товара.';
        });
        return;
      }
      items.add({'product_id': id, 'quantity': quantity});
    }
    Navigator.of(context).pop(
      _QuickRequestDraft(
        warehouseId: _warehouseId!,
        operationType: _operationType,
        items: items,
      ),
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      contentPadding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
      title: const Text('Добавить заявку'),
      content: SizedBox(
        width: 520,
        height: MediaQuery.textScalerOf(context).scale(14) > 18 ? 680 : 560,
        child: _loadingWarehouses
            ? const Center(child: CircularProgressIndicator())
            : _warehouses.isEmpty
            ? const Center(child: Text('Нет доступных складов'))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        child: DropdownButtonFormField<int>(
                          itemHeight: null,
                          value: _warehouseId,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Склад'),
                          items: _warehouses
                              .map(
                                (warehouse) => DropdownMenuItem<int>(
                                  value: warehouse['id'] as int,
                                  child: Text(
                                    warehouse['name']?.toString() ?? '',
                                    softWrap: true,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (value) {
                            setState(() {
                              _warehouseId = value;
                              _candidates = [];
                              _clearSelection();
                              _error = null;
                            });
                            _searchProducts(_searchController.text);
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: DropdownButtonFormField<String>(
                          itemHeight: null,
                          isExpanded: true,
                          value: _operationType,
                          decoration: const InputDecoration(
                            labelText: 'Раздел',
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: 'purchase',
                              child: Text('Закупка'),
                            ),
                            DropdownMenuItem(
                              value: 'order',
                              child: Text('Заказ'),
                            ),
                          ],
                          onChanged: (value) {
                            if (value == null) return;
                            setState(() {
                              _operationType = value;
                              _candidates = [];
                              _clearSelection();
                              _error = null;
                            });
                            _searchProducts(_searchController.text);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _searchController,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Поиск товаров от двух символов',
                    ),
                    onChanged: _searchProducts,
                  ),
                  if (_searching) const LinearProgressIndicator(),
                  const SizedBox(height: 4),
                  Expanded(
                    child: _candidates.isEmpty
                        ? Center(
                            child: Text(
                              _searchController.text.trim().length < 2
                                  ? 'Введите название товара'
                                  : 'Ничего не найдено',
                            ),
                          )
                        : ListView.builder(
                            itemCount: _candidates.length,
                            itemBuilder: (context, index) {
                              final product = _candidates[index];
                              final productId = product['id'] as int?;
                              final alreadyAdded =
                                  productId != null &&
                                  _selected.containsKey(productId);
                              return ListTile(
                                dense: true,
                                title: Text(
                                  product['name']?.toString() ?? '',
                                  softWrap: true,
                                ),
                                subtitle: Text(
                                  [
                                        product['uom_name']?.toString() ?? '',
                                        product['supplier_name']?.toString() ??
                                            '',
                                      ]
                                      .where((part) => part.isNotEmpty)
                                      .join(' • '),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (productId != null)
                                      _quickProductCardButton(productId),
                                    IconButton(
                                      tooltip: alreadyAdded
                                          ? 'Уже добавлен'
                                          : 'Добавить товар',
                                      onPressed: alreadyAdded
                                          ? null
                                          : () => _editProductQuantity(product),
                                      icon: Icon(
                                        alreadyAdded
                                            ? Icons.check
                                            : Icons.add_circle_outline,
                                      ),
                                    ),
                                  ],
                                ),
                                onTap: alreadyAdded
                                    ? null
                                    : () => _editProductQuantity(product),
                              );
                            },
                          ),
                  ),
                  if (_selected.isNotEmpty) ...[
                    const Divider(),
                    Text(
                      'В заявке: ' + _selected.length.toString(),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    SizedBox(
                      height: 142,
                      child: ListView(
                        children: [
                          for (final entry in _selected.entries)
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(
                                  child: Text(
                                    entry.value['name']?.toString() ?? '',
                                    softWrap: true,
                                  ),
                                ),
                                Row(
                                  children: [
                                    Expanded(
                                      child: OutlinedButton(
                                        key: ValueKey(
                                          'quick-request-quantity-${entry.key}',
                                        ),
                                        onPressed: () =>
                                            _editProductQuantity(entry.value),
                                        style: OutlinedButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 6,
                                          ),
                                        ),
                                        child: Text(
                                          '${_quantities[entry.key]!} ${entry.value['uom_name'] ?? ''}'
                                              .trim(),
                                          softWrap: true,
                                        ),
                                      ),
                                    ),
                                    _quickProductCardButton(entry.key),
                                    IconButton(
                                      tooltip: 'Убрать товар',
                                      onPressed: () =>
                                          _removeProduct(entry.key),
                                      icon: const Icon(Icons.close, size: 18),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          onPressed: _selected.isEmpty ? null : _submit,
          icon: const Icon(Icons.add),
          label: const Text('Создать'),
        ),
      ],
    );
  }
}

class ReceiveGoodsScreen extends StatefulWidget {
  const ReceiveGoodsScreen({
    super.key,
    required this.lines,
    required this.onConfirm,
    this.onUnitModeChanged,
    this.referenceRepository,
  });

  final List<Map<String, Object?>> lines;
  final ReferenceDataRepository? referenceRepository;
  final Future<Map<String, Object?>> Function({
    required List<Map<String, Object?>> items,
  })
  onConfirm;
  final Future<void> Function({required int lineId, required bool useBaseUnit})?
  onUnitModeChanged;

  @override
  State<ReceiveGoodsScreen> createState() => _ReceiveGoodsScreenState();
}

class _ReceiveGoodsScreenState extends State<ReceiveGoodsScreen> {
  late final List<TextEditingController> quantityControllers;
  late final List<TextEditingController> amountControllers;
  late final List<bool> amountManuallyEdited;
  late final List<bool> quantityReviewed;
  late final List<bool> amountReviewed;
  late final List<bool> useBaseUnitModes;
  late final List<double?> conversionFactors;
  final List<String> conversionErrors = [];
  late final List<GlobalKey> fieldKeys;
  late final List<GlobalKey> cardKeys;
  final ScrollController receiptScrollController = ScrollController();
  int activeIndex = 0;
  bool amountActive = false;
  bool saving = false;
  bool confirming = false;
  bool unitSwitching = false;
  bool get interactionBusy => saving || confirming || unitSwitching;

  TextEditingController get activeController => amountActive
      ? amountControllers[activeIndex]
      : quantityControllers[activeIndex];

  @override
  void initState() {
    super.initState();
    conversionFactors = widget.lines.map((line) {
      try {
        return supplierInvoiceConversionFactor(line);
      } catch (error) {
        conversionErrors.add(error.toString());
        return null;
      }
    }).toList();
    useBaseUnitModes = widget.lines
        .map(
          (line) =>
              line['receipt_use_base_unit'] == 1 ||
              line['receipt_use_base_unit'] == true,
        )
        .toList();
    quantityControllers = List.generate(widget.lines.length, (index) {
      final line = widget.lines[index];
      final factor = conversionFactors[index];
      if (factor == null) return TextEditingController();
      final saved = (line['receipt_quantity'] as num?)?.toDouble();
      final baseQuantity =
          saved ??
          (line['quantity'] as num?)?.toDouble() ??
          ((line['calendar_quantity'] as num?)?.toDouble() ?? 0) * factor;
      final display = useBaseUnitModes[index]
          ? baseQuantity
          : baseQuantity / factor;
      return TextEditingController(text: _formatRequestQuantity(display));
    });
    amountControllers = List.generate(widget.lines.length, (index) {
      final line = widget.lines[index];
      final savedAmount = (line['receipt_amount'] as num?)?.toDouble();
      final factor = conversionFactors[index];
      if (factor == null) return TextEditingController();
      final savedQuantity = (line['receipt_quantity'] as num?)?.toDouble();
      final baseQuantity =
          savedQuantity ??
          (line['quantity'] as num?)?.toDouble() ??
          ((line['calendar_quantity'] as num?)?.toDouble() ?? 0) * factor;
      final price = (line['purchase_price_snapshot'] as num?)?.toDouble() ?? 0;
      final calculatedAmount = baseQuantity * price;
      final initialAmount = savedAmount != null
          ? savedAmount
          : calculatedAmount;
      return TextEditingController(text: _formatMoney(initialAmount));
    });
    // Saved values can be a previously rejected draft. Preserve the values,
    // but require a new explicit review before any new physical invoice plan.
    quantityReviewed = List.filled(widget.lines.length, false);
    amountReviewed = List.filled(widget.lines.length, false);
    amountManuallyEdited = widget.lines
        .map((line) => line['receipt_amount'] != null)
        .toList();
    cardKeys = List<GlobalKey>.generate(
      widget.lines.length,
      (_) => GlobalKey(),
    );
    fieldKeys = List<GlobalKey>.generate(
      widget.lines.length * 2,
      (_) => GlobalKey(),
    );
    if (widget.lines.isNotEmpty && conversionErrors.isEmpty) {
      _scheduleFieldReveal(0, false, towardsStart: false, initial: true);
    }
  }

  void _selectField(int index, bool selectAmount) {
    if (interactionBusy) return;
    final previous = activeIndex * 2 + (amountActive ? 1 : 0);
    setState(() {
      activeIndex = index;
      amountActive = selectAmount;
    });
    _scheduleFieldReveal(
      index,
      selectAmount,
      towardsStart: index * 2 + (selectAmount ? 1 : 0) < previous,
    );
  }

  void _scheduleFieldReveal(
    int index,
    bool selectAmount, {
    required bool towardsStart,
    bool initial = false,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || activeIndex != index || amountActive != selectAmount) {
        return;
      }
      final field =
          fieldKeys[index * 2 + (selectAmount ? 1 : 0)].currentContext;
      final card = cardKeys[index].currentContext;
      final cardBox = card?.findRenderObject();
      final wholeCardFits =
          receiptScrollController.hasClients &&
          cardBox is RenderBox &&
          cardBox.hasSize &&
          cardBox.size.height <=
              receiptScrollController.position.viewportDimension;
      final target = wholeCardFits || initial ? card : field;
      if (target != null) {
        await Scrollable.ensureVisible(
          target,
          duration: const Duration(milliseconds: 180),
          alignment: initial ? 0 : 0.35,
          alignmentPolicy: !wholeCardFits
              ? ScrollPositionAlignmentPolicy.explicit
              : towardsStart
              ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
              : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      }
    });
  }

  void _moveField(int direction) {
    if (interactionBusy) return;
    // Advancing explicitly accepts the currently displayed default value.
    if (direction > 0) {
      if (amountActive) {
        amountReviewed[activeIndex] = true;
      } else {
        quantityReviewed[activeIndex] = true;
      }
    }
    final current = activeIndex * 2 + (amountActive ? 1 : 0);
    final next = (current + direction).clamp(0, widget.lines.length * 2 - 1);
    _selectField(next ~/ 2, next.isOdd);
  }

  Future<void> _toggleUnitMode(int index, bool useBaseUnit) async {
    if (interactionBusy || index < 0 || index >= widget.lines.length) return;
    final oldMode = useBaseUnitModes[index];
    if (oldMode == useBaseUnit) return;
    final line = widget.lines[index];
    final factor = conversionFactors[index];
    if (factor == null || conversionErrors.isNotEmpty) return;
    final oldFactor = oldMode ? 1.0 : factor;
    final raw = quantityControllers[index].text.trim().replaceAll(',', '.');
    final entered = double.tryParse(raw);
    if (entered == null || !entered.isFinite || entered <= 0) return;
    final baseQuantity = entered * oldFactor;
    final nextFactor = useBaseUnit ? 1.0 : factor;
    final nextQuantity = baseQuantity / nextFactor;
    if (!baseQuantity.isFinite || !nextQuantity.isFinite || nextQuantity <= 0)
      return;
    final lineId = (line['id'] ?? line['line_id']) as int?;
    setState(() => unitSwitching = true);
    try {
      if (lineId != null) {
        await widget.onUnitModeChanged?.call(
          lineId: lineId,
          useBaseUnit: useBaseUnit,
        );
      }
      if (!mounted) return;
      setState(() {
        useBaseUnitModes[index] = useBaseUnit;
        quantityControllers[index].text = _formatRequestQuantity(nextQuantity);
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось сохранить единицу приёмки: $error'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => unitSwitching = false);
    }
  }

  void _onKeyboardChanged() {
    if (interactionBusy || conversionErrors.isNotEmpty) return;
    if (amountActive) {
      amountManuallyEdited[activeIndex] = true;
      amountReviewed[activeIndex] = true;
    } else {
      quantityReviewed[activeIndex] = true;
      if (!amountManuallyEdited[activeIndex]) {
        amountReviewed[activeIndex] = false;
        final quantity = double.tryParse(
          quantityControllers[activeIndex].text.trim().replaceAll(',', '.'),
        );
        final line = widget.lines[activeIndex];
        final factor = useBaseUnitModes[activeIndex]
            ? 1.0
            : conversionFactors[activeIndex]!;
        final price =
            (line['purchase_price_snapshot'] as num?)?.toDouble() ?? 0;
        if (quantity != null && quantity.isFinite) {
          amountControllers[activeIndex].text = _formatMoney(
            quantity * factor * price,
          );
        }
      }
    }
    setState(() {});
  }

  Future<void> _confirm() async {
    if (interactionBusy || conversionErrors.isNotEmpty) return;
    final items = <Map<String, Object?>>[];
    final invalid = <int>[];
    var verified = 0;
    var total = 0;
    for (var index = 0; index < widget.lines.length; index++) {
      final quantity = double.tryParse(
        quantityControllers[index].text.trim().replaceAll(',', '.'),
      );
      final amountCents = _parseMoneyCents(amountControllers[index].text);
      if (quantity == null ||
          !quantity.isFinite ||
          quantity <= 0 ||
          amountCents == null ||
          amountCents < 0) {
        invalid.add(index);
        continue;
      }
      if (quantityReviewed[index] && amountReviewed[index]) verified++;
      total += amountCents;
      items.add({
        'line': widget.lines[index],
        'displayQuantity': quantity,
        'totalAmountCents': amountCents,
        'useBaseUnit': useBaseUnitModes[index],
      });
    }
    final unchecked = items.length - verified;
    SupplierInvoicePreview? invoicePreview;
    String? routeError;
    if (invalid.isEmpty) {
      try {
        invoicePreview = previewSupplierInvoice(items);
      } catch (error) {
        routeError = error.toString();
      }
    }
    setState(() => confirming = true);
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        titlePadding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
        contentPadding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
        actionsPadding: const EdgeInsets.all(8),
        title: const Text(
          'Проверить приёмку',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        content: DefaultTextStyle.merge(
          style: const TextStyle(fontSize: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (unchecked > 0 ||
                  invalid.isNotEmpty ||
                  routeError != null) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  color: Theme.of(dialogContext).colorScheme.errorContainer,
                  child: Text(
                    routeError != null
                        ? 'Нельзя создать накладную: $routeError'
                        : invalid.isNotEmpty
                        ? 'Есть ошибки. Исправьте до приёмки.'
                        : 'Есть непроверенные позиции. Сверьте количество и сумму.',
                    style: TextStyle(
                      color: Theme.of(dialogContext)
                          .colorScheme
                          .onErrorContainer,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Text(
                'Итого: ${_formatMoney(total / 100)} ₽',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (invoicePreview != null) ...[
                const SizedBox(height: 6),
                Text(
                  'Приёмка: ${invoicePreview.primaryWarehouseName}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                if (invoicePreview.movements.isNotEmpty) ...[
                  Text(
                    'Перемещения после приёмки: ${invoicePreview.movements.length}',
                  ),
                  for (final movement in invoicePreview.movements) ...[
                    Text(
                      'Перемещение: ${movement.destinationName} (${movement.lineCount} поз.)',
                    ),
                  ],
                  ExpansionTile(
                    dense: true,
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Состав перемещений'),
                    children: [
                      for (final movement in invoicePreview.movements) ...[
                        Text(
                          movement.destinationName,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        for (final entry in movement.entries)
                          ListTile(
                            dense: true,
                            title: Text(entry.productName),
                            subtitle: Text(
                              '${entry.quantity} ${entry.unit}',
                              softWrap: true,
                            ),
                          ),
                      ],
                    ],
                  ),
                ],
              ],
              const SizedBox(height: 4),
              Text('Проверено: $verified из ${widget.lines.length}'),
              Text('Заполнено: ${items.length}'),
              Text('Не проверено: $unchecked'),
              Text('Не заполнено или ошибка: ${invalid.length}'),
              if (invalid.isNotEmpty)
                Text(
                  'Первая ошибка: ${widget.lines[invalid.first]['product_name_snapshot']}',
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Вернуться'),
          ),
          FilledButton(
            onPressed:
                invalid.isEmpty && routeError == null && invoicePreview != null
                ? () => Navigator.pop(dialogContext, true)
                : null,
            child: const Text('Принять'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirmed != true ||
        invalid.isNotEmpty ||
        routeError != null ||
        invoicePreview == null) {
      setState(() => confirming = false);
      if (invalid.isNotEmpty) {
        final index = invalid.first;
        final amount = _parseMoneyCents(amountControllers[index].text);
        _selectField(index, amount == null || amount < 0);
      }
      return;
    }
    setState(() {
      confirming = false;
      saving = true;
    });
    try {
      final result = await widget.onConfirm(items: items);
      if (!mounted) return;
      final status = result['status'];
      final message = switch (status) {
        'accepted' =>
          'Приёмка всей записи успешно создана в МойСклад (${result['accepted_documents']} документа/документов)',
        'uncertain' => 'Результат приёмки не определён. Проверьте МойСклад, повторно не отправляйте',
        'partial' => 'Приёмка создана, но не все перемещения подтверждены. Откройте статус накладной',
        'pending' => 'Запросы ещё обрабатываются. Повторно не отправляйте',
        _ => 'МойСклад отклонил создание приёмки. Проверьте журнал склада',
      };
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
      if (result['batch_uid'] != null ||
          status == 'accepted' ||
          status == 'partial') {
        Navigator.pop(context);
      } else {
        setState(() => saving = false);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось создать приёмку: $error')),
        );
        setState(() => saving = false);
      }
    }
  }

  @override
  void dispose() {
    for (final controller in quantityControllers) {
      controller.dispose();
    }
    for (final controller in amountControllers) {
      controller.dispose();
    }
    receiptScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.lines.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Приёмка')),
        body: const Center(child: Text('Нет позиций для приёмки')),
      );
    }
    if (conversionErrors.isNotEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Приёмка')),
        body: ScreenNotice(
          icon: Icons.error_outline,
          title: 'Нельзя определить единицы приёмки',
          description:
              '${conversionErrors.join('\n')}\n\nВернитесь в календарь и проверьте единицы. Ничего не отправлено.',
        ),
      );
    }
    final first = widget.lines.first;
    final warehouseCount = widget.lines
        .map((line) => line['warehouse_moysklad_id_snapshot'])
        .toSet()
        .length;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(title: const Text('Приёмка')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compactLayout =
                constraints.maxHeight < 600 ||
                MediaQuery.textScalerOf(context).scale(14) > 18;
            final verticalFields =
                constraints.maxWidth < 320 ||
                MediaQuery.textScalerOf(context).scale(14) > 17;
            return Column(
              children: [
                Expanded(
                  child: ListView.builder(
                    controller: receiptScrollController,
                    scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                    padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
                    itemCount: widget.lines.length + 1,
                    itemBuilder: (context, itemIndex) {
                      if (itemIndex == 0)
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              ReferenceCardLink(
                                first['supplier_name_snapshot']?.toString() ??
                                    'Поставщик',
                                style: Theme.of(context).textTheme.titleSmall,
                                textAlign: TextAlign.start,
                                onTap:
                                    saving || widget.referenceRepository == null
                                    ? null
                                    : () => openSupplierDetails(
                                        context,
                                        widget.referenceRepository!,
                                        first['supplier_id'],
                                      ),
                              ),
                              Text(
                                '${widget.lines.length} ${_positionWord(widget.lines.length)} • $warehouseCount ${_warehouseWord(warehouseCount)}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        );
                      final index = itemIndex - 1;
                      final line = widget.lines[index];
                      final unit =
                          (useBaseUnitModes[index]
                                  ? line['uom_name_snapshot']
                                  : line['calendar_uom_name_snapshot'] ??
                                        line['custom_uom_name_snapshot'] ??
                                        line['display_uom_name_snapshot'] ??
                                        line['uom_name_snapshot'] ??
                                        '')
                              .toString();
                      final active = activeIndex == index;
                      final metadata = Text(
                        '${line['warehouse_name_snapshot'] ?? 'Без склада'} • ${_operationLabel(line['operation_type'])}',
                        softWrap: true,
                        style: Theme.of(context).textTheme.bodySmall,
                      );
                      final toggle = Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              onTap: interactionBusy
                                  ? null
                                  : () => _toggleUnitMode(
                                      index,
                                      !useBaseUnitModes[index],
                                    ),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 48,
                                ),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    'Основные единицы',
                                    softWrap: true,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Checkbox(
                            key: ValueKey('receiving-base-unit-$index'),
                            value: useBaseUnitModes[index],
                            onChanged: interactionBusy
                                ? null
                                : (value) =>
                                      _toggleUnitMode(index, value ?? false),
                          ),
                        ],
                      );

                      return Card(
                        key: cardKeys[index],
                        clipBehavior: Clip.antiAlias,
                        margin: const EdgeInsets.symmetric(vertical: 2),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ReferenceCardLink(
                                line['product_name_snapshot']?.toString() ?? '',
                                onTap:
                                    saving || widget.referenceRepository == null
                                    ? null
                                    : () => openProductDetails(
                                        context,
                                        widget.referenceRepository!,
                                        line['product_id'],
                                      ),
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              if (!verticalFields)
                                Row(
                                  children: [
                                    Expanded(child: metadata),
                                    const SizedBox(width: 4),
                                    Expanded(child: toggle),
                                  ],
                                ),
                              const SizedBox(height: 4),
                              Flex(
                                crossAxisAlignment: verticalFields
                                    ? CrossAxisAlignment.stretch
                                    : CrossAxisAlignment.center,
                                direction: verticalFields
                                    ? Axis.vertical
                                    : Axis.horizontal,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    flex: verticalFields ? 0 : 1,
                                    fit: FlexFit.tight,
                                    child: _ReceivingInput(
                                      key: fieldKeys[index * 2],
                                      label: 'Количество',
                                      value: quantityControllers[index].text,
                                      suffix: unit,
                                      selected: active && !amountActive,
                                      onTap: () => _selectField(index, false),
                                    ),
                                  ),
                                  const SizedBox(width: 6, height: 4),
                                  Flexible(
                                    flex: verticalFields ? 0 : 1,
                                    fit: FlexFit.tight,
                                    child: _ReceivingInput(
                                      key: fieldKeys[index * 2 + 1],
                                      label: 'Общая сумма',
                                      value: amountControllers[index].text,
                                      suffix: '₽',
                                      selected: active && amountActive,
                                      onTap: () => _selectField(index, true),
                                    ),
                                  ),
                                ],
                              ),
                              if (verticalFields) ...[
                                const SizedBox(height: 4),
                                metadata,
                                toggle,
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                QuantityKeyboard(
                  controller: activeController,
                  enabled: !interactionBusy,
                  onChanged: _onKeyboardChanged,
                  onModeChanged: (_) => _scheduleFieldReveal(
                    activeIndex,
                    amountActive,
                    towardsStart: false,
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: compactLayout
                        ? const EdgeInsets.fromLTRB(8, 0, 8, 4)
                        : const EdgeInsets.fromLTRB(8, 4, 8, 6),
                    child: LayoutBuilder(
                      builder: (context, actionConstraints) {
                        final inline =
                            !saving &&
                            actionConstraints.maxWidth >= 304 &&
                            MediaQuery.textScalerOf(context).scale(14) <= 15.4;
                        final backAction =
                            interactionBusy ||
                                (activeIndex == 0 && !amountActive)
                            ? null
                            : () => _moveField(-1);
                        final nextAction =
                            saving ||
                                (activeIndex == widget.lines.length - 1 &&
                                    amountActive)
                            ? null
                            : () => _moveField(1);
                        final back = inline
                            ? TextButton(
                                onPressed: backAction,
                                child: const Text('Назад'),
                              )
                            : TextButton.icon(
                                onPressed: backAction,
                                icon: const Icon(Icons.chevron_left, size: 18),
                                label: const Text('Назад'),
                              );
                        final next = inline
                            ? TextButton(
                                onPressed: nextAction,
                                child: const Text('Далее'),
                              )
                            : TextButton.icon(
                                onPressed: nextAction,
                                icon: const Icon(Icons.chevron_right, size: 18),
                                label: const Text('Далее'),
                                iconAlignment: IconAlignment.end,
                              );
                        final confirm = FilledButton(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          onPressed: interactionBusy ? null : _confirm,
                          child: Text(
                            saving ? 'Отправка и проверка…' : 'Принять запись',
                          ),
                        );
                        if (!inline &&
                            compactLayout &&
                            !saving &&
                            actionConstraints.maxWidth >= 260) {
                          return Row(
                            children: [
                              IconButton(
                                tooltip: 'Назад',
                                onPressed: backAction,
                                icon: const Icon(Icons.chevron_left),
                                style: IconButton.styleFrom(
                                  minimumSize: const Size(48, 48),
                                ),
                              ),
                              const SizedBox(width: AppTheme.compactSpacing),
                              IconButton(
                                tooltip: 'Далее',
                                onPressed: nextAction,
                                icon: const Icon(Icons.chevron_right),
                                style: IconButton.styleFrom(
                                  minimumSize: const Size(48, 48),
                                ),
                              ),
                              const SizedBox(width: AppTheme.compactSpacing),
                              Expanded(child: confirm),
                            ],
                          );
                        }
                        if (inline) {
                          return Row(
                            children: [
                              Expanded(child: back),
                              const SizedBox(width: AppTheme.compactSpacing),
                              Expanded(child: next),
                              const SizedBox(width: AppTheme.compactSpacing),
                              Expanded(flex: 2, child: confirm),
                            ],
                          );
                        }
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(child: back),
                                const SizedBox(width: AppTheme.itemSpacing),
                                Expanded(child: next),
                              ],
                            ),
                            SizedBox(width: double.infinity, child: confirm),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ReceivingInput extends StatelessWidget {
  const _ReceivingInput({
    super.key,
    required this.label,
    required this.value,
    required this.suffix,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String value;
  final String suffix;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final displayValue = suffix == '₽'
        ? moneyDisplay(value)
        : RegExp(r'^-?\d+(\.\d*)?$').hasMatch(value)
        ? value.replaceAll('.', ',')
        : value;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? colors.primary : colors.outlineVariant,
            width: selected ? 2 : 1,
          ),
          color: selected ? colors.primaryContainer.withOpacity(0.35) : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelSmall),
            const SizedBox(height: 3),
            Text(
              suffix.isEmpty
                  ? displayValue
                  : suffix.length > 3
                  ? '$displayValue · $suffix'
                  : '$displayValue $suffix',
              softWrap: true,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ],
        ),
      ),
    );
  }
}

String _calendarTransferDestination(Map<String, Object?> line) {
  final raw = line['operation_payload_json'];
  if (raw is! String) return 'Склад назначения не указан';
  try {
    final payload = jsonDecode(raw) as Map<String, dynamic>;
    return payload['destination_warehouse_name'] as String? ??
        'Склад назначения не указан';
  } catch (_) {
    return 'Склад назначения не указан';
  }
}

Map<String, List<Map<String, Object?>>> _groupReceivedLines(
  List<Map<String, Object?>> lines,
) {
  final groups = <String, List<Map<String, Object?>>>{};
  for (final line in lines) {
    final uid = line['receipt_task_uid']?.toString() ?? '';
    final physical = uid.startsWith('physical-invoice-')
        ? uid
        : physicalInvoiceGroupId(line['operation_uid']?.toString());
    final key =
        '${line['supplier_id'] ?? 'none'}:${line['supplier_name_snapshot'] ?? 'Без контрагента'}:${physical ?? ''}';
    groups.putIfAbsent(key, () => []).add(line);
  }
  return groups;
}

class _CalendarDateDialog extends StatefulWidget {
  const _CalendarDateDialog({required this.initialDate, required this.today});

  final DateTime initialDate;
  final DateTime today;

  @override
  State<_CalendarDateDialog> createState() => _CalendarDateDialogState();
}

class _CalendarDateDialogState extends State<_CalendarDateDialog> {
  late DateTime _month = CalendarDate.addMonths(widget.initialDate, 0);

  void _changeMonth(int direction) => setState(() {
    _month = CalendarDate.addMonths(_month, direction);
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Выбрать дату'),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: 'Предыдущий месяц',
                  onPressed: () => _changeMonth(-1),
                  icon: const Icon(Icons.chevron_left),
                ),
                Expanded(
                  child: Text(
                    CalendarDate.monthTitle(
                      _month.year,
                      _month.month,
                      currentYear: widget.today.year,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
                IconButton(
                  tooltip: 'Следующий месяц',
                  onPressed: () => _changeMonth(1),
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            _CalendarWeekdays(colors: colors),
            for (final week in CalendarDate.monthGrid(
              _month.year,
              _month.month,
            ))
              Row(
                children: [
                  for (final day in week)
                    Expanded(
                      child: _CalendarDay(
                        date: day,
                        selectedDate: widget.initialDate,
                        today: widget.today,
                        visibleMonth: _month,
                        dimOutsideMonth: true,
                        keyPrefix: 'calendar-picker',
                        onTap: () => Navigator.pop(context, day),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
      ],
    );
  }
}

class _CalendarWeekdays extends StatelessWidget {
  const _CalendarWeekdays({required this.colors});

  final ColorScheme colors;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (var weekday = DateTime.monday; weekday <= DateTime.sunday; weekday++)
        Expanded(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  CalendarDate.weekdayShort(weekday),
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: weekday >= DateTime.saturday
                        ? colors.tertiary
                        : colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}

class _CalendarDay extends StatelessWidget {
  const _CalendarDay({
    required this.date,
    required this.selectedDate,
    required this.today,
    required this.visibleMonth,
    required this.dimOutsideMonth,
    required this.onTap,
    this.keyPrefix = 'calendar',
  });
  final String keyPrefix;
  final DateTime date, selectedDate, today, visibleMonth;
  final bool dimOutsideMonth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isSelected = CalendarDate.sameDay(date, selectedDate);
    final isToday = CalendarDate.sameDay(date, today);
    final isCurrentMonth =
        date.month == visibleMonth.month && date.year == visibleMonth.year;
    final isWeekend = date.weekday >= DateTime.saturday;
    final dateKey =
        '$keyPrefix-date-${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    return AspectRatio(
      aspectRatio: MediaQuery.sizeOf(context).width < 400 ? 1.12 : 1.6,
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: InkWell(
          key: ValueKey(dateKey),
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              color: isSelected
                  ? colors.primary
                  : colors.primary.withOpacity(0.045),
              shape: BoxShape.circle,
              border: isSelected
                  ? null
                  : Border.all(
                      color: colors.primary.withOpacity(isToday ? 0.72 : 0.22),
                      width: isToday ? 1.4 : 1,
                    ),
            ),
            alignment: Alignment.center,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${date.day}',
                style: TextStyle(
                  color: isSelected
                      ? colors.onPrimary
                      : dimOutsideMonth && !isCurrentMonth
                      ? colors.onSurface.withValues(alpha: 0.32)
                      : isWeekend
                      ? colors.tertiary
                      : colors.onSurface,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RequestQuantityDialog extends StatefulWidget {
  const _RequestQuantityDialog({required this.line, required this.sent});
  final Map<String, Object?> line;
  final bool sent;
  @override
  State<_RequestQuantityDialog> createState() => _RequestQuantityDialogState();
}

class _RequestQuantityDialogState extends State<_RequestQuantityDialog> {
  late final TextEditingController _controller;
  bool _submitted = false;
  Object? get _current =>
      widget.line['calendar_quantity'] ??
      widget.line['display_quantity'] ??
      widget.line['quantity'];
  String get _unit =>
      (widget.line['calendar_uom_name_snapshot'] ??
              widget.line['display_uom_name_snapshot'] ??
              widget.line['uom_name_snapshot'] ??
              '')
          .toString();
  double? get _value =>
      double.tryParse(_controller.text.trim().replaceAll(',', '.'));
  String? get _error {
    final text = _controller.text.trim();
    final quantity = _value;
    if (!RegExp(r'^\d+(?:[.,]\d+)?$').hasMatch(text) ||
        quantity == null ||
        !quantity.isFinite ||
        quantity <= 0)
      return 'Введите число больше нуля';
    final baseUnit = widget.line['uom_name_snapshot']
        ?.toString()
        .trim()
        .toLowerCase();
    final custom = _unit.trim().toLowerCase() != baseUnit;
    final factor = custom
        ? (widget.line['conversion_factor_snapshot'] as num?)?.toDouble()
        : 1.0;
    if (factor == null || !factor.isFinite || factor <= 0)
      return 'Не удалось определить единицу';
    final baseQuantity = quantity * factor;
    if (!baseQuantity.isFinite || baseQuantity <= 0)
      return 'Некорректное количество';
    if (const {
          'шт',
          'шт.',
          'штука',
          'штук',
          'штуки',
          'pcs',
          'pc',
          'piece',
          'pieces',
          'each',
          'ед.',
          'ед',
        }.contains(baseUnit) &&
        (baseQuantity.roundToDouble() <= 0 ||
            (baseQuantity - baseQuantity.roundToDouble()).abs() > 1e-8))
      return 'Количество в штуках должно быть целым';
    return null;
  }

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _quantityLabel(_current, ''));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    if (_submitted || _error != null) return;
    _submitted = true;
    Navigator.pop(context, _value);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    titlePadding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
    contentPadding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
    title: const Text('Изменить количество'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          (widget.line['product_name'] ??
                  widget.line['product_name_snapshot'] ??
                  'Товар')
              .toString(),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        Text('Было: ${_quantityLabel(_current, _unit)}'),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('request-quantity-editor'),
          controller: _controller,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textInputAction: TextInputAction.done,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _save(),
          decoration: InputDecoration(
            labelText: 'Количество, $_unit',
            errorText: _error,
            errorMaxLines: 3,
          ),
        ),
        if (widget.sent) ...[
          const SizedBox(height: 8),
          Text(
            'Заявка уже отправлена. После сохранения сообщите поставщику об изменении вручную. Статус останется прежним.',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        key: const ValueKey('request-quantity-save'),
        onPressed: _error == null ? _save : null,
        child: const Text('Сохранить'),
      ),
    ],
  );
}

typedef _PaymentGroups = Map<String, List<Map<String, Object?>>>;

class _CalendarTotals extends StatelessWidget {
  const _CalendarTotals({required this.lines});

  final List<Map<String, Object?>> lines;

  static const _operationNames = {'purchase': 'Закупка', 'order': 'Заказ'};

  static const _cash = 'Наличные';
  static const _noncash = 'Безналичные';
  static const _missing = 'Без способа оплаты';

  String _methodName(Map<String, Object?> line) =>
      line['payment_method_name']?.toString().trim() ?? '';

  // Payment methods are arbitrary configured names, with no typed payment
  // category in the database. Only explicit aliases are safe to combine.
  String _bucket(String method) {
    final normalized = method
        .toLowerCase()
        .replaceAll('ё', 'е')
        .replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isEmpty) return _missing;
    if (const {
      'нал',
      'наличные',
      'наличными',
      'наличный',
      'наличный расчет',
      'наличная оплата',
      'оплата наличными',
    }.contains(normalized)) {
      return _cash;
    }
    if (const {
      'безнал',
      'безналичные',
      'безналичный',
      'безналичный расчет',
      'безналичная оплата',
      'безналичный платеж',
      'безналом',
      'карта',
      'банковская карта',
      'оплата картой',
      'по карте',
    }.contains(normalized)) {
      return _noncash;
    }
    return method;
  }

  int _bucketRank(String name) => switch (name) {
    _cash => 0,
    _noncash => 1,
    _missing => 3,
    _ => 2,
  };

  List<String> _sortedNames(_PaymentGroups groups) =>
      groups.keys.toList()..sort((a, b) {
        final rank = _bucketRank(a).compareTo(_bucketRank(b));
        return rank != 0 ? rank : a.toLowerCase().compareTo(b.toLowerCase());
      });

  @override
  Widget build(BuildContext context) {
    final groupsByType = <String, _PaymentGroups>{};
    for (final line in lines) {
      final type = line['operation_type'];
      if (!_operationNames.containsKey(type)) continue;
      final groups = groupsByType.putIfAbsent(type as String, () => {});
      final name = _bucket(_methodName(line));
      groups.putIfAbsent(name, () => []).add(line);
    }
    final types = _operationNames.keys.where(groupsByType.containsKey).toList();
    if (types.isEmpty) return const SizedBox.shrink();

    Widget sections({bool inlineSummaryTitle = false}) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < types.length; index++) ...[
          if (index > 0) const Divider(height: 12),
          _section(
            context,
            types[index],
            groupsByType[types[index]]!,
            inlineSummaryTitle: inlineSummaryTitle && types.length == 1,
          ),
        ],
      ],
    );

    // On a short/narrow screen keep the two operation estimates visible
    // without pushing supplier statuses out of the first viewport. All
    // individual payment buckets remain available in the expanded section.
    final groupCount = groupsByType.values.fold<int>(
      0,
      (total, groups) => total + groups.length,
    );
    final screenSize = MediaQuery.sizeOf(context);
    final enlarged = MediaQuery.textScalerOf(context).scale(14) > 17;
    if (groupCount > 1 &&
        screenSize.width <= 340 &&
        (screenSize.height <= 620 || enlarged)) {
      return Card(
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          dense: !enlarged,
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          minTileHeight: 48,
          title: Text(
            'По способам оплаты',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final type in types)
                _totalRow(
                  context,
                  _operationNames[type]!,
                  groupsByType[type]!.values.expand((rows) => rows).toList(),
                ),
            ],
          ),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          children: [sections()],
        ),
      );
    }

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (types.length > 1) ...[
              Text(
                'По способам оплаты',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
            ],
            sections(inlineSummaryTitle: true),
          ],
        ),
      ),
    );
  }

  Widget _section(
    BuildContext context,
    String type,
    _PaymentGroups groups, {
    required bool inlineSummaryTitle,
  }) {
    final names = _sortedNames(groups);
    final titleStyle = Theme.of(context).textTheme.titleSmall;
    return Column(
      key: ValueKey('calendar-total-$type'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (inlineSummaryTitle)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            runSpacing: 2,
            children: [
              Text('По способам оплаты', style: titleStyle),
              Text(_operationNames[type]!, style: titleStyle),
            ],
          )
        else
          Text(_operationNames[type]!, style: titleStyle),
        const SizedBox(height: 4),
        for (var index = 0; index < names.length; index++) ...[
          if (index > 0) const SizedBox(height: 4),
          _paymentRow(context, names[index], groups[names[index]]!),
        ],
      ],
    );
  }

  Widget _paymentRow(
    BuildContext context,
    String label,
    List<Map<String, Object?>> rows,
  ) {
    final aliases =
        rows
            .map(_methodName)
            .where((name) => name.isNotEmpty && name != label)
            .toSet()
            .toList()
          ..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _totalRow(context, label, rows),
        // Preserve actual configured names when an explicit alias is folded
        // into a category, without duplicating money in the total.
        for (final alias in aliases)
          Text(alias, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }

  Widget _totalRow(
    BuildContext context,
    String label,
    List<Map<String, Object?>> lines,
  ) {
    final estimate = _estimateCost(lines);
    final amount = estimate.missingPrices == 0
        ? moneyDisplay(_formatMoney(estimate.amount)) + ' ₽'
        : estimate.amount == 0
        ? 'нет цены по ' + estimate.missingPrices.toString() + ' поз.'
        : moneyDisplay(_formatMoney(estimate.amount)) +
              ' ₽ + ' +
              estimate.missingPrices.toString() +
              ' поз. без цены';
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 8,
      runSpacing: 2,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodyMedium),
        Text(
          amount,
          style: Theme.of(context).textTheme.titleSmall,
          textAlign: TextAlign.end,
        ),
      ],
    );
  }
}

({double amount, int missingPrices}) _estimateCost(
  List<Map<String, Object?>> lines,
) {
  var total = 0.0;
  var missing = 0;
  for (final line in lines) {
    final price = (line['purchase_price_snapshot'] as num?)?.toDouble();
    if (price == null || !price.isFinite) {
      missing++;
      continue;
    }
    final quantity = (line['quantity'] as num?)?.toDouble();
    if (quantity == null ||
        !quantity.isFinite ||
        quantity <= 0 ||
        price < 0 ||
        !(quantity * price).isFinite ||
        !(total + quantity * price).isFinite) {
      missing++;
      continue;
    }
    total += quantity * price;
  }
  return (amount: total, missingPrices: missing);
}

String _weekTitle(List<DateTime> days) {
  const months = [
    'января',
    'февраля',
    'марта',
    'апреля',
    'мая',
    'июня',
    'июля',
    'августа',
    'сентября',
    'октября',
    'ноября',
    'декабря',
  ];
  final first = days.first;
  final last = days.last;
  if (first.month == last.month && first.year == last.year) {
    return '${first.day}–${last.day} ${months[last.month - 1]} ${last.year}';
  }
  return '${first.day} ${months[first.month - 1]} – '
      '${last.day} ${months[last.month - 1]} ${last.year}';
}

int? _parseMoneyCents(String raw) {
  final normalized = raw.trim().replaceAll(',', '.');
  final match = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(normalized);
  if (match == null) return null;
  final whole = int.tryParse(match.group(1)!);
  if (whole == null) return null;
  final fraction = (match.group(2) ?? '').padRight(2, '0');
  return whole * 100 + (fraction.isEmpty ? 0 : int.parse(fraction));
}

String _formatMoney(double value) {
  if (!value.isFinite) return '0,00';
  return value.toStringAsFixed(2).replaceAll('.', ',');
}

double? _supplierEstimatedCost(List<Map<String, Object?>> lines) {
  final estimate = _estimateCost(lines);
  return estimate.missingPrices > 0 ? null : estimate.amount;
}

String _formatRequestQuantity(Object? raw) {
  final value = (raw as num?)?.toDouble() ?? 0;
  if (!value.isFinite) return '0';
  return value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toString();
}

String _dateLabel(DateTime date) =>
    '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';

String _warehouseWord(int count) {
  if (count % 10 == 1 && count % 100 != 11) return 'склад';
  if (count % 10 >= 2 &&
      count % 10 <= 4 &&
      (count % 100 < 12 || count % 100 > 14)) {
    return 'склада';
  }
  return 'складов';
}

String _positionWord(int count) {
  if (count % 10 == 1 && count % 100 != 11) return 'позиция';
  if (count % 10 >= 2 &&
      count % 10 <= 4 &&
      (count % 100 < 12 || count % 100 > 14)) {
    return 'позиции';
  }
  return 'позиций';
}

String _operationLabel(Object? type) => switch (type) {
  'purchase' => 'Закупка',
  'order' => 'Заказ',
  'transfer' => 'Перемещение',
  _ => 'Операция',
};

String _quantityLabel(Object? raw, Object? uom) {
  final quantity = (raw as num?)?.toString() ?? '0';
  final value = quantity.endsWith('.0')
      ? quantity.substring(0, quantity.length - 2)
      : quantity;
  return '${value.replaceAll('.', ',')} ${uom ?? ''}'.trim();
}
