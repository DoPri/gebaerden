import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/lists.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/ui/learn_screen.dart';
import 'package:gebaerden/ui/router.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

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

  testWidgets('a round leaves schedule and statistics alone', (tester) async {
    await open(tester, '/listen/${list.id}/ueben');
    // A word without a clip has nothing to show.
    expect(find.text('2 übrig'), findsOneWidget);

    await answer(tester, 'Nochmal');
    expect(find.text('2 übrig'), findsOneWidget);
    await answer(tester, 'Gewusst');
    await answer(tester, 'Gewusst');

    expect(find.text('Fertig! Du hast 2 Karten geübt.'), findsOneWidget);
    expect(await db.select(db.cards).get(), isEmpty);
    expect(await db.select(db.reviews).get(), isEmpty);

    await tester.tap(find.text('Noch einmal'));
    await settle(tester);
    expect(find.text('2 übrig'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('it promises no dates it will not keep', (tester) async {
    await open(tester, '/listen/${list.id}/ueben');
    await tester.tap(find.text('Auflösen'));
    await settle(tester, steps: 2);

    expect(find.text('Schwer'), findsNothing);
    expect(find.textContaining('Min.'), findsNothing);
    await drain(tester);
  });

  testWidgets('a list of known words can be practised', (tester) async {
    await addToList(db, knownList, [1]);
    await tester.pumpWidget(
      await harness(db, LearnScreen(db: db, listId: knownList)),
    );
    await settle(tester);

    // Nothing is due, free practice still has words.
    expect(find.text('Loslegen'), findsNothing);
    expect(find.text('Frei üben'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('without a list there is no free practice', (tester) async {
    await tester.pumpWidget(await harness(db, LearnScreen(db: db)));
    await settle(tester);
    expect(find.text('Loslegen'), findsOneWidget);
    expect(find.text('Frei üben'), findsNothing);
    await drain(tester);
  });

  testWidgets('an empty list says so', (tester) async {
    final empty = await createList(db, 'Leer');
    await open(tester, '/listen/${empty.id}/ueben');
    expect(find.text('Hier gibt es noch nichts zu üben.'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('it opens from a list and returns there', (tester) async {
    await open(tester, '/listen/${list.id}');
    await tester.tap(find.text('Frei üben'));
    await settle(tester);
    expect(find.text('2 übrig'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await settle(tester);
    expect(find.text('Diese Liste lernen'), findsOneWidget);
    await drain(tester);
  });
}
