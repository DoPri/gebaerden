import 'dart:async';

import 'package:background_downloader/background_downloader.dart';

import '../api/client.dart';
import 'queue.dart';

/// iOS, which runs a long list of transfers by itself.
class PluginQueue implements PackageQueue {
  final _changes = StreamController<String>.broadcast();
  StreamSubscription<TaskUpdate>? _sub;

  @override
  Stream<String> get changes => _changes.stream;

  @override
  bool get showsProgress => false;

  @override
  Future<void> start(Set<String> running) async {
    // Must listen before resumeFromBackground replays updates.
    _sub = FileDownloader().updates.listen(_onUpdate);
    await FileDownloader().trackTasks();
    // Replay background completions buffered while app was suspended.
    await FileDownloader().resumeFromBackground();
    // Drops orphaned records before reviving valid killed tasks.
    await _dropOrphans(running);
    await FileDownloader().rescheduleKilledTasks();
  }

  // Prevent rescheduleKilledTasks from restarting aborted packages.
  Future<void> _dropOrphans(Set<String> running) async {
    for (final record in await FileDownloader().database.allRecords()) {
      if (record.status.isFinalState) continue;
      if (running.contains(record.task.group)) continue;
      await FileDownloader().database.deleteRecordWithId(record.taskId);
    }
  }

  void _onUpdate(TaskUpdate update) {
    if (update is! TaskStatusUpdate) return;
    // System pauses on timeout or network loss; auto-resume immediately.
    final task = update.task;
    if (update.status == TaskStatus.paused && task is DownloadTask) {
      unawaited(FileDownloader().resume(task));
    }
    if (!_changes.isClosed) _changes.add(task.group);
  }

  // Enqueue in chunks to allow fast pause/cancel response.
  static const _block = 50;

  @override
  Future<void> put(
    PackagePlan plan,
    CancelToken run, {
    required bool fresh,
  }) async {
    // Prevent old task records from skewing progress counts.
    if (fresh) await forget(plan.id);
    final known = await states(plan.id);
    final tasks = [
      for (final file in plan.files)
        if (known[file.name] case null || FileState.stopped)
          _task(plan.id, file),
    ];
    for (var at = 0; at < tasks.length; at += _block) {
      if (run.isCancelled) return;
      await FileDownloader().enqueueAll(tasks.skip(at).take(_block));
    }
  }

  DownloadTask _task(String group, MediaFile file) => DownloadTask(
    taskId: file.id,
    url: file.url,
    filename: file.name,
    directory: mediaFolder,
    baseDirectory: BaseDirectory.applicationSupport,
    group: group,
    updates: Updates.statusAndProgress,
    retries: 3,
    // Parks task on timeout/network drop instead of failing.
    allowPause: true,
  );

  @override
  Future<Map<String, FileState>> states(String id) async => {
    for (final record in await FileDownloader().database.allRecords(group: id))
      record.task.filename: switch (record.status) {
        TaskStatus.complete => FileState.done,
        TaskStatus.failed || TaskStatus.notFound => FileState.failed,
        TaskStatus.canceled => FileState.stopped,
        _ => FileState.open,
      },
  };

  // reset avoids slow item-by-item cancel.
  @override
  Future<void> stop(String id) => FileDownloader().reset(group: id);

  @override
  Future<void> forget(String id) =>
      FileDownloader().database.deleteAllRecords(group: id);

  @override
  Future<void> dispose() async {
    await _sub?.cancel();
    await _changes.close();
  }
}
