import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/features/warehouse_journal/presentation/warehouse_journal_screen.dart';

void main() {
  test(
    'warehouse journal labels deleted purchase, order and transfer entries',
    () {
      expect(journalEntryTypeLabel('purchase'), 'Закупка');
      expect(journalEntryTypeLabel('order'), 'Заказ');
      expect(journalEntryTypeLabel('transfer'), 'Перемещение');
      expect(journalStateLabel('deleted'), 'Удалена');
      expect(journalEventLabel('operation_deleted'), 'Операция удалена');
    },
  );
}
