/// Immutable, pure plan used by both acceptance preview and durable queue.
class SupplierInvoiceEntry {
  const SupplierInvoiceEntry({
    required this.lineId,
    required this.productId,
    required this.productName,
    required this.kind,
    required this.quantity,
    required this.unit,
    required this.amountCents,
    required this.destinationId,
    required this.destinationName,
    required this.useBaseUnit,
  });
  final int lineId;
  final String productId,
      productName,
      kind,
      unit,
      destinationId,
      destinationName;
  final double quantity;
  final int amountCents;
  final bool useBaseUnit;
  Map<String, Object?> position({required bool supply}) => {
    'quantity': quantity,
    if (supply) 'price': amountCents / quantity,
    'assortment': invoiceMeta(kind, productId),
  };
}

class SupplierInvoiceMovement {
  SupplierInvoiceMovement(
    this.destinationId,
    this.destinationName,
    List<SupplierInvoiceEntry> entries,
  ) : entries = List.unmodifiable(entries);
  final String destinationId, destinationName;
  final List<SupplierInvoiceEntry> entries;
  int get lineCount => entries.length;
}

class SupplierInvoiceStep {
  const SupplierInvoiceStep(this.uid, this.kind, this.destination, this.body);
  final String uid, kind, destination;
  final Map<String, Object?> body;
  String get path => '/entity/$kind';
  String get externalCode => body['externalCode'] as String;
}

class SupplierInvoicePreview {
  SupplierInvoicePreview({
    required this.organizationId,
    required this.supplierId,
    required this.primaryWarehouseId,
    required this.primaryWarehouseName,
    required List<SupplierInvoiceEntry> entries,
    required List<SupplierInvoiceMovement> movements,
  }) : entries = List.unmodifiable(entries),
       movements = List.unmodifiable(movements);
  final String organizationId,
      supplierId,
      primaryWarehouseId,
      primaryWarehouseName;
  final List<SupplierInvoiceEntry> entries;
  final List<SupplierInvoiceMovement> movements;
  List<SupplierInvoiceStep> steps(String uid, String moment) => [
    SupplierInvoiceStep(uid, 'supply', primaryWarehouseName, {
      'name': '',
      'moment': moment,
      'externalCode': 'LZ-SUP-$uid',
      'applicable': true,
      'organization': invoiceMeta('organization', organizationId),
      'agent': invoiceMeta('counterparty', supplierId),
      'store': invoiceMeta('store', primaryWarehouseId),
      'positions': entries.map((e) => e.position(supply: true)).toList(),
    }),
    for (var i = 0; i < movements.length; i++)
      SupplierInvoiceStep(
        '$uid-move-${i + 1}',
        'move',
        movements[i].destinationName,
        {
          'name': '',
          'moment': moment,
          'externalCode': 'LZ-MOVE-$uid-${i + 1}',
          'applicable': true,
          'organization': invoiceMeta('organization', organizationId),
          'sourceStore': invoiceMeta('store', primaryWarehouseId),
          'targetStore': invoiceMeta('store', movements[i].destinationId),
          'positions': movements[i].entries
              .map((e) => e.position(supply: false))
              .toList(),
        },
      ),
  ];
}

Map<String, Object?> invoiceMeta(String type, String id) => {
  'meta': {
    'href': 'https://api.moysklad.ru/api/remap/1.2/entity/$type/$id',
    'type': type,
    'mediaType': 'application/json',
  },
};
String _required(Object? value, String field) {
  final s = value?.toString().trim();
  if (s == null || s.isEmpty)
    throw StateError('Не указан $field в позиции накладной.');
  return s;
}

int? invoiceAmountCents(Map<String, Object?> item) {
  final cents = item['totalAmountCents'];
  if (cents is int) return cents;
  final raw = item['totalAmount'];
  if (raw is! num || !raw.isFinite || raw < 0) return null;
  final m = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(raw.toString());
  if (m == null) return null;
  final whole = int.tryParse(m.group(1)!);
  if (whole == null) return null;
  final fraction = (m.group(2) ?? '').padRight(2, '0');
  return whole * 100 + (fraction.isEmpty ? 0 : int.parse(fraction));
}

/// Validate the original request snapshot before converting the newly
/// entered receipt quantity. The accepted quantity may differ from the
/// requested quantity, but its unit must still be unambiguous.
/// Calendar rows provide their derived visible label/amount; raw DB rows
/// can provide the stored label or the current custom-unit lookup name.
double supplierInvoiceConversionFactor(Map<String, Object?> line) =>
    supplierInvoiceUnitSnapshot(line).factor;

({double factor, String visibleUnit}) supplierInvoiceUnitSnapshot(
  Map<String, Object?> line,
) {
  Never invalid() => throw StateError(
    'Не удалось однозначно пересчитать количество «${line['product_name_snapshot'] ?? ''}». Проверьте единицу товара.',
  );
  String? unit(Object? value) {
    final normalized = value?.toString().trim().toLowerCase();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }

  String? customName(Object? value) {
    final n = unit(value);
    return n == 'шт' || n == 'шт.' ? null : n;
  }

  bool near(double a, double b) =>
      a.isFinite &&
      b.isFinite &&
      (a - b).abs() <= 1e-10 * (a.abs() > b.abs() ? a.abs() : b.abs());
  double? amount(Object? value) {
    if (value == null) return null;
    if (value is! num || !value.isFinite || value <= 0) invalid();
    return value.toDouble();
  }

  final base = unit(line['uom_name_snapshot']);
  if (base == null || base == 'не указано') invalid();
  final rawFactor = line['conversion_factor_snapshot'];
  if (rawFactor != null &&
      (rawFactor is! num || !rawFactor.isFinite || rawFactor < 0))
    invalid();
  final factor = (rawFactor as num?)?.toDouble();
  final storedUnit = unit(line['display_uom_name_snapshot']);
  final explicitCustom =
      customName(line['custom_uom_name_snapshot']) ??
      customName(line['current_custom_unit_name']) ??
      (storedUnit != base ? customName(storedUnit) : null);
  final shownUnit = unit(line['calendar_uom_name_snapshot']);
  final hasVisible = line.containsKey('calendar_uom_name_snapshot');
  if (hasVisible && shownUnit == null) invalid();
  if (explicitCustom != null &&
      shownUnit != null &&
      explicitCustom != shownUnit)
    invalid();
  final visible = shownUnit ?? explicitCustom ?? base;
  final isCustom = visible != base;
  final customId = line['custom_unit_id_snapshot'];
  final currentBase = amount(line['quantity']);
  final calendarQty = amount(line['calendar_quantity']);
  final storedQty = amount(line['display_quantity']);
  if (!isCustom) {
    // Native legacy rows had no explicit conversion. Zero is also a legacy
    // default, not evidence that a known custom unit converts to zero.
    if ((customId != null &&
            (explicitCustom != base || factor == null || !near(factor, 1))) ||
        explicitCustom != null && explicitCustom != base ||
        factor != null && factor != 0 && !near(factor, 1) ||
        storedUnit != null && storedUnit != base)
      invalid();
    if (currentBase != null &&
            calendarQty != null &&
            !near(currentBase, calendarQty) ||
        currentBase != null &&
            storedQty != null &&
            !near(currentBase, storedQty))
      invalid();
    return (factor: 1.0, visibleUnit: visible);
  }
  if (factor == null || factor <= 0 || currentBase == null) invalid();
  // Bare visible custom labels are accepted only in the actual calendar
  // snapshot. The authoritative DB will independently derive this label
  // from stored metadata or the custom-unit join before reserving rows.
  if (explicitCustom == null && shownUnit == null) invalid();
  final baseStorage =
      line['use_base_unit_snapshot'] == 1 ||
      line['use_base_unit_snapshot'] == true ||
      (customId != null && storedUnit == base);
  if (storedUnit != null && storedUnit != (baseStorage ? base : visible))
    invalid();
  if (calendarQty != null && !near(calendarQty * factor, currentBase))
    invalid();
  if (storedQty != null &&
      !near(baseStorage ? storedQty : storedQty * factor, currentBase))
    invalid();
  return (factor: factor, visibleUnit: visible);
}

SupplierInvoicePreview previewSupplierInvoice(
  List<Map<String, Object?>> items,
) {
  if (items.isEmpty) throw ArgumentError('Нет позиций для приёмки.');
  String? org, supplier;
  final entries = <SupplierInvoiceEntry>[];
  final ids = <int>{};
  final names = <String, String>{};
  for (final item in items) {
    final raw = item['line'];
    if (raw is! Map) throw ArgumentError('Некорректная строка.');
    final line = Map<String, Object?>.from(raw);
    final id = (line['id'] ?? line['line_id']);
    if (id is! int || !ids.add(id))
      throw ArgumentError('Неверная или повторная строка накладной.');
    final currentOrg = _required(
      line['organization_moysklad_id_snapshot'] ??
          line['organization_moysklad_id'],
      'организация',
    );
    final currentSupplier = _required(
      line['supplier_moysklad_id'],
      'поставщик',
    );
    if ((org != null && org != currentOrg) ||
        (supplier != null && supplier != currentSupplier))
      throw StateError(
        'В накладной разные организации или поставщики. Разделите заявку.',
      );
    org = currentOrg;
    supplier = currentSupplier;
    final kind = line['product_kind_snapshot']?.toString() ?? 'product';
    if (kind != 'product' && kind != 'service')
      throw StateError('Неподдерживаемый тип позиции: $kind');
    final destination = _required(
      line['warehouse_moysklad_id_snapshot'],
      'склад',
    );
    final name =
        (line['warehouse_name_snapshot']?.toString().trim().isNotEmpty == true)
        ? line['warehouse_name_snapshot'].toString().trim()
        : destination;
    if (names.containsKey(destination) && names[destination] != name)
      throw StateError('Противоречивое название склада. Обновите календарь.');
    names[destination] = name;
    final base = item['useBaseUnit'] == true;
    final conversion = supplierInvoiceConversionFactor(line);
    final factor = base ? 1.0 : conversion;
    final shown = (item['displayQuantity'] as num?)?.toDouble();
    final qty = (shown ?? 0) * factor;
    final cents = invoiceAmountCents(item);
    if (!factor.isFinite ||
        factor <= 0 ||
        !qty.isFinite ||
        qty <= 0 ||
        cents == null ||
        cents < 0)
      throw ArgumentError('Проверьте количество, единицу и сумму позиции.');
    entries.add(
      SupplierInvoiceEntry(
        lineId: id,
        productId: _required(line['product_moysklad_id_snapshot'], 'товар'),
        productName: line['product_name_snapshot']?.toString() ?? '',
        kind: kind,
        quantity: qty,
        unit: line['uom_name_snapshot']?.toString() ?? '',
        amountCents: cents,
        destinationId: destination,
        destinationName: name,
        useBaseUnit: base,
      ),
    );
  }
  final destinations = names.keys.toList()
    ..sort((a, b) {
      final n = names[a]!.toLowerCase().compareTo(names[b]!.toLowerCase());
      return n != 0 ? n : a.compareTo(b);
    });
  final primary = destinations.first;
  final movements = <SupplierInvoiceMovement>[];
  for (final dest in destinations.skip(1)) {
    final rows = entries.where((e) => e.destinationId == dest).toList();
    if (rows.any((e) => e.kind == 'service'))
      throw StateError(
        'Услугу нельзя переместить на другой склад. Разделите накладную.',
      );
    movements.add(SupplierInvoiceMovement(dest, names[dest]!, rows));
  }
  return SupplierInvoicePreview(
    organizationId: org!,
    supplierId: supplier!,
    primaryWarehouseId: primary,
    primaryWarehouseName: names[primary]!,
    entries: entries,
    movements: movements,
  );
}

/// Exact readback matcher. Handles explicit and metadata-expanded positions;
/// balance is matched as a multiset so duplicate product rows cannot vanish.
bool invoiceDocumentMatches(
  Map<String, Object?> expected,
  Map<String, dynamic> remote,
  List<dynamic> remotePositions,
) {
  if (remote['applicable'] != true ||
      remote['externalCode'] != expected['externalCode'] ||
      (remote['id']?.toString().trim().isEmpty ?? true))
    return false;
  String? href(Object? v) => v is Map && v['meta'] is Map
      ? (v['meta'] as Map)['href']?.toString().split('?').first
      : null;
  for (final field in [
    'organization',
    'agent',
    'store',
    'sourceStore',
    'targetStore',
  ]) {
    if (expected.containsKey(field) &&
        href(expected[field]) != href(remote[field]))
      return false;
  }
  final positions = expected['positions'];
  if (positions is! List || positions.length != remotePositions.length)
    return false;
  if (expected.containsKey('agent') && remote.containsKey('sum')) {
    final sum = remote['sum'];
    final expectedSum = positions.fold<double>(0, (total, p) {
      if (p is! Map || p['price'] is! num || p['quantity'] is! num)
        return double.nan;
      return total + (p['price'] as num) * (p['quantity'] as num);
    });
    if (sum is! num ||
        !sum.isFinite ||
        !expectedSum.isFinite ||
        (sum - expectedSum.round()).abs() > 0.005)
      return false;
  }
  final remaining = List<dynamic>.from(remotePositions);
  for (final e in positions) {
    if (e is! Map) return false;
    final i = remaining.indexWhere((r) {
      if (r is! Map || href(r['assortment']) != href(e['assortment']))
        return false;
      if (r.containsKey('discount') &&
          (r['discount'] is! num || r['discount'] != 0))
        return false;
      final eq = e['quantity'];
      final rq = r['quantity'];
      if (eq is! num || rq is! num || !rq.isFinite || (eq - rq).abs() > 1e-8)
        return false;
      if (e.containsKey('price')) {
        final price = r['price'];
        if (price is! num ||
            !price.isFinite ||
            ((price * rq) - (e['price'] as num) * eq).abs() > 0.005)
          return false;
      }
      return true;
    });
    if (i < 0) return false;
    remaining.removeAt(i);
  }
  return remaining.isEmpty;
}
