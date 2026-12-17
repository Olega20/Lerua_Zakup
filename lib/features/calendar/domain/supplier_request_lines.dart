/// Removes duplicate representations of the same base quantity from a
/// supplier request while keeping the more useful display-unit row.
List<Map<String, Object?>> collapseEquivalentSupplierRequestLines(
  List<Map<String, Object?>> lines,
) {
  final result = <Map<String, Object?>>[];
  for (final line in lines) {
    final productId =
        line['product_moysklad_id_snapshot'] ?? line['product_id'];
    final quantity = (line['quantity'] as num?)?.toDouble();
    final usesDisplayUnit = _usesDisplayUnit(line);
    var equivalentIndex = -1;
    if (productId != null && quantity != null && quantity.isFinite) {
      for (var index = 0; index < result.length; index++) {
        final existing = result[index];
        final existingProductId =
            existing['product_moysklad_id_snapshot'] ?? existing['product_id'];
        final existingQuantity = (existing['quantity'] as num?)?.toDouble();
        if (existingProductId?.toString() == productId.toString() &&
            existingQuantity != null &&
            existingQuantity.isFinite &&
            (existingQuantity - quantity).abs() <= 0.000001 &&
            _usesDisplayUnit(existing) != usesDisplayUnit) {
          equivalentIndex = index;
          break;
        }
      }
    }
    if (equivalentIndex == -1) {
      result.add(line);
    } else if (usesDisplayUnit && !_usesDisplayUnit(result[equivalentIndex])) {
      result[equivalentIndex] = line;
    }
  }
  return result;
}

bool _usesDisplayUnit(Map<String, Object?> line) {
  final customUnit = line['custom_uom_name_snapshot']?.toString().trim();
  if (customUnit != null && customUnit.isNotEmpty) return true;
  final displayUnit = line['display_uom_name_snapshot']?.toString().trim();
  final baseUnit = line['uom_name_snapshot']?.toString().trim();
  return displayUnit != null &&
      displayUnit.isNotEmpty &&
      displayUnit != baseUnit;
}

/// For each source operation, route an unsplit multi-warehouse receipt to the
/// alphabetically first warehouse. Storage locations do not participate:
/// they are local subdivisions of a warehouse, not separate receipt stores.
List<Map<String, Object?>> useFirstAlphabeticalWarehousePerOperation(
  List<Map<String, Object?>> lines,
) {
  final groups = <Object, List<Map<String, Object?>>>{};
  for (var index = 0; index < lines.length; index++) {
    final line = lines[index];
    final operationId = line['operation_id'];
    final key = operationId ??
        'line:${line['line_id'] ?? line['id'] ?? index}';
    groups.putIfAbsent(key, () => []).add(line);
  }

  final result = <Map<String, Object?>>[];
  for (final operationLines in groups.values) {
    final sorted = [...operationLines]
      ..sort((a, b) {
        final aName = (a['warehouse_name_snapshot'] as String? ?? '')
            .trim()
            .toLowerCase();
        final bName = (b['warehouse_name_snapshot'] as String? ?? '')
            .trim()
            .toLowerCase();
        final byName = aName.compareTo(bName);
        if (byName != 0) return byName;
        return (a['warehouse_moysklad_id_snapshot'] ?? a['warehouse_id'] ?? '')
            .toString()
            .compareTo(
              (b['warehouse_moysklad_id_snapshot'] ??
                      b['warehouse_id'] ??
                      '')
                  .toString(),
            );
      });
    final selectedWarehouse = sorted.first;
    for (final line in operationLines) {
      result.add({
        ...line,
        'warehouse_id': selectedWarehouse['warehouse_id'],
        'warehouse_name_snapshot':
            selectedWarehouse['warehouse_name_snapshot'],
        'warehouse_moysklad_id_snapshot':
            selectedWarehouse['warehouse_moysklad_id_snapshot'],
      });
    }
  }
  return result;
}
