import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/api/client.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/lists.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/packages/manager.dart';
import 'package:gebaerden/ui/offline_screen.dart';
import 'package:http/http.dart' as http;

import 'channels.dart';
import 'fake_storage.dart';
import 'harness.dart';
import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late FakeChannels channels;

  setUpAll(fakeDownloader);

  setUp(() {
    db = testDb();
    channels = FakeChannels()..install();
    downloads = Downloads(db);
  });

  tearDown(() async {
    useClient(http.Client());
    await FileDownloader().database.deleteAllRecords();
    channels.remove();
    await db.close();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(await harness(db, OfflineScreen(db: db)));
    // Avoids infinite progress animation hangs.
    await settle(tester);
  }

  /// Ensures element is scrolled into view before tapping.
  Future<void> hit(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await settle(tester, steps: 2);
    await tester.tap(what);
    await settle(tester);
  }

  /// background_downloader queues its writes outside our fake clock.
  Future<void> letThrough(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await settle(tester, steps: 1);
    }
  }

  Future<StoredPackage?> package(String id) =>
      (db.select(db.packages)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> queue(String id, String label, PackageStatus status) => db
      .into(db.packages)
      .insertOnConflictUpdate(
        StoredPackage(
          id: id,
          label: label,
          spec: jsonEncode(const EntryPackage(1, 'Hallo').toJson()),
          status: status,
          done: 1,
          total: 4,
          bytes: 12,
          updatedAt: DateTime.now(),
        ),
      );

  group('starting a package', () {
    testWidgets('the whole dictionary', (tester) async {
      stubApi({'index': <Object>[]});
      await open(tester);

      await hit(tester, find.text('Alle Gebärden'));

      expect(await package('all'), isNotNull);
      await drain(tester);
    });

    testWidgets('a single letter', (tester) async {
      stubApi({'search': <Object>[]});
      await open(tester);

      await hit(tester, find.text('B'));

      expect(await package('letter:B'), isNotNull);
      await drain(tester);
    });

    testWidgets('a list of the user, under its own name', (tester) async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
      ]);
      final list = await createList(db, 'Küche');
      await addToList(db, list.id, [1]);
      await open(tester);

      await hit(tester, find.text('Küche'));

      expect((await package('list:${list.id}'))?.label, 'Küche');
      await drain(tester);
    });
  });

  group('a job on the screen', () {
    testWidgets('resuming walks the package again', (tester) async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
      ]);
      // Pre-seeded assets allow immediate completion upon resume.
      for (final kind in AssetKind.values) {
        await db
            .into(db.assets)
            .insert(
              StoredAsset(
                videoId: sampleVideo.id,
                kind: kind,
                entryId: 1,
                localPath: '/tmp/951.${kind.name}',
                bytes: 1,
                downloadedAt: DateTime.now(),
              ),
            );
      }
      await queue('entry:1', 'Hallo', PackageStatus.paused);
      await open(tester);

      await hit(tester, find.byTooltip('Fortsetzen'));
      await letThrough(tester);

      expect((await package('entry:1'))?.status, PackageStatus.done);
      await drain(tester);
    });

    testWidgets('cancelling takes the row off the screen', (tester) async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await open(tester);

      await hit(tester, find.byTooltip('Abbrechen'));

      expect(await package('entry:1'), isNull);
      await drain(tester);
    });

    testWidgets('what went missing is written next to the bar', (tester) async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await (db.update(db.packages)..where((t) => t.id.equals('entry:1')))
          .write(const PackagesCompanion(error: Value('2 Dateien fehlen.')));
      await open(tester);

      expect(find.text('2 Dateien fehlen.'), findsOneWidget);
      await drain(tester);
    });
  });

  testWidgets('clearing asks first and can be waved off', (tester) async {
    final file = File('${channels.tempDir.path}/951.mp4')
      ..writeAsStringSync('x');
    await db
        .into(db.assets)
        .insert(
          StoredAsset(
            videoId: 951,
            kind: AssetKind.video,
            entryId: 1,
            localPath: file.path,
            bytes: 5,
            downloadedAt: DateTime.now(),
          ),
        );
    await queue('entry:1', 'Hallo', PackageStatus.running);
    await open(tester);

    await hit(tester, find.text('Leeren'));
    expect(find.text('Downloads löschen?'), findsOneWidget);
    await hit(tester, find.text('Abbrechen'));
    await letThrough(tester);

    expect(file.existsSync(), isTrue);
    expect(await db.select(db.assets).get(), hasLength(1));
    expect((await package('entry:1'))?.status, PackageStatus.running);
    await drain(tester);
  });

  testWidgets('it says what a download takes and does', (tester) async {
    await open(tester);

    expect(find.text('Etwa 4.500 Gebärden, rund 900 MB.'), findsOneWidget);
    expect(
      find.text(
        'Der Download läuft im Hintergrund weiter. Wird er unterbrochen, geht '
        'es beim nächsten Öffnen der App weiter.',
      ),
      findsOneWidget,
    );
    await drain(tester);
  });

  testWidgets('clearing stops a package that is still running', (tester) async {
    await db
        .into(db.assets)
        .insert(
          StoredAsset(
            videoId: 951,
            kind: AssetKind.video,
            entryId: 1,
            localPath: '${channels.tempDir.path}/951.mp4',
            bytes: 5,
            downloadedAt: DateTime.now(),
          ),
        );
    await queue('entry:1', 'Hallo', PackageStatus.running);
    await open(tester);

    await hit(tester, find.text('Leeren'));
    await hit(tester, find.text('Löschen'));
    await letThrough(tester);

    expect(await package('entry:1'), isNull);
    expect(channels.stopped, contains('entry:1'));
    await drain(tester);
  });

  testWidgets('clearing throws the files and the rows out', (tester) async {
    final dir = Directory('${channels.tempDir.path}/media')
      ..createSync(recursive: true);
    final file = File('${dir.path}/951.mp4')..writeAsStringSync('x');
    await db
        .into(db.assets)
        .insert(
          StoredAsset(
            videoId: 951,
            kind: AssetKind.video,
            entryId: 1,
            localPath: file.path,
            bytes: 5,
            downloadedAt: DateTime.now(),
          ),
        );
    await queue('entry:1', 'Hallo', PackageStatus.done);

    await open(tester);
    await hit(tester, find.text('Leeren'));
    await hit(tester, find.text('Löschen'));
    await letThrough(tester);

    expect(file.existsSync(), isFalse);
    expect(await db.select(db.assets).get(), isEmpty);
    expect(await db.select(db.packages).get(), isEmpty);
    await drain(tester);
  });
}
