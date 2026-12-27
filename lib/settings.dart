import 'package:material_ui/material_ui.dart';

import 'db/database.dart';
import 'theme.dart';

enum ReviewMode { self, choice, typing }

enum DirectionMode { recognition, production, both }

const _fallbackMode = ReviewMode.self;
const _fallbackDirection = DirectionMode.recognition;

final _defaults = Map<String, Object?>.unmodifiable({
  'themeMode': 'system',
  'accent': defaultAccent,
  'speed': 1.0,
  'loop': true,
  'mirror': false,
  'mode': _fallbackMode.name,
  'direction': _fallbackDirection.name,
  'newPerDay': 20,
  'reviewPerDay': 200,
  'showWithoutVideo': false,
  'tourDone': false,
});

class AppSettings extends ChangeNotifier {
  AppSettings(this._db);

  final AppDatabase _db;
  final Map<String, Object?> _values = Map.of(_defaults);

  Future<void> load() async {
    _values.addAll(_defaults);
    for (final row in await _db.select(_db.settings).get()) {
      final fallback = _defaults[row.key];
      final value = row.value;
      if (fallback == null) continue;

      final fits = fallback is num
          ? value is num
          : value.runtimeType == fallback.runtimeType;
      if (fits) _values[row.key] = value;
    }
    notifyListeners();
  }

  Future<void> set(String key, Object? value) async {
    _values[key] = value;
    notifyListeners();
    await _db
        .into(_db.settings)
        .insertOnConflictUpdate(StoredSetting(key: key, value: value));
  }

  T _read<T>(String key) => _values[key] as T;

  // Parse via num to accept integer or float JSON representations.
  int _whole(String key) => (_values[key]! as num).toInt();

  double _decimal(String key) => (_values[key]! as num).toDouble();

  ThemeMode get themeMode => switch (_read<String>('themeMode')) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  Future<void> setThemeMode(ThemeMode mode) => set('themeMode', mode.name);

  int get accent => _whole('accent');

  Future<void> setAccent(int value) => set('accent', value);

  // An imported file may hold a speed that players refuse.
  double get speed => _decimal('speed').clamp(0.25, 2);
  bool get loop => _read<bool>('loop');
  bool get mirror => _read<bool>('mirror');
  int get newPerDay => _whole('newPerDay');
  int get reviewPerDay => _whole('reviewPerDay');
  bool get showWithoutVideo => _read<bool>('showWithoutVideo');
  bool get tourDone => _read<bool>('tourDone');

  // Fall back gracefully on unrecognized string values from imported backups.
  ReviewMode get mode => ReviewMode.values.firstWhere(
    (m) => m.name == _read<String>('mode'),
    orElse: () => _fallbackMode,
  );

  DirectionMode get direction => DirectionMode.values.firstWhere(
    (d) => d.name == _read<String>('direction'),
    orElse: () => _fallbackDirection,
  );

  List<Direction> get directions => switch (direction) {
    DirectionMode.recognition => const [Direction.recognition],
    DirectionMode.production => const [Direction.production],
    DirectionMode.both => const [Direction.recognition, Direction.production],
  };
}

class SettingsScope extends InheritedNotifier<AppSettings> {
  const SettingsScope({
    required AppSettings super.notifier,
    required super.child,
    super.key,
  });

  static AppSettings of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsScope>()!.notifier!;
}
