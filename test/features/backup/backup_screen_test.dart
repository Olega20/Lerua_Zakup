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
  String? restoredUri;
  BackupRestoreResult restoreResult = BackupRestoreResult.cancelled;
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
  @override
  Future<BackupRestoreResult> restoreSelectedBackup({String? uri}) async {
    restoredUri = uri;
    return restoreResult;
  }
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
  testWidgets(
    'restore from saved file names it in confirmation and uses its URI',
    (tester) async {
      final fake = _BackupFake()
        ..folder = 'app://backups'
        ..restoreResult = BackupRestoreResult.restored
        ..copies = [
          {
            'name': 'lerua_zakup_test.db',
            'modified': 123,
            'uri': 'app-backup:///lerua_zakup_test.db',
          },
        ];
      await show(tester, fake);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('Восстановить эту копию'));
      await tester.tap(find.byTooltip('Восстановить эту копию'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('lerua_zakup_test.db'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Восстановить'));
      await tester.pumpAndSettle();
      expect(fake.restoredUri, 'app-backup:///lerua_zakup_test.db');
    },
  );
  testWidgets(
    'restore warning distinguishes committed database from service failure',
    (tester) async {
      final fake = _BackupFake()
        ..folder = 'app://backups'
        ..restoreResult = BackupRestoreResult.restoredWithWarnings;
      await show(tester, fake);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Восстановить из файла'));
      await tester.tap(find.text('Восстановить из файла'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Восстановить'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'База восстановлена, но не удалось завершить обслуживание',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Перезапустите приложение'), findsOneWidget);
      expect(find.textContaining('Операция не выполнена'), findsNothing);
    },
  );
  testWidgets(
    'missing provider timestamp is shown as unknown in list and confirmation',
    (tester) async {
      final fake = _BackupFake()
        ..folder = 'app://backups'
        ..copies = [
          {
            'name': 'lerua_zakup_unknown.db',
            'modified': 0,
            'uri': 'app-backup:///lerua_zakup_unknown.db',
          },
        ];
      await show(tester, fake);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('Восстановить эту копию'));
      expect(find.text('Дата неизвестна'), findsOneWidget);
      await tester.tap(find.byTooltip('Восстановить эту копию'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('Дата неизвестна'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('1970'), findsNothing);
    },
  );
  testWidgets('cancelling native picker never claims successful restoration', (
    tester,
  ) async {
    final fake = _BackupFake()..folder = 'app://backups';
    await show(tester, fake);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Восстановить из файла'));
    await tester.tap(find.text('Восстановить из файла'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Восстановить'));
    await tester.pumpAndSettle();
    expect(find.textContaining('База восстановлена'), findsNothing);
    expect(find.textContaining('Операция не выполнена'), findsNothing);
  });
}
