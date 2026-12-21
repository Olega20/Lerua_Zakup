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
        final sameWarehouse =
            (existing['warehouse_id'] ?? existing['warehouse_name_snapshot'])
                ?.toString() ==
            (line['warehouse_id'] ?? line['warehouse_name_snapshot'])
                ?.toString();
        if (sameWarehouse &&
            existingProductId?.toString() == productId.toString() &&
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

/// Routes every line in one unsplit receipt to the alphabetically first
/// warehouse that actually occurs among the selected request lines.
/// Warehouses absent from this card are never considered. Storage locations
/// do not participate because they are subdivisions within a warehouse.
List<Map<String, Object?>> useFirstAlphabeticalWarehouseForReceipt(
  List<Map<String, Object?>> lines,
) {
  if (lines.isEmpty) return [];

  final sorted = [...lines]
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
            (b['warehouse_moysklad_id_snapshot'] ?? b['warehouse_id'] ?? '')
                .toString(),
          );
    });
  final selectedWarehouse = sorted.first;

  return [
    for (final line in lines)
      {
        ...line,
        'warehouse_id': selectedWarehouse['warehouse_id'],
        'warehouse_name_snapshot': selectedWarehouse['warehouse_name_snapshot'],
        'warehouse_moysklad_id_snapshot':
            selectedWarehouse['warehouse_moysklad_id_snapshot'],
      },
  ];
}
