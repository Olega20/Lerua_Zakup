import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';

class CalendarRepository {
  CalendarRepository({required this.database});

  final AppDatabase database;

  Future<void> _ensureSupplierCards(dynamic db) async {
    await db.execute('''
      INSERT OR IGNORE INTO business_operation_supplier_cards
        (operation_id,supplier_id,calendar_date,request_status)
      SELECT DISTINCT o.id,l.supplier_id,COALESCE(o.calendar_date,DATE('now')),'not_sent'
      FROM business_operations o
      JOIN business_operation_lines l ON l.operation_id=o.id
      WHERE o.business_status='completed' AND l.supplier_id IS NOT NULL
    ''');
  }

  Future<List<Map<String, Object?>>> operationsForDate(DateTime date) async {
    final db = await database.database;
    await _ensureSupplierCards(db);
    final dateKey = _dateKey(date);
    return db.rawQuery(
      '''
      SELECT o.id AS operation_id,o.operation_type,o.calendar_date,
             c.id AS supplier_card_id,c.calendar_date AS supplier_calendar_date,
             c.request_status,
             l.id AS line_id,l.product_id,l.product_moysklad_id_snapshot,
             l.product_name_snapshot,l.quantity,l.uom_name_snapshot,
             l.supplier_id,l.supplier_name_snapshot,
             l.warehouse_id,l.warehouse_name_snapshot,
             s.phone AS supplier_phone,s.preferred_contact_method,
             pm.name AS payment_method_name,org.name AS organization_name
      FROM business_operation_supplier_cards c
      JOIN business_operations o ON o.id=c.operation_id
      JOIN business_operation_lines l
        ON l.operation_id=o.id AND l.supplier_id=c.supplier_id
      LEFT JOIN suppliers s ON s.id=c.supplier_id
      LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id
      LEFT JOIN organizations org ON org.id=pm.organization_id
      WHERE o.business_status='completed' AND c.calendar_date=?
      ORDER BY COALESCE(l.supplier_name_snapshot,'Без поставщика') COLLATE NOCASE,
               COALESCE(l.warehouse_name_snapshot,'Без склада') COLLATE NOCASE,
               l.product_name_snapshot COLLATE NOCASE
    ''',
      [dateKey],
    );
  }

  Future<List<Map<String, Object?>>> linesForSupplierCard(int cardId) async {
    final db = await database.database;
    return db.rawQuery(
      '''
      SELECT l.*,c.calendar_date,c.request_status,
             s.phone AS supplier_phone,s.preferred_contact_method,
             pm.name AS payment_method_name,org.name AS organization_name,
             s.name AS supplier_name
      FROM business_operation_supplier_cards c
      JOIN business_operation_lines l
        ON l.operation_id=c.operation_id AND l.supplier_id=c.supplier_id
      LEFT JOIN suppliers s ON s.id=c.supplier_id
      LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id
      LEFT JOIN organizations org ON org.id=pm.organization_id
      WHERE c.id=?
      ORDER BY l.warehouse_name_snapshot COLLATE NOCASE,l.product_name_snapshot COLLATE NOCASE
    ''',
      [cardId],
    );
  }

  Future<void> updateSupplierCardDate(int cardId, DateTime date) async {
    final db = await database.database;
    await db.update(
      'business_operation_supplier_cards',
      {'calendar_date': _dateKey(date)},
      where: 'id=?',
      whereArgs: [cardId],
    );
  }

  Future<void> updateSupplierCardStatus(int cardId, String status) async {
    if (!{'not_sent', 'not_confirmed', 'confirmed'}.contains(status)) {
      throw ArgumentError.value(status);
    }
    final db = await database.database;
    await db.update(
      'business_operation_supplier_cards',
      {'request_status': status},
      where: 'id=?',
      whereArgs: [cardId],
    );
  }

  Future<void> reassignLineSupplier(int lineId, int supplierId) async {
    final db = await database.database;
    final suppliers = await db.query(
      'suppliers',
      columns: ['id', 'name'],
      where: 'id=?',
      whereArgs: [supplierId],
      limit: 1,
    );
    if (suppliers.isEmpty) throw StateError('Поставщик не найден');
    final lines = await db.query(
      'business_operation_lines',
      where: 'id=?',
      whereArgs: [lineId],
      limit: 1,
    );
    if (lines.isEmpty) throw StateError('Товар не найден');
    final line = lines.first;
    final cards = await db.query(
      'business_operation_supplier_cards',
      where: 'operation_id=? AND supplier_id=?',
      whereArgs: [line['operation_id'], supplierId],
      limit: 1,
    );
    final oldCard = await db.query(
      'business_operation_supplier_cards',
      where: 'operation_id=? AND supplier_id=?',
      whereArgs: [line['operation_id'], line['supplier_id']],
      limit: 1,
    );
    await db.transaction((txn) async {
      await txn.update(
        'business_operation_lines',
        {
          'supplier_id': supplierId,
          'supplier_name_snapshot': suppliers.first['name'],
        },
        where: 'id=?',
        whereArgs: [lineId],
      );
      if (cards.isEmpty && oldCard.isNotEmpty) {
        await txn.insert('business_operation_supplier_cards', {
          'operation_id': line['operation_id'],
          'supplier_id': supplierId,
          'calendar_date': oldCard.first['calendar_date'],
          'request_status': 'not_sent',
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
  }

  Future<void> deleteLine(int lineId) async {
    final db = await database.database;
    await db.delete(
      'business_operation_lines',
      where: 'id=?',
      whereArgs: [lineId],
    );
  }

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
}
