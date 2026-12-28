import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as f;
import 'package:gebaerden/api/client.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/lists.dart';
import 'package:gebaerden/db/notes.dart';
import 'package:gebaerden/db/reminders.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/media/variants.dart';
import 'package:gebaerden/platform/notify.dart';
import 'package:gebaerden/search/corpus.dart';
import 'package:gebaerden/settings.dart';
import 'package:gebaerden/srs/scheduler.dart';
import 'package:gebaerden/transfer/backup.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'harness.dart';
import 'support.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = testDb());
  tearDown(() async {
    useClient(http.Client());
    await db.close();
  });

  Future<void> seed(AppDatabase target) async {
    await cacheEntries(target, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
      sampleEntry(id: 2, text: 'Tschüss', currentVideo: sampleVideo),
    ]);
    final list = await createList(target, 'Begrüßung');
    await addToList(target, list.id, [1, 2]);

    final card = await getOrCreateCard(target, 1, Direction.recognition);
    await gradeCard(target, card, f.Rating.good);
    await setPreferred(target, 1, sampleVideo);
    await target
        .into(target.settings)
        .insertOnConflictUpdate(
          const StoredSetting(key: 'newPerDay', value: 7),
        );
  }

  test('a round trip carries progress, lists and settings', () async {
    await seed(db);
    final text = await exportBackup(db);

    final fresh = testDb();
    addTearDown(fresh.close);
    final summary = await importBackup(fresh, text, ImportMode.replace);

    expect(summary.cards, 1);
    expect(summary.reviews, 1);
    expect(summary.lists, greaterThanOrEqualTo(1));

    final cards = await fresh.select(fresh.cards).get();
    expect(cards.single.entryId, 1);
    expect(cards.single.reps, 1);

    final lists = await allLists(fresh);
    final copied = lists.firstWhere((l) => l.name == 'Begrüßung');
    expect(await listEntryIds(fresh, copied.id), [1, 2]);

    final settings = await fresh.select(fresh.settings).get();
    expect(settings.firstWhere((s) => s.key == 'newPerDay').value, 7);
    expect(await fresh.select(fresh.variants).get(), hasLength(1));
  });

  group('notes', () {
    Future<void> put(AppDatabase target, String body, DateTime at) => target
        .into(target.notes)
        .insertOnConflictUpdate(
          StoredNote(entryId: 1, body: body, updatedAt: at),
        );

    test('merging keeps a later text, whichever side has it', () async {
      final other = testDb();
      addTearDown(other.close);
      await put(db, 'alt', DateTime(2026, 5));
      await put(other, 'neu', DateTime(2026, 6));

      await importBackup(db, await exportBackup(other), ImportMode.merge);
      expect(await getNote(db, 1), 'neu');

      await put(db, 'am neuesten', DateTime(2026, 7));
      await importBackup(db, await exportBackup(other), ImportMode.merge);
      expect(await getNote(db, 1), 'am neuesten');

      await importBackup(db, await exportBackup(other), ImportMode.replace);
      expect(await getNote(db, 1), 'neu');
    });

    test('a file without notes leaves existing ones alone', () async {
      await saveNote(db, 1, 'bleibt');
      final other = testDb();
      addTearDown(other.close);
      await seed(other);
      final text = await exportBackup(other);
      expect(sectionsIn(text), isNot(contains(BackupSection.notes)));

      await importBackup(
        db,
        text,
        ImportMode.replace,
        sections: sectionsIn(text),
      );
      expect(await getNote(db, 1), 'bleibt');
    });

    test('a word behind a note is fetched again', () async {
      await saveNote(db, 77, 'Notiz');
      expect(await missingEntryIds(db), [77]);
    });
  });

  test('a backup folder belongs to one device', () async {
    const mine = StoredSetting(key: 'device:backup', value: {'folder': 'a'});
    await db.into(db.settings).insert(mine);
    final other = testDb();
    addTearDown(other.close);
    await other
        .into(other.settings)
        .insert(const StoredSetting(key: 'device:backup', value: 'fremd'));

    expect(await exportBackup(db), isNot(contains('device:backup')));
    final text = (await exportBackup(other)).replaceFirst(
      '"settings":[',
      '"settings":[{"key":"device:backup","value":"fremd"}',
    );
    await importBackup(db, text, ImportMode.replace);
    expect((await db.select(db.settings).get()).single.value, mine.value);
  });

  test('the due date survives to the microsecond', () async {
    await seed(db);
    final before = (await db.select(db.cards).get()).single;

    final fresh = testDb();
    addTearDown(fresh.close);
    await importBackup(fresh, await exportBackup(db), ImportMode.replace);

    expect((await fresh.select(fresh.cards).get()).single.due, before.due);
  });

  test('merging keeps the card with more reps', () async {
    await seed(db);
    final text = await exportBackup(db);

    final other = testDb();
    addTearDown(other.close);
    await cacheEntries(other, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
    ]);
    var card = await getOrCreateCard(other, 1, Direction.recognition);
    card = await gradeCard(other, card, f.Rating.good);
    await gradeCard(other, card, f.Rating.good);

    await importBackup(other, text, ImportMode.merge);
    expect((await other.select(other.cards).get()).single.reps, 2);
  });

  test('merging keeps the incoming card when it is further along', () async {
    await seed(db);
    var card = (await db.select(db.cards).get()).single;
    card = await gradeCard(db, card, f.Rating.good);
    final text = await exportBackup(db);

    final other = testDb();
    addTearDown(other.close);
    await cacheEntries(other, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
    ]);
    final behind = await getOrCreateCard(other, 1, Direction.recognition);
    await gradeCard(other, behind, f.Rating.good);

    await importBackup(other, text, ImportMode.merge);
    expect((await other.select(other.cards).get()).single.reps, 2);
  });

  test('merging adds no duplicate reviews', () async {
    await seed(db);
    final text = await exportBackup(db);

    await importBackup(db, text, ImportMode.merge);
    expect(await db.select(db.reviews).get(), hasLength(1));
  });

  test('replacing throws the local progress away', () async {
    await seed(db);
    final text = await exportBackup(db);

    final other = testDb();
    addTearDown(other.close);
    await cacheEntries(other, [
      sampleEntry(id: 9, text: 'Auto', currentVideo: sampleVideo),
    ]);
    final gone = await getOrCreateCard(other, 9, Direction.recognition);
    await gradeCard(other, gone, f.Rating.good);

    await importBackup(other, text, ImportMode.replace);
    final cards = await other.select(other.cards).get();
    expect(cards.map((c) => c.entryId), [1]);
  });

  test('taking only the lists leaves the cards alone', () async {
    await seed(db);
    final text = await exportBackup(db);

    final other = testDb();
    addTearDown(other.close);
    await importBackup(
      other,
      text,
      ImportMode.merge,
      sections: const {BackupSection.lists},
    );

    expect(await other.select(other.cards).get(), isEmpty);
    expect((await allLists(other)).map((l) => l.name), contains('Begrüßung'));
  });

  test('reminders come back on the list they belong to', () async {
    await seed(db);
    final list = (await allLists(db)).firstWhere((l) => l.name == 'Begrüßung');
    await addReminder(
      db,
      list.id,
      const Reminder(days: {1, 2, 3, 4, 5}, hour: 8, minute: 0),
    );
    final text = await exportBackup(db);

    final fresh = testDb();
    addTearDown(fresh.close);
    await importBackup(fresh, text, ImportMode.replace);

    final restored = await remindersFor(fresh, list.id);
    expect(restored.single.reminder.days, {1, 2, 3, 4, 5});
    expect(restored.single.reminder.time, '08:00');
    // Device-local IDs are reassigned on import.
    expect(restored.single.id, isNotNull);
  });

  test('importing the same file twice keeps one set of reminders', () async {
    await seed(db);
    final list = (await allLists(db)).firstWhere((l) => l.name == 'Begrüßung');
    await addReminder(
      db,
      list.id,
      const Reminder(days: {1}, hour: 8, minute: 0),
    );
    final text = await exportBackup(db);

    final fresh = testDb();
    addTearDown(fresh.close);
    await importBackup(fresh, text, ImportMode.replace);
    await importBackup(fresh, text, ImportMode.replace);

    expect(await allReminders(fresh), hasLength(1));
  });

  test('merging the same file twice keeps one set of reminders', () async {
    await seed(db);
    final list = (await allLists(db)).firstWhere((l) => l.name == 'Begrüßung');
    await addReminder(
      db,
      list.id,
      const Reminder(days: {1}, hour: 8, minute: 0),
    );
    final text = await exportBackup(db);

    final fresh = testDb();
    addTearDown(fresh.close);
    await importBackup(fresh, text, ImportMode.merge);
    await importBackup(fresh, text, ImportMode.merge);

    expect(await allReminders(fresh), hasLength(1));
  });

  test('merging keeps a reminder the file does not carry', () async {
    await seed(db);
    final list = (await allLists(db)).firstWhere((l) => l.name == 'Begrüßung');
    await addReminder(
      db,
      list.id,
      const Reminder(days: {1}, hour: 8, minute: 0),
    );
    final text = await exportBackup(db);

    final fresh = testDb();
    addTearDown(fresh.close);
    await importBackup(fresh, text, ImportMode.merge);
    await addReminder(
      fresh,
      list.id,
      const Reminder(days: {6, 7}, hour: 10, minute: 30),
    );
    await importBackup(fresh, text, ImportMode.merge);

    expect(await allReminders(fresh), hasLength(2));
  });

  test('a section left out of the export is not in the file', () async {
    await seed(db);
    final text = await exportBackup(db, sections: const {BackupSection.lists});

    expect(sectionsIn(text), const {BackupSection.lists});
  });

  test('a foreign file is refused with a reason', () async {
    await expectLater(
      () => importBackup(db, '{"schema":"etwas-anderes"}', ImportMode.merge),
      throwsA(isA<BackupError>()),
    );
    await expectLater(
      () => importBackup(db, 'kein json', ImportMode.merge),
      throwsA(isA<BackupError>()),
    );
    await expectLater(
      () => importBackup(db, '[]', ImportMode.merge),
      throwsA(isA<BackupError>()),
    );
  });

  test('a damaged section is refused', () async {
    final broken = jsonEncode({
      'schema': backupSchema,
      'cards': [
        {'id': 'x'},
      ],
    });
    await expectLater(
      () => importBackup(db, broken, ImportMode.merge),
      throwsA(isA<BackupError>()),
    );
  });

  test('missing sections are simply empty', () async {
    final bare = jsonEncode({'schema': backupSchema});
    final summary = await importBackup(db, bare, ImportMode.merge);
    expect(summary.cards, 0);
  });

  test('the file name carries the day', () {
    expect(
      backupFileName(DateTime(2026, 8, 7)),
      'dgs-lernen-2026-08-07.dgsbackup',
    );
  });

  test('restoring pulls the words the progress points at', () async {
    await seed(db);
    final text = await exportBackup(db);

    final fresh = testDb();
    addTearDown(fresh.close);
    await importBackup(fresh, text, ImportMode.replace);

    expect(await missingEntryIds(fresh), unorderedEquals([1, 2]));

    stubPer(
      (_) => {
        'e0': {'id': 1, 'text': 'Hallo', 'currentVideo': sampleVideo.toJson()},
        'e1': {'id': 2, 'text': 'Tschüss'},
      },
    );
    expect(await restoreEntries(fresh), 2);
    expect(await missingEntryIds(fresh), isEmpty);
  });

  test(
    'a half loaded dictionary is not marked complete by an import',
    () async {
      const marker = StoredSetting(key: 'index:synced', value: true);
      await db.into(db.settings).insert(marker);
      final text = await exportBackup(db);
      // Files written before this was filtered still carry a marker.
      final old = jsonEncode({
        ...jsonDecode(text) as Map<String, dynamic>,
        'settings': [marker.toJson()],
      });

      for (final file in [text, old]) {
        final fresh = testDb();
        addTearDown(fresh.close);
        await importBackup(fresh, file, ImportMode.replace);
        expect(await dictionarySynced(fresh), isFalse);
      }

      await importBackup(db, text, ImportMode.replace);
      expect(await dictionarySynced(db), isTrue);
    },
  );

  test('a malformed section is refused, not thrown at', () {
    final broken = jsonEncode({'schema': backupSchema, 'lists': 'kaputt'});
    expect(() => sectionsIn(broken), throwsA(isA<BackupError>()));
  });

  test('rows that cannot work are refused and change nothing', () async {
    await seed(db);
    final good = jsonDecode(await exportBackup(db)) as Map<String, dynamic>;
    Map<String, dynamic> first(String key) =>
        (good[key] as List).first as Map<String, dynamic>;
    final before = await exportBackup(db);

    for (final (key, change) in [
      ('cards', {'state': 9}),
      ('cards', {'id': '1:unbekannt'}),
      ('reviews', {'before': 'kein json'}),
      ('reviews', {'rating': 7}),
      ('reminders', {'listId': 'x', 'days': '', 'hour': 8, 'minute': 0}),
      ('reminders', {'listId': 'x', 'days': '1', 'hour': 99, 'minute': 0}),
    ]) {
      final row = key == 'reminders' ? change : {...first(key), ...change};
      await expectLater(
        () => importBackup(
          db,
          jsonEncode({
            ...good,
            key: [row],
          }),
          ImportMode.replace,
        ),
        throwsA(isA<BackupError>()),
        reason: '$key $change',
      );
    }
    final after = jsonDecode(await exportBackup(db)) as Map<String, dynamic>;
    expect(
      after..remove('exportedAt'),
      (jsonDecode(before) as Map<String, dynamic>)..remove('exportedAt'),
    );
  });

  test('a speed no player can run is brought into range', () async {
    for (final value in [0, 40]) {
      await db
          .into(db.settings)
          .insertOnConflictUpdate(StoredSetting(key: 'speed', value: value));
      final settings = AppSettings(db);
      await settings.load();
      expect(settings.speed, inInclusiveRange(0.25, 2));
    }
  });

  test('merging keeps a list and its order when asked to', () async {
    final list = await createList(db, 'Alt');
    await addToList(db, list.id, [1, 2]);
    final text = await exportBackup(db);

    await removeFromList(db, list.id, [1]);
    await addToList(db, list.id, [1]);
    await renameList(db, list.id, 'Neu');
    final conflict = (await listConflicts(db, text)).single;
    expect((conflict.here.name, conflict.there.name), ('Neu', 'Alt'));
    await importBackup(db, text, ImportMode.merge, keep: {list.id});

    expect((await allLists(db)).map((l) => l.name), contains('Neu'));
    expect(await listEntryIds(db, list.id), [2, 1]);
  });

  test('only a list that was changed here and differs is a conflict', () async {
    final same = await createList(db, 'Gleich');
    await addToList(db, same.id, [1]);
    final other = testDb();
    addTearDown(other.close);
    await importBackup(other, await exportBackup(db), ImportMode.replace);
    await ensureSystemLists(db);
    await setListLimits(other, 'favourites', newPerDay: 3);
    await addToList(other, same.id, [2]);
    final text = await exportBackup(other);

    expect(await listConflicts(db, text), isEmpty);
    await addToList(db, 'favourites', [1]);
    expect((await listConflicts(db, text)).single.there.newPerDay, 3);
  });

  test('merging takes over that a list went back to its default', () async {
    final list = await createList(db, 'Küche');
    final other = testDb();
    addTearDown(other.close);
    await importBackup(other, await exportBackup(db), ImportMode.merge);
    await setListLimits(db, list.id, newPerDay: 5);

    await clearListLimits(other, list.id);
    await renameList(other, list.id, 'Neu');
    await importBackup(db, await exportBackup(other), ImportMode.merge);

    final merged = (await allLists(db)).firstWhere((l) => l.id == list.id);
    expect((merged.name, merged.newPerDay), ('Neu', null));
  });

  test('an import leaves reminders alone that were not chosen', () async {
    final mine = await createList(db, 'Meine');
    await addReminder(
      db,
      mine.id,
      const Reminder(days: {1}, hour: 8, minute: 0),
    );
    final other = testDb();
    addTearDown(other.close);
    await createList(other, 'Andere');

    await importBackup(
      db,
      await exportBackup(other),
      ImportMode.replace,
      sections: {BackupSection.lists},
    );
    expect((await allReminders(db)).map((r) => r.listId), [mine.id]);
  });

  test('a summary counts only what was taken', () async {
    await seed(db);
    final summary = await importBackup(
      testDb(),
      await exportBackup(db),
      ImportMode.merge,
      sections: {BackupSection.progress},
    );
    expect(summary.cards, 1);
    expect(summary.lists, 0);
  });

  test('a word gone upstream does not keep others away', () async {
    await seed(db);
    final fresh = testDb();
    addTearDown(fresh.close);
    await importBackup(fresh, await exportBackup(db), ImportMode.replace);
    useClient(
      MockClient(
        (_) async => http.Response(
          jsonEncode({
            'data': {
              'e0': {'id': 1, 'text': 'Hallo'},
              'e1': null,
            },
            'errors': [
              {
                'message': 'Not found',
                'path': ['e1'],
              },
            ],
          }),
          200,
        ),
      ),
    );

    expect(await restoreEntries(fresh), 1);
    expect((await getEntry(fresh, 1))?.word, 'Hallo');
  });

  test('restoring does nothing when everything is there', () async {
    await seed(db);
    expect(await restoreEntries(db), 0);
  });
}
