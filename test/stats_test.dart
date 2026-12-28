import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as f;
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/srs/scheduler.dart';
import 'package:gebaerden/srs/stats.dart';
import 'package:gebaerden/ui/calendar_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'harness.dart';
import 'support.dart';

void main() {
  late AppDatabase db;
  final today = DateTime(2026, 8, 7, 12);

  DateTime daysAgo(int n) => today.subtract(Duration(days: n));

  setUp(() => db = testDb());
  tearDown(() => db.close());

  group('streak', () {
    Set<DateTime> days(List<int> ago) => ago
        .map((n) => DateTime(2026, 8, 7).subtract(Duration(days: n)))
        .toSet();

    test('counts back from today', () {
      expect(streakFrom(days([0, 1, 2]), today), 3);
    });

    test('a blank today does not break yesterday', () {
      expect(streakFrom(days([1, 2]), today), 2);
    });

    test('a gap ends it', () {
      expect(streakFrom(days([0, 1, 3, 4]), today), 2);
    });

    test('no days at all is zero', () {
      expect(streakFrom({}, today), 0);
    });

    test('a streak counts across both clock changes', () {
      // DST shifts in March/October must normalize to midnight across timezones.
      final spring = {
        DateTime(2026, 3, 28),
        DateTime(2026, 3, 29),
        DateTime(2026, 3, 30),
      };
      expect(streakFrom(spring, DateTime(2026, 3, 30, 12)), 3);

      final fall = {
        DateTime(2026, 10, 24),
        DateTime(2026, 10, 25),
        DateTime(2026, 10, 26),
      };
      expect(streakFrom(fall, DateTime(2026, 10, 26, 12)), 3);
    });
  });

  group('collect', () {
    Future<void> review(int entryId, {required int ago}) async {
      await cacheEntries(db, [
        sampleEntry(
          id: entryId,
          text: 'Word $entryId',
          currentVideo: sampleVideo,
        ),
      ]);
      final card = await getOrCreateCard(db, entryId, Direction.recognition);
      await gradeCard(db, card, f.Rating.good, now: daysAgo(ago));
    }

    test(
      'history covers the asked window and lands on the right days',
      () async {
        await review(1, ago: 0);
        await review(2, ago: 3);

        final stats = await collectStats(db, now: today);
        expect(stats.history, hasLength(14));
        expect(stats.history.last.count, 1);
        expect(stats.history[10].count, 1);
        expect(stats.history[9].count, 0);
      },
    );

    test('forecast is seven days and folds overdue into today', () async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'A', currentVideo: sampleVideo),
      ]);
      final card = await getOrCreateCard(db, 1, Direction.recognition);
      await db
          .into(db.cards)
          .insertOnConflictUpdate(
            card.copyWith(
              stability: const Value(10),
              difficulty: const Value(5),
              state: f.State.review.value,
              due: daysAgo(4),
            ),
          );

      final stats = await collectStats(db, now: today);
      expect(stats.forecast, hasLength(7));
      expect(stats.forecast.first.count, 1);
    });

    test('never reviewed cards stay out of the forecast', () async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'A', currentVideo: sampleVideo),
      ]);
      final card = await getOrCreateCard(db, 1, Direction.recognition);
      await db.into(db.cards).insertOnConflictUpdate(card);

      final stats = await collectStats(db, now: today);
      expect(stats.forecast.fold(0, (sum, d) => sum + d.count), 0);
    });

    test('suspended cards stay out of the forecast', () async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'A', currentVideo: sampleVideo),
      ]);
      final card = await getOrCreateCard(db, 1, Direction.recognition);
      await db
          .into(db.cards)
          .insertOnConflictUpdate(
            card.copyWith(
              stability: const Value(10),
              difficulty: const Value(5),
              state: f.State.review.value,
              due: today,
              suspended: true,
            ),
          );

      final stats = await collectStats(db, now: today);
      expect(stats.forecast.first.count, 0);
    });

    test('counts cards and how many are past learning', () async {
      await review(1, ago: 0);
      final stats = await collectStats(db, now: today);
      expect(stats.cards, 1);
      expect(stats.retained, lessThanOrEqualTo(stats.cards));
    });

    test('an empty database returns zeroes, not an error', () async {
      final stats = await collectStats(db, now: today);
      expect(stats.cards, 0);
      expect(stats.streak, 0);
      expect(stats.history, hasLength(14));
    });

    test('history keeps the clock-change day in its slot', () async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'Word 1', currentVideo: sampleVideo),
      ]);
      final card = await getOrCreateCard(db, 1, Direction.recognition);
      await gradeCard(db, card, f.Rating.good, now: DateTime(2026, 3, 29, 9));

      final stats = await collectStats(db, now: DateTime(2026, 3, 30, 12));
      expect(stats.history[12].count, 1);
      expect(stats.history.last.count, 0);
    });

    test('forecast lands on the day after the long autumn day', () async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'A', currentVideo: sampleVideo),
      ]);
      final card = await getOrCreateCard(db, 1, Direction.recognition);
      await db
          .into(db.cards)
          .insertOnConflictUpdate(
            card.copyWith(
              stability: const Value(10),
              difficulty: const Value(5),
              state: f.State.review.value,
              due: DateTime(2026, 10, 26),
            ),
          );

      // Validates calendar-day calculation across 25-hour DST fall-back day.
      final stats = await collectStats(db, now: DateTime(2026, 10, 25, 12));
      expect(stats.forecast[1].count, 1);
    });
  });

  group('calendar', () {
    Future<void> answers(DateTime at, int times) async {
      final card = await getOrCreateCard(db, 1, Direction.recognition);
      for (var i = 0; i < times; i++) {
        await gradeCard(db, card, f.Rating.good, now: at);
      }
    }

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(
        await harness(db, CalendarScreen(db: db, now: today)),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('adds up a year and each month', (tester) async {
      await answers(DateTime(2026, 3, 29, 0, 5), 2);
      await answers(DateTime(2026, 3, 29, 23, 55), 1);
      await answers(DateTime(2026, 3, 30, 12), 1);
      await answers(DateTime(2026, 8, 7, 9), 1);
      await open(tester);

      expect(
        find.text('Du hast an 3 Tagen gelernt und 5 Karten beantwortet.'),
        findsOneWidget,
      );
      expect(find.text('2 Tage'), findsOneWidget);
      expect(find.text('1 Tag'), findsOneWidget);
      expect(find.text('0 Tage'), findsNWidgets(10));
      await drain(tester);
    });

    testWidgets('turns back as far as there are answers', (tester) async {
      await answers(DateTime(2025, 12, 31, 12), 1);
      await open(tester);
      expect(
        find.text('In diesem Jahr hast du noch nicht gelernt.'),
        findsOneWidget,
      );

      IconButton button(String tooltip) => tester.widget(
        find.widgetWithIcon(
          IconButton,
          tooltip == 'Voriges Jahr' ? Icons.chevron_left : Icons.chevron_right,
        ),
      );
      expect(button('Nächstes Jahr').onPressed, isNull);

      await tester.tap(find.byTooltip('Voriges Jahr'));
      await tester.pumpAndSettle();
      expect(find.text('2025'), findsOneWidget);
      expect(
        find.text('Du hast an 1 Tag gelernt und 1 Karte beantwortet.'),
        findsOneWidget,
      );
      expect(button('Voriges Jahr').onPressed, isNull);
      await drain(tester);
    });

    test('a day counts from midnight to midnight', () async {
      await answers(DateTime(2026, 10, 25, 0, 1), 1);
      await answers(DateTime(2026, 10, 25, 23, 59), 1);
      expect(await reviewsPerDay(db), {DateTime(2026, 10, 25): 2});
    });
  });
}
