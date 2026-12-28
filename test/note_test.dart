import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/lists.dart';
import 'package:gebaerden/db/notes.dart';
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

  testWidgets('a note is written, changed and taken away', (tester) async {
    stubApiFailure();
    await open(tester, '/eintrag/1');
    await tester.scrollUntilVisible(
      find.text('Notiz hinzufügen'),
      100,
      scrollable: find.byType(Scrollable).hitTestable().first,
    );
    await tester.tap(find.text('Notiz hinzufügen'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), '  Winken wie im Zug ');
    // A tap beside this dialog must not lose any text.
    await tester.tapAt(const Offset(5, 5));
    await settle(tester);
    await tester.tap(find.text('Speichern'));
    await settle(tester);

    expect(find.text('Winken wie im Zug'), findsOneWidget);
    expect(await getNote(db, 1), 'Winken wie im Zug');

    await tester.tap(find.byTooltip('Notiz bearbeiten'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), ' ');
    await tester.tap(find.text('Speichern'));
    await settle(tester);

    expect(find.text('Notiz hinzufügen'), findsOneWidget);
    expect(await db.select(db.notes).get(), isEmpty);
    await drain(tester);
  });

  testWidgets('a card shows its note with an answer, not before', (
    tester,
  ) async {
    await saveNote(db, 1, 'Winken wie im Zug');
    final one = await createList(db, 'Eins');
    await addToList(db, one.id, [1]);
    await tester.pumpWidget(
      await harness(db, LearnScreen(db: db, listId: one.id)),
    );
    await settle(tester);
    await tester.tap(find.text('Loslegen'));
    await settle(tester);
    expect(find.text('Winken wie im Zug'), findsNothing);

    await tester.tap(find.text('Auflösen'));
    await settle(tester);
    await tester.scrollUntilVisible(
      find.text('Winken wie im Zug'),
      50,
      scrollable: find.byType(Scrollable).hitTestable().first,
    );
    expect(find.text('Winken wie im Zug'), findsOneWidget);
    await drain(tester);
  });
}
