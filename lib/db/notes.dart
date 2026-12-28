import 'database.dart';

Future<String?> getNote(AppDatabase db, int entryId) async =>
    (await getNotes(db, [entryId]))[entryId];

Future<Map<int, String>> getNotes(AppDatabase db, List<int> entryIds) async {
  final rows = await (db.select(
    db.notes,
  )..where((t) => t.entryId.isIn(entryIds))).get();
  return {for (final row in rows) row.entryId: row.body};
}

/// An empty text removes a note.
Future<void> saveNote(AppDatabase db, int entryId, String text) async {
  final body = text.trim();
  if (body.isEmpty) {
    await (db.delete(db.notes)..where((t) => t.entryId.equals(entryId))).go();
    return;
  }
  await db
      .into(db.notes)
      .insertOnConflictUpdate(
        StoredNote(entryId: entryId, body: body, updatedAt: DateTime.now()),
      );
}
