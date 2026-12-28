import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/api/client.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/packages/manager.dart';
import 'package:gebaerden/packages/plugin_queue.dart';
import 'package:gebaerden/packages/queue.dart';
import 'package:gebaerden/platform/notify.dart';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'channels.dart';
import 'fake_storage.dart';
import 'harness.dart';
import 'support.dart';

/// Simulates native platform update stream events.
Future<void> report(Task task, TaskStatus status) async {
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'com.bbflight.background_downloader.background',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('statusUpdate', [jsonEncode(task.toJson()), status.index]),
        ),
        (_) {},
      );
}

DownloadTask videoTask({
  int videoId = 951,
  int entryId = 1,
  String group = 'entry:1',
  AssetKind kind = AssetKind.video,
}) => DownloadTask(
  taskId: '$videoId-${kind.name}',
  url: 'https://example.invalid/$videoId',
  filename: kind == AssetKind.video ? '$videoId.mp4' : '$videoId.jpg',
  directory: 'media',
  baseDirectory: BaseDirectory.applicationSupport,
  group: group,
  updates: Updates.statusAndProgress,
);

MediaFile file({
  int videoId = 951,
  int entryId = 1,
  AssetKind kind = AssetKind.video,
}) => MediaFile(
  videoId: videoId,
  kind: kind,
  entryId: entryId,
  url: 'https://example.invalid/$videoId',
);

/// background_downloader is for iOS, Android has jobs_test.dart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late FakeChannels channels;
  late Downloads manager;
  late MemoryStorage storage;

  setUpAll(() async {
    storage = MemoryStorage();
    await fakeDownloader(storage);
  });

  setUp(() async {
    db = testDb();
    channels = FakeChannels()..install();
    // Reset single-listener update stream before each start().
    await FileDownloader().resetUpdates();
    manager = Downloads(db, queue: PluginQueue());
    downloads = manager;
  });

  tearDown(() async {
    await manager.dispose();
    await FileDownloader().database.deleteAllRecords();
    channels.remove();
    await db.close();
  });

  Future<File> lay(Task task, {int bytes = 40}) async {
    // background_downloader keeps its first folder across tests.
    final file = File('${channels.tempDir.path}/media/${task.filename}');
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(List.filled(bytes, 0));
    return file;
  }

  Future<void> queue(String id, String label, PackageStatus status) => db
      .into(db.packages)
      .insertOnConflictUpdate(
        StoredPackage(
          id: id,
          label: label,
          spec: jsonEncode(const EntryPackage(1, 'Hallo').toJson()),
          status: status,
          done: 0,
          total: 2,
          bytes: 0,
          updatedAt: DateTime.now(),
        ),
      );

  Future<void> plan([String id = 'entry:1', List<MediaFile>? files]) =>
      PackagePlan(
        id,
        'Hallo',
        files ?? [file(), file(kind: AssetKind.thumbnail)],
      ).save('${channels.tempDir.path}/media');

  /// Waits for what start() leaves running behind a first screen.
  Future<void> boot() async {
    await manager.start();
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  Future<StoredPackage> package(String id) =>
      (db.select(db.packages)..where((t) => t.id.equals(id))).getSingle();

  group('starting up', () {
    test('catches up on what the native side finished meanwhile', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      final task = videoTask();
      await lay(task, bytes: 32);
      await FileDownloader().database.updateRecord(
        TaskRecord(task, TaskStatus.complete, 1, 32),
      );

      await boot();
      expect((await db.select(db.assets).get()).single.bytes, 32);
    });

    test('files that were never handed over are fetched after all', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      final task = videoTask();
      await lay(task);
      await FileDownloader().database.updateRecord(
        TaskRecord(task, TaskStatus.complete, 1, 40),
      );

      await boot();
      expect(channels.enqueued, ['951-thumbnail']);
      final row = await package('entry:1');
      expect(row.status, PackageStatus.running);
      expect(row.done, 1);
    });

    test('a package that lost its plan is walked again', () async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
      ]);
      await queue('entry:1', 'Hallo', PackageStatus.queued);
      File('${channels.tempDir.path}/packages/entry%3A1.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"label": "Hal');

      await boot();
      expect(channels.enqueued, ['951-video', '951-thumbnail']);
      expect((await package('entry:1')).status, PackageStatus.running);
    });

    test('the shade says what the row says', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      // Notification reflects database package state, not downloader task tally.
      final last = channels.shown.last;
      expect(last['title'], 'Hallo');
      expect(last['body'], '0 von 2');
    });

    test('a package that is gone takes its notification with it', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();
      final id = channels.shown.last['id'];

      await manager.cancelPackage('entry:1');
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(channels.cancelled, contains(id));
    });

    test('a task of a package that is not running stays gone', () async {
      await queue('entry:1', 'Hallo', PackageStatus.paused);
      // Leftover records from ungraceful shutdown must not resume paused packages.
      await FileDownloader().database.updateRecord(
        TaskRecord(videoTask(videoId: 7777), TaskStatus.enqueued, 0, 0),
      );

      await manager.start();
      expect(channels.enqueued, isNot(contains('7777-video')));
      expect((await package('entry:1')).status, PackageStatus.paused);
    });

    test('a task killed with the app is enqueued again', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan('entry:1', [file(videoId: 7777)]);
      // Simulates process termination leaving uncompleted enqueued records.
      await FileDownloader().database.updateRecord(
        TaskRecord(videoTask(videoId: 7777), TaskStatus.enqueued, 0, 0),
      );

      await boot();
      expect(channels.enqueued, contains('7777-video'));
      expect((await package('entry:1')).status, PackageStatus.running);
    });
  });

  group('an update from the native side', () {
    test('a finished file lands in the assets', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      final task = videoTask();
      await lay(task, bytes: 128);
      await report(task, TaskStatus.complete);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      final asset = (await db.select(db.assets).get()).single;
      expect(asset.videoId, 951);
      expect(asset.entryId, 1);
      expect(asset.kind, AssetKind.video);
      expect(asset.bytes, 128);
    });

    test('the counters on the package follow', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      final video = videoTask();
      final thumb = videoTask(kind: AssetKind.thumbnail);
      await lay(video, bytes: 100);
      await lay(thumb, bytes: 20);
      await report(video, TaskStatus.complete);
      await report(thumb, TaskStatus.complete);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      final row = await package('entry:1');
      expect(row.done, 2);
      expect(row.total, 2);
      expect(row.bytes, 120);
      expect(row.status, PackageStatus.done);
    });

    test('a package that got nothing is an error', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      await report(videoTask(), TaskStatus.failed);
      await report(videoTask(kind: AssetKind.thumbnail), TaskStatus.failed);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect((await package('entry:1')).status, PackageStatus.error);
    });

    test('one lost file does not sink the package', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      final video = videoTask();
      await lay(video, bytes: 64);
      await report(video, TaskStatus.complete);
      // Missing thumbnails upstream should not fail the entire package.
      await report(videoTask(kind: AssetKind.thumbnail), TaskStatus.failed);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      final row = await package('entry:1');
      expect(row.status, PackageStatus.done);
      expect(row.done, 1);
      expect(row.error, 'Eine Datei fehlt.');
    });

    test('a package is not done before its plan has reported', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      final video = videoTask();
      await lay(video);
      await report(video, TaskStatus.complete);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      final row = await package('entry:1');
      expect(row.status, PackageStatus.running);
      expect(row.done, 1);
      expect(row.total, 2);
    });

    test('files of an earlier choice do not finish a package', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      for (final kind in AssetKind.values) {
        await report(videoTask(videoId: 7777, kind: kind), TaskStatus.complete);
      }
      await Future<void>.delayed(const Duration(milliseconds: 600));

      final row = await package('entry:1');
      expect(row.status, PackageStatus.running);
      expect(row.done, 0);
    });

    test('a file that never arrived is not recorded', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan('entry:1', [file(videoId: 4242)]);
      await boot();

      await report(videoTask(videoId: 4242), TaskStatus.complete);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(await db.select(db.assets).get(), isEmpty);
    });

    test('an update for a package nobody knows is dropped', () async {
      await manager.start();

      final task = videoTask(group: 'letter:Z');
      await lay(task);
      await report(task, TaskStatus.complete);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(await db.select(db.packages).get(), isEmpty);
      expect(await db.select(db.assets).get(), isEmpty);
    });

    test('many updates are counted once', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      final task = videoTask();
      await lay(task);
      for (var i = 0; i < 5; i++) {
        await report(task, TaskStatus.running);
      }
      await report(task, TaskStatus.complete);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect((await package('entry:1')).done, 1);
    });

    test('a task the system paused goes back into the queue', () async {
      // Simulates OS-initiated task pause.
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      final task = videoTask();
      await storage.storeResumeData(ResumeData(task, 'weiter', 20));
      addTearDown(() => storage.removeResumeData(null));
      await report(task, TaskStatus.paused);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(channels.enqueued, contains(task.taskId));
    });

    test('a package that was only cancelled is not done', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      await report(videoTask(), TaskStatus.canceled);
      await report(videoTask(kind: AssetKind.thumbnail), TaskStatus.canceled);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      // iOS dropped them, so a button to go on has to be there.
      expect((await package('entry:1')).status, PackageStatus.queued);
      expect((await package('entry:1')).done, 0);
    });

    test('a paused package survives the cancels that follow', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      await manager.pausePackage('entry:1');
      // Plugin emits cancel events when pausing.
      await report(videoTask(), TaskStatus.canceled);
      await report(videoTask(kind: AssetKind.thumbnail), TaskStatus.canceled);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect((await package('entry:1')).status, PackageStatus.paused);
    });
  });

  group('catching up after the app was gone', () {
    Future<void> finished(Task task, {int bytes = 40}) async {
      await lay(task, bytes: bytes);
      await FileDownloader().database.updateRecord(
        TaskRecord(task, TaskStatus.complete, 1, bytes),
      );
    }

    test('finished tasks the app missed are written', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await finished(videoTask(), bytes: 64);

      await manager.reconcile();
      expect((await db.select(db.assets).get()).single.bytes, 64);
    });

    test('what is already known is left alone', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await finished(videoTask());
      await manager.reconcile();

      final first = (await db.select(db.assets).get()).single;
      await Downloads(db, queue: PluginQueue()).reconcile();
      expect((await db.select(db.assets).get()).single, first);
    });

    test('a row without its file goes', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await finished(videoTask());
      await manager.reconcile();

      File('${channels.tempDir.path}/media/951.mp4').deleteSync();
      await manager.reconcile();
      expect(await db.select(db.assets).get(), isEmpty);
    });

    test('one package that finished does not stop another', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan('entry:1', [file()]);
      await finished(videoTask());
      await queue('entry:2', 'Tschüss', PackageStatus.running);
      await plan('entry:2', [file(videoId: 8888, entryId: 2)]);
      await FileDownloader().database.updateRecord(
        TaskRecord(
          videoTask(videoId: 8888, entryId: 2, group: 'entry:2'),
          TaskStatus.running,
          0.5,
          0,
        ),
      );

      await manager.reconcile();
      expect((await package('entry:1')).status, PackageStatus.done);
      expect((await package('entry:2')).status, PackageStatus.running);
    });
  });

  group('the queue', () {
    Future<void> seed() async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
      ]);
    }

    test('pausing drops the queue and marks the row', () async {
      await seed();
      await manager.startPackage(const EntryPackage(1, 'Hallo'));
      await manager.pausePackage('entry:1');

      expect((await package('entry:1')).status, PackageStatus.paused);
      expect(
        await FileDownloader().database.allRecords(group: 'entry:1'),
        isEmpty,
      );
    });

    test('a paused row keeps its counts', () async {
      await queue('entry:1', 'Hallo', PackageStatus.running);
      await plan();
      await boot();

      final video = videoTask();
      await lay(video, bytes: 64);
      await report(video, TaskStatus.complete);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final before = await package('entry:1');

      await manager.pausePackage('entry:1');
      // In-flight reports after pause must not mutate counts.
      await report(videoTask(kind: AssetKind.thumbnail), TaskStatus.complete);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      final after = await package('entry:1');
      expect(after.status, PackageStatus.paused);
      expect(after.done, before.done);
    });

    test('resuming by id walks the same package again', () async {
      await seed();
      await manager.startPackage(const EntryPackage(1, 'Hallo'));
      await manager.pausePackage('entry:1');
      channels.enqueued.clear();

      // Notification action only provides the group ID.
      await manager.resumeById('entry:1');
      expect(channels.enqueued, contains('951-video'));
    });

    test('another start takes back what an earlier one handed over', () async {
      await seed();
      await manager.startPackage(const EntryPackage(1, 'Hallo'));
      channels.reset.clear();
      await manager.startPackage(const EntryPackage(1, 'Hallo'));
      expect(channels.reset, ['entry:1']);
    });

    test('resuming walks the same package again', () async {
      await seed();
      await manager.startPackage(const EntryPackage(1, 'Hallo'));
      channels.enqueued.clear();

      await manager.resumePackage(await package('entry:1'));
      expect(channels.enqueued, contains('951-video'));
    });

    test('resuming skips what is on disk', () async {
      await seed();
      await db
          .into(db.assets)
          .insert(
            StoredAsset(
              videoId: 951,
              kind: AssetKind.video,
              entryId: 1,
              localPath: (await lay(videoTask())).path,
              bytes: 40,
              downloadedAt: DateTime.now(),
            ),
          );

      await manager.startPackage(const EntryPackage(1, 'Hallo'));
      expect(channels.enqueued, isNot(contains('951-video')));
      expect(channels.enqueued, contains('951-thumbnail'));
    });

    test('cancelling takes the row with it', () async {
      await seed();
      await manager.startPackage(const EntryPackage(1, 'Hallo'));
      await manager.cancelPackage('entry:1');

      expect(await db.select(db.packages).get(), isEmpty);
    });

    group('a button in the shade', () {
      /// Simulates action callback registered by [Downloads.start].
      Future<void> press(String action, String id) async {
        packageActionHandler!(action, id);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }

      test('pausing stops the package', () async {
        await seed();
        await manager.start();
        await manager.startPackage(const EntryPackage(1, 'Hallo'));

        await press('pause', 'entry:1');
        expect((await package('entry:1')).status, PackageStatus.paused);
      });

      test('resuming walks the package again', () async {
        await seed();
        await manager.start();
        await manager.startPackage(const EntryPackage(1, 'Hallo'));
        await manager.pausePackage('entry:1');
        channels.enqueued.clear();

        await press('resume', 'entry:1');
        expect(channels.enqueued, contains('951-video'));
      });

      test('aborting takes the row with it', () async {
        await seed();
        await manager.start();
        await manager.startPackage(const EntryPackage(1, 'Hallo'));

        await press('cancel', 'entry:1');
        expect(await db.select(db.packages).get(), isEmpty);
      });

      test('an action that is not ours leaves the row alone', () async {
        await seed();
        await manager.start();
        await manager.startPackage(const EntryPackage(1, 'Hallo'));
        final before = (await package('entry:1')).status;

        await press('weiterleiten', 'entry:1');
        expect((await package('entry:1')).status, before);
      });
    });

    test('a package without anything to fetch is done right away', () async {
      await cacheEntries(db, [sampleEntry(id: 2, text: 'Ohne')]);
      await manager.startPackage(const EntryPackage(2, 'Ohne'));

      final row = await package('entry:2');
      expect(row.status, PackageStatus.done);
      expect(row.total, 0);
    });

    test('a failing lookup leaves a readable reason on its row', () async {
      stubApiFailure();
      await manager.startPackage(const LetterPackage('B'));

      final row = await package('letter:B');
      expect(row.status, PackageStatus.error);
      expect(
        row.error,
        'Das hat nicht funktioniert. Bitte überprüfe deine Verbindung '
        'und versuche es noch einmal.',
      );
    });

    group('while a package is still being prepared', () {
      late Completer<void> gate;

      setUp(() {
        gate = Completer<void>();
        useClient(
          MockClient((_) async {
            await gate.future;
            return http.Response(
              jsonEncode({
                'data': {
                  'search': [
                    {
                      'id': 1,
                      'text': 'Baum',
                      'currentVideo': sampleVideo.toJson(),
                    },
                  ],
                },
              }),
              200,
            );
          }),
        );
        addTearDown(() => useClient(http.Client()));
      });

      Future<void> settled() =>
          Future<void>.delayed(const Duration(milliseconds: 100));

      test('a pause holds', () async {
        final start = manager.startPackage(const LetterPackage('B'));
        await settled();
        await manager.pausePackage('letter:B');
        gate.complete();
        await start;
        await settled();

        expect((await package('letter:B')).status, PackageStatus.paused);
        expect(channels.enqueued, isEmpty);
      });

      test('a cancel holds', () async {
        final start = manager.startPackage(const LetterPackage('B'));
        await settled();
        await manager.cancelPackage('letter:B');
        gate.complete();
        await start;
        await settled();

        expect(await db.select(db.packages).get(), isEmpty);
        expect(channels.enqueued, isEmpty);
      });

      test('a second tap does not fetch everything twice', () async {
        final first = manager.startPackage(const LetterPackage('B'));
        await settled();
        final second = manager.startPackage(const LetterPackage('B'));
        await settled();
        gate.complete();
        await Future.wait([first, second]);

        expect(channels.enqueued, ['951-video', '951-thumbnail']);
      });
    });

    test('the total stays the plan while the records come in', () async {
      await seed();
      await manager.start();
      await manager.startPackage(const EntryPackage(1, 'Hallo'));
      expect((await package('entry:1')).total, 2);

      // Total count must reflect planned items, not incrementally registered native records.
      await report(videoTask(), TaskStatus.enqueued);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      final row = await package('entry:1');
      expect(row.total, 2);
      expect(row.done, 0);
    });

    test('a resumed package counts only what is left to fetch', () async {
      await seed();
      await db
          .into(db.assets)
          .insert(
            StoredAsset(
              videoId: 951,
              kind: AssetKind.video,
              entryId: 1,
              localPath: (await lay(videoTask())).path,
              bytes: 40,
              downloadedAt: DateTime.now(),
            ),
          );

      await manager.start();
      await manager.startPackage(const EntryPackage(1, 'Hallo'));

      final thumb = videoTask(kind: AssetKind.thumbnail);
      await lay(thumb);
      await report(thumb, TaskStatus.complete);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      final row = await package('entry:1');
      expect(row.total, 1);
      expect(row.done, 1);
    });

    test('starting a package asks for the notification permission', () async {
      await seed();
      channels.notificationsAllowed = false;
      await manager.startPackage(const EntryPackage(1, 'Hallo'));

      expect(
        channels.calls,
        contains('com.bbflight.background_downloader.requestPermission'),
      );
    });

    test('a permission already given is not asked for again', () async {
      await seed();
      await manager.startPackage(const EntryPackage(1, 'Hallo'));

      expect(
        channels.calls,
        isNot(contains('com.bbflight.background_downloader.requestPermission')),
      );
    });
  });

  group('what is on the device', () {
    test('removing deletes the files and the rows', () async {
      final task = videoTask();
      final file = await lay(task);
      await db
          .into(db.assets)
          .insert(
            StoredAsset(
              videoId: 951,
              kind: AssetKind.video,
              entryId: 1,
              localPath: file.path,
              bytes: 40,
              downloadedAt: DateTime.now(),
            ),
          );

      expect(await manager.isDownloaded(1), isTrue);
      await manager.removeDownloads([1]);

      expect(file.existsSync(), isFalse);
      expect(await manager.isDownloaded(1), isFalse);
    });

    test('removing what is not there is quiet', () async {
      await manager.removeDownloads([99]);
      expect(await db.select(db.assets).get(), isEmpty);
    });
  });

  group('after a variant change', () {
    test('an entry that is offline gets the new clip', () async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
      ]);
      await db
          .into(db.assets)
          .insert(
            StoredAsset(
              videoId: 4,
              kind: AssetKind.video,
              entryId: 1,
              localPath: '${channels.tempDir.path}/media/4.mp4',
              bytes: 1,
              downloadedAt: DateTime.now(),
            ),
          );

      await refreshDownloadFor(db, 1);
      expect(channels.enqueued, contains('951-video'));
    });

    test('an entry that is not offline is left alone', () async {
      await cacheEntries(db, [
        sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
      ]);
      await refreshDownloadFor(db, 1);
      expect(channels.enqueued, isEmpty);
    });

    test('an entry the cache never saw is left alone', () async {
      await db
          .into(db.assets)
          .insert(
            StoredAsset(
              videoId: 4,
              kind: AssetKind.video,
              entryId: 7,
              localPath: 'egal',
              bytes: 1,
              downloadedAt: DateTime.now(),
            ),
          );
      await refreshDownloadFor(db, 7);
      expect(channels.enqueued, isEmpty);
    });
  });

  test('a package row survives being written twice', () async {
    await queue('entry:1', 'Hallo', PackageStatus.queued);
    await (db.update(db.packages)..where((t) => t.id.equals('entry:1'))).write(
      const PackagesCompanion(done: Value(1)),
    );
    expect((await package('entry:1')).done, 1);
  });
}
