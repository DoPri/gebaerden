import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Browsers cannot write into a folder unasked, and iOS has no counterpart to
/// BackupJob.kt yet.
BackupFolder? platformFolder() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android
    ? const BackupFolder()
    : null;

/// Files in a picked folder and a job that fills it. background_downloader can
/// only pick it, BackupFolder.kt does everything else.
class BackupFolder {
  const BackupFolder();

  static const _channel = MethodChannel('gg.prinz.gebaerden/folder');

  Future<String?> pick() async =>
      (await FileDownloader().uri.pickDirectory(persistedUriPermission: true))
          ?.toString();

  /// What a folder or file is called, null or an error once it is gone.
  Future<String?> name(String address) =>
      _channel.invokeMethod('name', {'uri': address});

  /// Makes an empty file and returns its address.
  Future<String> create(String folder, String name) async => (await _channel
      .invokeMethod<String>('create', {'uri': folder, 'name': name}))!;

  Future<void> write(String file, Uint8List bytes) =>
      _channel.invokeMethod('write', {'uri': file, 'bytes': bytes});

  Future<void> delete(String file) =>
      _channel.invokeMethod('delete', {'uri': file});

  /// Gives up access to a folder.
  Future<void> release(String folder) =>
      _channel.invokeMethod('release', {'uri': folder});

  /// Asks for a run a day, unless that has been arranged already.
  Future<void> schedule() => _channel.invokeMethod('schedule');

  Future<void> cancel() => _channel.invokeMethod('cancel');
}
