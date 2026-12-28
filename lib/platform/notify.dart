import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

final _plugin = FlutterLocalNotificationsPlugin();

// Plugin throws MissingPluginException on mobile web browsers.
bool get remindersAvailable =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

const weekdayNames = ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'];

const weekdayLongNames = [
  'Montag',
  'Dienstag',
  'Mittwoch',
  'Donnerstag',
  'Freitag',
  'Samstag',
  'Sonntag',
];

// ISO weekdays: 1 is Monday, 7 is Sunday.
@immutable
class Reminder {
  const Reminder({
    required this.days,
    required this.hour,
    required this.minute,
  });

  final Set<int> days;
  final int hour;
  final int minute;

  bool get daily => days.length == 7;

  String get time =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  Reminder copyWith({Set<int>? days, int? hour, int? minute}) => Reminder(
    days: days ?? this.days,
    hour: hour ?? this.hour,
    minute: minute ?? this.minute,
  );

  @override
  bool operator ==(Object other) =>
      other is Reminder &&
      other.hour == hour &&
      other.minute == minute &&
      other.days.length == days.length &&
      other.days.containsAll(days);

  @override
  int get hashCode => Object.hash(hour, minute, Object.hashAllUnordered(days));
}

String reminderBody(int due) => switch (due) {
  0 => 'Zeit für ein paar Gebärden.',
  1 => 'Eine Karte wartet auf dich.',
  _ => '$due Karten warten auf dich.',
};

tz.TZDateTime nextOccurrence(
  ({int hour, int minute}) at, {
  int? weekday,
  tz.TZDateTime? now,
}) {
  final from = now ?? tz.TZDateTime.now(tz.local);

  // Constructing from calendar components avoids DST 24-hour drift.
  tz.TZDateTime on(int days) => tz.TZDateTime(
    from.location,
    from.year,
    from.month,
    from.day + days,
    at.hour,
    at.minute,
  );

  var day = on(0).isAfter(from) ? 0 : 1;
  // Bound search to 7 days to prevent infinite loop on invalid weekday.
  final last = day + 7;
  while (weekday != null && day < last && on(day).weekday != weekday) {
    day++;
  }
  return on(day);
}

// Partition notification IDs to allow independent cancellation.
const _firstPackageId = 1000;
const _packageIds = 100000;

int _packageId(String group) =>
    _firstPackageId + group.hashCode.abs() % _packageIds;

typedef PackageAction = void Function(String action, String group);

PackageAction? packageActionHandler;

Future<void> initNotifications() async {
  if (!remindersAvailable) return;
  tzdata.initializeTimeZones();
  final zone = await FlutterTimezone.getLocalTimezone();
  // An unknown zone must not prevent a start.
  tz.setLocalLocation(tz.timeZoneDatabase.locations[zone.identifier] ?? tz.UTC);

  await _plugin.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher_foreground'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    ),
    onDidReceiveNotificationResponse: _onResponse,
  );
}

Future<void> handleNotificationLaunch() async {
  if (!remindersAvailable) return;
  final launch = await _plugin.getNotificationAppLaunchDetails();
  final response = launch?.notificationResponse;
  if ((launch?.didNotificationLaunchApp ?? false) && response != null) {
    _onResponse(response);
  }
}

typedef ReminderTap = void Function(String listId);
ReminderTap? reminderTapHandler;

void _onResponse(NotificationResponse response) {
  final payload = response.payload;
  if (payload == null) return;

  if (payload.startsWith(reminderPayload)) {
    reminderTapHandler?.call(payload.substring(reminderPayload.length));
    return;
  }
  final action = response.actionId;
  if (action != null) packageActionHandler?.call(action, payload);
}

// Mirrors DB state to avoid erratic native download progress jumps.
Future<void> showPackage({
  required String group,
  required String label,
  required int done,
  required int total,
  required bool stopped,
  String? note,
}) async {
  if (!remindersAvailable) return;

  await _plugin.show(
    id: _packageId(group),
    title: label,
    body: switch (null) {
      _ when note != null => note,
      _ when stopped => 'Pausiert bei $done von $total',
      _ when total > 0 => '$done von $total',
      _ => 'Wird vorbereitet…',
    },
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        'downloads',
        'Downloads',
        channelDescription: 'Fortschritt beim Herunterladen',
        importance: Importance.low,
        priority: Priority.low,
        // Avoid audio ping on every progress update.
        onlyAlertOnce: true,
        // Ongoing prevents dismissing while download is active.
        ongoing: !stopped,
        autoCancel: false,
        showProgress: total > 0,
        maxProgress: total,
        progress: done.clamp(0, total < 0 ? 0 : total),
        indeterminate: total == 0,
        // showsUserInterface routes action to main isolate with DB access.
        actions: [
          AndroidNotificationAction(
            stopped ? 'resume' : 'pause',
            stopped ? 'Fortsetzen' : 'Pausieren',
            showsUserInterface: true,
            cancelNotification: false,
          ),
          const AndroidNotificationAction(
            'cancel',
            'Abbrechen',
            showsUserInterface: true,
            cancelNotification: false,
          ),
        ],
      ),
      iOS: const DarwinNotificationDetails(presentBanner: false),
    ),
    payload: group,
  );
}

Future<void> hidePackage(String group) async {
  if (!remindersAvailable) return;
  await _plugin.cancel(id: _packageId(group));
}

// Clear stale notifications from killed processes. Higher ids belong to jobs
// that are still at work, see PackageJob.kt.
Future<void> hideAllPackages() async {
  final android = _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();
  if (android == null) return;

  for (final active in await android.getActiveNotifications()) {
    final id = active.id ?? 0;
    if (id >= _firstPackageId && id < _firstPackageId + _packageIds) {
      await _plugin.cancel(id: id);
    }
  }
}

Future<bool> _permitted({required bool ask}) async {
  final android = _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();
  if (android != null) {
    if (!ask) return await android.areNotificationsEnabled() ?? false;
    return await android.requestNotificationsPermission() ?? false;
  }

  final ios = _plugin
      .resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin
      >();
  if (ios != null && ask) {
    return await ios.requestPermissions(alert: true, sound: true) ?? false;
  }
  return true;
}

// Cancel reminders without affecting active download notifications.
Future<void> cancelReminders() async {
  if (!remindersAvailable) return;
  for (final pending in await pendingReminders()) {
    await _plugin.cancel(id: pending.id);
  }
}

Future<List<PendingNotificationRequest>> pendingReminders() async =>
    remindersAvailable
    ? (await _plugin.pendingNotificationRequests())
          .where((p) => p.id < _firstPackageId)
          .toList()
    : [];

const _details = NotificationDetails(
  android: AndroidNotificationDetails(
    'reminder',
    'Erinnerung',
    channelDescription: 'Erinnerung zum Üben',
  ),
  iOS: DarwinNotificationDetails(),
);

const reminderPayload = 'lernen:';

Future<void> _put(
  int id,
  ({int hour, int minute}) at,
  int? weekday,
  int due,
  String listId,
) => _plugin.zonedSchedule(
  id: id,
  title: 'Gebärden üben',
  body: reminderBody(due),
  payload: '$reminderPayload$listId',
  scheduledDate: nextOccurrence(at, weekday: weekday),
  notificationDetails: _details,
  // Avoid exact alarm permission for non-critical reminder timing.
  androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
  matchDateTimeComponents: weekday == null
      ? DateTimeComponents.time
      : DateTimeComponents.dayOfWeekAndTime,
);

typedef DueReminder = ({Reminder reminder, String listId, int due});

Future<void>? _scheduling;

// Overlapping runs would leave alarms of both behind, so they take turns.
Future<void> _schedule(List<DueReminder> reminders) async {
  while (_scheduling != null) {
    await _scheduling;
  }
  final done = Completer<void>();
  _scheduling = done.future;
  try {
    await _replace(reminders);
  } finally {
    _scheduling = null;
    done.complete();
  }
}

Future<void> _replace(List<DueReminder> reminders) async {
  await cancelReminders();

  var id = 1;
  for (final (:reminder, :listId, :due) in reminders) {
    final at = (hour: reminder.hour, minute: reminder.minute);
    if (reminder.daily) {
      await _put(id++, at, null, due, listId);
      continue;
    }
    for (final day in reminder.days.toList()..sort()) {
      await _put(id++, at, day, due, listId);
    }
  }
}

Future<bool> scheduleReminders(List<DueReminder> reminders) async {
  if (!remindersAvailable) return false;
  if (!await _permitted(ask: true)) return false;
  await _schedule(reminders);
  return true;
}

/// Rewrites all alarms without asking. False when notifications are off.
Future<bool> refreshReminders(List<DueReminder> reminders) async {
  if (!remindersAvailable) return false;
  if (reminders.isNotEmpty && !await _permitted(ask: false)) return false;
  await _schedule(reminders);
  return true;
}
