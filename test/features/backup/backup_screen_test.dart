import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/features/backup/data/backup_service.dart';
import 'package:lerua_zakup/features/backup/presentation/backup_screen.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_dispatcher.dart';

class _BackupFake extends Fake implements BackupService {
  String? folder;
  bool fail = false;
  Completer<void>? wait;
  List<Map<String, dynamic>> copies = [];
  @override
  Future<String?> folderUri() async {
    if (wait != null) await wait!.future;
    if (fail) throw StateError('unavailable');
    return folder;
  }

  @override
  Future<DateTime?> lastBackupAt() async =>
      copies.isEmpty ? null : DateTime(2026, 12, 25, 11, 45);
  @override
  Future<List<Map<String, dynamic>>> backups() async => copies;
  @override
  Future<int> journalRetentionDays() async => 30;
}

class _ApiFake extends Fake implements ApiTaskDispatcher {}

void main() {
  Future<void> show(WidgetTester tester, _BackupFake fake) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: BackupScreen(service: fake, api: _ApiFake()),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'backup distinguishes loading and unselected folder from empty saved copies',
    (tester) async {
      final fake = _BackupFake()..wait = Completer<void>();
      await show(tester, fake);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.textContaining('Выбрана внешняя папка'), findsNothing);
      fake.wait!.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('Папка не выбрана'), findsOneWidget);
      expect(find.text('Резервных копий пока нет'), findsOneWidget);
      final create = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Создать резервную копию'),
      );
      expect(create.onPressed, isNull);
    },
  );
  testWidgets(
    'backup initial load error retries and does not masquerade as empty data',
    (tester) async {
      final fake = _BackupFake()..fail = true;
      await show(tester, fake);
      await tester.pumpAndSettle();
      expect(find.text('Не удалось загрузить резервные копии'), findsOneWidget);
      expect(find.text('Резервных копий пока нет'), findsNothing);
      fake.fail = false;
      fake.folder = 'app://backups';
      await tester.tap(find.text('Повторить'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Внутреннее хранилище'), findsOneWidget);
    },
  );
  testWidgets(
    'backup retains existing copies on refresh failure and restore cancel is safe',
    (tester) async {
      final fake = _BackupFake()
        ..folder = 'app://backups'
        ..copies = [
          {
            'name': 'backup.zip',
            'modified': DateTime(2026, 12, 25).millisecondsSinceEpoch,
            'uri': 'test',
          },
        ];
      await show(tester, fake);
      await tester.pumpAndSettle();
      expect(find.text('backup.zip'), findsOneWidget);
      fake.fail = true;
      await tester.tap(find.byTooltip('Обновить'));
      await tester.pumpAndSettle();
      expect(find.text('backup.zip'), findsOneWidget);
      expect(find.text('Не удалось обновить сведения'), findsOneWidget);
      await tester.ensureVisible(find.text('Восстановить из файла'));
      await tester.tap(find.text('Восстановить из файла'));
      await tester.pumpAndSettle();
      expect(find.text('Восстановить резервную копию?'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
}
