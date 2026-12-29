import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/packages/manager.dart';

import 'channels.dart';
import 'fake_storage.dart';
import 'support.dart';

/// Does something just as somebody starts to read a file.
final class _Reading extends IOOverrides {
  _Reading(this.path, this.act);

  final String path;
  final void Function(File) act;

  @override
  File createFile(String path) => path == this.path
      ? _ReadFile(super.createFile(path), act)
      : super.createFile(path);
}

class _ReadFile extends Fake implements File {
  _ReadFile(this._file, this._act);

  final File _file;
  final void Function(File) _act;

  @override
  Uri get uri => _file.uri;

  @override
  bool existsSync() => _file.existsSync();

  @override
  Future<Uint8List> readAsBytes() {
    _act(_file);
    return _file.readAsBytes();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const missing =
      'Die SD-Karte fehlt. Setze sie wieder ein oder wähle den internen '
      'Speicher.';

  /// What stays free on a card, see ADR 0019.
  const reserve = 50 << 20;

  late AppDatabase db;
  late FakeChannels channels;
  late Downloads manager;
  late Directory card;

  setUpAll(fakeDownloader);

  setUp(() async {
    db = testDb();
    channels = FakeChannels()..install();
    card = Directory('${channels.tempDir.path}/karte')..createSync();
    channels.card = card.path;
    manager = Downloads(db);
    downloads = manager;
    await db
        .into(db.settings)
        .insert(const StoredSetting(key: 'device:folder', value: 'abc'));
    await cacheEntries(db, [
      sampleEntry(id: 1, text: 'Hallo', currentVideo: sampleVideo),
    ]);
  });

  tearDown(() async {
    await manager.dispose();
    channels.remove();
    await db.close();
  });

  String internal(String name) => '${channels.tempDir.path}/media/$name';
  String onCard(String name) => '${card.path}/media/abc/$name';

  Future<void> have(
    int videoId, {
    String Function(String)? at,
    int bytes = 40,
  }) async {
    final file = File((at ?? internal)('$videoId.mp4'))
      ..createSync(recursive: true)
      ..writeAsStringSync('clip $videoId');
    await db
        .into(db.assets)
        .insert(
          StoredAsset(
            videoId: videoId,
            kind: AssetKind.video,
            entryId: videoId,
            localPath: file.path,
            bytes: bytes,
            downloadedAt: DateTime.now(),
          ),
        );
  }

  Future<List<String>> paths() async => [
    for (final asset in await db.select(db.assets).get()) asset.localPath,
  ];

  /// Moving goes on after a choice has returned.
  Future<void> moved() async {
    for (var i = 0; i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (i > 1 && manager.place.value?.moving != true) return;
    }
  }

  Future<void> choose({required bool onCard}) async {
    expect(await manager.store(onCard: onCard), isNull);
    await moved();
  }

  /// A new process with whatever is on disk.
  Future<void> restart() async {
    await manager.dispose();
    manager = Downloads(db);
    await manager.start();
    await moved();
  }

  Future<StoredPackage> package() => db.select(db.packages).getSingle();

  Map<String, dynamic> plan() => jsonDecode(
    File('${channels.tempDir.path}/packages/entry%3A1.json').readAsStringSync(),
  ) as Map<String, dynamic>;

  group('a choice', () {
    test('needs a card', () async {
      channels.card = null;
      await manager.start();
      expect(manager.place.value, isNull);

      channels.card = card.path;
      await manager.reconcile();
      expect(manager.place.value!.onCard, isFalse);
    });

    test('is left to Android', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await manager.look();
      expect(manager.place.value, isNull);
    });

    test('outlives a restart', () async {
      await manager.start();
      await choose(onCard: true);
      await restart();
      expect(manager.place.value!.onCard, isTrue);
      expect(manager.place.value!.folder, '${card.path}/media/abc');
    });

    test('for a card that has just gone changes nothing', () async {
      await manager.start();
      channels.card = null;
      await choose(onCard: true);
      expect(manager.place.value, isNull);

      channels.card = card.path;
      await restart();
      expect(manager.place.value!.onCard, isFalse);
    });
  });

  group('on a card of another phone', () {
    late File foreign;

    setUp(() async {
      foreign = File('${card.path}/media/xyz/7.mp4')
        ..createSync(recursive: true);
      await db.delete(db.settings).go();
    });

    test('its downloads stay', () async {
      await have(1);
      await manager.start();
      await choose(onCard: true);
      await restart();
      expect(foreign.existsSync(), isTrue);

      await choose(onCard: false);
      expect(await paths(), [internal('1.mp4')]);
      expect(foreign.existsSync(), isTrue);
    });

    test('ours get a folder that is kept', () async {
      await manager.start();
      await choose(onCard: true);
      final folder = manager.place.value!.folder;
      expect(folder, matches(r'/karte/media/[0-9a-f]+$'));

      await choose(onCard: false);
      await restart();
      await choose(onCard: true);
      expect(manager.place.value!.folder, folder);
    });
  });

  group('moving', () {
    test('takes downloads to a card and back', () async {
      for (var id = 1; id <= 120; id++) {
        await have(id);
      }
      await manager.start();
      await choose(onCard: true);

      expect(await paths(), everyElement(startsWith(onCard(''))));
      expect(File(onCard('120.mp4')).readAsStringSync(), 'clip 120');
      expect(File(onCard('.nomedia')).existsSync(), isTrue);
      expect(Directory(internal('')).existsSync(), isFalse);
      expect(manager.place.value!.moving, isFalse);

      await choose(onCard: false);
      expect(await paths(), hasLength(120));
      expect(await paths(), everyElement(startsWith(internal(''))));
      expect(File(internal('7.mp4')).readAsStringSync(), 'clip 7');
      expect(Directory(onCard('')).existsSync(), isFalse);
    });

    test('is refused without enough room', () async {
      const needed = reserve + 3000;
      await have(1, bytes: 3000);
      channels.cardFree = needed - 1;
      await manager.start();

      expect(await manager.store(onCard: true), (
        needed: needed,
        free: needed - 1,
      ));
      await moved();
      expect(manager.place.value!.onCard, isFalse);
      expect(await paths(), [internal('1.mp4')]);

      channels
        ..cardFree = needed
        ..free = 100;
      await choose(onCard: true);
      expect(await manager.store(onCard: false), (needed: needed, free: 100));
      expect(await paths(), [onCard('1.mp4')]);
    });

    test('stops before a card is full', () async {
      for (var id = 1; id <= 30; id++) {
        await have(id);
      }
      await manager.start();
      await manager.store(onCard: true);
      channels.cardFree = reserve;
      await moved();

      expect(manager.place.value!.stuck, isTrue);
      expect(await paths(), hasLength(30));
      expect(await paths(), contains(startsWith(internal(''))));
      expect([
        for (final path in await paths()) File(path).existsSync(),
      ], everyElement(isTrue));
    });

    test('goes on after a kill', () async {
      await manager.start();
      await choose(onCard: true);
      await have(1, at: onCard);
      await have(2);

      await restart();
      expect(await paths(), [onCard('1.mp4'), onCard('2.mp4')]);
      expect(File(internal('2.mp4')).existsSync(), isFalse);
    });

    test('keeps what cannot be written and tries again on request', () async {
      await have(1);
      await have(2);
      await manager.start();
      // Nothing can be written over a folder.
      final block = Directory(onCard('2.mp4.part'))
        ..createSync(recursive: true);
      await choose(onCard: true);

      expect(manager.place.value!.stuck, isTrue);
      expect(await paths(), [onCard('1.mp4'), internal('2.mp4')]);
      expect(File(internal('2.mp4')).existsSync(), isTrue);

      block.deleteSync();
      await choose(onCard: true);
      expect(manager.place.value!.stuck, isFalse);
      expect(await paths(), [onCard('1.mp4'), onCard('2.mp4')]);
    });

    test('a change of mind wins', () async {
      for (var id = 1; id <= 200; id++) {
        await have(id);
      }
      await manager.start();
      final first = manager.store(onCard: true);
      final second = manager.store(onCard: false);
      await first;
      await second;
      await moved();
      expect(await paths(), everyElement(startsWith(internal(''))));
      expect(File(internal('200.mp4')).existsSync(), isTrue);
    });

    test('goes on after a refused change of mind', () async {
      for (var id = 1; id <= 60; id++) {
        await have(id);
      }
      await manager.start();
      await manager.store(onCard: true);
      channels.free = 0;
      while (!File(onCard('3.mp4')).existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(await manager.store(onCard: false), isNotNull);
      await moved();
      expect(await paths(), everyElement(startsWith(onCard(''))));
    });

    test('leaves alone what arrives at its old place meanwhile', () async {
      await have(1);
      await manager.start();
      await manager.store(onCard: true);
      channels.looking = () async {
        channels.looking = null;
        await have(2);
      };
      await moved();

      expect(await paths(), [onCard('1.mp4'), internal('2.mp4')]);
      expect(File(internal('2.mp4')).existsSync(), isTrue);
    });

    test('is not stuck if only clearing up fails', () async {
      await have(1);
      await manager.start();
      // Nothing can be renamed to a folder where a file is.
      File('${channels.tempDir.path}/media.old').createSync();
      await choose(onCard: true);
      expect(await paths(), [onCard('1.mp4')]);
      expect(manager.place.value!.stuck, isFalse);
    });

    test('keeps a download that was deleted and saved again', () async {
      for (var id = 1; id <= 41; id++) {
        await have(id);
      }
      await manager.start();
      await manager.store(onCard: true);
      while (!File(onCard('1.mp4')).existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await manager.removeDownloads([1]);
      await have(1, at: onCard);
      await moved();

      expect(await paths(), contains(onCard('1.mp4')));
      expect(File(onCard('1.mp4')).existsSync(), isTrue);
    });

    test('a file that vanishes does not hold up any other', () async {
      for (var id = 1; id <= 3; id++) {
        await have(id);
      }
      await manager.start();
      await IOOverrides.runWithIOOverrides(
        () => choose(onCard: true),
        _Reading(internal('2.mp4'), (file) => file.deleteSync()),
      );

      expect(manager.place.value!.stuck, isFalse);
      expect(await paths(), containsAll([onCard('1.mp4'), onCard('3.mp4')]));
    });

    test('a download deleted meanwhile does not come back', () async {
      for (var id = 1; id <= 41; id++) {
        await have(id);
      }
      await manager.start();
      await manager.store(onCard: true);
      while (!File(onCard('3.mp4')).existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      // Backwards, so both meet at one file.
      for (var id = 40; id > 0; id--) {
        await manager.removeDownloads([id]);
      }
      await moved();

      expect(await paths(), [onCard('41.mp4')]);
      expect(
        [
          for (final file in Directory(onCard('')).listSync())
            if (file.path.endsWith('.mp4')) file.path,
        ],
        [endsWith('/41.mp4')],
      );
    });
  });

  test('downloads come along when an app moves to another path', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await have(1);
    await have(2, at: (name) => '${channels.tempDir.path}/alt/$name');
    Directory('${channels.tempDir.path}/alt').deleteSync(recursive: true);
    await db.customStatement(
      "UPDATE assets SET local_path = '/alt/media/1.mp4' WHERE video_id = 1",
    );
    await manager.reconcile();
    expect(await paths(), [internal('1.mp4')]);
  });

  group('without its card', () {
    setUp(() async {
      await have(1);
      await manager.start();
      await choose(onCard: true);
      card.renameSync('${card.path}.weg');
      channels.card = null;
    });

    void insert() {
      Directory('${card.path}.weg').renameSync(card.path);
      channels.card = card.path;
    }

    test('downloads are kept for its return', () async {
      await manager.reconcile();
      expect(manager.place.value!.folder, isNull);
      expect(await paths(), [onCard('1.mp4')]);

      insert();
      await manager.reconcile();
      await moved();
      expect(manager.place.value!.folder, isNotNull);
      expect(File((await paths()).single).existsSync(), isTrue);
    });

    test('a new package says what is wrong', () async {
      await manager.startPackage(const EntryPackage(1, 'Hallo'));
      expect((await package()).status, PackageStatus.error);
      expect((await package()).error, missing);
      expect(channels.jobs, isEmpty);
    });

    /// Pulls that card out again, halfway back to internal storage.
    Future<void> pullWhileMoving() async {
      insert();
      for (var id = 2; id <= 200; id++) {
        await have(id, at: onCard);
      }
      await manager.store(onCard: false);
      while (!File(internal('60.mp4')).existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      card.renameSync('${card.path}.weg');
      channels.card = null;
      await moved();
    }

    test('a move waits for its return', () async {
      await pullWhileMoving();
      await restart();
      expect(manager.place.value!.waiting, isTrue);
      expect(manager.place.value!.onCard, isFalse);
      expect(await paths(), hasLength(200));
      expect(await paths(), contains(startsWith(onCard(''))));

      insert();
      await manager.reconcile();
      await moved();
      expect(manager.place.value!.waiting, isFalse);
      expect(await paths(), hasLength(200));
      expect(await paths(), everyElement(startsWith(internal(''))));
      expect(Directory(onCard('')).existsSync(), isFalse);
    });

    test('a move notices if reading fails first', () async {
      insert();
      await IOOverrides.runWithIOOverrides(
        () => choose(onCard: false),
        _Reading(onCard('1.mp4'), (_) {
          channels.card = null;
          throw const FileSystemException('ejected');
        }),
      );
      expect(manager.place.value!.waiting, isTrue);
      expect(await paths(), [onCard('1.mp4')]);
    });

    test('a move can be given up', () async {
      await pullWhileMoving();
      await choose(onCard: false);
      expect(manager.place.value, isNull);
      expect(await paths(), isNotEmpty);
      expect(await paths(), everyElement(startsWith(internal(''))));
    });

    test('internal storage starts over', () async {
      await choose(onCard: false);
      expect(await paths(), isEmpty);
      expect(manager.place.value, isNull);

      insert();
      await manager.reconcile();
      await moved();
      expect(Directory(onCard('')).existsSync(), isFalse);
    });

    test('deleted downloads leave it on its return', () async {
      await manager.removeDownloads([1]);
      insert();
      expect(File(onCard('1.mp4')).existsSync(), isTrue);
      await restart();
      expect(File(onCard('1.mp4')).existsSync(), isFalse);
    });

    test('only deleted downloads leave it', () async {
      insert();
      await have(2, at: onCard);
      card.renameSync('${card.path}.weg');
      channels.card = null;
      await manager.removeDownloads([1]);

      insert();
      await restart();
      expect(File(onCard('1.mp4')).existsSync(), isFalse);
      expect(File(onCard('2.mp4')).existsSync(), isTrue);
      expect(File(onCard('.nomedia')).existsSync(), isTrue);
    });

    test('downloads survive its return during a check', () async {
      var looks = 0;
      channels.looking = () async {
        if (++looks == 2) insert();
      };
      await manager.reconcile();
      await moved();
      expect(looks, greaterThan(1));
      expect(await paths(), [onCard('1.mp4')]);
      expect(File(onCard('1.mp4')).existsSync(), isTrue);
    });

    test('another card starts over', () async {
      channels.card = (Directory(
        '${channels.tempDir.path}/andere',
      )..createSync()).path;
      await manager.reconcile();
      expect(await paths(), isEmpty);
      expect(manager.place.value!.folder, endsWith('/andere/media/abc'));
    });
  });

  group('a running package', () {
    setUp(() async {
      await manager.start();
      await manager.startPackage(const EntryPackage(1, 'Hallo'));
      expect(plan()['folder'], '${channels.tempDir.path}/media');
    });

    test('goes on at its new place', () async {
      File(internal('951.mp4')).createSync(recursive: true);
      File('${channels.jobs.single['log']}').writeAsStringSync('951.mp4\tok\n');
      await choose(onCard: true);

      expect(channels.stopped.last, 'entry:1');
      expect(channels.jobs, hasLength(2));
      expect(plan()['folder'], '${card.path}/media/abc');
      expect((await package()).status, PackageStatus.running);
      expect((await package()).done, 1);
      expect(await paths(), [onCard('951.mp4')]);
    });

    test('that was paused stays paused', () async {
      await manager.pausePackage('entry:1');
      await choose(onCard: true);
      expect(channels.jobs, hasLength(1));
      expect((await package()).status, PackageStatus.paused);

      await manager.resumeById('entry:1');
      expect(plan()['folder'], '${card.path}/media/abc');
    });

    test('stops when its card is pulled out', () async {
      await choose(onCard: true);
      channels.card = null;
      File('${channels.jobs.last['log']}').writeAsStringSync('away\n');
      await Future<void>.delayed(const Duration(milliseconds: 1700));
      expect((await package()).status, PackageStatus.error);
      expect((await package()).error, missing);
    });

    /// Both files arrive on a card that is gone before anyone looks.
    Future<void> arriveAndVanish() async {
      await choose(onCard: true);
      for (final name in ['951.mp4', '951.jpg']) {
        File(onCard(name)).createSync(recursive: true);
      }
      File('${channels.jobs.last['log']}')
          .writeAsStringSync('951.mp4\tok\n951.jpg\tok\n');
      card.renameSync('${card.path}.weg');
      channels.card = null;
    }

    void insert() {
      Directory('${card.path}.weg').renameSync(card.path);
      channels.card = card.path;
    }

    test('that ended on a card counts once it is back', () async {
      await arriveAndVanish();
      await manager.reconcile();
      expect((await package()).status, PackageStatus.running);

      insert();
      await manager.reconcile();
      await moved();
      expect((await package()).status, PackageStatus.done);
      expect(await paths(), [onCard('951.mp4'), onCard('951.jpg')]);
    });

    test('that ended on a card is not lost by a restart', () async {
      await arriveAndVanish();
      await restart();
      expect((await package()).error, missing);

      insert();
      await manager.reconcile();
      await moved();
      expect(File(onCard('951.mp4')).existsSync(), isTrue);
      expect((await package()).status, PackageStatus.running);
      expect(channels.jobs.last['count'], 2);
    });

    test('fetches again what was lost with its card', () async {
      await arriveAndVanish();
      await choose(onCard: false);
      expect((await package()).status, PackageStatus.running);
      expect(plan()['folder'], '${channels.tempDir.path}/media');
      expect(channels.jobs.last['count'], 2);
      expect(File('${channels.jobs.last['log']}').existsSync(), isFalse);
    });

    test('goes on by itself once there is a place', () async {
      await choose(onCard: true);
      channels.card = null;
      File('${channels.jobs.last['log']}').writeAsStringSync('away\n');
      await Future<void>.delayed(const Duration(milliseconds: 1700));
      await manager.reconcile();
      expect((await package()).error, missing);

      await choose(onCard: false);
      await moved();
      expect((await package()).status, PackageStatus.running);
      expect((await package()).error, isNull);
      expect(plan()['folder'], '${channels.tempDir.path}/media');
    });

    test('that stopped without its card goes on at a start', () async {
      await choose(onCard: true);
      channels.card = null;
      await restart();
      expect((await package()).error, missing);

      channels.card = card.path;
      await restart();
      expect((await package()).error, isNull);
      expect((await package()).status, PackageStatus.running);
    });

    test('goes on at a start that finds its card again', () async {
      await choose(onCard: true);
      final jobs = channels.jobs.length;
      File('${channels.jobs.last['log']}').writeAsStringSync('away\n');
      await manager.dispose();
      manager = Downloads(db);
      await manager.start();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect((await package()).error, isNull);
      expect((await package()).status, PackageStatus.running);
      expect(channels.jobs, hasLength(jobs + 1));
    });

    test('says which place is full', () async {
      Future<String?> full() async {
        File('${channels.jobs.last['log']}').writeAsStringSync('full\n');
        await Future<void>.delayed(const Duration(milliseconds: 1700));
        return (await package()).error;
      }

      expect(await full(), startsWith('Dein Speicherplatz ist voll.'));
      await choose(onCard: true);
      await manager.resumeById('entry:1');
      expect(
        await full(),
        'Deine SD-Karte ist voll. Bitte gib dort Speicherplatz frei und setze '
        'den Download dann fort.',
      );
    });

    test('does not carry on without its card after a restart', () async {
      await choose(onCard: true);
      channels.card = null;
      final before = channels.jobs.length;
      await restart();
      expect(channels.jobs, hasLength(before));
      expect((await package()).error, missing);
    });
  });
}
