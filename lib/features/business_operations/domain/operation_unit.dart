// Old drafts can contain the former UI placeholder instead of a unit name.
Future<Map<String, Object?>?> resolveOperationUnit(
  Map<String, Object?> line,
  int id,
  Future<Map<String, Object?>?> Function(int) lookup,
) async {
  String? validName(Object? value) {
    final name = value?.toString().trim() ?? '';
    if (name.isEmpty || name == 'Ед.' || name == 'Ед') return null;
    return name;
  }

  final display = validName(line['display_uom_name_snapshot']);
  final name =
      validName(line['custom_uom_name_snapshot']) ??
      validName((await lookup(id))?['name']) ??
      (display != line['uom_name_snapshot'] ? display : null);
  if (name == null) return null;
  return {
    'id': id,
    'name': name,
    'base_quantity': line['conversion_factor_snapshot'] ?? 1.0,
  };
}
