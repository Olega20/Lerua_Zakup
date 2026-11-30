import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';

class CalendarRepository {
  CalendarRepository({required this.database});

  final AppDatabase database;

  Future<List<Map<String, Object?>>> operationsForDate(DateTime date) async {
    final db = await database.database;
    final dateKey =
        '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    return db.rawQuery(
      '''
      SELECT o.id AS operation_id,o.operation_type,o.calendar_date,
             l.id AS line_id,l.product_id,l.product_moysklad_id_snapshot,
             l.product_name_snapshot,l.quantity,l.uom_name_snapshot,
             l.supplier_id,l.supplier_name_snapshot,
             l.warehouse_id,l.warehouse_name_snapshot
      FROM business_operations o
      JOIN business_operation_lines l ON l.operation_id=o.id
      WHERE o.business_status='completed' AND o.calendar_date=?
      ORDER BY COALESCE(l.supplier_name_snapshot,'Без поставщика') COLLATE NOCASE,
               COALESCE(l.warehouse_name_snapshot,'Без склада') COLLATE NOCASE,
               l.product_name_snapshot COLLATE NOCASE
      ''',
      [dateKey],
    );
  }
}
