import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart'
    show FileDownloader;
import 'package:flutter/services.dart';

import '../api/client.dart';
import '../platform/notify.dart';
import 'queue.dart';

/// Android, see PackageJob.kt and ADR 0017. A job appends what became of each
/// file to a log, which outlives both job and app.
class JobQueue implements PackageQueue {
  static const channel = MethodChannel('gg.prinz.gebaerden/downloads');

  final _changes = StreamController<String>.broadcast();
  final _logs = <String, _Log>{};
  Timer? _poll;

  @override
  Stream<String> get changes => _changes.stream;

  @override
  bool get showsProgress => true;

  static Future<File> logFile(String id) async =>
      File('${(await PackagePlan.file(id)).path}.log');

  @override
  Future<void> start(Set<String> running, List<String> folders) async {
    // A kill may have come between a pause and stopping its job.
    await channel.invokeMethod('keep', {'ids': running.toList()});
    // Version 1.0.0 had one plugin job per file, and those outlive an update.
    for (final id in running) {
      await FileDownloader().reset(group: id);
      final log = await _open(id);
      await log.read();
      // That card may be back by now, so whoever carries on looks again.
      if (log.action == 'away') {
        log.action = null;
      } else {
        _logs.remove(id);
      }
    }
    // A job clears up after itself, unless it was last and got killed.
    if (running.isNotEmpty) return;
    for (final folder in folders) {
      try {
        await for (final file in Directory(folder).list()) {
          if (file.path.endsWith('.part')) await file.delete();
        }
      } on FileSystemException {
        // Not there yet, or on a card that was just pulled out.
      }
    }
  }

  @override
  Future<void> put(PackagePlan plan, CancelToken run) async {
    final log = await _open(plan.id);
    await _tail(plan.id, log);
    // Paused or cancelled by notification while nobody was here to notice.
    if (log.action != null || run.isCancelled) return;

    final taken = await channel.invokeMethod<bool>('start', {
      'id': plan.id,
      'label': plan.label,
      'plan': (await PackagePlan.file(plan.id)).path,
      'log': log.file.path,
      'count': plan.files.length,
    });
    if (taken != true) throw StateError('no job for ${plan.id}');
    _poll ??= Timer.periodic(const Duration(seconds: 1), (_) => _readAll());
  }

  @override
  Future<Map<String, FileState>> states(String id) async {
    final log = await _open(id);
    await _tail(id, log);
    return log.states;
  }

  @override
  Future<void> stop(String id) => channel.invokeMethod('stop', {'id': id});

  @override
  Future<void> forget(String id) async {
    _logs.remove(id);
    if (_logs.isEmpty) {
      _poll?.cancel();
      _poll = null;
    }
    final file = await logFile(id);
    if (file.existsSync()) await file.delete();
  }

  @override
  Future<void> dispose() async {
    _poll?.cancel();
    await _changes.close();
  }

  Future<_Log> _open(String id) async {
    final file = await logFile(id);
    return _logs.putIfAbsent(id, () => _Log(file));
  }

  Future<void> _readAll() async {
    for (final MapEntry(key: id, value: log) in _logs.entries.toList()) {
      if (await _tail(id, log) && !_changes.isClosed) _changes.add(id);
    }
  }

  Future<bool> _tail(String id, _Log log) async {
    final before = log.action;
    final grown = await log.read();
    final action = log.action;
    if (action != null && action != before) {
      packageActionHandler?.call(action, id);
    }
    return grown;
  }
}

class _Log {
  _Log(this.file);

  final File file;
  final states = <String, FileState>{};
  String? action;
  var _offset = 0;

  Future<bool> read() async {
    if (!file.existsSync() || file.lengthSync() <= _offset) return false;
    final bytes = file.readAsBytesSync();
    // Its job may be halfway through a line.
    final end = bytes.lastIndexOf(0x0a) + 1;
    if (end <= _offset) return false;

    final lines = utf8.decode(
      bytes.sublist(_offset, end),
      allowMalformed: true,
    );
    _offset = end;
    for (final line in const LineSplitter().convert(lines)) {
      switch (line.split('\t')) {
        case [final name, 'ok']:
          states[name] = FileState.done;
        case [final name, 'failed']:
          states[name] = FileState.failed;
        case ['pause' || 'cancel' || 'full' || 'away']:
          action = line;
      }
    }
    return true;
  }
}
