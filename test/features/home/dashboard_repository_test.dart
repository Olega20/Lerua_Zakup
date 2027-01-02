import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:lerua_zakup/features/home/domain/dashboard_summary.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  test(
    'dashboard reads exact local dates and never creates or rolls cards',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      final db = await database.database;
      final supplier = await db.insert('suppliers', {
        'moysklad_id': 'dashboard-supplier',
        'name': 'Поставщик',
      });
      final product = await db.insert('products', {
        'moysklad_id': 'dashboard-product',
        'name': 'Товар',
        'kind': 'product',
        'purchase_price': 10.0,
      });
      final method = await db.insert('payment_methods', {
        'name': 'Наличный расчёт',
        'created_at': 1,
        'updated_at': 1,
      });
      await db.update(
        'suppliers',
        {'payment_method_id': method},
        where: 'id=?',
        whereArgs: [supplier],
      );
      Future<int> put(
        String tag,
        String day,
        String type, {
        String status = 'completed',
        int? received,
        double quantity = 2,
      }) async {
        final id = await db.insert('business_operations', {
          'operation_uid': tag,
          'operation_type': type,
          'business_status': status,
          'calendar_date': day,
          'created_at': 1,
          'updated_at': 1,
        });
        await db.insert('business_operation_lines', {
          'operation_id': id,
          'product_id': product,
          'product_moysklad_id_snapshot': 'dashboard-product',
          'product_name_snapshot': 'Товар',
          'supplier_id': supplier,
          'quantity': quantity,
          'uom_name_snapshot': 'кг',
          'warehouse_name_snapshot': 'Склад',
          'received_at': received,
        });
        return id;
      }

      await put('late', '2001-01-01', 'order');
      await put('today', '2090-02-01', 'order');
      final relocated = await put('relocated', '2090-02-05', 'purchase');
      await db.insert('business_operation_supplier_cards', {
        'operation_id': relocated,
        'supplier_id': supplier,
        'calendar_date': '2090-02-01',
        'request_status': 'not_sent',
      });
      await put('future', '2090-02-02', 'purchase');
      await put('further', '2090-02-03', 'purchase');
      await put('transfer', '2090-02-01', 'transfer');
      await put('draft', '2090-02-01', 'order', status: 'draft');
      final before = await db.query('business_operation_supplier_cards');
      final selected = DateTime(2090, 2, 1);
      final rows = await CalendarRepository(database: database)
          .homeDashboardRows(selected);
      final result = DashboardSummary.fromRows(selected, rows);
      expect(rows, hasLength(3));
      expect(result.total, 1);
      expect(result.knownCash, 40);
      expect(result.nextDate, DateTime(2090, 2, 2));
      expect(await db.query('business_operation_supplier_cards'), before);
    },
  );
}
