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
    expect(find.text('Р‘Р°Р·Р° РґР°РЅРЅС‹С… СЃРІРѕР±РѕРґРЅР°'), findsOneWidget);
    database.activity.value = const SqliteActivitySnapshot(
      activeOperation: 'РЎРѕС…СЂР°РЅРµРЅРёРµ РїСЂРёС‘РјРєРё',
      waitingCount: 2,
    );
    await tester.pump();
    expect(find.text('РЎРѕС…СЂР°РЅРµРЅРёРµ РїСЂРёС‘РјРєРё'), findsOneWidget);
    expect(find.text('Р’ РѕС‡РµСЂРµРґРё: 2'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    database.activity.dispose();
  });
}
