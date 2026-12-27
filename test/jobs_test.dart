import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/packages/job_queue.dart';
import 'package:gebaerden/packages/manager.dart';
import 'package:gebaerden/packages/queue.dart';

import 'channels.dart';
import 'fake_storage.dart';
import 'support.dart';

/// Android, where one job per package works through a plan and logs outcomes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const id = 'entry:1';

  late AppDatabase db;
  late FakeChannels channels;
  late Downloads manager;

  setUpAll(fakeDownloader);

  setUp(() async {
    db = testDb();
    channels = FakeChannels()..install();
    manager = Downloads(db);
    downloads = manager;
    await cacheEntries(db, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
    ]);
  });

  tearDown(() async {
    await manager.dispose();
    channels.remove();
    await db.close();
  });

  File planFile() => File('${channels.tempDir.path}/packages/entry%3A1.json');
  File logFile() => File('${planFile().path}.log');

  void lay(String name, {int bytes = 40}) =>
      File('${channels.tempDir.path}/media/$name')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(bytes, 0));

  /// What PackageJob.kt does.
  void log(String text) =>
      logFile().writeAsStringSync(text, mode: FileMode.append);

  /// Longer than a log goes unread.
  Future<void> look() =>
      Future<void>.delayed(const Duration(milliseconds: 1700));

  Future<StoredPackage> package() =>
      (db.select(db.packages)..where((t) => t.id.equals(id))).getSingle();

  Future<void> begin() async {
    await manager.start();
    await manager.startPackage(const EntryPackage(1, 'Hallo'));
  }

  /// A package as an app that was swiped away leaves it.
  Future<void> leftBehind({
    PackageStatus status = PackageStatus.running,
  }) async {
    await db
        .into(db.packages)
        .insert(
          StoredPackage(
            id: id,
            label: 'Hallo',
            spec: jsonEncode(const EntryPackage(1, 'Hallo').toJson()),
            status: status,
            done: 0,
            total: 2,
            bytes: 0,
            updatedAt: DateTime.now(),
          ),
        );
    await PackagePlan(id, 'Hallo', [
      for (final kind in AssetKind.values)
        MediaFile(
          videoId: 951,
          kind: kind,
          entryId: 1,
          url: 'https://example.invalid/951',
        ),
    ]).save();
  }

  test('a package goes to Android in one piece', () async {
    await begin();

    final job = channels.jobs.single;
    expect(job['id'], id);
    expect(job['label'], 'Hallo');
    expect(job['count'], 2);
    expect(job['log'], logFile().path);

    final plan = jsonDecode(File('${job['plan']}').readAsStringSync()) as Map;
    expect(plan['folder'], '${channels.tempDir.path}/media');
    expect(
      [for (final file in plan['files'] as List) (file as Map)['name']],
      ['951.mp4', '951.jpg'],
    );
    expect((await package()).status, PackageStatus.running);
  });

  test('what a job wrote down reaches our dictionary', () async {
    await begin();
    lay('951.mp4', bytes: 100);
    log('951.mp4\tok\n');
    await look();

    var row = await package();
    expect(row.status, PackageStatus.running);
    expect((row.done, row.total, row.bytes), (1, 2, 100));

    lay('951.jpg', bytes: 20);
    log('951.jpg\tok\n');
    await look();

    row = await package();
    expect(row.status, PackageStatus.done);
    expect((row.done, row.bytes), (2, 120));
    expect(await db.select(db.assets).get(), hasLength(2));
    expect(planFile().existsSync(), isFalse);
    expect(logFile().existsSync(), isFalse);
  });

  test('a line that is still being written waits', () async {
    await begin();
    lay('951.mp4');
    log('951.mp4\to');
    await look();
    expect((await package()).done, 0);

    log('k\n');
    await look();
    expect((await package()).done, 1);
  });

  test('one lost file does not sink its package', () async {
    await begin();
    lay('951.mp4');
    log('951.mp4\tok\n951.jpg\tfailed\n');
    await look();

    final row = await package();
    expect(row.status, PackageStatus.done);
    expect(row.error, 'Eine Datei fehlt.');
  });

  test('a refused job leaves a readable reason', () async {
    channels.jobsAllowed = false;
    await begin();

    final row = await package();
    expect(row.status, PackageStatus.error);
    expect(row.error, startsWith('Das hat nicht funktioniert.'));
  });

  group('after being swiped away', () {
    test('whatever is left is fetched and nothing is counted twice', () async {
      await leftBehind();
      lay('951.mp4');
      log('951.mp4\tok\n');

      await manager.start();
      await look();
      expect(channels.jobs.single['id'], id);
      expect(channels.stopped, isEmpty);
      expect((await package()).done, 1);

      lay('951.jpg');
      log('951.jpg\tok\n');
      await look();
      final row = await package();
      expect(row.status, PackageStatus.done);
      expect(row.done, 2);
    });

    test('a package that was still being prepared starts over', () async {
      await leftBehind(status: PackageStatus.queued);
      planFile().deleteSync();
      // Nobody tapped anything, so nothing may pop up.
      channels.notificationsAllowed = false;

      await manager.start();
      await look();
      expect(
        channels.calls,
        isNot(contains('com.bbflight.background_downloader.requestPermission')),
      );
      expect(channels.jobs.single['count'], 2);
      expect((await package()).status, PackageStatus.running);
    });

    test('a paused package stays paused', () async {
      await leftBehind(status: PackageStatus.paused);
      await manager.start();
      await look();
      expect(channels.jobs, isEmpty);
      expect((await package()).status, PackageStatus.paused);
    });

    test('without a job a button to go on is there', () async {
      await leftBehind();
      channels.jobsAllowed = false;
      await manager.start();
      await look();
      expect((await package()).status, PackageStatus.queued);
    });

    test('a pause by notification holds', () async {
      await leftBehind();
      lay('951.mp4');
      log('951.mp4\tok\npause\n');

      await manager.start();
      await look();
      expect(channels.jobs, isEmpty);
      expect((await package()).status, PackageStatus.paused);
      expect((await package()).done, 1);
      // This clip arrived earlier and is here to stay.
      expect((await db.select(db.assets).get()).single.videoId, 951);
    });

    test('a cancel by notification holds', () async {
      await leftBehind();
      log('cancel\n');

      await manager.start();
      await look();
      expect(channels.jobs, isEmpty);
      expect(await db.select(db.packages).get(), isEmpty);
      expect(planFile().existsSync(), isFalse);
    });
  });

  group('half a file from a killed job', () {
    File half() =>
        File('${channels.tempDir.path}/media/951.mp4.1073741825.part');

    test('goes once nothing is running', () async {
      lay('951.mp4.1073741825.part');
      lay('950.mp4');
      await manager.start();
      expect(half().existsSync(), isFalse);
      expect(
        File('${channels.tempDir.path}/media/950.mp4').existsSync(),
        isTrue,
      );
    });

    test('is left to a package that goes on', () async {
      await leftBehind();
      lay('951.mp4.1073741825.part');
      await manager.start();
      expect(half().existsSync(), isTrue);
      await look();
    });
  });

  group('stopping', () {
    test('a notification button reaches an open app', () async {
      await begin();
      log('pause\n');
      await look();
      expect((await package()).status, PackageStatus.paused);
    });

    test('what arrived just before a pause is kept', () async {
      await begin();
      lay('951.mp4');
      log('951.mp4\tok\n');
      await manager.pausePackage(id);

      expect(channels.stopped.last, id);
      expect((await db.select(db.assets).get()).single.videoId, 951);

      await manager.resumeById(id);
      expect(channels.jobs.last['count'], 1);
    });

    test('a cancelled package leaves nothing to carry on with', () async {
      await begin();
      await manager.cancelPackage(id);
      expect(channels.stopped.last, id);
      expect(planFile().existsSync(), isFalse);
      expect(await db.select(db.packages).get(), isEmpty);
    });
  });

  group('notifications', () {
    test('a running package is left to its job', () async {
      await begin();
      await look();
      expect(
        channels.shown.map((s) => s['body']),
        everyElement('Wird vorbereitet…'),
      );
      expect(channels.cancelled, isNotEmpty);
    });

    test('a job at work keeps its entry through a start', () async {
      const job = 0x40000001;
      channels.active = [
        {'id': job, 'channelId': 'downloads'},
        {'id': 1234, 'channelId': 'downloads'},
      ];
      await manager.start();
      expect(channels.cancelled, [1234]);
    });
  });

  test('without a job there is no log to read', () async {
    expect(await JobQueue().states('all'), isEmpty);
  });
}
