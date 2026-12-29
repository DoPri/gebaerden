import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

/// Mocks platform plugin method channels for tests.
class FakeChannels {
  final calls = <String>[];
  final _channels = <String>[];

  final scheduled = <Map<Object?, Object?>>[];
  final enqueued = <String>[];
  final queue = <String, String>{};
  final jobs = <Map<Object?, Object?>>[];
  final stopped = <String>[];
  final reset = <String>[];
  List<Object?>? kept;
  bool jobsAllowed = true;

  /// What Android says about an SD card, its folder included.
  String? card;
  int cardFree = 1 << 30;
  int free = 1 << 30;

  /// Runs before Android answers where files can go.
  Future<void> Function()? looking;

  /// Runs while native code is still busy with a stop.
  Future<void> Function()? stopping;

  void _queue(Map<Object?, Object?> task) {
    final id = '${task['taskId']}';
    enqueued.add(id);
    queue[id] = jsonEncode(task);
  }

  String zone = 'Europe/Berlin';
  String? pick;
  bool notificationsAllowed = true;
  bool shareFails = false;
  String? shared;
  List<Map<String, Object?>> pending = [];
  String? launchPayload;
  final cancelled = <int>[];
  final shown = <Map<Object?, Object?>>[];
  List<Map<String, Object?>> active = [];
  late final Directory tempDir;

  // background_downloader shares this stream and may subscribe before a mock
  // exists, so events go to its channel instead of a captured sink.
  void reportConnectivity(List<String> kinds) =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'dev.fluttercommunity.plus/connectivity_status',
            const StandardMethodCodec().encodeSuccessEnvelope(kinds),
            (_) {},
          );

  void install() {
    // Explicitly binds Android plugin implementation in test environment.
    FlutterLocalNotificationsPlatform.instance =
        AndroidFlutterLocalNotificationsPlugin();

    _handle('flutter_timezone', (call) => zone);

    _handle('dev.fluttercommunity.plus/connectivity', (call) => ['wifi']);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
          MockStreamHandler.inline(onListen: (arguments, sink) {}),
        );

    _handle('dexterous.com/flutter/local_notifications', (call) {
      switch (call.method) {
        case 'initialize':
          return true;
        case 'areNotificationsEnabled':
        case 'requestNotificationsPermission':
        case 'requestPermissions':
          return notificationsAllowed;
        case 'pendingNotificationRequests':
          return pending;
        case 'getNotificationAppLaunchDetails':
          if (launchPayload == null) return null;
          return {
            'notificationLaunchedApp': true,
            'notificationResponse': {
              'notificationId': 1,
              'notificationResponseType': 0,
              'payload': launchPayload,
              'data': <String, Object?>{},
            },
          };
        case 'show':
          shown.add(call.arguments as Map<Object?, Object?>);
          return null;
        case 'getActiveNotifications':
          return active;
        case 'cancel':
          cancelled.add((call.arguments as Map)['id'] as int);
          return null;
        case 'zonedSchedule':
          scheduled.add(call.arguments as Map<Object?, Object?>);
          return null;
        default:
          return null;
      }
    });

    for (final name in [
      'com.bbflight.background_downloader',
      'com.bbflight.background_downloader.background',
      'com.bbflight.background_downloader.callbacks',
      'com.bbflight.background_downloader.uriutils',
    ]) {
      _handle(name, (call) {
        final args = call.arguments;
        if (call.method == 'enqueue' || call.method == 'resume') {
          _queue(jsonDecode((args as List<Object?>).first! as String) as Map);
          return true;
        }
        if (call.method == 'enqueueAll') {
          final tasks =
              jsonDecode((args as List<Object?>).first! as String) as List;
          for (final task in tasks) {
            _queue(task as Map);
          }
          return List.filled(tasks.length, true);
        }
        if (call.method == 'reset') {
          reset.add('$args');
          return 0;
        }
        if (call.method == 'cancelTasksWithIds') {
          for (final id in args as List<Object?>) {
            queue.remove('$id');
          }
          return true;
        }
        return switch (call.method) {
          'allTaskIds' => queue.keys.toList(),
          'allTasks' => queue.values.toList(),
          // Background downloader expects JSON map response.
          'popResumeData' || 'popStatusUpdates' || 'popProgressUpdates' => '{}',
          'configureNotification' || 'trackTasks' || 'requireWiFi' => null,
          // 2: granted, 1: denied (downloader requires granted status).
          'permissionStatus' => notificationsAllowed ? 2 : 1,
          // Simulates unfulfilled synchronous permission request.
          'requestPermission' => false,
          _ => null,
        };
      });
    }

    Map<String, Object?> storage() => {
      'card': card,
      'cardFree': cardFree,
      'free': free,
    };

    _handle('gg.prinz.gebaerden/downloads', (call) {
      if (call.method == 'storage') {
        return looking?.call().then((_) => storage()) ?? storage();
      }
      final args = call.arguments as Map<Object?, Object?>;
      if (call.method == 'stop') {
        stopped.add('${args['id']}');
        return stopping?.call();
      }
      if (call.method == 'keep') {
        kept = args['ids'] as List<Object?>;
        return null;
      }
      if (jobsAllowed) jobs.add(args);
      return jobsAllowed;
    });

    _handle(
      'receive_sharing_intent/messages',
      (call) => call.method == 'getInitialMedia' ? shared : null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          const EventChannel('receive_sharing_intent/events-media'),
          MockStreamHandler.inline(onListen: (arguments, sink) {}),
        );

    _handle('dev.fluttercommunity.plus/share', (call) {
      if (shareFails) throw PlatformException(code: 'kaputt');
      return 'success';
    });

    _handle(
      'plugins.flutter.io/file_selector',
      (call) => pick == null ? null : [pick],
    );

    // Pre-creates directory for file sharing operations.
    tempDir = Directory.systemTemp.createTempSync('gebaerden_test');
    _handle('plugins.flutter.io/path_provider', (call) => tempDir.path);
    _handle('plugins.flutter.io/url_launcher', (call) => true);
  }

  void _handle(String name, Object? Function(MethodCall) answer) {
    _channels.add(name);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannel(name), (call) async {
          calls.add('$name.${call.method}');
          return answer(call);
        });
  }

  void remove() {
    for (final channel in const [
      EventChannel('receive_sharing_intent/events-media'),
      EventChannel('dev.fluttercommunity.plus/connectivity_status'),
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(channel, null);
    }
    for (final name in _channels) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), null);
    }
    _channels.clear();
  }
}
