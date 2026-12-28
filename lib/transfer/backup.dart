import 'dart:convert';

import 'package:drift/drift.dart';

import '../api/queries.dart';
import '../db/database.dart';
import '../db/lists.dart';
import '../db/repo.dart';
import '../srs/scheduler.dart';

const backupSchema = 'signdict-trainer/v2';

enum ImportMode { replace, merge }

enum BackupSection { lists, progress, notes, settings, reminders }

const _sectionKeys = {
  BackupSection.lists: ['lists', 'listItems'],
  BackupSection.progress: ['cards', 'reviews'],
  BackupSection.notes: ['notes'],
  BackupSection.settings: ['settings', 'variants'],
  BackupSection.reminders: ['reminders'],
};

// How far this device got with its dictionary and where it puts its backups
// says nothing about another one.
const _devicePrefixes = ['index:', 'device:'];

Expression<bool> _portable($SettingsTable t) => Expression.and([
  for (final prefix in _devicePrefixes) t.key.like('$prefix%').not(),
]);

Set<BackupSection> sectionsIn(String text) {
  final backup = _parse(text);
  return {
    for (final entry in _sectionKeys.entries)
      if (entry.value.any((k) => _list(backup, k).isNotEmpty)) entry.key,
  };
}

class BackupError implements Exception {
  BackupError(this.message);

  final String message;

  @override
  String toString() => message;
}

class ImportSummary {
  const ImportSummary({
    required this.cards,
    required this.reviews,
    required this.lists,
    required this.notes,
  });

  final int cards;
  final int reviews;
  final int lists;
  final int notes;
}

// Default serializer rounds timestamps to ms, losing order precision.
final _exact = ValueSerializer.defaults(serializeDateTimeValuesAsString: true);

const backupExtension = 'dgsbackup';

// iOS file picker requires declared UTI in Info.plist.
const backupUti = 'gg.prinz.gebaerden.sicherung';

String backupFileName(DateTime at) =>
    'dgs-lernen-${at.toIso8601String().substring(0, 10)}.$backupExtension';

Future<String> exportBackup(
  AppDatabase db, {
  DateTime? now,
  Set<BackupSection> sections = const {...BackupSection.values},
}) async {
  Future<List<Map<String, dynamic>>> rows<T extends DataClass>(
    BackupSection section,
    Future<List<T>> Function() read, {
    bool dropId = false,
  }) async {
    if (!sections.contains(section)) return const [];
    return [
      for (final row in await read())
        row.toJson(serializer: _exact)
          ..removeWhere((k, _) => dropId && k == 'id'),
    ];
  }

  return jsonEncode({
    'schema': backupSchema,
    'exportedAt': (now ?? DateTime.now()).toIso8601String(),
    'cards': await rows(BackupSection.progress, db.select(db.cards).get),
    // Device-local autoincrement ID would collide on import.
    'reviews': await rows(
      BackupSection.progress,
      db.select(db.reviews).get,
      dropId: true,
    ),
    'lists': await rows(BackupSection.lists, db.select(db.lists).get),
    'listItems': await rows(BackupSection.lists, db.select(db.listItems).get),
    'notes': await rows(BackupSection.notes, db.select(db.notes).get),
    'settings': await rows(
      BackupSection.settings,
      (db.select(db.settings)..where(_portable)).get,
    ),
    'variants': await rows(BackupSection.settings, db.select(db.variants).get),
    'reminders': await rows(
      BackupSection.reminders,
      db.select(db.reminders).get,
      dropId: true,
    ),
  });
}

Map<String, dynamic> _parse(String text) {
  Object? raw;
  try {
    raw = jsonDecode(text);
  } on FormatException {
    throw BackupError('Die Datei ist kein gültiges JSON.');
  }
  if (raw is! Map<String, dynamic>) {
    throw BackupError('Die Datei hat einen unerwarteten Inhalt.');
  }
  if (raw['schema'] != backupSchema) {
    throw BackupError('Das ist keine Sicherung dieser App.');
  }
  return raw;
}

BackupError _damaged() => BackupError(
  'Die Sicherung ist beschädigt. Es wurde nichts importiert. '
  'Versuche es mit einer anderen Datei.',
);

List<Object?> _list(Map<String, dynamic> backup, String key) {
  final raw = backup[key] ?? const <Object?>[];
  return raw is List ? raw : throw _damaged();
}

List<T> _rows<T>(
  Map<String, dynamic> backup,
  String key,
  T Function(Map<String, dynamic>) build,
) {
  final raw = _list(backup, key);
  try {
    return [for (final row in raw) build(row! as Map<String, dynamic>)];
  } on Object {
    throw _damaged();
  }
}

// These throw on values that trainer or alarms would choke on later.
StoredCard _card(Map<String, dynamic> json) {
  final card = StoredCard.fromJson(json, serializer: _exact);
  RangeError.checkValueInInterval(card.state, 1, 3);
  if (card.id != cardId(card.entryId, card.direction)) {
    throw FormatException(card.id);
  }
  return card;
}

StoredReview _review(Map<String, dynamic> json) {
  final review = StoredReview.fromJson({...json, 'id': 0}, serializer: _exact);
  RangeError.checkValueInInterval(review.rating, 1, 4);
  jsonDecode(review.before) as Map<String, dynamic>;
  return review;
}

StoredReminder _reminder(Map<String, dynamic> json) {
  final row = StoredReminder.fromJson({...json, 'id': 0}, serializer: _exact);
  RangeError.checkValueInInterval(row.hour, 0, 23);
  RangeError.checkValueInInterval(row.minute, 0, 59);
  if (!RegExp(r'^[1-7]+$').hasMatch(row.days)) throw FormatException(row.days);
  return row;
}

StoredList _listRow(Map<String, dynamic> json) =>
    StoredList.fromJson(json, serializer: _exact);

/// One list, as it is on this device and in a backup.
typedef ListConflict = ({StoredList here, StoredList there});

bool _alike(StoredList a, StoredList b) =>
    (a.name, a.newPerDay, a.reviewPerDay) ==
    (b.name, b.newPerDay, b.reviewPerDay);

/// Lists whose name or limits differ, so somebody has to say which ones count.
/// A list nobody has touched here since it was made has nothing to lose.
Future<List<ListConflict>> listConflicts(AppDatabase db, String text) async {
  final incoming = _rows(_parse(text), 'lists', _listRow);
  final local = {for (final l in await db.select(db.lists).get()) l.id: l};
  return [
    for (final there in incoming)
      if (local[there.id] case final here?
          when here.updatedAt != here.createdAt && !_alike(here, there))
        (here: here, there: there),
  ];
}

/// When merging, lists in [keep] stay as they are here and only gain words.
Future<ImportSummary> importBackup(
  AppDatabase db,
  String text,
  ImportMode mode, {
  Set<BackupSection> sections = const {...BackupSection.values},
  Set<String> keep = const {},
}) async {
  final backup = _parse(text);
  bool want(BackupSection section) => sections.contains(section);

  List<T> rows<T>(
    BackupSection section,
    String key,
    T Function(Map<String, dynamic>) build,
  ) => want(section) ? _rows(backup, key, build) : [];

  final cards = rows(BackupSection.progress, 'cards', _card);
  final reviews = rows(BackupSection.progress, 'reviews', _review);
  final lists = rows(BackupSection.lists, 'lists', _listRow);
  final items = rows(
    BackupSection.lists,
    'listItems',
    (r) => StoredListItem.fromJson(r, serializer: _exact),
  );
  final notes = rows(
    BackupSection.notes,
    'notes',
    (r) => StoredNote.fromJson(r, serializer: _exact),
  );
  final settings = rows(
    BackupSection.settings,
    'settings',
    (r) => StoredSetting.fromJson(r, serializer: _exact),
  )..removeWhere((s) => _devicePrefixes.any(s.key.startsWith));
  final variants = rows(
    BackupSection.settings,
    'variants',
    (r) => StoredVariant.fromJson(r, serializer: _exact),
  );
  final reminders = rows(BackupSection.reminders, 'reminders', _reminder);

  await db.transaction(() async {
    if (mode == ImportMode.replace) {
      if (want(BackupSection.progress)) {
        await db.delete(db.reviews).go();
        await db.delete(db.cards).go();
      }
      if (want(BackupSection.lists)) {
        await db.delete(db.listItems).go();
        await db.delete(db.lists).go();
      }
      if (want(BackupSection.notes)) await db.delete(db.notes).go();
      if (want(BackupSection.settings)) {
        await db.delete(db.variants).go();
        await (db.delete(db.settings)..where(_portable)).go();
      }
      if (want(BackupSection.reminders)) await db.delete(db.reminders).go();
    }

    if (want(BackupSection.lists)) await _mergeLists(db, lists, items, keep);
    if (want(BackupSection.notes)) await _mergeNotes(db, notes);
    if (want(BackupSection.settings)) {
      await db.batch((b) {
        b.insertAllOnConflictUpdate(db.settings, settings);
        b.insertAllOnConflictUpdate(
          db.variants,
          variants.map((v) => v.toCompanion(false)),
        );
      });
    }
    if (want(BackupSection.reminders)) {
      await _mergeReminders(db, reminders, mode);
    }
    if (want(BackupSection.progress)) {
      await _mergeCards(db, cards, mode);
      await _mergeReviews(db, reviews, mode);
    }
  });

  await ensureSystemLists(db);
  return ImportSummary(
    cards: cards.length,
    reviews: reviews.length,
    lists: lists.length,
    notes: notes.length,
  );
}

Future<void> _mergeLists(
  AppDatabase db,
  List<StoredList> lists,
  List<StoredListItem> items,
  Set<String> keep,
) async {
  await db.batch((b) {
    // Passed as rows, drift would leave out a limit that was taken away.
    b.insertAllOnConflictUpdate(
      db.lists,
      lists.where((l) => !keep.contains(l.id)).map((l) => l.toCompanion(false)),
    );
    // A word that is already in its list keeps its place.
    b.insertAll(db.listItems, items, mode: InsertMode.insertOrIgnore);
  });
}

/// A later text wins. After a replace there is nothing left to compare with.
Future<void> _mergeNotes(AppDatabase db, List<StoredNote> incoming) async {
  final local = {
    for (final n in await db.select(db.notes).get()) n.entryId: n.updatedAt,
  };
  await db.batch(
    (b) => b.insertAllOnConflictUpdate(
      db.notes,
      incoming.where((n) => local[n.entryId]?.isBefore(n.updatedAt) ?? true),
    ),
  );
}

Future<void> _mergeCards(
  AppDatabase db,
  List<StoredCard> incoming,
  ImportMode mode,
) async {
  Future<void> put(Iterable<StoredCard> cards) => db.batch(
    (b) => b.insertAllOnConflictUpdate(
      db.cards,
      cards.map((c) => c.toCompanion(false)),
    ),
  );
  if (mode == ImportMode.replace) return put(incoming);

  final local = {for (final c in await db.select(db.cards).get()) c.id: c};
  await put(
    incoming.where((card) {
      final here = local[card.id];
      if (here == null) return true;
      // More reps wins; tie goes to later review.
      if (card.reps != here.reps) return card.reps > here.reps;
      final a = card.lastReview?.millisecondsSinceEpoch ?? 0;
      final b = here.lastReview?.millisecondsSinceEpoch ?? 0;
      return a > b;
    }),
  );
}

String _reviewKey(StoredReview r) =>
    '${r.cardId}@${r.reviewedAt.microsecondsSinceEpoch}';

Future<void> _mergeReviews(
  AppDatabase db,
  List<StoredReview> incoming,
  ImportMode mode,
) async {
  var fresh = incoming;
  if (mode != ImportMode.replace) {
    final seen = (await db.select(db.reviews).get()).map(_reviewKey).toSet();
    fresh = incoming.where((r) => !seen.contains(_reviewKey(r))).toList();
  }

  await db.batch(
    (b) => b.insertAll(db.reviews, [
      for (final r in fresh)
        ReviewsCompanion.insert(
          cardId: r.cardId,
          entryId: r.entryId,
          rating: r.rating,
          reviewedAt: r.reviewedAt,
          before: r.before,
        ),
    ]),
  );
}

// Composite key deduplicates reminders since IDs are omitted on export.
String _reminderKey(StoredReminder r) =>
    '${r.listId}@${r.days}@${r.hour}:${r.minute}';

Future<void> _mergeReminders(
  AppDatabase db,
  List<StoredReminder> incoming,
  ImportMode mode,
) async {
  var fresh = incoming;
  if (mode != ImportMode.replace) {
    final seen = (await db.select(db.reminders).get())
        .map(_reminderKey)
        .toSet();
    fresh = incoming.where((r) => !seen.contains(_reminderKey(r))).toList();
  }

  await db.batch(
    (b) => b.insertAll(db.reminders, [
      for (final r in fresh)
        RemindersCompanion.insert(
          listId: r.listId,
          days: r.days,
          hour: r.hour,
          minute: r.minute,
        ),
    ]),
  );
}

Future<List<int>> missingEntryIds(AppDatabase db) async {
  final wanted = <int>{
    ...(await db.select(db.cards).get()).map((c) => c.entryId),
    ...(await db.select(db.listItems).get()).map((i) => i.entryId),
    ...(await db.select(db.notes).get()).map((n) => n.entryId),
  };
  if (wanted.isEmpty) return [];

  final have = (await (db.select(
    db.entries,
  )..where((t) => t.id.isIn(wanted))).get()).map((e) => e.id).toSet();
  return wanted.where((id) => !have.contains(id)).toList();
}

// Limit GraphQL query size per request.
const _chunk = 100;

Future<int> restoreEntries(AppDatabase db) async {
  final missing = await missingEntryIds(db);
  var restored = 0;
  for (var i = 0; i < missing.length; i += _chunk) {
    final slice = missing.sublist(i, (i + _chunk).clamp(0, missing.length));
    restored += (await cacheEntries(db, await fetchEntries(slice))).length;
  }
  return restored;
}
