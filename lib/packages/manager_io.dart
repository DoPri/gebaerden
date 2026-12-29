import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart'
    show FileDownloader, PermissionStatus, PermissionType;
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../api/queries.dart';
import '../db/database.dart';
import '../db/lists.dart';
import '../db/repo.dart';
import '../media/variants.dart';
import '../platform/notify.dart';
import '../search/dictionary.dart';
import 'job_queue.dart';
import 'plugin_queue.dart';
import 'queue.dart';
import 'spec.dart';
import 'storage.dart';

export 'spec.dart';

const downloadsAvailable = true;

class Downloads {
  Downloads(this._db, {PackageQueue? queue})
    : _queue =
          queue ??
          (defaultTargetPlatform == TargetPlatform.android
              ? JobQueue()
              : PluginQueue());

  final AppDatabase _db;
  final PackageQueue _queue;
  late final _storage = MediaStorage(_db);

  ValueListenable<MediaPlace?> get place => _storage.place;
  StreamSubscription<String>? _sub;

  // Debounce queries across bulk updates.
  final _dirty = <String>{};
  Timer? _flush;

  final _refreshing = <String>{};
  final _rerun = <String>{};

  Future<void> start() async {
    _sub = _queue.changes.listen(_onChange);

    // Clear stale notifications from killed processes.
    await hideAllPackages();
    // One after another, or a cancelled package's notification can come back.
    _rows = _db
        .select(_db.packages)
        .watch()
        .asyncMap(_mirrorAll)
        .listen((_) {});

    packageActionHandler = _onPackageAction;

    await look();
    await _dropMissing();
    final open = await openPackages(_db);
    await _queue.start({
      for (final row in open) row.id,
    }, await _storage.folders());
    // Planning may need a network and must not hold up a first screen.
    for (final row in open) {
      unawaited(_carryOn(row));
    }
    await _goOn();
    unawaited(_storage.gather());
  }

  /// A card may have come or gone.
  Future<void> look() => _storage.look();

  /// Takes all downloads along, unless that is more than fits.
  Future<Shortage?> store({required bool onCard}) => _inTurn('', () async {
    try {
      final shortage = await _storage.choose(onCard: onCard);
      if (shortage != null) return shortage;
      // Chosen while a card was out, so nobody waits for it any more.
      await _dropMissing(givenUp: place.value?.waiting ?? false);
      for (final row in await openPackages(_db)) {
        _release(row.id);
        await _inTurn(row.id, () => _halt(row.id));
      }
      // Paused or started again in between, a package is not ours to carry on.
      for (final row in await openPackages(_db)) {
        if (!_runs.containsKey(row.id)) unawaited(_carryOn(row));
      }
      await _goOn();
      return null;
    } on NoCard {
      return null;
    } finally {
      // A refused choice has halted an earlier move as well.
      unawaited(_storage.gather());
    }
  });

  // Dart was gone, so whatever was not handed over by then is still open.
  Future<void> _carryOn(StoredPackage row) async {
    final id = row.id;
    final run = _runs[id] = CancelToken();

    try {
      await _storage.folder();
      final plan = await _plan(id);
      if (run.isCancelled) return;
      // What its log calls done was lost along with an earlier card.
      if (plan == null || !await _storage.reaches(plan.folder)) {
        return await _begin(_specOf(row));
      }
      await _refresh(id);
      // It ended while Dart was gone.
      if (!_plans.containsKey(id)) return;
      await _inTurn(id, () async {
        run.throwIfCancelled();
        await plan.save(await _storage.folder());
        await _setStatus(id, PackageStatus.running);
        await _queue.put(plan, run);
      });
    } on NoCard {
      if (!run.isCancelled) await _giveUp(id, _cardMissing);
      // Without a job nothing would ever move, so offer a button instead.
    } on Object {
      if (!run.isCancelled) await _setStatus(id, PackageStatus.queued);
    }
  }

  /// Takes up again what only stopped for want of a card.
  Future<void> _goOn() async {
    final now = place.value;
    if (now != null && now.folder == null) return;
    final stopped = _db.select(_db.packages)
      ..where(
        (t) =>
            t.status.equalsValue(PackageStatus.error) &
            t.error.equals(_cardMissing),
      );
    for (final row in await stopped.get()) {
      unawaited(_begin(_specOf(row)));
    }
  }

  Future<void> _setStatus(String id, PackageStatus status) =>
      (_db.update(_db.packages)..where((t) => t.id.equals(id))).write(
        PackagesCompanion(
          status: Value(status),
          updatedAt: Value(DateTime.now()),
        ),
      );

  // Avoid platform call delays in start/pause/cancel and prevent test deadlocks.
  StreamSubscription<void>? _rows;

  final _shown = <String, String>{};

  Future<void> _mirrorAll(List<StoredPackage> rows) async {
    for (final id in _shown.keys.toSet()) {
      if (!rows.any((r) => r.id == id)) {
        _shown.remove(id);
        await hidePackage(id);
      }
    }
    for (final row in rows) {
      final state = '${row.status}|${row.done}|${row.total}|${row.error}';
      if (_shown[row.id] == state) continue;
      _shown[row.id] = state;
      await _mirror(row);
    }
  }

  Future<void> _mirror(StoredPackage row) async {
    final elsewhere =
        row.status == PackageStatus.running && _queue.showsProgress;
    if (row.status == PackageStatus.done || elsewhere) {
      await hidePackage(row.id);
      return;
    }
    await showPackage(
      group: row.id,
      label: row.label,
      done: row.done,
      total: row.total,
      stopped:
          row.status == PackageStatus.paused ||
          row.status == PackageStatus.error,
      note: row.status == PackageStatus.error ? row.error : null,
    );
  }

  Future<void> dispose() async {
    _flush?.cancel();
    packageActionHandler = null;
    await _rows?.cancel();
    await _sub?.cancel();
    await _storage.halt();
    await _queue.dispose();
  }

  void _onChange(String id) {
    _dirty.add(id);
    _flush ??= Timer(const Duration(milliseconds: 400), () {
      _flush = null;
      final groups = _dirty.toList();
      _dirty.clear();
      for (final group in groups) {
        unawaited(_refresh(group));
      }
    });
  }

  // Prevent concurrent DB scans from writing stale progress out of order.
  Future<void> _refresh(String group) async {
    if (!_refreshing.add(group)) {
      _rerun.add(group);
      return;
    }
    try {
      await _refreshRow(group);
    } finally {
      _refreshing.remove(group);
      if (_rerun.remove(group)) unawaited(_refresh(group));
    }
  }

  final _plans = <String, _Progress>{};

  Future<PackagePlan?> _plan(String id) async => (await _progress(id))?.plan;

  Future<_Progress?> _progress(String id) async {
    final known = _plans[id];
    if (known != null) return known;
    final plan = await PackagePlan.read(id);
    return plan == null ? null : _plans[id] ??= _Progress(plan);
  }

  /// Writes down what arrived since its last look.
  Future<Map<String, FileState>> _collect(_Progress progress) async {
    final states = await _queue.states(progress.plan.id);
    final folders = await _storage.folders();
    final fresh = <StoredAsset>[];
    for (final file in progress.plan.files) {
      if (states[file.name] != FileState.done) continue;
      if (!progress.recorded.add(file.name)) continue;
      final source = [
        for (final folder in folders) File('$folder/${file.name}'),
      ].where((found) => found.existsSync()).firstOrNull;
      if (source == null) continue;
      fresh.add(
        StoredAsset(
          videoId: file.videoId,
          kind: file.kind,
          entryId: file.entryId,
          localPath: source.path,
          bytes: source.lengthSync(),
          downloadedAt: DateTime.now(),
        ),
      );
    }
    if (fresh.isEmpty) return states;

    try {
      await _db.batch(
        (b) => b.insertAll(_db.assets, fresh, mode: InsertMode.insertOrIgnore),
      );
    } on Object {
      // On a full device nothing was written, so a later look tries again.
      progress.recorded.clear();
      progress.bytes = 0;
      rethrow;
    }
    progress.bytes += fresh.fold(0, (sum, asset) => sum + asset.bytes);
    return states;
  }

  Future<void> _refreshRow(String id) async {
    final progress = await _progress(id);
    if (progress == null) return;
    // While a card is out nobody can tell what has arrived on it.
    if (!await _storage.reaches(progress.plan.folder)) return;

    final states = await _collect(progress);
    // Atomic read-modify-write prevents overwriting a concurrent pause.
    final status = await _db.transaction(() => _write(progress, states));
    if (status != PackageStatus.done && status != PackageStatus.error) return;
    await _inTurn(id, () async {
      if (identical(_plans[id], progress)) await _forget(id);
    });
  }

  Future<PackageStatus?> _write(
    _Progress progress,
    Map<String, FileState> states,
  ) async {
    final id = progress.plan.id;
    final row = await (_db.select(
      _db.packages,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null || row.status == PackageStatus.paused) return null;
    // Restarted or stopped meanwhile, these numbers belong to an old run.
    if (!identical(_plans[id], progress)) return null;

    // This queue may still know files of an earlier plan.
    int count(FileState state) =>
        progress.plan.files.where((f) => states[f.name] == state).length;
    final done = count(FileState.done);
    final failed = count(FileState.failed);
    final stopped = count(FileState.stopped);

    final status = switch (row.status) {
      // Files show up here once they are handed over, a plan knows them all.
      _ when done + failed + stopped < progress.plan.files.length =>
        PackageStatus.running,
      // iOS gave up on some, another start or a tap takes them on.
      _ when stopped > 0 => PackageStatus.queued,
      // Upstream 403s on single assets are non-fatal unless all files fail.
      _ when failed > 0 && done == 0 => PackageStatus.error,
      _ => PackageStatus.done,
    };

    await (_db.update(_db.packages)..where((t) => t.id.equals(id))).write(
      PackagesCompanion(
        done: Value(done),
        total: Value(progress.plan.files.length),
        bytes: Value(progress.bytes),
        status: Value(status),
        error: Value(switch (failed) {
          0 => null,
          1 => 'Eine Datei fehlt.',
          _ => '$failed Dateien fehlen.',
        }),
        updatedAt: Value(DateTime.now()),
      ),
    );
    return status;
  }

  Future<List<CachedEntry>> _resolve(PackageSpec spec, CancelToken run) async {
    switch (spec) {
      case AllPackage():
        final all = <CachedEntry>[];
        // Letter search index is incomplete.
        await for (final batch in iterateIndex(cancel: run)) {
          all.addAll(await cacheEntries(_db, batch));
        }
        return all;
      case LetterPackage(:final letter):
        return liveLetter(_db, letter, cancel: run);
      case ListPackage(:final listId):
        return getEntries(_db, await listEntryIds(_db, listId));
      case EntryPackage(:final entryId):
        return getEntries(_db, [entryId]);
    }
  }

  Future<List<MediaFile>> _files(List<CachedEntry> entries) async {
    final videos = await preferredVideos(_db, entries);
    final have = {
      for (final row in await _db.select(_db.assets).get())
        '${row.videoId}-${row.kind.name}',
    };

    // Entries may share a clip, it is only fetched once.
    final files = <String, MediaFile>{};
    for (final entry in entries) {
      final video = videos[entry.id];
      if (video?.videoUrl == null) continue;

      for (final (kind, url) in [
        (AssetKind.video, video!.videoUrl),
        (AssetKind.thumbnail, video.thumbnailUrl),
      ]) {
        if (url == null) continue;
        final file = MediaFile(
          videoId: video.id,
          kind: kind,
          entryId: entry.id,
          url: url,
        );
        if (!have.contains(file.id)) files.putIfAbsent(file.id, () => file);
      }
    }
    return files.values.toList();
  }

  Future<void> _askForNotifications() async {
    final permissions = FileDownloader().permissions;
    const type = PermissionType.notifications;
    if (await permissions.status(type) == PermissionStatus.granted) return;
    // Guard against hanging native permission callback.
    await permissions
        .request(type)
        .timeout(
          const Duration(seconds: 30),
          onTimeout: () => PermissionStatus.denied,
        );
  }

  // Its latest start owns a package until a pause, a cancel or another start.
  final _runs = <String, CancelToken>{};

  void _release(String id) => _runs.remove(id)?.cancel();

  Future<void> startPackage(PackageSpec spec) async {
    await _askForNotifications();
    await _begin(spec);
  }

  Future<void> _begin(PackageSpec spec) async {
    _release(spec.id);
    final run = _runs[spec.id] = CancelToken();
    await _db
        .into(_db.packages)
        .insertOnConflictUpdate(
          StoredPackage(
            id: spec.id,
            label: spec.label,
            spec: jsonEncode(spec.toJson()),
            status: PackageStatus.queued,
            done: 0,
            total: 0,
            bytes: 0,
            updatedAt: DateTime.now(),
            // Writes null as well, or an old error would stay.
          ).toCompanion(false),
        );

    try {
      await _storage.folder();
      final files = await _files(await _resolve(spec, run));
      final plan = PackagePlan(spec.id, spec.label, files);
      await _inTurn(spec.id, () => _handOver(plan, run));
    } on Cancelled {
      return;
      // Catch Error (e.g. JSON cast failures) to prevent stuck queued status.
    } on Object catch (error) {
      if (run.isCancelled) return;
      await _fail(
        spec.id,
        error is NoCard
            ? _cardMissing
            : 'Das hat nicht funktioniert. Bitte überprüfe deine Verbindung '
                  'und versuche es noch einmal.',
      );
    }
  }

  static const _cardMissing =
      'Die SD-Karte fehlt. Setze sie wieder ein oder wähle den internen '
      'Speicher.';

  Future<void> _fail(String id, String reason, {int? done}) =>
      (_db.update(_db.packages)..where((t) => t.id.equals(id))).write(
        PackagesCompanion(
          status: const Value(PackageStatus.error),
          done: Value.absentIfNull(done),
          error: Value(reason),
          updatedAt: Value(DateTime.now()),
        ),
      );

  // Plan, log and job of a package belong together, so whoever changes them
  // waits for any change before. Its errors are its own.
  final _turns = <String, Future<void>>{};

  Future<T> _inTurn<T>(String id, Future<T> Function() work) {
    final turn = (_turns[id] ?? Future<void>.value()).then((_) => work());
    _turns[id] = turn.then((_) {}, onError: (_) {});
    return turn;
  }

  Future<void> _handOver(PackagePlan plan, CancelToken run) async {
    run.throwIfCancelled();
    await _stop(plan.id);
    final empty = plan.files.isEmpty;
    if (!empty) {
      await plan.save(await _storage.folder());
      _plans[plan.id] = _Progress(plan);
    }
    run.throwIfCancelled();
    await (_db.update(_db.packages)..where((t) => t.id.equals(plan.id))).write(
      PackagesCompanion(
        done: const Value(0),
        total: Value(plan.files.length),
        bytes: const Value(0),
        status: Value(empty ? PackageStatus.done : PackageStatus.running),
        updatedAt: Value(DateTime.now()),
      ),
    );
    if (!empty) await _queue.put(plan, run);
  }

  Future<_Progress?> _halt(String id) async {
    await _queue.stop(id);
    // What arrived up to now stays on this device and has to be known.
    final progress = await _progress(id);
    if (progress != null) await _collect(progress);
    return progress;
  }

  Future<_Progress?> _stop(String id) async {
    final progress = await _halt(id);
    await _forget(id);
    return progress;
  }

  Future<void> _forget(String id) async {
    _plans.remove(id);
    await _queue.forget(id);
    await PackagePlan.remove(id);
  }

  void _onPackageAction(String action, String group) {
    unawaited(switch (action) {
      'pause' => pausePackage(group),
      'resume' => resumeById(group),
      'cancel' => cancelPackage(group),
      'full' => _giveUp(
        group,
        place.value?.onCard ?? false
            ? 'Deine SD-Karte ist voll. Bitte gib dort Speicherplatz frei und '
                  'setze den Download dann fort.'
            : 'Dein Speicherplatz ist voll. Bitte gib Speicherplatz frei und '
                  'setze den Download dann fort.',
      ),
      'away' => _giveUp(group, _cardMissing),
      _ => Future<void>.value(),
    });
  }

  Future<void> pausePackage(String id) async {
    _release(id);
    await _setStatus(id, PackageStatus.paused);
    final progress = await _inTurn(id, () => _stop(id));
    if (progress == null) return;
    await (_db.update(_db.packages)..where(
          (t) => t.id.equals(id) & t.status.equalsValue(PackageStatus.paused),
        ))
        .write(
          PackagesCompanion(
            done: Value(progress.recorded.length),
            bytes: Value(progress.bytes),
          ),
        );
  }

  Future<void> _giveUp(String id, String reason) async {
    _release(id);
    final progress = await _inTurn(id, () => _stop(id));
    if (_runs.containsKey(id)) return;
    await _fail(id, reason, done: progress?.recorded.length);
  }

  Future<void> resumeById(String id) async {
    final row = await (_db.select(
      _db.packages,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row != null) await resumePackage(row);
  }

  PackageSpec _specOf(StoredPackage row) =>
      PackageSpec.fromJson(jsonDecode(row.spec) as Map<String, dynamic>);

  Future<void> resumePackage(StoredPackage row) => startPackage(_specOf(row));

  Future<void> cancelPackage(String id) async {
    _release(id);
    await (_db.delete(_db.packages)..where((t) => t.id.equals(id))).go();
    await _inTurn(id, () => _stop(id));
  }

  Future<void> reconcile() async {
    await look();
    await _dropMissing();
    await _goOn();
    unawaited(_storage.gather());
    final running = await (_db.select(
      _db.packages,
    )..where((t) => t.status.equalsValue(PackageStatus.running))).get();
    for (final row in running) {
      await _refresh(row.id);
    }
  }

  // Purge records if files were deleted externally.
  Future<void> _dropMissing({bool givenUp = false}) async {
    final gone = await _storage.gone(givenUp: givenUp);
    if (gone.isEmpty) return;
    await _db.batch((b) {
      for (final asset in gone) {
        // Moved in between, its row names another path.
        b.deleteWhere(
          _db.assets,
          (t) =>
              t.videoId.equals(asset.videoId) &
              t.kind.equalsValue(asset.kind) &
              t.localPath.equals(asset.localPath),
        );
      }
    });
  }

  // In one transaction, or a file on its way to another place would stay there.
  Future<void> removeDownloads(List<int> entryIds) => _db.transaction(() async {
    final assets = await (_db.select(
      _db.assets,
    )..where((t) => t.entryId.isIn(entryIds))).get();

    for (final asset in assets) {
      final file = File(asset.localPath);
      if (file.existsSync()) file.deleteSync();
    }
    await (_db.delete(_db.assets)..where((t) => t.entryId.isIn(entryIds))).go();
  });

  Future<bool> isDownloaded(int entryId) async {
    final rows = await (_db.select(
      _db.assets,
    )..where((t) => t.entryId.equals(entryId))).get();
    return rows.isNotEmpty;
  }
}

class _Progress {
  _Progress(this.plan);

  final PackagePlan plan;
  final recorded = <String>{};
  int bytes = 0;
}

late Downloads downloads;

Future<void> refreshDownloadFor(AppDatabase db, int entryId) async {
  if (!await downloads.isDownloaded(entryId)) return;
  final entry = await getEntry(db, entryId);
  if (entry == null) return;
  await downloads.startPackage(EntryPackage(entryId, entry.word));
}
