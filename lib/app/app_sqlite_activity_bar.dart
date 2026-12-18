import 'package:material_ui/material_ui.dart';

import '../core/storage/app_database.dart';

class AppSqliteActivityBar extends StatelessWidget {
  const AppSqliteActivityBar({super.key, required this.database});
  final AppDatabase database;

  @override
  Widget build(
    BuildContext context,
  ) => ValueListenableBuilder<SqliteActivitySnapshot>(
    valueListenable: database.activity,
    builder: (context, activity, _) {
      final theme = Theme.of(context);
      final busy = activity.isBusy;
      final label = busy
          ? (activity.activeOperation ??
                'РћР¶РёРґР°РЅРёРµ РґРѕСЃС‚СѓРїР° Рє Р±Р°Р·Рµ')
          : 'Р‘Р°Р·Р° РґР°РЅРЅС‹С… СЃРІРѕР±РѕРґРЅР°';
      return Material(
        color: theme.colorScheme.surface,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 3,
              child: busy
                  ? const LinearProgressIndicator()
                  : ColoredBox(
                      color: theme.colorScheme.surfaceContainerHighest,
                    ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              child: Row(
                children: [
                  Icon(
                    busy ? Icons.storage_rounded : Icons.check_circle_outline,
                    size: 15,
                    color: busy
                        ? theme.colorScheme.primary
                        : theme.colorScheme.secondary,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
                  if (activity.waitingCount > 0)
                    Text(
                      'Р’ РѕС‡РµСЂРµРґРё: ' + activity.waitingCount.toString(),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  else if (!busy)
                    Text(
                      '0 Р·Р°РґР°С‡',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.secondary,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}
