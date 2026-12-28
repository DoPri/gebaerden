import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/packages/queue.dart';

/// Verifies required Android manifest entries for plugins not validated at build time.
void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml')
      .readAsStringSync();

  test('the reminder has its receivers', () {
    expect(
      manifest,
      contains('flutterlocalnotifications.ScheduledNotificationReceiver'),
    );
    expect(
      manifest,
      contains('flutterlocalnotifications.ScheduledNotificationBootReceiver'),
    );
    expect(manifest, contains('android.permission.RECEIVE_BOOT_COMPLETED'));
    expect(manifest, contains('android.permission.POST_NOTIFICATIONS'));
  });

  test('a shared list finds its way in', () {
    expect(manifest, contains(r'.*\\.dgsliste'));
    expect(manifest, contains('android.intent.action.SEND'));
    expect(manifest, contains('android.intent.action.VIEW'));
  });

  test('an opened file is not mistaken for a page', () {
    expect(
      manifest,
      matches(RegExp(r'flutter_deeplinking_enabled"\s+android:value="false"')),
    );
    expect(
      File('ios/Runner/Info.plist').readAsStringSync(),
      matches(RegExp(r'<key>FlutterDeepLinkingEnabled</key>\s*<false/>')),
    );
  });

  test('sharing only gets a private copy under a fixed name', () {
    final activity = File(
      'android/app/src/main/kotlin/gg/prinz/gebaerden/MainActivity.kt',
    ).readAsStringSync();

    expect(activity, contains('intent = ownCopy(intent)'));
    expect(activity, contains('super.onNewIntent(ownCopy(intent))'));
    expect(activity, contains('File(cacheDir, "geteilt.dgsliste")'));
  });

  test('Android may back up progress', () {
    expect(manifest, isNot(contains('allowBackup="false"')));
  });

  test('a backup leaves out videos, which would exceed its limit', () {
    for (final (attribute, file) in [
      ('dataExtractionRules', 'data_extraction_rules'),
      ('fullBackupContent', 'backup_rules'),
    ]) {
      expect(manifest, contains('android:$attribute="@xml/$file"'));
      expect(
        File('android/app/src/main/res/xml/$file.xml').readAsStringSync(),
        stringContainsInOrder([
          for (final domain in ['file', 'external'])
            '<exclude domain="$domain" path="$mediaFolder" />',
        ]),
      );
    }
  });

  test('the downloads may reach the net', () {
    expect(manifest, contains('android.permission.INTERNET'));
  });

  test('a package may run as a user-initiated job', () {
    expect(manifest, contains('android.permission.RUN_USER_INITIATED_JOBS'));
    // A job that needs a network is refused without it.
    expect(manifest, contains('android.permission.ACCESS_NETWORK_STATE'));
    expect(
      manifest,
      matches(
        RegExp(
          r'android:name="\.PackageJob"[^>]*'
          r'android:permission="android\.permission\.BIND_JOB_SERVICE"',
        ),
      ),
    );
    expect(manifest, contains('android:name=".PackageAction"'));
  });

  test('a daily backup has its job', () {
    expect(
      manifest,
      matches(
        RegExp(
          r'android:name="\.BackupJob"[^>]*'
          r'android:permission="android\.permission\.BIND_JOB_SERVICE"',
        ),
      ),
    );
    // Nothing checks this name at build time.
    expect(
      File('android/app/src/main/kotlin/gg/prinz/gebaerden/BackupJob.kt')
          .readAsStringSync(),
      contains('"backgroundBackup"'),
    );
    expect(
      File('lib/main.dart').readAsStringSync(),
      contains("@pragma('vm:entry-point')\nFuture<void> backgroundBackup()"),
    );
  });

  test('notifications show a hand', () {
    // Android only keeps an outline, and our full icon is a filled disc.
    for (final path in [
      'lib/platform/notify.dart',
      'android/app/src/main/kotlin/gg/prinz/gebaerden/PackageJob.kt',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source, contains('ic_launcher_foreground'), reason: path);
      expect(source, isNot(matches(r'ic_launcher\b')), reason: path);
    }
  });

  test('nothing asks for a foreground service', () {
    // Google Play wants a declaration and a video for each of them.
    for (final entry in [
      r'android\.permission\.FOREGROUND_SERVICE"',
      r'background_downloader\.UIDTJobService"',
    ]) {
      expect(manifest, matches(RegExp('$entry\\s+tools:node="remove"')));
    }
    expect(manifest, isNot(contains('foregroundServiceType')));
    expect(manifest, isNot(contains('FOREGROUND_SERVICE_')));
  });
}
