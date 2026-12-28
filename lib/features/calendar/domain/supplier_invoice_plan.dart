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
    final factor = base
        ? 1.0
        : ((line['conversion_factor_snapshot'] as num?)?.toDouble() ?? 1.0);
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
