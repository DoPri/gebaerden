import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/api/client.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/lists.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/packages/manager.dart';
import 'package:gebaerden/ui/offline_screen.dart';
import 'package:gebaerden/ui/widgets/entry_list.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart'
    show Image, LinearProgressIndicator, NetworkImage;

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

  Future<void> queue(
    String id,
    String label,
    PackageStatus status, {
    int done = 1,
    int total = 4,
  }) => db
      .into(db.packages)
      .insertOnConflictUpdate(
        StoredPackage(
          id: id,
          label: label,
          spec: jsonEncode(const EntryPackage(1, 'Hallo').toJson()),
          status: status,
          done: done,
          total: total,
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

    for (final (status, bar) in [
      (PackageStatus.queued, null),
      (PackageStatus.paused, 0.0),
      (PackageStatus.error, 0.0),
    ]) {
      testWidgets('its bar ${bar == null ? 'moves' : 'stays empty'} when '
          '${status.name} without a file count', (tester) async {
        await queue('entry:1', 'Hallo', status, done: 0, total: 0);
        await open(tester);

        final shown = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        expect(shown.value, bar);
        await drain(tester);
      });
    }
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
      find.text('Der Download läuft im Hintergrund weiter.'),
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

  group('on a device with an SD card', () {
    late Directory card;

    setUp(() async {
      card = Directory('${channels.tempDir.path}/karte')..createSync();
      channels.card = card.path;
      await db
          .into(db.settings)
          .insert(const StoredSetting(key: 'device:folder', value: 'abc'));
    });

    /// Files take real time, a flush most of all.
    Future<void> until(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
      }
      await settle(tester, steps: 2);
    }

    bool shows(String text) => find.textContaining(text).evaluate().isNotEmpty;

    Future<void> have({int bytes = 5}) async {
      final file = File('${channels.tempDir.path}/media/951.mp4')
        ..createSync(recursive: true);
      await db
          .into(db.assets)
          .insert(
            StoredAsset(
              videoId: 951,
              kind: AssetKind.video,
              entryId: 1,
              localPath: file.path,
              bytes: bytes,
              downloadedAt: DateTime.now(),
            ),
          );
    }

    testWidgets('downloads move there and back', (tester) async {
      await have(bytes: 2048);
      await open(tester);
      expect(find.text('SPEICHERORT'), findsOneWidget);

      final old = File('${channels.tempDir.path}/media/951.mp4');
      final moved = File('${card.path}/media/abc/951.mp4');
      await hit(tester, find.text('SD-Karte'));
      await until(tester, () => moved.existsSync() && !old.existsSync());
      expect(moved.existsSync(), isTrue);

      await hit(tester, find.text('Interner Speicher'));
      await until(tester, () => old.existsSync() && !moved.existsSync());
      expect(moved.existsSync(), isFalse);
      await until(tester, () => !downloads.place.value!.moving);
      await drain(tester);
    });

    testWidgets('a move shows how far it is', (tester) async {
      await have(bytes: 2048);
      await open(tester);
      (downloads.place as ValueNotifier<MediaPlace?>).value = MediaPlace(
        onCard: true,
        folder: '${card.path}/media/abc',
        moving: true,
      );
      await settle(tester, steps: 1);
      expect(
        find.text('Downloads werden verschoben: 0 B von 2,0 KB'),
        findsOneWidget,
      );
      await drain(tester);
    });

    testWidgets('a full one says how much is missing', (tester) async {
      await have(bytes: 3 << 20);
      channels.cardFree = 40 << 20;
      await open(tester);

      await hit(tester, find.text('SD-Karte'));
      await until(tester, () => shows('benötigten'));
      expect(
        find.text(
          'Auf der SD-Karte sind nur 40 MB von den benötigten 53 MB frei.',
        ),
        findsOneWidget,
      );
      expect(downloads.place.value!.onCard, isFalse);
      await drain(tester);
    });

    testWidgets('a move that got stuck can be tried again', (tester) async {
      await have();
      final block = Directory('${card.path}/media/abc/951.mp4.part')
        ..createSync(recursive: true);
      await open(tester);
      await hit(tester, find.text('SD-Karte'));
      await until(tester, () => shows('Einige Downloads'));
      expect(
        find.text(
          'Einige Downloads konnten nicht verschoben werden. Prüfe, ob noch '
          'Speicherplatz frei ist, und versuche es erneut.',
        ),
        findsOneWidget,
      );

      block.deleteSync();
      await hit(tester, find.text('SD-Karte'));
      final moved = File('${card.path}/media/abc/951.mp4');
      await until(tester, () => moved.existsSync() && !shows('verschoben'));
      expect(find.textContaining('verschoben'), findsNothing);
      expect(moved.existsSync(), isTrue);
      await drain(tester);
    });

    testWidgets('a missing card is explained and can be given up', (
      tester,
    ) async {
      await db
          .into(db.settings)
          .insert(const StoredSetting(key: 'device:card', value: true));
      channels.card = null;
      await open(tester);
      expect(
        find.text(
          'Die SD-Karte fehlt. Bis du sie wieder einsetzt, werden die Videos '
          'immer aus dem Internet geladen.',
        ),
        findsOneWidget,
      );

      await hit(tester, find.text('Interner Speicher'));
      expect(find.text('Ohne SD-Karte weitermachen?'), findsOneWidget);
      expect(
        find.text(
          'Die Downloads auf der SD-Karte gehen dann verloren. Du kannst sie '
          'später neu herunterladen.',
        ),
        findsOneWidget,
      );
      await hit(tester, find.text('Abbrechen'));
      expect(find.text('SPEICHERORT'), findsOneWidget);

      await hit(tester, find.text('Interner Speicher'));
      await hit(tester, find.text('Weitermachen'));
      await until(tester, () => !shows('SPEICHERORT'));
      expect(find.text('SPEICHERORT'), findsNothing);
      await drain(tester);
    });
  });

  testWidgets('a missing card is not given up by choosing it again', (
    tester,
  ) async {
    await open(tester);
    (downloads.place as ValueNotifier<MediaPlace?>).value = const MediaPlace(
      onCard: true,
      folder: null,
      stuck: true,
    );
    await settle(tester, steps: 1);
    await hit(tester, find.text('SD-Karte'));
    expect(find.text('Ohne SD-Karte weitermachen?'), findsNothing);
    await drain(tester);
  });

  testWidgets('a card that left during a move is waited for', (tester) async {
    await db
        .into(db.settings)
        .insert(const StoredSetting(key: 'device:folder', value: 'abc'));
    await db
        .into(db.assets)
        .insert(
          StoredAsset(
            videoId: 951,
            kind: AssetKind.video,
            entryId: 1,
            localPath: '/storage/karte/media/abc/951.mp4',
            bytes: 5,
            downloadedAt: DateTime.now(),
          ),
        );
    await open(tester);
    const hint =
        'Die SD-Karte fehlt. Setze sie wieder ein, damit die übrigen '
        'Downloads verschoben werden können. Wenn du sie nicht mehr hast, '
        'tippe auf „Interner Speicher“.';
    expect(find.text(hint), findsOneWidget);

    await hit(tester, find.text('SD-Karte'));
    expect(find.text('Ohne SD-Karte weitermachen?'), findsNothing);
    await hit(tester, find.text('Interner Speicher'));
    expect(find.text('Ohne SD-Karte weitermachen?'), findsOneWidget);
    await hit(tester, find.text('Abbrechen'));
    expect(find.text(hint), findsOneWidget);
    await drain(tester);
  });

  testWidgets('a thumbnail on a missing card comes from its url', (
    tester,
  ) async {
    final rows = await cacheEntries(db, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
    ]);
    await db
        .into(db.assets)
        .insert(
          StoredAsset(
            videoId: sampleVideo.id,
            kind: AssetKind.thumbnail,
            entryId: 1,
            localPath: '/storage/karte/951.jpg',
            bytes: 1,
            downloadedAt: DateTime.now(),
          ),
        );
    await tester.pumpWidget(
      await harness(db, EntryListView(db: db, entries: rows, onOpen: (_) {})),
    );
    await settle(tester, steps: 2);
    await letThrough(tester);
    expect(
      find.byWidgetPredicate((w) => w is Image && w.image is NetworkImage),
      findsOneWidget,
    );
    await drain(tester);
  });

  testWidgets('without an SD card there is nothing to choose', (tester) async {
    await open(tester);
    expect(find.text('SPEICHERORT'), findsNothing);
    await drain(tester);
  });
}
