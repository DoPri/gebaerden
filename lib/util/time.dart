import 'text.dart';

/// Parses upstream date format ("YYYY-MM-DD HH:MM:SS").
DateTime? parseApiDate(String? value) {
  if (value == null || value.isEmpty) return null;
  return DateTime.tryParse(value.replaceFirst(' ', 'T'));
}

const _units = [
  ('Jahr', 'Jahren', Duration(days: 365)),
  ('Monat', 'Monaten', Duration(days: 30)),
  ('Woche', 'Wochen', Duration(days: 7)),
  ('Tag', 'Tagen', Duration(days: 1)),
  ('Stunde', 'Stunden', Duration(hours: 1)),
  ('Minute', 'Minuten', Duration(minutes: 1)),
];

/// Provides explicit singular and plural forms for German declension.
String? relativeTime(String? value, [DateTime? now]) {
  final date = parseApiDate(value);
  if (date == null) return null;

  final diff = date.difference(now ?? DateTime.now());
  final past = diff.isNegative;
  final abs = diff.abs();

  for (final (one, many, unit) in _units) {
    // Truncates rather than rounds to prevent premature unit promotion.
    final amount = abs.inSeconds ~/ unit.inSeconds;
    if (amount == 0) continue;
    final noun = amount == 1 ? one : many;
    return past ? 'vor $amount $noun' : 'in $amount $noun';
  }
  return 'gerade eben';
}

String _amount(double value, String one, String many) {
  final text = value.toStringAsFixed(1).replaceAll('.', ',');
  final whole = text.endsWith(',0') ? text.substring(0, text.length - 2) : text;
  return '$whole ${whole == '1' ? one : many}';
}

String humanInterval(DateTime due, DateTime now) {
  final minutes = due.difference(now).inMinutes;
  if (minutes < 60) return '${minutes < 1 ? 1 : minutes} Min.';

  final hours = (minutes / 60).round();
  if (hours < 24) return '$hours Std.';

  final days = (hours / 24).round();
  if (days < 30) return count(days, 'Tag', 'Tage');

  final months = days / 30.4;
  if (months < 3) return _amount(months, 'Monat', 'Monate');
  // Threshold avoids displaying 12 months instead of 1 year.
  if (months < 11.5) return '${months.round()} Monate';
  return _amount(days / 365, 'Jahr', 'Jahre');
}

/// "heute um 9:05 Uhr", for something that happened not long ago.
String whenDone(DateTime at, [DateTime? now]) {
  final today = now ?? DateTime.now();
  final days = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime.utc(at.year, at.month, at.day)).inDays;
  final day = switch (days) {
    0 => 'heute',
    1 => 'gestern',
    _ => 'am ${at.day}.${at.month}.${at.year}',
  };
  return '$day um ${at.hour}:${'${at.minute}'.padLeft(2, '0')} Uhr';
}
