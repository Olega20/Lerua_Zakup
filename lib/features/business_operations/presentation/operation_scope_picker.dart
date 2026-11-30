import 'package:material_ui/material_ui.dart';

import '../../../core/storage/app_database.dart';

/// Lets the user choose warehouses and their storage locations before creating
/// a business operation. All active locations are selected by default.
class OperationScopePicker {
  static Future<Map<int, Set<int>>?> show(
    BuildContext context, {
    required AppDatabase database,
  }) async {
    final db = await database.database;
    final warehouses = await db.query(
      'warehouses',
      where: 'is_present=1 AND is_archived=0',
      orderBy: 'name COLLATE NOCASE',
    );
    final locationsByWarehouse = <int, List<Map<String, Object?>>>{};
    final selected = <int, Set<int>>{};
    for (final warehouse in warehouses) {
      final id = warehouse['id'] as int;
      final locations = await db.query(
        'storage_locations',
        where: 'warehouse_id=? AND is_active=1',
        whereArgs: [id],
        orderBy: 'sort_order,name COLLATE NOCASE',
      );
      locationsByWarehouse[id] = locations;
      if (locations.isNotEmpty) {
        selected[id] = locations.map((row) => row['id'] as int).toSet();
      }
    }
    if (warehouses.isEmpty || selected.isEmpty) {
      throw StateError('Нет складов с активными местами хранения.');
    }
    if (!context.mounted) return null;

    return showDialog<Map<int, Set<int>>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Выбор складов и мест хранения'),
          content: SizedBox(
            width: 520,
            height: 480,
            child: ListView(
              children: [
                const Text(
                  'По умолчанию выбраны все места хранения. Снимите отметки, чтобы ограничить список товаров.',
                ),
                const SizedBox(height: 8),
                for (final warehouse in warehouses)
                  Builder(
                    builder: (context) {
                      final warehouseId = warehouse['id'] as int;
                      final locations = locationsByWarehouse[warehouseId]!;
                      final chosen = selected[warehouseId] ?? <int>{};
                      final allSelected =
                          locations.isNotEmpty &&
                          chosen.length == locations.length;
                      return Card(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        child: Column(
                          children: [
                            CheckboxListTile(
                              value: chosen.isNotEmpty,
                              title: Text(warehouse['name'] as String),
                              subtitle: Text(
                                chosen.isEmpty
                                    ? 'Склад не выбран'
                                    : allSelected
                                    ? 'Все места хранения'
                                    : '${chosen.length} из ${locations.length} мест хранения',
                              ),
                              onChanged: (value) {
                                setDialogState(() {
                                  if (value == true) {
                                    selected[warehouseId] = locations
                                        .map((row) => row['id'] as int)
                                        .toSet();
                                  } else {
                                    selected.remove(warehouseId);
                                  }
                                });
                              },
                            ),
                            if (chosen.isNotEmpty && locations.length > 1)
                              const Divider(height: 1),
                            if (chosen.isNotEmpty)
                              for (final location in locations)
                                Padding(
                                  padding: const EdgeInsets.only(left: 20),
                                  child: CheckboxListTile(
                                    dense: true,
                                    controlAffinity:
                                        ListTileControlAffinity.leading,
                                    value: chosen.contains(location['id']),
                                    title: Text(location['name'] as String),
                                    onChanged: (value) {
                                      setDialogState(() {
                                        final next = Set<int>.from(chosen);
                                        final id = location['id'] as int;
                                        if (value == true) {
                                          next.add(id);
                                        } else {
                                          next.remove(id);
                                        }
                                        if (next.isEmpty) {
                                          selected.remove(warehouseId);
                                        } else {
                                          selected[warehouseId] = next;
                                        }
                                      });
                                    },
                                  ),
                                ),
                          ],
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(
                      dialogContext,
                      selected.map(
                        (key, value) => MapEntry(key, Set<int>.from(value)),
                      ),
                    ),
              child: const Text('Продолжить'),
            ),
          ],
        ),
      ),
    );
  }
}
