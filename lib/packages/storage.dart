import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../db/database.dart';
import 'job_queue.dart';
import 'queue.dart';
import 'spec.dart';

const _key = 'device:card';
const _idKey = 'device:folder';

Future<List<StoredPackage>> openPackages(AppDatabase db) =>
    (db.select(db.packages)..where(
          (t) =>
              t.status.equalsValue(PackageStatus.running) |
              t.status.equalsValue(PackageStatus.queued),
        ))
        .get();

class NoCard implements Exception {
  const NoCard();
}

/// Knows where downloads lie and moves them on request, see ADR 0019.
class MediaStorage {
  MediaStorage(this._db);

  final AppDatabase _db;

  /// Null without a choice, which is everywhere but on Android with a card.
  final place = ValueNotifier<MediaPlace?>(null);

  var _onCard = false;
  String? _inserted;
  String? _id;
  var _cardFree = 0;
  var _free = 0;
  var _moving = false;
  var _stuck = false;

  String? _support;

  Future<String> _internal() async => _support ??=
      '${(await getApplicationSupportDirectory()).path}/$mediaFolder';

  // Another phone may have used that card, so each has a folder of its own.
  String? get _card => switch ((_inserted, _id)) {
    (final card?, final id?) => '$card/$mediaFolder/$id',
    _ => null,
  };

  /// All that may hold downloads right now.
  Future<List<String>> folders() async => [await _internal(), ?_card];

  /// False for a [folder] on a card that is out or was exchanged.
  Future<bool> reaches(String? folder) async =>
      defaultTargetPlatform != TargetPlatform.android ||
      (await folders()).contains(folder);

  Future<void> _ask() async {
    final found = await JobQueue.channel.invokeMapMethod<String, Object?>(
      'storage',
    );
    _inserted = found?['card'] as String?;
    _cardFree = (found?['cardFree'] as num?)?.toInt() ?? 0;
    _free = (found?['free'] as num?)?.toInt() ?? 0;
  }

  /// Cards come and go, so this is asked again on every return.
  Future<void> look() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    await _ask();
    final rows = await (_db.select(
      _db.settings,
    )..where((t) => t.key.isIn(const [_key, _idKey]))).get();
    final found = {for (final row in rows) row.key: row.value};
    _onCard = found[_key] == true;
    _id = found[_idKey] as String? ?? _id;
    await _show();
  }

  Future<void> _show() async {
    final internal = await _internal();
    final waiting = !_onCard && _inserted == null && await _anyOnCard();
    place.value = _onCard || _inserted != null || waiting
        ? MediaPlace(
            onCard: _onCard,
            folder: _onCard ? _card : internal,
            moving: _moving,
            stuck: _stuck,
            waiting: waiting,
          )
        : null;
  }

  Future<bool> _anyOnCard() async {
    if (_id == null) return false;
    final some = _db.select(_db.assets)
      ..where((t) => t.localPath.contains('/$mediaFolder/$_id/'))
      ..limit(1);
    return (await some.get()).isNotEmpty;
  }

  /// Where new downloads go.
  Future<String> folder() async {
    await look();
    if (!_onCard) return _internal();
    final card = _card;
    if (card == null) throw const NoCard();
    // Keeps clips out of galleries.
    await File('$card/.nomedia').create(recursive: true);
    return card;
  }

  // One look at each folder, as an SD card takes seconds to look up every file.
  Future<Set<String>> _listed() async => {
    for (final folder in await folders())
      // Its card may be pulled out at any moment.
      ...await Directory(folder)
          .list()
          .map((file) => file.path)
          .handleError((_) {})
          .toList(),
  };

  Future<bool Function(StoredAsset)> _present() async {
    final known = await _listed();
    return (StoredAsset asset) =>
        known.contains(asset.localPath) || File(asset.localPath).existsSync();
  }

  /// Rows without a file. Those on a card that is out only count if it was
  /// [givenUp].
  Future<List<StoredAsset>> gone({required bool givenUp}) async {
    final isThere = await _present();
    final missing = [
      for (final asset in await _db.select(_db.assets).get())
        if (!isThere(asset)) asset,
    ];
    if (missing.isEmpty) return missing;
    // Asked afterwards, since a card can come or go during that check.
    await look();
    final keep = _inserted == null && !givenUp;
    return [
      for (final asset in await _rebase(missing))
        if (!keep || !asset.localPath.contains('/$mediaFolder/$_id/'))
          if (!File(asset.localPath).existsSync()) asset,
    ];
  }

  /// iOS may give an app another path with an update, its files come along.
  /// Returns all that is not there either.
  Future<List<StoredAsset>> _rebase(List<StoredAsset> assets) async {
    final internal = await _internal();
    String here(StoredAsset asset) =>
        '$internal/${asset.localPath.split('/').last}';
    final found = {
      for (final asset in assets)
        if (File(here(asset)).existsSync()) asset,
    };
    await _db.batch((b) {
      for (final asset in found) {
        b.update(
          _db.assets,
          AssetsCompanion(localPath: Value(here(asset))),
          where: (t) =>
              t.videoId.equals(asset.videoId) &
              t.kind.equalsValue(asset.kind) &
              t.localPath.equals(asset.localPath),
        );
      }
    });
    return assets.where((asset) => !found.contains(asset)).toList();
  }

  /// Null if there is room. Moving starts with [gather].
  Future<Shortage?> choose({required bool onCard}) async {
    await halt();
    try {
      return await _choose(onCard);
    } finally {
      _halted = false;
    }
  }

  Future<Shortage?> _choose(bool onCard) async {
    await look();
    if (onCard) _id ??= Random().nextInt(1 << 32).toRadixString(16);
    final target = onCard ? _card : await _internal();
    if (target == null) throw const NoCard();
    final assets = await _elsewhere(target);
    final needed = assets.fold(_reserve, (sum, asset) => sum + asset.bytes);
    final free = onCard ? _cardFree : _free;
    if (assets.isNotEmpty && needed > free) return (needed: needed, free: free);

    await _db.batch(
      (b) => b.insertAllOnConflictUpdate(_db.settings, [
        StoredSetting(key: _key, value: onCard),
        if (_id != null) StoredSetting(key: _idKey, value: _id),
      ]),
    );
    _onCard = onCard;
    await _show();
    return null;
  }

  Future<List<StoredAsset>> _elsewhere(String target) async {
    final isThere = await _present();
    return [
      for (final asset in await _db.select(_db.assets).get())
        if (!asset.localPath.startsWith('$target/') && isThere(asset)) asset,
    ];
  }

  Future<void>? _work;
  var _halted = false;

  /// Returns once nothing is being moved any more.
  Future<void> halt() async {
    _halted = true;
    while (_work != null) {
      await _work;
    }
  }

  /// Brings every download to its chosen place. After a kill it goes on with
  /// whatever is still elsewhere.
  Future<void> gather() async {
    while (_work != null) {
      await _work;
    }
    _work = _gather();
    try {
      await _work;
    } finally {
      _work = null;
    }
  }

  // Rows are written in one go for that many files.
  static const _step = 50;

  // An SD card that fills up cuts files short without any error, so it never
  // gets that far. Packages may be writing at that time as well.
  static const _reserve = 50 << 20;

  Future<void> _expectRoom(Iterable<StoredAsset> assets) async {
    await _ask();
    final needed = assets.fold(_reserve, (sum, asset) => sum + asset.bytes);
    if (needed > (_onCard ? _cardFree : _free)) {
      throw const FileSystemException('full');
    }
  }

  Future<void> _gather() async {
    final target = place.value?.folder;
    if (_halted || target == null) return;
    try {
      final assets = await _elsewhere(target);
      _moving = assets.isNotEmpty;
      _stuck = false;
      if (_moving) {
        await _show();
        await folder();
      }

      for (var at = 0; !_halted && at < assets.length; at += _step) {
        await _move(assets.skip(at).take(_step), target);
      }
      _moving = false;
      if (!_halted) await _clear();
    } on NoCard {
      return;
      // No room, or a card that was pulled out. Clearing up can wait.
    } on FileSystemException {
      _stuck = _moving;
      await _ask();
    } finally {
      _moving = false;
      await _show();
    }
  }

  Future<void> _move(Iterable<StoredAsset> assets, String target) async {
    final copies = <StoredAsset, File>{};
    try {
      for (final (at, asset) in assets.indexed) {
        if (_halted) break;
        if (at % 10 == 0) await _expectRoom(assets.skip(at).take(10));
        final source = File(asset.localPath);
        if (!source.existsSync()) continue;
        final copy = File('$target/${source.uri.pathSegments.last}');
        final part = File('${copy.path}.part');
        try {
          await _copy(source, part);
        } on FileSystemException {
          // Deleted by hand just now, which is no reason to stop.
          if (source.existsSync()) rethrow;
          continue;
        }
        copies[asset] = await part.rename(copy.path);
      }
    } finally {
      await _record(copies);
    }
  }

  // Without a flush neither errors nor free space of an SD card are known.
  Future<void> _copy(File source, File target) async {
    await target.parent.create(recursive: true);
    final out = await target.open(mode: FileMode.write);
    try {
      await out.writeFrom(await source.readAsBytes());
      await out.flush();
    } on FileSystemException {
      await target.delete();
      rethrow;
    } finally {
      await out.close();
    }
  }

  Future<void> _record(Map<StoredAsset, File> copies) async {
    final spare = <File>[];
    await _db.transaction(() async {
      for (final MapEntry(key: asset, value: copy) in copies.entries) {
        final hits =
            await (_db.update(_db.assets)..where(
                  (t) =>
                      t.videoId.equals(asset.videoId) &
                      t.kind.equalsValue(asset.kind) &
                      t.localPath.equals(asset.localPath),
                ))
                .write(AssetsCompanion(localPath: Value(copy.path)));
        // Deleted by hand meanwhile, its copy is left to [_clear]. By now it
        // may serve a new download.
        if (hits > 0) spare.add(File(asset.localPath));
      }
    });
    for (final file in spare) {
      if (file.existsSync()) await file.delete();
    }
  }

  /// Removes files no row knows, like those deleted while their card was out.
  Future<void> _clear() async {
    // Listed first, so that nothing newer is taken for a leftover.
    final spare = await _listed();
    // A package that goes on takes over any file it finds.
    final unfinished = _db.select(_db.packages)
      ..where((t) => t.status.equalsValue(PackageStatus.done).not());
    if ((await unfinished.get()).isNotEmpty) return;

    final known = {
      for (final asset in await _db.select(_db.assets).get()) asset.localPath,
    };
    for (final folder in await folders()) {
      final media = Directory(folder);
      // Renamed first, so a new download starts out with a folder of its own.
      final old = Directory('$folder.old');
      if (old.existsSync()) await old.delete(recursive: true);
      if (known.any((path) => path.startsWith('$folder/'))) {
        known.add('$folder/.nomedia');
      } else if (media.existsSync()) {
        await (await media.rename(old.path)).delete(recursive: true);
      }
    }
    for (final path in spare.difference(known)) {
      final file = File(path);
      if (file.existsSync()) await file.delete();
    }
  }
}
