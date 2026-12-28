import 'dart:io';
import 'dart:math';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/api/queries.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/lists.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/media/variants.dart';
import 'package:gebaerden/packages/manager.dart';
import 'package:gebaerden/platform/notify.dart';
import 'package:gebaerden/settings.dart';
import 'package:gebaerden/srs/charset.dart';
import 'package:gebaerden/theme.dart';
import 'package:gebaerden/topics.dart';
import 'package:gebaerden/ui/compare_screen.dart';
import 'package:gebaerden/ui/widgets/sign_video.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

/// Runs on a device against the live API:
///   flutter test integration_test
///
/// The app ships no dictionary of its own, so these check that signdict.org
/// still answers the way the app expects.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;

  setUp(() => db = AppDatabase.forTesting());
  tearDown(() => db.close());

  testWidgets('a search reaches the dictionary and lands in the cache', (
    _,
  ) async {
    final rows = await cacheEntries(db, await searchWord('Haus'));
    expect(rows, isNotEmpty);
    expect(rows.any((r) => r.word.toLowerCase() == 'haus'), isTrue);
    expect(rows.any((r) => r.hasVideo), isTrue);
  });

  testWidgets('an entry carries its variants and a playable url', (_) async {
    final hits = await searchWord('Haus');
    final entry = await fetchEntry(
      hits.firstWhere((e) => e.text.toLowerCase() == 'haus').id,
    );

    expect(entry, isNotNull);
    expect(entry!.videos, isNotNull);
    // docker/default.conf.template allows this host and no other new one.
    expect(
      entry.currentVideo?.videoUrl,
      startsWith('https://cdn.wishlephant.com/'),
    );
  });

  testWidgets('the picked variant survives a round trip', (_) async {
    final hits = await searchWord('Haus');
    final full = await fetchEntry(
      hits.firstWhere((e) => e.text.toLowerCase() == 'haus').id,
    );
    final row = (await cacheEntries(db, [full!])).single;

    final other = row.videos!.last;
    await setPreferred(db, row.id, other);

    final again = await getEntry(db, row.id);
    expect((await preferredVideo(db, again!))!.id, other.id);
  });

  group('real clips', () {
    Future<CachedEntry> variants() async {
      final hits = await searchWord('Haus');
      final entry = await fetchEntry(
        hits.firstWhere((e) => e.text.toLowerCase() == 'haus').id,
      );
      return (await cacheEntries(db, [entry!])).single;
    }

    Future<void> show(WidgetTester tester, Widget child) async {
      final settings = AppSettings(db);
      await settings.load();
      await tester.pumpWidget(
        SettingsScope(
          notifier: settings,
          child: MaterialApp(theme: appTheme(Brightness.light), home: child),
        ),
      );
    }

    /// Lets both clips run and notes where each player is every 20 ms.
    Future<List<List<int>>> positions(
      WidgetTester tester,
      List<VideoPlayerController> Function() players,
      Duration time,
    ) async {
      final seen = <List<int>>[];
      final watch = Stopwatch()..start();
      while (watch.elapsed < time) {
        await tester.pump(const Duration(milliseconds: 20));
        seen.add([
          for (final player in players())
            (await player.position)?.inMilliseconds ?? 0,
        ]);
      }
      return seen;
    }

    Future<void> until(WidgetTester tester, bool Function() ready) async {
      for (var i = 0; i < 200 && !ready(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(ready(), isTrue);
    }

    testWidgets('a section repeats without leaving its ends', (tester) async {
      final entry = await variants();
      VideoPlayerController? player;
      await show(
        tester,
        Scaffold(
          body: ListView(
            children: [
              SignVideo(
                db: db,
                video: entry.currentVideo!,
                label: 'Haus',
                onPlayer: (next) => player = next,
              ),
            ],
          ),
        ),
      );
      await until(tester, () => player != null);
      await tester.tap(find.byTooltip('Abschnitt wiederholen'));
      await tester.pump();

      RangeSlider slider() => tester.widget(find.byType(RangeSlider));
      slider().onChanged!(RangeValues(1000, slider().max));
      await tester.pump();
      slider().onChanged!(const RangeValues(1000, 1800));
      await tester.pump();
      slider().onChangeEnd!(slider().values);
      await tester.pump(const Duration(milliseconds: 300));

      final seen = [
        for (final [at] in await positions(
          tester,
          () => [player!],
          const Duration(seconds: 6),
        ))
          at,
      ];
      final jumps = [
        for (var i = 1; i < seen.length; i++)
          if (seen[i] < seen[i - 1] - 300) seen[i],
      ];
      debugPrint(
        'section: ${seen.length} samples, ${seen.reduce(min)} to '
        '${seen.reduce(max)} ms, jumps to $jumps, '
        '${seen.where((at) => at < 1040).length} samples below 1040 ms',
      );
      // A jump takes an emulator about a second, so only a few fit in.
      expect(jumps.length, greaterThan(1));
      expect(seen.reduce(min), greaterThan(940));
      expect(seen.reduce(max), lessThan(1900));
    });

    testWidgets('two variants run in step and start over together', (
      tester,
    ) async {
      final entry = await variants();
      await show(tester, CompareScreen(db: db, id: entry.id));
      List<VideoPlayerController> players() => [
        for (final view in tester.widgetList<VideoPlayer>(
          find.byType(VideoPlayer),
        ))
          view.controller,
      ];
      await until(
        tester,
        () =>
            players().length == 2 && players().every((p) => p.value.isPlaying),
      );
      await tester.pump(const Duration(milliseconds: 500));

      final seen = await positions(
        tester,
        players,
        const Duration(seconds: 15),
      );
      final shorter = players()
          .map((p) => p.value.duration.inMilliseconds)
          .reduce(min);
      final apart = [
        for (final [a, b] in seen)
          if (a > 300 && b > 300 && max(a, b) < shorter - 100) (a - b).abs(),
      ]..sort();
      final middle = apart[apart.length ~/ 2];
      final restarts = [
        for (var i = 1; i < seen.length; i++)
          if (seen[i][0] < seen[i - 1][0] - 1000) seen[i],
      ];
      debugPrint(
        'pair: ${apart.length} samples, $middle ms apart, at most '
        '${apart.last} ms, restarts at $restarts',
      );
      // An emulator freezes one clip for a moment, up to 350 ms seen.
      expect(middle, lessThan(100));
      expect(restarts, isNotEmpty);
    });
  });

  testWidgets('every word of every topic has a clip', (_) async {
    for (final topic in topics) {
      final list = await importTopic(db, topic);
      expect(
        await listEntryIds(db, list!.id),
        hasLength(topic.words.length),
        reason: topic.name,
      );
    }
  });

  testWidgets('the alphabet resolves to handshapes with video', (_) async {
    final set = await loadCharset(db, Charset.alphabet);
    expect(set.length, greaterThan(20));
    expect(set.values.every((e) => e.hasVideo), isTrue);
    expect(set.keys, containsAll(['a', 'z']));
  });

  testWidgets('the letter index is complete enough to browse', (_) async {
    final page = await fetchIndexPage(1);
    expect(page, hasLength(pageSize));
  });

  /// Polls the row until the queue settles, the download is real.
  Future<StoredPackage> settled(String id, {int seconds = 120}) async {
    for (var i = 0; i < seconds * 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final row = await (db.select(
        db.packages,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (row != null &&
          const [
            PackageStatus.done,
            PackageStatus.error,
          ].contains(row.status)) {
        return row;
      }
    }
    fail('package $id never settled');
  }

  group('the downloader', () {
    late Downloads manager;

    setUp(() async {
      // Same order as main(). start() posts into the shade at once, and an
      // uninitialized plugin answers that with a NullPointerException.
      await initNotifications();
      manager = Downloads(db);
      downloads = manager;
      // The update stream takes one listener and every start() adds one.
      await FileDownloader().resetUpdates();
      await FileDownloader().database.deleteAllRecords();
      // forTesting() is a real file on the device and outlives the run.
      await db.delete(db.assets).go();
      await db.delete(db.packages).go();
      await manager.start();
    });

    tearDown(() async {
      await manager.dispose();
      await FileDownloader().database.deleteAllRecords();
    });

    testWidgets('a package lands on disk and the counters add up', (_) async {
      final hits = await searchWord('Haus');
      final entry = hits.firstWhere(
        (e) =>
            e.text.toLowerCase() == 'haus' && e.currentVideo?.videoUrl != null,
      );
      await cacheEntries(db, [entry]);

      await manager.startPackage(EntryPackage(entry.id, entry.text));
      final row = await settled('entry:${entry.id}');

      expect(row.status, PackageStatus.done, reason: row.error);
      // One video and one thumbnail. The denominator is the plan, it used to
      // count the records and climbed while the queue was still filling.
      expect(row.total, 2);
      expect(row.done, greaterThan(0));
      expect(row.done, lessThanOrEqualTo(row.total));

      final assets = await db.select(db.assets).get();
      expect(assets, isNotEmpty);
      for (final asset in assets) {
        expect(File(asset.localPath).existsSync(), isTrue);
        expect(asset.bytes, greaterThan(0));
        expect(File(asset.localPath).lengthSync(), asset.bytes);
      }
      // Counted from the records of this run, so at most what is on disk.
      final onDisk = assets.fold<int>(0, (sum, a) => sum + a.bytes);
      expect(row.bytes, greaterThan(0));
      expect(row.bytes, lessThanOrEqualTo(onDisk));

      await manager.removeDownloads([entry.id]);
    });

    testWidgets('a second run only fetches what is missing', (_) async {
      final hits = await searchWord('Haus');
      final entry = hits.firstWhere(
        (e) =>
            e.text.toLowerCase() == 'haus' && e.currentVideo?.videoUrl != null,
      );
      await cacheEntries(db, [entry]);
      final id = 'entry:${entry.id}';

      await manager.startPackage(EntryPackage(entry.id, entry.text));
      final first = await settled(id);
      expect(first.done, greaterThan(0));

      // What arrived is on disk now, so the second run plans only what is
      // still missing and must not count the run before it. A file that is
      // gone upstream stays missing, so the plan may not be empty.
      await manager.startPackage(EntryPackage(entry.id, entry.text));
      final second = await settled(id);
      expect(second.total, lessThan(first.total));
      expect(second.done, lessThanOrEqualTo(second.total));

      await manager.removeDownloads([entry.id]);
    });

    testWidgets('a package goes on while nobody is looking', (_) async {
      await cacheEntries(db, await searchLetter('Q'));
      await manager.startPackage(const LetterPackage('Q'));
      await manager.dispose();
      await Future<void>.delayed(const Duration(seconds: 10));
      expect(await db.select(db.assets).get(), isEmpty);

      manager = Downloads(db);
      downloads = manager;
      await FileDownloader().resetUpdates();
      await manager.start();
      final row = await settled('letter:Q');
      expect(row.status, PackageStatus.done, reason: row.error);
      expect(row.done, greaterThan(0));
      final assets = await db.select(db.assets).get();
      expect(assets, hasLength(row.done));
      expect(assets.every((a) => File(a.localPath).existsSync()), isTrue);

      await manager.removeDownloads([for (final a in assets) a.entryId]);
    });

    testWidgets('pausing stops the queue and resuming finishes it', (_) async {
      final entries = await searchLetter('Q');
      await cacheEntries(db, entries);
      final id = 'letter:Q';

      await manager.startPackage(const LetterPackage('Q'));
      await manager.pausePackage(id);

      var row = await (db.select(
        db.packages,
      )..where((t) => t.id.equals(id))).getSingle();
      expect(row.status, PackageStatus.paused);

      // The cancels the pause triggers arrive after it. The row has to stay
      // put through them instead of flipping to done.
      await Future<void>.delayed(const Duration(seconds: 3));
      row = await (db.select(
        db.packages,
      )..where((t) => t.id.equals(id))).getSingle();
      expect(row.status, PackageStatus.paused);

      await manager.resumePackage(row);
      final finished = await settled(id);
      expect(finished.status, isNot(PackageStatus.running));

      // What the pause interrupted has to be on disk after the resume. Single
      // files are gone upstream, the clips are what counts.
      final videos = (await db.select(db.assets).get()).where(
        (a) => a.kind == AssetKind.video,
      );
      expect(videos, isNotEmpty, reason: finished.error);
      for (final asset in videos) {
        expect(File(asset.localPath).existsSync(), isTrue);
      }

      await manager.cancelPackage(id);
      expect(
        await (db.select(db.packages)..where((t) => t.id.equals(id))).get(),
        isEmpty,
      );
    });
  });

  group('files that take a second each', () {
    late HttpServer server;
    late Downloads manager;
    const package = ListPackage('favourites', 'Favoriten');

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.contentLength = 4;
        try {
          for (var i = 0; i < 4; i++) {
            request.response.add([i]);
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 300));
          }
          await request.response.close();
        } on Exception {
          // A stopped job hangs up.
        }
      });

      await initNotifications();
      await FileDownloader().resetUpdates();
      await db.delete(db.assets).go();
      await db.delete(db.packages).go();
      await db.delete(db.listItems).go();
      await cacheEntries(db, [
        for (var id = 1; id <= 8; id++)
          ApiEntry(
            id: id,
            text: 'Wort $id',
            type: 'word',
            description: null,
            language: 'DGS',
            currentVideo: ApiVideo(
              id: id,
              videoUrl: 'http://127.0.0.1:${server.port}/$id.mp4',
            ),
            videos: null,
          ),
      ]);
      await ensureSystemLists(db);
      await addToList(db, 'favourites', [for (var id = 1; id <= 8; id++) id]);
      manager = Downloads(db);
      downloads = manager;
      await manager.start();
    });

    tearDown(() async {
      await manager.cancelPackage(package.id);
      await manager.removeDownloads([for (var id = 1; id <= 8; id++) id]);
      await manager.dispose();
      await server.close(force: true);
    });

    Future<void> expectAll() async {
      final row = await settled(package.id);
      expect(row.status, PackageStatus.done);
      expect(row.error, isNull);
      expect(await db.select(db.assets).get(), hasLength(8));
    }

    // Files on their way belong to two runs for a moment.
    for (final wait in [0, 1000, 1500]) {
      testWidgets('all arrive when it goes on $wait ms after a pause', (
        _,
      ) async {
        await manager.startPackage(package);
        await Future<void>.delayed(const Duration(milliseconds: 900));
        await manager.pausePackage(package.id);
        await Future<void>.delayed(Duration(milliseconds: wait));
        await manager.resumeById(package.id);
        await expectAll();
      });
    }

    testWidgets('all arrive when a package is tapped again', (_) async {
      await manager.startPackage(package);
      await Future<void>.delayed(const Duration(milliseconds: 900));
      await manager.startPackage(package);
      await expectAll();
    });
  });

  testWidgets('the reminder can be scheduled and taken back', (_) async {
    await initNotifications();

    // Needs the notification permission, which the runner grants beforehand.
    final ok = await scheduleReminders(const [
      (
        reminder: Reminder(days: {1, 2, 3, 4, 5}, hour: 19, minute: 30),
        listId: 'kueche',
        due: 5,
      ),
    ]);
    expect(ok, isTrue, reason: 'without the permission this fails');

    // Five days, so five alarms.
    final pending = await pendingReminders();
    expect(pending, hasLength(5));
    expect(pending.first.body, contains('5'));

    await cancelReminders();
    expect(await pendingReminders(), isEmpty);
  });
}
