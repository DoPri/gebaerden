import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:material_ui/material_ui.dart';

import '../db/database.dart';
import '../srs/stats.dart';
import '../theme.dart';
import '../util/text.dart';
import 'live.dart';
import 'widgets/pieces.dart';

const _months = [
  'Januar',
  'Februar',
  'März',
  'April',
  'Mai',
  'Juni',
  'Juli',
  'August',
  'September',
  'Oktober',
  'November',
  'Dezember',
];

/// How many answers a day needs for each shade.
const _steps = [1, 10, 30, 60];

Color _shade(AppColors c, int answers) {
  final level = _steps.where((s) => answers >= s).length;
  return Color.lerp(c.surface2, c.accent, level / _steps.length)!;
}

/// All answers of a year, one square per day.
class CalendarScreen extends StatefulWidget {
  const CalendarScreen({required this.db, this.now, super.key});

  final AppDatabase db;
  final DateTime? now;

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen>
    with LiveReload<CalendarScreen> {
  Map<DateTime, int>? _days;
  late var _year = _today.year;

  DateTime get _today => widget.now ?? DateTime.now();

  @override
  AppDatabase get db => widget.db;

  @override
  TableUpdateQuery get watched => TableUpdateQuery.onAllTables([db.reviews]);

  @override
  void initState() {
    super.initState();
    reload();
  }

  @override
  Future<void> reload() async {
    final days = await reviewsPerDay(db);
    if (mounted) setState(() => _days = days);
  }

  @override
  Widget build(BuildContext context) => DetailScaffold(
    title: 'Lernkalender',
    body: switch (_days) {
      null => const SizedBox.shrink(),
      final days => _calendar(days),
    },
  );

  Widget _calendar(Map<DateTime, int> days) {
    final year = {
      for (final MapEntry(:key, :value) in days.entries)
        if (key.year == _year) key: value,
    };
    final answers = year.values.fold(0, (sum, n) => sum + n);

    return ListView(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _turn(
              -1,
              Icons.chevron_left,
              'Voriges Jahr',
              days.keys.any((d) => d.year < _year),
            ),
            Text('$_year', style: Theme.of(context).textTheme.titleMedium),
            _turn(1, Icons.chevron_right, 'Nächstes Jahr', _year < _today.year),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Text(
            year.isEmpty
                ? 'In diesem Jahr hast du '
                      '${_year == _today.year ? 'noch ' : ''}nicht gelernt.'
                : 'Du hast an ${count(year.length, 'Tag', 'Tagen')} gelernt und '
                      '${count(answers, 'Karte', 'Karten')} beantwortet.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: context.colors.fgMuted),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: LayoutBuilder(
            builder: (context, constraints) {
              const gap = 16.0;
              final columns = (constraints.maxWidth / 130).ceil();
              final width =
                  (constraints.maxWidth - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (var month = 1; month <= 12; month++)
                    SizedBox(
                      // Rounding must not push December into another row.
                      width: width.floorToDouble(),
                      child: _Month(
                        first: DateTime(_year, month),
                        today: _today,
                        days: year,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        const Padding(padding: EdgeInsets.all(16), child: _Legend()),
      ],
    );
  }

  Widget _turn(int by, IconData icon, String label, bool enabled) => IconButton(
    icon: Icon(icon),
    color: context.colors.fgMuted,
    tooltip: label,
    onPressed: enabled ? () => setState(() => _year += by) : null,
  );
}

class _Month extends StatelessWidget {
  const _Month({required this.first, required this.today, required this.days});

  final DateTime first;
  final DateTime today;
  final Map<DateTime, int> days;

  @override
  Widget build(BuildContext context) {
    final learned = days.keys.where((d) => d.month == first.month).length;
    // Day 1 sits under its weekday, so each week starts on a Monday.
    final start = 2 - first.weekday;

    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_months[first.month - 1], style: const TextStyle(fontSize: 14)),
          Text(
            count(learned, 'Tag', 'Tage'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          for (var week = 0; week < 6; week++)
            Row(
              children: [
                for (var day = 0; day < 7; day++)
                  Expanded(
                    child: _Day(
                      day: DateTime(
                        first.year,
                        first.month,
                        start + week * 7 + day,
                      ),
                      month: first.month,
                      today: today,
                      days: days,
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _Day extends StatelessWidget {
  const _Day({
    required this.day,
    required this.month,
    required this.today,
    required this.days,
  });

  final DateTime day;
  final int month;
  final DateTime today;
  final Map<DateTime, int> days;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final isToday = day == DateTime(today.year, today.month, today.day);

    return AspectRatio(
      aspectRatio: 1,
      child: day.month != month
          ? null
          : Container(
              margin: const EdgeInsets.all(1),
              decoration: BoxDecoration(
                color: _shade(c, days[day] ?? 0),
                borderRadius: BorderRadius.circular(2),
                border: isToday ? Border.all(color: c.fg) : null,
              ),
            ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final small = Theme.of(context).textTheme.bodySmall;
    return Wrap(
      spacing: 14,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('Karten am Tag:', style: small),
        for (final step in _steps)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: _shade(c, step),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 5),
              Text('ab $step', style: small),
            ],
          ),
      ],
    );
  }
}
