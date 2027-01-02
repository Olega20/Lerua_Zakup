import 'package:material_ui/material_ui.dart';

import '../../../core/formatting/display_format.dart';
import '../domain/dashboard_summary.dart';

class DashboardPanel extends StatelessWidget {
  const DashboardPanel({
    super.key,
    required this.summary,
    required this.date,
    required this.today,
    required this.onOpenDate,
  });
  final DashboardSummary summary;
  final DateTime date;
  final DateTime today;
  final ValueChanged<DateTime> onOpenDate;
  String _day(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}';
  String _money(double amount) =>
      '${moneyDisplay(amount.toStringAsFixed(amount == amount.roundToDouble() ? 0 : 2).replaceAll('.', ','))} ₽';
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final texts = Theme.of(context).textTheme;
    final progress = summary.total == 0
        ? 0.0
        : summary.accepted / summary.total;
    final incomplete = summary.missingCashPrices + summary.unknownPayment;
    final cash = Card(
      color: colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Наличными к подготовке', style: texts.labelMedium),
            const SizedBox(height: 4),
            Text(
              incomplete > 0 && summary.knownCash == 0
                  ? 'Не рассчитано'
                  : _money(summary.knownCash),
              style: texts.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            if (incomplete > 0)
              Text(
                'не рассчитано: $incomplete поз.',
                style: texts.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
    final ring = Row(
      children: [
        SizedBox(
          width: 90,
          height: 90,
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox.expand(
                child: CircularProgressIndicator(
                  value: progress,
                  strokeWidth: 8,
                  backgroundColor: colors.surfaceContainerHighest,
                  color: colors.primary,
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(11),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    summary.total == 0
                        ? 'Нет заявок'
                        : '${summary.accepted} из ${summary.total}',
                    style: texts.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Принято ${summary.accepted}', style: texts.bodyMedium),
              const SizedBox(height: 4),
              Text('Осталось ${summary.remaining}', style: texts.bodyMedium),
            ],
          ),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          DashboardSummary.dateKey(date) == DashboardSummary.dateKey(today)
              ? 'План на сегодня'
              : 'План на ${_day(date)}',
          style: texts.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, c) =>
              c.maxWidth >= 330 &&
                  MediaQuery.textScalerOf(context).scale(14) <= 16
              ? Row(
                  children: [
                    Expanded(flex: 3, child: ring),
                    Expanded(flex: 2, child: cash),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [ring, const SizedBox(height: 4), cash],
                ),
        ),
        const SizedBox(height: 6),
        if (summary.nextDate != null)
          Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              key: const ValueKey('dashboard-next-delivery'),
              leading: Icon(
                Icons.local_shipping_outlined,
                color: colors.primary,
              ),
              title: Text(
                '${_day(summary.nextDate!)} · Заявки: ${summary.nextCount}',
              ),
              subtitle: const Text('Следующая поставка'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => onOpenDate(summary.nextDate!),
            ),
          )
        else
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text('Ближайших поставок нет'),
          ),
      ],
    );
  }
}
