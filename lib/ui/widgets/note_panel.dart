import 'package:material_ui/material_ui.dart';

import '../../db/database.dart';
import '../../db/notes.dart';
import '../../theme.dart';
import 'pieces.dart';

class NotePanel extends StatefulWidget {
  const NotePanel({required this.db, required this.entry, super.key});

  final AppDatabase db;
  final CachedEntry entry;

  @override
  State<NotePanel> createState() => _NotePanelState();
}

class _NotePanelState extends State<NotePanel> {
  String? _note;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final note = await getNote(widget.db, widget.entry.id);
    if (mounted) setState(() => _note = note);
  }

  Future<void> _edit() async {
    final text = await askText(
      context,
      'Notiz zu ${widget.entry.word}',
      _note ?? '',
      hint: 'Zum Beispiel eine Eselsbrücke',
      lines: 3,
    );
    if (text == null) return;
    await saveNote(widget.db, widget.entry.id, text);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final note = _note;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: note == null
          ? AppButton(
              label: 'Notiz hinzufügen',
              icon: Icons.edit_note,
              onPressed: _edit,
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SectionLabel('Deine Notiz'),
                      const SizedBox(height: 8),
                      Text(note, style: const TextStyle(height: 1.5)),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  color: c.fgMuted,
                  tooltip: 'Notiz bearbeiten',
                  onPressed: _edit,
                ),
              ],
            ),
    );
  }
}
