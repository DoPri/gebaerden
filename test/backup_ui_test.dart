import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as f;
import 'package:gebaerden/api/client.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/lists.dart';
import 'package:gebaerden/db/notes.dart';
import 'package:gebaerden/db/reminders.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/platform/notify.dart';
import 'package:gebaerden/srs/scheduler.dart';
import 'package:gebaerden/transfer/backup.dart';
import 'package:gebaerden/ui/more_screen.dart';
import 'package:gebaerden/ui/widgets/pieces.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'channels.dart';
import 'harness.dart';
import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late FakeChannels channels;
  late Directory tmp;

  setUp(() {
    db = testDb();
    channels = FakeChannels()..install();
    tmp = Directory.systemTemp.createTempSync('backup_ui_test');
  });

  tearDown(() async {
    useClient(http.Client());
    channels.remove();
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(await harness(db, MoreScreen(db: db)));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Exportieren'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Exportieren'));
    await tester.pumpAndSettle();
  }

  testWidgets('export and import share one row', (tester) async {
    await open(tester);
    Rect button(String label) => tester.getRect(
      find.ancestor(of: find.text(label), matching: find.byType(AppButton)),
    );
    final (left, right) = (button('Exportieren'), button('Importieren'));

    expect((left.top, left.size), (right.top, right.size));
    expect((left.left, right.right), (16, 800 - 16));
    expect(right.left - left.right, 8);
    await drain(tester);
  });

  testWidgets('exporting hands a file to the share sheet', (tester) async {
    await cacheEntries(db, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
    ]);
    final card = await getOrCreateCard(db, 1, Direction.recognition);
    await gradeCard(db, card, f.Rating.good);

    await open(tester);
    await tester.runAsync(() async {
      await tester.tap(find.text('Exportieren'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    // Targets modal dialog button over matching screen button.
    await tester.runAsync(() async {
      await tester.tap(find.text('Exportieren').last);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();

    expect(channels.calls, contains('dev.fluttercommunity.plus/share.share'));
    await drain(tester);
  });

  testWidgets('backing out of the picker changes nothing', (tester) async {
    channels.pick = null;
    await open(tester);

    await tester.tap(find.text('Importieren'));
    await tester.pumpAndSettle();

    expect(await db.select(db.cards).get(), isEmpty);
    await drain(tester);
  });

  testWidgets('importing a file reports what came in', (tester) async {
    final source = testDb();
    addTearDown(source.close);
    await cacheEntries(source, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
    ]);
    final card = await getOrCreateCard(source, 1, Direction.recognition);
    await gradeCard(source, card, f.Rating.good);
    await createList(source, 'Küche');

    final file = File('${tmp.path}/sicherung.json')
      ..writeAsStringSync(await exportBackup(source));
    channels.pick = file.path;
    stubPer(
      (_) => {
        'e0': {'id': 1, 'text': 'Hallo', 'currentVideo': sampleVideo.toJson()},
      },
    );

    await open(tester);
    await tester.runAsync(() async {
      await tester.tap(find.text('Importieren'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Importieren').last);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();

    expect(
      find.textContaining('1 Karte, 1 Antwort und 1 Liste importiert.'),
      findsOneWidget,
    );
    expect(find.textContaining('1 Wort importiert.'), findsOneWidget);
    expect((await db.select(db.cards).get()).single.entryId, 1);
    expect((await allLists(db)).map((l) => l.name), contains('Küche'));
    await drain(tester);
  });

  testWidgets('importing only notes counts those', (tester) async {
    final source = testDb();
    addTearDown(source.close);
    await saveNote(source, 1, 'Merkhilfe');
    final file = File('${tmp.path}/sicherung.json')
      ..writeAsStringSync(
        await exportBackup(source, sections: {BackupSection.notes}),
      );
    channels.pick = file.path;
    stubApi({'e0': null});

    await open(tester);
    for (final button in [
      find.text('Importieren'),
      find.text('Importieren').last,
    ]) {
      await tester.runAsync(() async {
        await tester.tap(button);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
    }

    expect(find.text('1 Notiz importiert.'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('imported settings and reminders apply at once', (tester) async {
    final source = testDb();
    addTearDown(source.close);
    await source
        .into(source.settings)
        .insert(const StoredSetting(key: 'newPerDay', value: 7));
    final list = await createList(source, 'Küche');
    await addReminder(
      source,
      list.id,
      const Reminder(days: {1}, hour: 8, minute: 0),
    );
    final file = File('${tmp.path}/sicherung.json')
      ..writeAsStringSync(await exportBackup(source));
    channels.pick = file.path;
    await initNotifications();

    await open(tester);
    for (var i = 0; i < 2; i++) {
      await tester.runAsync(() async {
        await tester.tap(find.text('Importieren').last);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
    }

    expect(channels.scheduled.single['payload'], 'lernen:${list.id}');
    await tester.scrollUntilVisible(
      find.text('Neue Karten'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('7'), findsOneWidget);
    await drain(tester);
  });

  group('a list that differs on both sides', () {
    late StoredList list;

    // Here it is „Kurs“ with its own limit, in a file it has an older name.
    Future<void> import(WidgetTester tester) async {
      list = await createList(db, 'Kurs alt');
      await addToList(db, list.id, [1]);
      final file = File('${tmp.path}/sicherung.json')
        ..writeAsStringSync(await exportBackup(db));
      channels.pick = file.path;
      await renameList(db, list.id, 'Kurs');
      await setListLimits(db, list.id, newPerDay: 5);
      await removeFromList(db, list.id, [1]);
      await addToList(db, list.id, [2]);
      stubApi({'e0': null, 'e1': null});

      await open(tester);
      for (var i = 0; i < 2; i++) {
        await tester.runAsync(() async {
          await tester.tap(find.text('Importieren').last);
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await tester.pumpAndSettle();
      }
      expect(find.text('Welche Liste behalten?'), findsOneWidget);
      expect(find.text('Kurs, 5 neue Karten am Tag'), findsOneWidget);
      expect(find.text('Kurs alt, ohne eigene Tageslimits'), findsOneWidget);
    }

    Future<void> answer(WidgetTester tester, String label) async {
      await tester.runAsync(() async {
        await tester.tap(find.text(label));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
      expect(find.text('Welche Liste behalten?'), findsNothing);
    }

    Future<(String, int?)> stored() async {
      final row = (await allLists(db)).firstWhere((l) => l.id == list.id);
      return (row.name, row.newPerDay);
    }

    testWidgets('stays as it is here', (tester) async {
      await import(tester);
      await answer(tester, 'Vom Gerät');
      expect(await stored(), ('Kurs', 5));
      expect(await listEntryIds(db, list.id), unorderedEquals([1, 2]));
      await drain(tester);
    });

    testWidgets('becomes what its file says', (tester) async {
      await import(tester);
      await answer(tester, 'Aus der Sicherung');
      expect(await stored(), ('Kurs alt', null));
      expect(await listEntryIds(db, list.id), unorderedEquals([1, 2]));
      await drain(tester);
    });

    testWidgets('without an answer nothing is imported', (tester) async {
      await import(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Welche Liste behalten?'), findsNothing);
      expect(await stored(), ('Kurs', 5));
      expect(await listEntryIds(db, list.id), [2]);
      expect(find.textContaining('importiert.'), findsNothing);
      await drain(tester);
    });
  });

  testWidgets('a file that cannot be read says so', (tester) async {
    channels.pick = '${tmp.path}/weg.dgsbackup';
    await open(tester);

    await tester.runAsync(() async {
      await tester.tap(find.text('Importieren'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Die Sicherung konnte nicht gelesen werden. '
        'Versuche es mit einer anderen Datei.',
      ),
      findsOneWidget,
    );
    await drain(tester);
  });

  testWidgets('a foreign file is refused with a reason', (tester) async {
    final file = File('${tmp.path}/fremd.json')
      ..writeAsStringSync('{"schema":"etwas-anderes"}');
    channels.pick = file.path;

    await open(tester);
    await tester.runAsync(() async {
      await tester.tap(find.text('Importieren'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();

    expect(find.text('Das ist keine Sicherung dieser App.'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('a section left unticked is not imported', (tester) async {
    final source = testDb();
    addTearDown(source.close);
    await cacheEntries(source, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
    ]);
    await gradeCard(
      source,
      await getOrCreateCard(source, 1, Direction.recognition),
      f.Rating.good,
    );
    await createList(source, 'Küche');

    final file = File('${tmp.path}/sicherung.json')
      ..writeAsStringSync(await exportBackup(source));
    channels.pick = file.path;

    await open(tester);
    await tester.runAsync(() async {
      await tester.tap(find.text('Importieren'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();

    await tester.tap(find.text('Lernstand und Verlauf'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Listen und Wörter'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Listen und Wörter'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Importieren').last);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();

    expect(await db.select(db.cards).get(), isEmpty);
    expect((await allLists(db)).map((l) => l.name), contains('Küche'));
    await drain(tester);
  });

  testWidgets('backing out of the section picker changes nothing', (
    tester,
  ) async {
    final source = testDb();
    addTearDown(source.close);
    await createList(source, 'Küche');

    final file = File('${tmp.path}/sicherung.json')
      ..writeAsStringSync(await exportBackup(source));
    channels.pick = file.path;

    await open(tester);
    await tester.runAsync(() async {
      await tester.tap(find.text('Importieren'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();

    await tester.tap(find.text('Abbrechen'));
    await tester.pumpAndSettle();

    expect((await allLists(db)).map((l) => l.name), isNot(contains('Küche')));
    await drain(tester);
  });

  testWidgets('the picked mode reaches the import', (tester) async {
    final source = testDb();
    addTearDown(source.close);
    await cacheEntries(source, [
      sampleEntry(id: 2, text: 'Tschüss', currentVideo: sampleVideo),
    ]);
    await gradeCard(
      source,
      await getOrCreateCard(source, 2, Direction.recognition),
      f.Rating.good,
    );

    // Pre-populates cache to avoid network requests during import.
    await cacheEntries(db, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
      sampleEntry(id: 2, text: 'Tschüss', currentVideo: sampleVideo),
    ]);
    await gradeCard(
      db,
      await getOrCreateCard(db, 1, Direction.recognition),
      f.Rating.good,
    );

    final file = File('${tmp.path}/sicherung.json')
      ..writeAsStringSync(await exportBackup(source));
    channels.pick = file.path;

    await open(tester);
    await tester.runAsync(() async {
      await tester.tap(find.text('Importieren'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ersetzen'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Importieren').last);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();

    expect((await db.select(db.cards).get()).map((c) => c.entryId), [2]);
    await drain(tester);
  });
}
