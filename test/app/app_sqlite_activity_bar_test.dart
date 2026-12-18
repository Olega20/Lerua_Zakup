import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/app/app_sqlite_activity_bar.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';

void main() {
  testWidgets('shows idle and active SQLite states', (tester) async {
    final database = AppDatabase();
    await tester.pumpWidget(
      MaterialApp(home: AppSqliteActivityBar(database: database)),
    );
    expect(find.text('База данных свободна'), findsOneWidget);
    database.activity.value = const SqliteActivitySnapshot(
      activeOperation: 'Сохранение приёмки',
      waitingCount: 2,
    );
    await tester.pump();
    expect(find.text('Сохранение приёмки'), findsOneWidget);
    expect(find.text('В очереди: 2'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    database.activity.dispose();
  });
}
