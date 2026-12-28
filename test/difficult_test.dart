import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/lists.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/srs/scheduler.dart';
import 'package:gebaerden/ui/router.dart';
import 'package:go_router/go_router.dart';

import 'channels.dart';
import 'fake_video.dart';
import 'harness.dart';
import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late FakeChannels channels;
  late GoRouter router;
  late StoredList list;

  setUp(() async {
    db = testDb();
    channels = FakeChannels()..install();
    FakeVideoPlayer().install();
    router = buildRouter(db);
    await cacheEntries(db, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
      sampleEntry(id: 2, text: 'Danke', currentVideo: sampleVideo),
      sampleEntry(id: 3, text: 'Stumm'),
    ]);
    list = await createList(db, 'Kurs');
    await addToList(db, list.id, [1, 2, 3]);
  });

  tearDown(() async {
    router.dispose();
    channels.remove();
    await db.close();
  });

  Future<void> open(WidgetTester tester, String path) async {
    await tester.pumpWidget(await routed(db, router));
    router.push(path).ignore();
    await settle(tester);
  }

  Future<void> answer(WidgetTester tester, String label) async {
    await tester.tap(find.text('Auflösen'));
    await settle(tester, steps: 2);
    await tester.tap(find.text(label));
    await settle(tester, steps: 2);
  }

  Future<void> forgotten(int id, Direction direction, int lapses) async {
    final card = await getOrCreateCard(db, id, direction);
    await db
        .into(db.cards)
        .insertOnConflictUpdate(
          card.copyWith(
            state: 2,
            stability: const Value(3),
            difficulty: const Value(5),
            due: DateTime.now().subtract(const Duration(days: 1)),
            lapses: lapses,
            suspended: lapses >= leechLapses,
          ),
        );
  }

  testWidgets('worst words come first, each direction with its count', (
    tester,
  ) async {
    await forgotten(1, Direction.recognition, 3);
    await forgotten(1, Direction.production, 4);
    await forgotten(2, Direction.recognition, 8);
    await open(tester, '/schwierig');

    expect(
      find.text(
        'Wort → Gebärde: 4-mal vergessen\n'
        'Gebärde → Wort: 3-mal vergessen',
      ),
      findsOneWidget,
    );
    expect(
      find.text('Gebärde → Wort: 8-mal vergessen, pausiert'),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(find.text('Danke')).dy,
      lessThan(tester.getTopLeft(find.text('Hallo')).dy),
    );
    await drain(tester);
  });

  testWidgets('a suspended word can be learned again', (tester) async {
    await forgotten(2, Direction.recognition, 8);
    const all = DeckOptions(newLimit: 0);
    expect((await buildDeck(db, all)).dueCount, 0);

    await open(tester, '/schwierig');
    await tester.tap(find.byTooltip('Danke wieder lernen'));
    await settle(tester);

    expect(find.text('Gebärde → Wort: 8-mal vergessen'), findsOneWidget);
    expect(find.byTooltip('Danke wieder lernen'), findsNothing);
    expect((await buildDeck(db, all)).dueCount, 1);
    await drain(tester);
  });

  testWidgets('practice asks in whichever direction was forgotten', (
    tester,
  ) async {
    await forgotten(2, Direction.production, 5);
    await open(tester, '/schwierig');
    await tester.tap(find.text('Frei üben'));
    await settle(tester);

    expect(find.text('Wie wird das gebärdet?'), findsOneWidget);
    expect(find.text('1 übrig'), findsOneWidget);
    await answer(tester, 'Gewusst');
    expect(find.text('Fertig! Du hast 1 Karte geübt.'), findsOneWidget);
    expect((await db.select(db.cards).get()).single.lapses, 5);
    await drain(tester);
  });

  testWidgets('few lapses and known words stay out', (tester) async {
    await forgotten(1, Direction.recognition, 2);
    await forgotten(2, Direction.recognition, 6);
    await addToList(db, knownList, [2]);
    await open(tester, '/schwierig');

    expect(find.textContaining('Im Moment keine.'), findsOneWidget);
    await drain(tester);
  });
}
