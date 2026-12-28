import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../db/database.dart';
import '../platform/folder.dart';
import 'backup.dart';

const _key = 'device:backup';

/// One file per day, so an unwanted state has older ones behind it.
const keptBackups = 7;

class BackupPlan {
  const BackupPlan({
    required this.folder,
    required this.name,
    this.files = const {},
    this.stale = const [],
    this.mark,
    this.at,
    this.failed = false,
  });

  factory BackupPlan.fromJson(Map<String, dynamic> json) => BackupPlan(
    folder: json['folder'] as String,
    name: json['name'] as String?,
    files: (json['files'] as Map).cast<String, String>(),
    stale: (json['stale'] as List).cast<String>(),
    mark: (json['mark'] as num?)?.toInt(),
    at: DateTime.tryParse('${json['at']}'),
    failed: json['failed'] == true,
  );

  final String folder;
  final String? name;

  /// Only files made here, by day. Nothing else in a folder is touched.
  final Map<String, String> files;

  /// Files made here that have to go, like one that was never finished.
  final List<String> stale;

  /// Tells whether content has changed since our last file.
  final int? mark;
  final DateTime? at;
  final bool failed;

  Map<String, dynamic> toJson() => {
    'folder': folder,
    'name': name,
    'files': files,
    'stale': stale,
    'mark': mark,
    'at': at?.toIso8601String(),
    'failed': failed,
  };

  BackupPlan copyWith({
    Map<String, String>? files,
    List<String>? stale,
    int? mark,
    DateTime? at,
    bool? failed,
  }) => BackupPlan(
    folder: folder,
    name: name,
    files: files ?? this.files,
    stale: stale ?? this.stale,
    mark: mark ?? this.mark,
    at: at ?? this.at,
    failed: failed ?? this.failed,
  );

  /// Takes [file] in for its day and lets go of what it replaces.
  BackupPlan completed(String file, int mark, DateTime now) {
    final all = {...files, now.toIso8601String().substring(0, 10): file};
    final days = all.keys.toList()..sort();
    final kept = {
      for (final day in days.skip(max(0, days.length - keptBackups)))
        day: all[day]!,
    };
    return copyWith(
      files: kept,
      stale: [
        for (final old in files.values)
          if (!kept.containsValue(old)) old,
      ],
      mark: mark,
      at: now,
      failed: false,
    );
  }
}

/// Null where a platform cannot do it, see [platformFolder].
AutoBackup? autoBackup;

/// Writes a backup into a picked folder. BackupJob.kt calls [save] once a day,
/// whether DGS Lernen is open or not.
class AutoBackup {
  AutoBackup(this._db, this._folder);

  final AppDatabase _db;
  final BackupFolder _folder;

  Future<BackupPlan?> read() async {
    final row = await (_db.select(
      _db.settings,
    )..where((t) => t.key.equals(_key))).getSingleOrNull();
    return switch (row?.value) {
      final Map<String, dynamic> json => BackupPlan.fromJson(json),
      _ => null,
    };
  }

  /// False when backing out. A first file is written right away.
  Future<bool> choose() async {
    final folder = await _folder.pick();
    if (folder == null) return false;

    final old = await read();
    final plan = BackupPlan(
      folder: folder,
      name: await _folder.name(folder),
      files: old?.folder == folder ? old!.files : const {},
    );
    await _db
        .into(_db.settings)
        .insertOnConflictUpdate(StoredSetting(key: _key, value: plan.toJson()));
    if (old != null && old.folder != folder) await _release(old);
    await save();
    await _folder.schedule();
    return true;
  }

  Future<void> stop() async {
    await _folder.cancel();
    final old = await read();
    await (_db.delete(_db.settings)..where((t) => t.key.equals(_key))).go();
    if (old != null) await _release(old);
  }

  /// Android forgets this job after a forced stop.
  Future<void> reschedule() async {
    if (await read() != null) await _folder.schedule();
  }

  Future<void> _release(BackupPlan plan) async {
    try {
      await _folder.release(plan.folder);
    } on Exception {
      // Access can be taken away first.
    }
  }

  Future<void> save() async {
    final found = await read();
    if (found == null) return;

    var plan = found;
    try {
      final now = DateTime.now();
      final text = await exportBackup(_db, now: now);
      final mark = _fingerprint(text.replaceFirst(now.toIso8601String(), ''));
      plan = await _clear(plan);
      if (mark == plan.mark && await _exists(plan.files.values.last)) {
        if (plan.failed) await _store(plan.copyWith(failed: false));
        return;
      }

      // A run can end at any moment, so its last good file stays until another
      // one is complete, and an unfinished one is known beforehand.
      final file = await _folder.create(plan.folder, _name(now));
      plan = await _store(plan.copyWith(stale: [file]));
      await _folder.write(file, utf8.encode(text));
      plan = await _store(plan.completed(file, mark, now));
      await _clear(plan);
    } on Exception {
      await _store((await _clear(plan)).copyWith(failed: true));
    }
  }

  Future<bool> _exists(String file) async {
    try {
      return await _folder.name(file) != null;
    } on Exception {
      return false;
    }
  }

  /// Leaves a folder alone that was chosen or switched off during a run.
  Future<BackupPlan> _store(BackupPlan plan) => _db.transaction(() async {
    if ((await read())?.folder != plan.folder) return plan;
    await (_db.update(_db.settings)..where((t) => t.key.equals(_key))).write(
      SettingsCompanion(value: Value(plan.toJson())),
    );
    return plan;
  });

  Future<BackupPlan> _clear(BackupPlan plan) async {
    if (plan.stale.isEmpty) return plan;
    for (final file in plan.stale) {
      try {
        await _folder.delete(file);
      } on Exception {
        // Already gone.
      }
    }
    return _store(plan.copyWith(stale: const []));
  }

  // FNV-1a, since hashCode may differ between two starts.
  static int _fingerprint(String text) => text.codeUnits.fold(
    0x811c9dc5,
    (hash, unit) => (hash ^ unit) * 0x01000193 & 0xffffffff,
  );

  static String _name(DateTime at) {
    final time = at.toIso8601String().substring(11, 19).replaceAll(':', '');
    return backupFileName(at).replaceFirst('.', '-$time.');
  }
}
