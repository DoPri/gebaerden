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

/// Deletes one file just as somebody starts to read it.
final class _Vanishing extends IOOverrides {
  _Vanishing(this.path);

  final String path;

  @override
  File createFile(String path) => path == this.path
      ? _VanishingFile(super.createFile(path))
      : super.createFile(path);
}

class _VanishingFile extends Fake implements File {
  _VanishingFile(this._file);

  final File _file;

  @override
  Uri get uri => _file.uri;

  @override
  bool existsSync() => _file.existsSync();

  @override
  Future<Uint8List> readAsBytes() {
    _file.deleteSync();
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
  String onCard(String name) => '${card.path}/media/$name';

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
      expect(manager.place.value!.folder, '${card.path}/media');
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

  group('moving', () {
    test('takes downloads to a card and back', () async {
      for (var id = 1; id <= 120; id++) {
        await have(id);
      }
      await manager.start();
      await choose(onCard: true);

      expect(await paths(), everyElement(startsWith('${card.path}/media/')));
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

    test('a file that vanishes does not hold up any other', () async {
      for (var id = 1; id <= 3; id++) {
        await have(id);
      }
      await manager.start();
      await IOOverrides.runWithIOOverrides(
        () => choose(onCard: true),
        _Vanishing(internal('2.mp4')),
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

    test('another card starts over', () async {
      channels.card = (Directory(
        '${channels.tempDir.path}/andere',
      )..createSync()).path;
      await manager.reconcile();
      expect(await paths(), isEmpty);
      expect(manager.place.value!.folder, endsWith('/andere/media'));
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
      expect(plan()['folder'], '${card.path}/media');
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
      expect(plan()['folder'], '${card.path}/media');
    });

    test('stops when its card is pulled out', () async {
      await choose(onCard: true);
      channels.card = null;
      File('${channels.jobs.last['log']}').writeAsStringSync('away\n');
      await Future<void>.delayed(const Duration(milliseconds: 1700));
      expect((await package()).status, PackageStatus.error);
      expect((await package()).error, missing);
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
