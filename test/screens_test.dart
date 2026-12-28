import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as f;
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/lists.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/settings.dart';
import 'package:gebaerden/srs/scheduler.dart';
import 'package:gebaerden/ui/dictionary_screen.dart';
import 'package:gebaerden/ui/learn_screen.dart';
import 'package:gebaerden/ui/lists_screen.dart';
import 'package:gebaerden/ui/more_screen.dart';
import 'package:gebaerden/ui/offline_screen.dart';
import 'package:gebaerden/ui/shell.dart';
import 'package:gebaerden/ui/widgets/entry_list.dart';
import 'package:gebaerden/ui/widgets/stats_panel.dart';
import 'package:material_ui/material_ui.dart';

import 'harness.dart';
import 'support.dart';

/// Every query takes [by], so a longer row of them ends after a shorter one.
class _Slow extends QueryInterceptor {
  var by = Duration.zero;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (by > Duration.zero) await Future<void>.delayed(by);
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  late AppDatabase db;

  setUp(() => db = testDb());
  tearDown(() => db.close());

  Future<void> seed(int count) async {
    await cacheEntries(db, [
      for (var i = 1; i <= count; i++)
        sampleEntry(id: i, text: 'Wort $i', currentVideo: sampleVideo),
    ]);
  }

  group('dictionary', () {
    testWidgets('an empty query shows the letters', (tester) async {
      await tester.pumpWidget(await harness(db, DictionaryScreen(db: db)));
      await tester.pumpAndSettle();

      expect(find.text('Nach Buchstabe'.toUpperCase()), findsOneWidget);
      expect(find.text('A'), findsOneWidget);
      expect(find.text('Z'), findsOneWidget);
    });

    testWidgets('a query shows what the server sends', (tester) async {
      stubApi({
        'search': [
          {'id': 1, 'text': 'Haus', 'currentVideo': sampleVideo.toJson()},
        ],
      });

      await tester.pumpWidget(await harness(db, DictionaryScreen(db: db)));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'Haus');
      await settle(tester);

      expect(find.widgetWithText(EntryRow, 'Haus'), findsOneWidget);
    });

    testWidgets('a failed request does not leave earlier hits standing', (
      tester,
    ) async {
      stubApi({
        'search': [
          {'id': 1, 'text': 'Haus', 'currentVideo': sampleVideo.toJson()},
        ],
      });
      await tester.pumpWidget(await harness(db, DictionaryScreen(db: db)));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Haus');
      await settle(tester);

      stubApiFailure();
      await tester.enterText(find.byType(TextField), 'Xylophon');
      await settle(tester);

      expect(find.widgetWithText(EntryRow, 'Haus'), findsNothing);
      expect(
        find.textContaining('Die Suche hat nicht funktioniert.'),
        findsOneWidget,
      );
      await drain(tester);
    });

    testWidgets('a failed request says so', (tester) async {
      stubApiFailure();

      await tester.pumpWidget(await harness(db, DictionaryScreen(db: db)));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'Haus');
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(find.textContaining('nicht funktioniert'), findsOneWidget);
    });

    testWidgets('entries without video stay hidden by default', (tester) async {
      stubApi({
        'search': [
          {'id': 1, 'text': 'Beispielsatz'},
        ],
      });

      await tester.pumpWidget(await harness(db, DictionaryScreen(db: db)));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'Beispiel');
      await settle(tester);

      expect(find.text('Beispielsatz'), findsNothing);
      expect(find.textContaining('keine Videos'), findsOneWidget);
    });
  });

  group('learn', () {
    testWidgets('counts what is waiting and offers the three modes', (
      tester,
    ) async {
      await seed(5);
      await tester.pumpWidget(await harness(db, LearnScreen(db: db)));
      await tester.pumpAndSettle();

      expect(find.text('5'), findsOneWidget);
      for (final mode in ['Selbst', 'Auswahl', 'Tippen']) {
        expect(find.text(mode), findsOneWidget);
      }
      expect(find.text('Loslegen'), findsOneWidget);
    });

    testWidgets('an empty deck explains itself instead of offering a start', (
      tester,
    ) async {
      await tester.pumpWidget(await harness(db, LearnScreen(db: db)));
      await tester.pumpAndSettle();

      expect(find.text('Loslegen'), findsNothing);
      expect(find.textContaining('nichts fällig'), findsOneWidget);
    });

    testWidgets('leaving a list at once does not bring its numbers along', (
      tester,
    ) async {
      final slow = _Slow();
      final db = AppDatabase(NativeDatabase.memory().interceptWith(slow));
      addTearDown(db.close);
      await cacheEntries(db, [
        for (var i = 1; i <= 5; i++)
          sampleEntry(id: i, text: 'Wort $i', currentVideo: sampleVideo),
      ]);
      final list = await createList(db, 'Küche');
      await addToList(db, list.id, [1, 2]);
      // Creating them later would count everything once more.
      await ensureSystemLists(db);
      final every = await harness(db, LearnScreen(db: db));
      final one = await harness(db, LearnScreen(db: db, listId: list.id));

      slow.by = const Duration(milliseconds: 10);
      await tester.pumpWidget(one);
      await tester.pumpWidget(every);
      await settle(tester);
      expect(find.text('Frei üben'), findsNothing);
      expect(find.text('5'), findsOneWidget);
      slow.by = Duration.zero;
      await drain(tester);
    });

    testWidgets('an answer builds on what an import stored meanwhile', (
      tester,
    ) async {
      await seed(1);
      await tester.pumpWidget(await harness(db, LearnScreen(db: db)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Loslegen'));
      await settle(tester);

      final before = DateTime.now().subtract(const Duration(days: 90));
      await db
          .into(db.cards)
          .insert(
            newCard(1, Direction.recognition, before).copyWith(
              state: f.State.review.value,
              stability: const Value(90),
              difficulty: const Value(5),
              lastReview: Value(before),
              reps: 7,
            ),
          );
      await tester.tap(find.text('Auflösen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gut'));
      await settle(tester);

      final card = (await db.select(db.cards).get()).single;
      expect(card.reps, 8);
      expect(card.stability, greaterThan(90));
      await drain(tester);
    });

    testWidgets('taking back an answer from an import opens no card', (
      tester,
    ) async {
      await seed(1);
      await tester.pumpWidget(await harness(db, LearnScreen(db: db)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Loslegen'));
      await settle(tester);
      await tester.tap(find.text('Auflösen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gut'));
      await settle(tester);
      expect(find.text('1 Karte gelernt.'), findsOneWidget);

      // This answer belongs to a word our round never had.
      await gradeCard(
        db,
        newCard(99, Direction.recognition, DateTime.now()),
        f.Rating.good,
      );
      await tester.tap(find.byTooltip('Letzte Antwort zurücknehmen'));
      await settle(tester);
      expect(find.text('Umfang'.toUpperCase()), findsOneWidget);
      expect(await db.select(db.reviews).get(), hasLength(2));
      await drain(tester);
    });

    testWidgets('the counts follow the dictionary arriving afterwards', (
      tester,
    ) async {
      await tester.pumpWidget(await harness(db, LearnScreen(db: db)));
      await tester.pumpAndSettle();
      expect(find.textContaining('nichts fällig'), findsOneWidget);

      // Tests reactivity when background dictionary sync finishes after mount.
      await seed(3);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      expect(find.text('3'), findsOneWidget);
      expect(find.text('Loslegen'), findsOneWidget);
    });

    testWidgets('the scope offers all words next to every list', (
      tester,
    ) async {
      await seed(3);
      final list = await createList(db, 'Küche');
      await addToList(db, list.id, [1]);

      await tester.pumpWidget(
        await harness(db, LearnScreen(db: db, listId: list.id)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Alle Wörter'), findsOneWidget);
      expect(find.text('Küche'), findsOneWidget);
    });

    testWidgets('a list counts only its own words', (tester) async {
      await seed(5);
      final list = await createList(db, 'Küche');
      await addToList(db, list.id, [1, 2]);

      await tester.pumpWidget(
        await harness(db, LearnScreen(db: db, listId: list.id)),
      );
      await tester.pumpAndSettle();

      expect(find.text('2'), findsOneWidget);
      expect(find.text('5'), findsNothing);
    });

    testWidgets('a list keeps its own daily budget', (tester) async {
      await seed(3);
      final list = await createList(db, 'Küche');
      await addToList(db, list.id, [1]);
      await setListLimits(db, list.id, newPerDay: 7, reviewPerDay: 9);

      await tester.pumpWidget(
        await harness(db, LearnScreen(db: db, listId: list.id)),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Tageslimits dieser Liste'.toUpperCase()),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.widgetWithText(TextFormField, '7'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, '9'), findsOneWidget);
    });

    testWidgets('typing a budget keeps its field and cursor', (tester) async {
      await seed(3);
      final list = await createList(db, 'Küche');
      await addToList(db, list.id, [1, 2]);
      await tester.pumpWidget(
        await harness(db, LearnScreen(db: db, listId: list.id)),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Tageslimits dieser Liste'.toUpperCase()),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      final field = find.byType(EditableText).first;
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      await tester.tap(field);
      await tester.pump();

      for (final typed in ['1', '15']) {
        tester.testTextInput.enterText(typed);
        await tester.pumpAndSettle();
        expect(
          tester.widget<EditableText>(field).focusNode.hasFocus,
          isTrue,
          reason: typed,
        );
      }
      expect((await allLists(db)).last.newPerDay, 15);
      await drain(tester);
    });

    testWidgets('a budget typed into the list is kept there', (tester) async {
      await seed(3);
      final list = await createList(db, 'Küche');
      await addToList(db, list.id, [1]);

      await tester.pumpWidget(
        await harness(db, LearnScreen(db: db, listId: list.id)),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Tageslimits dieser Liste'.toUpperCase()),
        200,
        scrollable: find.byType(Scrollable).first,
      );

      await tester.enterText(find.widgetWithText(TextFormField, '20'), '4');
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextFormField, '200'), '8');
      await tester.pumpAndSettle();

      final row = (await allLists(db)).firstWhere((l) => l.id == list.id);
      expect(row.newPerDay, 4);
      expect(row.reviewPerDay, 8);
      expect(find.text('Vorgabe verwenden'), findsOneWidget);
    });

    testWidgets('switching the scope recounts', (tester) async {
      await seed(5);
      final list = await createList(db, 'Küche');
      await addToList(db, list.id, [1]);

      await tester.pumpWidget(await harness(db, LearnScreen(db: db)));
      await tester.pumpAndSettle();
      expect(find.text('5'), findsOneWidget);

      // Router reuses State; verifies didUpdateWidget updates scope counts.
      await tester.pumpWidget(
        await harness(db, LearnScreen(db: db, listId: list.id)),
      );
      await tester.pumpAndSettle();

      expect(find.text('1'), findsOneWidget);
      expect(find.text('5'), findsNothing);
    });

    testWidgets('the budget can be handed back to the setting', (tester) async {
      await seed(3);
      final list = await createList(db, 'Küche');
      await addToList(db, list.id, [1]);
      await setListLimits(db, list.id, newPerDay: 7, reviewPerDay: 9);

      await tester.pumpWidget(
        await harness(db, LearnScreen(db: db, listId: list.id)),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Vorgabe verwenden'),
        200,
        scrollable: find.byType(Scrollable).first,
      );

      await tester.tap(find.text('Vorgabe verwenden'));
      await tester.pumpAndSettle();

      final row = (await allLists(db)).firstWhere((l) => l.id == list.id);
      expect(row.newPerDay, isNull);
      expect(row.reviewPerDay, isNull);
      expect(find.text('Vorgabe verwenden'), findsNothing);
      expect(find.widgetWithText(TextFormField, '20'), findsOneWidget);
    });

    testWidgets('without a list there is no per-list budget', (tester) async {
      await seed(3);
      await createList(db, 'Küche');

      await tester.pumpWidget(await harness(db, LearnScreen(db: db)));
      await tester.pumpAndSettle();

      expect(find.text('Tageslimits dieser Liste'.toUpperCase()), findsNothing);
    });

    testWidgets('picking a mode keeps it', (tester) async {
      await seed(3);
      await tester.pumpWidget(await harness(db, LearnScreen(db: db)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Tippen'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Tippe das Wort frei ein'), findsOneWidget);
    });

    testWidgets('both directions doubles the count', (tester) async {
      await seed(4);
      await tester.pumpWidget(await harness(db, LearnScreen(db: db)));
      await tester.pumpAndSettle();

      expect(find.text('4'), findsOneWidget);
      await tester.tap(find.text('Beides'));
      await tester.pumpAndSettle();
      expect(find.text('8'), findsOneWidget);
    });
  });

  group('lists', () {
    testWidgets('shows the built-ins with their counts', (tester) async {
      await tester.pumpWidget(await harness(db, ListsScreen(db: db)));
      await tester.pumpAndSettle();

      expect(find.text('Kenne ich schon'), findsOneWidget);
      expect(find.text('Favoriten'), findsOneWidget);
      expect(find.text('Lernen'), findsOneWidget);
    });

    testWidgets('creating one adds it without a reload', (tester) async {
      await tester.pumpWidget(await harness(db, ListsScreen(db: db)));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Neue Liste'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Küche');
      await tester.tap(find.text('Anlegen'));
      await tester.pumpAndSettle();

      expect(find.text('Küche'), findsOneWidget);
    });

    testWidgets('deleting elsewhere reaches the overview', (tester) async {
      final list = await createList(db, 'Weg');
      await tester.pumpWidget(await harness(db, ListsScreen(db: db)));
      await tester.pumpAndSettle();
      expect(find.text('Weg'), findsOneWidget);

      await deleteList(db, list.id);
      await tester.pumpAndSettle();
      expect(find.text('Weg'), findsNothing);
    });
  });

  group('more', () {
    testWidgets('renders the settings', (tester) async {
      await tester.pumpWidget(await harness(db, MoreScreen(db: db)));
      await tester.pumpAndSettle();

      expect(find.text('System'), findsOneWidget);
      expect(find.text('Neue Karten'), findsOneWidget);

      expect(find.text('Erinnerung einrichten'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Exportieren'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Exportieren'), findsOneWidget);
      await drain(tester);
    });

    testWidgets('a changed limit is written through', (tester) async {
      await tester.pumpWidget(await harness(db, MoreScreen(db: db)));
      await tester.pumpAndSettle();

      await tester.enterText(find.widgetWithText(TextFormField, '20'), '7');
      await tester.pumpAndSettle();

      final again = AppSettings(db);
      await again.load();
      expect(again.newPerDay, 7);
      await drain(tester);
    });
  });

  group('offline', () {
    testWidgets('shows nothing stored and the packages', (tester) async {
      await tester.pumpWidget(await harness(db, OfflineScreen(db: db)));
      await tester.pumpAndSettle();

      expect(find.text('0 B'), findsOneWidget);
      expect(find.text('Alle Gebärden'), findsOneWidget);
      expect(find.text('Leeren'), findsNothing);
      // Flushes Drift zero-timer stream cancellation.
      await drain(tester);
    });
  });

  group('shell', () {
    testWidgets('four tabs, the offline one is gone', (tester) async {
      await tester.pumpWidget(
        await harness(
          db,
          Shell(
            index: 0,
            onSelect: (_) {},
            title: 'Wörterbuch',
            child: const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tabs, hasLength(4));
      expect(find.text('Offline'), findsNothing);
      expect(find.text('Mehr'), findsOneWidget);
    });

    testWidgets('says so when there is no network', (tester) async {
      await tester.pumpWidget(
        await harness(
          db,
          Shell(
            index: 0,
            onSelect: (_) {},
            title: 'Wörterbuch',
            child: const SizedBox.shrink(),
          ),
          online: false,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Keine Internetverbindung'), findsOneWidget);
    });
  });

  group('stats', () {
    testWidgets('stays out of the way with no cards', (tester) async {
      await tester.pumpWidget(await harness(db, StatsPanel(db: db)));
      await tester.pumpAndSettle();

      expect(find.text('Aktueller Streak'.toUpperCase()), findsNothing);
    });
  });
}
