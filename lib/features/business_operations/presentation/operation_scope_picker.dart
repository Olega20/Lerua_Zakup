import '../../../core/search/prefix_search.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/storage/app_database.dart';
import '../../../core/voice.dart';

/// Lets the user choose warehouses and their storage locations before creating
/// a business operation. All active locations are selected by default.
class OperationScopePicker {
  static Future<Map<int, Set<int>>?> show(
    BuildContext context, {
    required AppDatabase database,
    VoiceRequest? initial,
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
    if (!context.mounted ||
        (initial != null &&
            (!initial.valid || ModalRoute.of(context)?.isCurrent != true))) {
      return null;
    }
    if (initial?.isCompound == true) {
      final initialRequest = initial!;
      final units = (await db.query(
        'custom_units',
        columns: ['name'],
      )).map((row) => row['name'] as String).toList();
      if (!context.mounted ||
          !initialRequest.valid ||
          ModalRoute.of(context)?.isCurrent != true)
        return null;
      final scope = initialRequest.compoundScope(
        warehouses,
        locationsByWarehouse,
        units,
      );
      if (scope != null) return scope;
      initialRequest.cancelCompound();
    }
    return showLoaded(
      context,
      warehouses,
      locationsByWarehouse,
      selected,
      initial,
    );
  }

  static Future<Map<int, Set<int>>?> showLoaded(
    BuildContext context,
    List<Map<String, Object?>> warehouses,
    Map<int, List<Map<String, Object?>>> locationsByWarehouse,
    Map<int, Set<int>> initialSelection,
    VoiceRequest? initial,
  ) {
    final selected = initialSelection.map(
      (key, value) => MapEntry(key, Set<int>.from(value)),
    );
    var query = PrefixSearch('');
    var searchRevision = 0;
    bool matches(Object? value) => query.matches(value);
    void finish(BuildContext dialog) {
      if (selected.isEmpty || selected.values.any((v) => v.isEmpty)) return;
      Navigator.pop(
        dialog,
        selected.map((key, value) => MapEntry(key, Set<int>.from(value))),
      );
    }

    final voiced = <int>{};
    final expandedWarehouses = <int>{};
    return showDialog<Map<int, Set<int>>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          titlePadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          titleTextStyle: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.w700),
          contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          actionsPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          actionsOverflowButtonSpacing: 4,
          title: WarehouseTitle(
            title: 'Склады и места хранения',
            initial: initial,
            rows: warehouses,
            multiple: true,
            select: (ids) {
              if (ids.any(
                (id) => locationsByWarehouse[id]?.isNotEmpty != true,
              )) {
                return false;
              }
              setDialogState(() {
                query = PrefixSearch('');
                searchRevision++;
                selected.clear();
                voiced
                  ..clear()
                  ..addAll(ids);
                expandedWarehouses
                  ..clear()
                  ..addAll(ids);
              });
              return true;
            },
            choose: () {
              if (selected.length != 1 || selected.values.single.isEmpty)
                return false;
              finish(dialogContext);
              return true;
            },
            confirmCurrent: () {
              if (selected.length != 1) return false;
              final id = selected.keys.single;
              final locations = locationsByWarehouse[id];
              if (locations == null || locations.isEmpty) return false;
              selected[id] = locations.map((row) => row['id'] as int).toSet();
              finish(dialogContext);
              return true;
            },
            confirm: (ids) {
              for (final id in ids) {
                selected[id] = locationsByWarehouse[id]!
                    .map((row) => row['id'] as int)
                    .toSet();
              }
              finish(dialogContext);
            },
          ),
          content: SizedBox(
            width: 520,
            height:
                ((158 +
                            warehouses.length * 82 +
                            expandedWarehouses.fold<int>(
                                  0,
                                  (n, id) =>
                                      n +
                                      (locationsByWarehouse[id]?.length ?? 0),
                                ) *
                                48) *
                        (MediaQuery.textScalerOf(context).scale(14) / 14))
                    .clamp(180.0, 480.0)
                    .toDouble(),
            child: ListView(
              key: const ValueKey('warehouse-location-list'),
              children: [
                KeyedSubtree(
                  key: ValueKey(searchRevision),
                  child: TextField(
                    key: const ValueKey('warehouse-location-search'),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Склад или место хранения',
                      isDense: true,
                    ),
                    onChanged: (value) =>
                        setDialogState(() => query = PrefixSearch(value)),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${selected.length} ${selected.length == 1
                      ? 'склад'
                      : selected.length >= 2 && selected.length <= 4
                      ? 'склада'
                      : 'складов'} • ${selected.values.fold<int>(0, (n, v) => n + v.length)} мест хранения',
                ),
                Text(
                  selected.isEmpty
                      ? 'Выберите места хранения вручную.'
                      : 'Раскройте склад стрелкой.',
                ),
                const SizedBox(height: 8),
                for (final warehouse in warehouses)
                  Builder(
                    builder: (context) {
                      final warehouseId = warehouse['id'] as int;
                      final locations = locationsByWarehouse[warehouseId]!;
                      final chosen = selected[warehouseId] ?? <int>{};
                      final warehouseMatch = matches(warehouse['name']);
                      final filteredLocations =
                          !query.isEmpty && !warehouseMatch
                          ? locations
                                .where((row) => matches(row['name']))
                                .toList()
                          : locations;
                      if (!warehouseMatch && filteredLocations.isEmpty)
                        return const SizedBox.shrink();
                      final isExpanded =
                          expandedWarehouses.contains(warehouseId) ||
                          (!query.isEmpty && !warehouseMatch);
                      final allSelected =
                          locations.isNotEmpty &&
                          chosen.length == locations.length;
                      return Card(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        child: Column(
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: CheckboxListTile(
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    controlAffinity:
                                        ListTileControlAffinity.leading,
                                    value: chosen.isNotEmpty,
                                    title: Text(warehouse['name'] as String),
                                    subtitle: Text(
                                      locations.isEmpty
                                          ? 'Нет мест хранения'
                                          : chosen.isEmpty
                                          ? voiced.contains(warehouseId)
                                                ? 'Выберите места хранения'
                                                : 'Склад не выбран'
                                          : allSelected
                                          ? 'Все места хранения'
                                          : '${chosen.length} из ${locations.length} мест хранения',
                                    ),
                                    onChanged: locations.isEmpty
                                        ? null
                                        : (value) {
                                            setDialogState(() {
                                              if (value == true) {
                                                selected[warehouseId] =
                                                    locations
                                                        .map(
                                                          (row) =>
                                                              row['id'] as int,
                                                        )
                                                        .toSet();
                                              } else {
                                                selected.remove(warehouseId);
                                              }
                                            });
                                          },
                                  ),
                                ),
                                if (locations.isNotEmpty)
                                  IconButton(
                                    tooltip: isExpanded
                                        ? 'Свернуть места хранения: ${warehouse['name']}'
                                        : 'Развернуть места хранения: ${warehouse['name']}',
                                    icon: Icon(
                                      isExpanded
                                          ? Icons.expand_less
                                          : Icons.expand_more,
                                    ),
                                    onPressed: () {
                                      setDialogState(() {
                                        if (isExpanded) {
                                          expandedWarehouses.remove(
                                            warehouseId,
                                          );
                                        } else {
                                          expandedWarehouses.add(warehouseId);
                                        }
                                      });
                                    },
                                  ),
                              ],
                            ),
                            if (isExpanded) const Divider(height: 1),
                            if (isExpanded)
                              for (final location in filteredLocations)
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
              onPressed: selected.isEmpty ? null : () => finish(dialogContext),
              child: const Text('Продолжить'),
            ),
          ],
        ),
      ),
    );
  }
}
