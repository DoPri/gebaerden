import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:file_selector/file_selector.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../db/database.dart';
import '../db/recent.dart';
import '../db/reminders.dart';
import '../packages/manager.dart';
import '../platform/files.dart';
import '../platform/local.dart';
import '../search/dictionary.dart';
import '../settings.dart';
import '../srs/scheduler.dart';
import '../theme.dart';
import '../transfer/auto_backup.dart';
import '../transfer/backup.dart';
import '../util/text.dart';
import '../util/time.dart';
import 'live.dart';
import 'offline_screen.dart';
import 'tour.dart';
import 'widgets/entry_list.dart';
import 'widgets/list_conflict_dialog.dart';
import 'widgets/pieces.dart';
import 'widgets/section_dialog.dart';
import 'widgets/stats_panel.dart';

const _themes = [
  (ThemeMode.system, 'System'),
  (ThemeMode.light, 'Hell'),
  (ThemeMode.dark, 'Dunkel'),
];

class MoreScreen extends StatefulWidget {
  const MoreScreen({required this.db, super.key});

  final AppDatabase db;

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> with LiveReload<MoreScreen> {
  var _today = const TodayCount(total: 0, fresh: 0);

  @override
  AppDatabase get db => widget.db;

  @override
  TableUpdateQuery get watched => TableUpdateQuery.onAllTables([db.reviews]);

  @override
  void initState() {
    super.initState();
    reload();
  }

  @override
  Future<void> reload() async {
    final today = await reviewedToday(db);
    if (mounted) setState(() => _today = today);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final settings = SettingsScope.of(context);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        const SectionLabel('Heute'),
        const SizedBox(height: 6),
        Text(
          '${_today.total} ${_today.total == 1 ? 'Karte' : 'Karten'} beantwortet, '
          'davon ${_today.fresh} neu.',
          style: TextStyle(fontSize: 14, color: c.fgMuted),
        ),
        const SizedBox(height: 24),

        StatsPanel(db: widget.db),
        const SizedBox(height: 24),

        // Hide offline section when download queue is unavailable.
        if (downloadsAvailable) ...[
          const SectionLabel('Offline'),
          const SizedBox(height: 8),
          TourAnchor(
            spot: TourSpot.offline,
            child: _OfflineLink(db: widget.db),
          ),
          const SizedBox(height: 24),
        ],

        const SectionLabel('Darstellung'),
        const SizedBox(height: 8),
        ChoiceRow(
          label: 'Farbschema',
          options: _themes,
          value: settings.themeMode,
          onChanged: settings.setThemeMode,
        ),
        const SizedBox(height: 14),
        _AccentRow(value: settings.accent, onChanged: settings.setAccent),
        const SizedBox(height: 24),

        const SectionLabel('Tageslimits'),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: NumberField(
                label: 'Neue Karten',
                value: settings.newPerDay,
                onChanged: (v) => settings.set('newPerDay', v),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: NumberField(
                label: 'Wiederholungen',
                value: settings.reviewPerDay,
                onChanged: (v) => settings.set('reviewPerDay', v),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Wörter, die du achtmal vergessen hast, werden pausiert. Du findest '
          'sie unter Lernen bei „Schwierige Gebärden“.',
          style: TextStyle(fontSize: 12, height: 1.5, color: c.fgMuted),
        ),
        const SizedBox(height: 16),
        _Switch(
          label: 'Einträge ohne Video zeigen',
          hint: 'Nicht alle Einträge in SignDict haben bereits ein Video.',
          value: settings.showWithoutVideo,
          onChanged: (v) => settings.set('showWithoutVideo', v),
        ),
        const SizedBox(height: 24),

        const SectionLabel('Daten sichern'),
        const SizedBox(height: 8),
        _Backup(db: widget.db),
        if (autoBackup case final backup?) ...[
          const SizedBox(height: 16),
          _AutoBackup(db: widget.db, backup: backup),
        ],
        const SizedBox(height: 24),

        const SectionLabel('Verlauf'),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton(
            label: 'Suchverlauf löschen',
            icon: Icons.history,
            onPressed: () async {
              await clearRecent(widget.db);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Verlauf gelöscht.')),
                );
              }
            },
          ),
        ),
        const SizedBox(height: 24),

        const SectionLabel('Rundgang'),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          // Resetting tourDone triggers tour rerun.
          child: AppButton(
            label: 'Rundgang erneut ansehen',
            icon: Icons.explore_outlined,
            onPressed: () => settings.set('tourDone', false),
          ),
        ),
        const SizedBox(height: 24),

        const SectionLabel('Über die App'),
        const SizedBox(height: 6),
        Text(
          'Alle Gebärdenvideos stammen von SignDict und stehen unter '
          'Creative-Commons-Lizenzen (Details unter dem jeweiligen Video). '
          'Diese App ist kein offizielles Angebot von SignDict.',
          style: TextStyle(fontSize: 13, height: 1.6, color: c.fgMuted),
        ),
        const SizedBox(height: 8),
        const LinkText(label: 'signdict.org', url: 'https://signdict.org'),
      ],
    );
  }
}

class _AccentRow extends StatelessWidget {
  const _AccentRow({required this.value, required this.onChanged});

  final int value;
  final ValueChanged<int> onChanged;

  Widget _swatch(BuildContext context, Color color, String label, bool active) {
    final c = context.colors;
    return Tappable(
      onTap: () => onChanged(color.toARGB32()),
      semanticLabel: label,
      selected: active,
      child: Container(
        width: minTap,
        height: minTap,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: active ? c.fg : c.border,
            width: active ? 2 : 1,
          ),
        ),
        child: Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color),
        ),
      ),
    );
  }

  Future<void> _pick(BuildContext context) async {
    final picked = await showDialog<int>(
      context: context,
      builder: (context) => _AccentDialog(value: value),
    );
    if (picked != null) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final known = suggestedAccents.map((a) => a.$1).toSet();

    return Semantics(
      label: 'Akzentfarbe',
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (color, label) in suggestedAccents)
            _swatch(context, Color(color), label, color == value),
          Tappable(
            onTap: () => _pick(context),
            semanticLabel: 'Eigene Farbe',
            selected: !known.contains(value),
            child: Container(
              width: minTap,
              height: minTap,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: known.contains(value) ? c.border : c.fg,
                  width: known.contains(value) ? 1 : 2,
                ),
              ),
              child: Icon(Icons.colorize_outlined, size: 18, color: c.fgMuted),
            ),
          ),
        ],
      ),
    );
  }
}

class _AccentDialog extends StatefulWidget {
  const _AccentDialog({required this.value});

  final int value;

  @override
  State<_AccentDialog> createState() => _AccentDialogState();
}

class _AccentDialogState extends State<_AccentDialog> {
  late var _color = Color(widget.value);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return AlertDialog(
      backgroundColor: c.surface,
      title: const Text('Akzentfarbe'),
      content: SingleChildScrollView(
        child: Column(
          children: [
            ColorPicker(
              pickerColor: _color,
              onColorChanged: (color) => setState(() => _color = color),
              enableAlpha: false,
              // Its own label needs a Material library that Flutter deprecated.
              labelTypes: const [],
              pickerAreaBorderRadius: BorderRadius.circular(4),
              portraitOnly: true,
            ),
            _HslValues(_color),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Abbrechen'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _color.toARGB32()),
          child: const Text('Übernehmen'),
        ),
      ],
    );
  }
}

class _HslValues extends StatelessWidget {
  const _HslValues(this.color);

  final Color color;

  static String _percent(double value) => '${(value * 100).round()}%';

  @override
  Widget build(BuildContext context) {
    final hsl = HSLColor.fromColor(color);
    final style = Theme.of(context).textTheme.bodyLarge;

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('HSL', style: style),
        const SizedBox(width: 24),
        for (final (name, value) in [
          ('H', '${hsl.hue.round()}°'),
          ('S', _percent(hsl.saturation)),
          ('L', _percent(hsl.lightness)),
        ])
          MergeSemantics(
            child: Container(
              constraints: const BoxConstraints(minWidth: 28),
              margin: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(
                children: [
                  Text(name, style: style),
                  const SizedBox(height: 10),
                  Text(value),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _Switch extends StatelessWidget {
  const _Switch({
    required this.label,
    required this.hint,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final String hint;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // One node, or this switch would be announced without a name.
    return MergeSemantics(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontSize: 14)),
                Text(
                  hint,
                  style: TextStyle(fontSize: 12, height: 1.5, color: c.fgMuted),
                ),
              ],
            ),
          ),
          Switch(
            value: value,
            activeThumbColor: c.accent,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class LetterScreen extends StatefulWidget {
  const LetterScreen({required this.db, required this.letter, super.key});

  final AppDatabase db;
  final String letter;

  @override
  State<LetterScreen> createState() => _LetterScreenState();
}

class _LetterScreenState extends State<LetterScreen> {
  List<CachedEntry> _entries = [];
  var _busy = true;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cached = await cachedLetter(widget.db, widget.letter);
    if (mounted && cached.isNotEmpty) setState(() => _entries = cached);

    try {
      final live = await liveLetter(widget.db, widget.letter);
      live.sort((a, b) => compareDe(a.word, b.word));
      if (mounted) setState(() => _entries = live);
    } on Exception {
      // Cached entries stay on screen, this note only shows without any.
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = SettingsScope.of(context);
    final rows = settings.showWithoutVideo
        ? _entries
        : _entries.where((e) => e.hasVideo).toList();

    return DetailScaffold(
      title: widget.letter,
      body: rows.isEmpty
          ? Note(
              _busy
                  ? 'Lädt…'
                  : _failed
                  ? 'Das hat nicht funktioniert. '
                        'Bitte überprüfe deine Verbindung.'
                  : 'Nichts gefunden.',
              problem: _failed,
            )
          : EntryListView(
              db: widget.db,
              entries: rows,
              onOpen: (entry) => context.push('/eintrag/${entry.id}'),
            ),
    );
  }
}

class _OfflineLink extends StatelessWidget {
  const _OfflineLink({required this.db});

  final AppDatabase db;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return StreamBuilder<List<StoredAsset>>(
      stream: db.select(db.assets).watch(),
      builder: (context, snapshot) {
        final assets = snapshot.data ?? const <StoredAsset>[];
        final bytes = assets.fold(0, (sum, a) => sum + a.bytes);
        final entries = assets.map((a) => a.entryId).toSet().length;

        return Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          child: Tappable(
            onTap: () => context.push('/offline'),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: [
                  Icon(Icons.download_outlined, size: 18, color: c.fgMuted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Gebärden herunterladen'),
                        Text(
                          bytes == 0
                              ? 'Nichts gespeichert'
                              : '$entries ${entries == 1 ? 'Gebärde' : 'Gebärden'}, '
                                    '${formatBytes(bytes)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 16, color: c.fgMuted),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

const _unreadable =
    'Die Sicherung konnte nicht gelesen werden. '
    'Versuche es mit einer anderen Datei.';

String _imported(ImportSummary summary) {
  final parts = [
    if (summary.cards > 0) count(summary.cards, 'Karte', 'Karten'),
    if (summary.reviews > 0) count(summary.reviews, 'Antwort', 'Antworten'),
    if (summary.lists > 0) count(summary.lists, 'Liste', 'Listen'),
    if (summary.notes > 0) count(summary.notes, 'Notiz', 'Notizen'),
  ];
  if (parts.isEmpty) return 'Deine Auswahl wurde importiert.';
  final last = parts.removeLast();
  return parts.isEmpty
      ? '$last importiert.'
      : '${parts.join(', ')} und $last importiert.';
}

class _Backup extends StatefulWidget {
  const _Backup({required this.db});

  final AppDatabase db;

  @override
  State<_Backup> createState() => _BackupState();
}

class _BackupState extends State<_Backup> {
  var _busy = false;
  String? _note;

  Future<void> _export() async {
    final choice = await pickSections(
      context,
      title: 'Was soll exportiert werden?',
      action: 'Exportieren',
    );
    if (choice == null || !mounted) return;

    setState(() => _busy = true);
    try {
      final text = await exportBackup(widget.db, sections: choice.sections);
      final file = await textFile(backupFileName(DateTime.now()), text);
      await SharePlus.instance.share(
        ShareParams(files: [file], subject: 'DGS Lernen Sicherung'),
      );
    } on Exception {
      if (mounted) {
        setState(() => _note = 'Die Sicherung hat nicht funktioniert.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Null once a question is left open, which calls off an import.
  Future<Set<String>?> _listsToKeep(String text, SectionChoice choice) async {
    if (choice.mode == ImportMode.replace) return const {};
    if (!choice.sections.contains(BackupSection.lists)) return const {};

    final keep = <String>{};
    for (final conflict in await listConflicts(widget.db, text)) {
      if (!mounted) return null;
      switch (await askWhichList(context, conflict)) {
        case null:
          return null;
        case ListSide.device:
          keep.add(conflict.here.id);
        case ListSide.backup:
      }
    }
    return keep;
  }

  Future<void> _import() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Sicherung',
          extensions: [backupExtension],
          uniformTypeIdentifiers: [backupUti],
        ),
      ],
    );
    if (file == null) return;

    final String text;
    final Set<BackupSection> offered;
    try {
      text = await readText(file);
      offered = sectionsIn(text);
    } on BackupError catch (e) {
      if (mounted) setState(() => _note = e.message);
      return;
    } on Exception {
      if (mounted) {
        setState(() => _note = _unreadable);
      }
      return;
    }
    if (!mounted) return;

    final choice = await pickSections(
      context,
      title: 'Was soll importiert werden?',
      action: 'Importieren',
      offered: offered,
      withMode: true,
    );
    if (choice == null || !mounted) return;

    final settings = SettingsScope.of(context);
    setState(() => _busy = true);
    try {
      final keep = await _listsToKeep(text, choice);
      if (keep == null) return;
      final summary = await importBackup(
        widget.db,
        text,
        choice.mode,
        sections: choice.sections,
        keep: keep,
      );
      await settings.load();
      await syncReminders(widget.db, settings.directions);
      var note = _imported(summary);

      // Restore entry metadata referenced by imported progress IDs.
      try {
        final fetched = await restoreEntries(widget.db);
        if (fetched > 0) {
          note += ' ${count(fetched, 'Wort', 'Wörter')} importiert.';
        }
      } on Exception {
        note += ' Die Wörter werden geladen, sobald eine Internetverbindung besteht.';
      }
      if (mounted) setState(() => _note = note);
    } on BackupError catch (e) {
      if (mounted) setState(() => _note = e.message);
    } on Exception {
      if (mounted) {
        setState(() => _note = _unreadable);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'Exportieren',
                icon: Icons.upload_outlined,
                onPressed: _busy ? null : _export,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: AppButton(
                label: 'Importieren',
                icon: Icons.download_outlined,
                onPressed: _busy ? null : _import,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Du kannst genau auswählen, was exportiert bzw. importiert werden soll.',
          style: TextStyle(fontSize: 12, height: 1.5, color: c.fgMuted),
        ),
        if (_note != null) ...[
          const SizedBox(height: 8),
          Text(_note!, style: TextStyle(fontSize: 12, color: c.fgMuted)),
        ],
      ],
    );
  }
}

class _AutoBackup extends StatefulWidget {
  const _AutoBackup({required this.db, required this.backup});

  final AppDatabase db;
  final AutoBackup backup;

  @override
  State<_AutoBackup> createState() => _AutoBackupState();
}

// Background jobs write past this connection, so coming back reloads.
class _AutoBackupState extends State<_AutoBackup> with LiveReload<_AutoBackup> {
  BackupPlan? _plan;
  var _failed = false;

  @override
  AppDatabase get db => widget.db;

  @override
  TableUpdateQuery get watched => TableUpdateQuery.onAllTables([db.settings]);

  @override
  void initState() {
    super.initState();
    reload();
  }

  @override
  Future<void> reload() async {
    final plan = await widget.backup.read();
    if (mounted) setState(() => _plan = plan);
  }

  Future<void> _run(Future<void> Function() change) async {
    setState(() => _failed = false);
    try {
      await change();
    } on Exception {
      if (mounted) setState(() => _failed = true);
    }
    await reload();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final plan = _plan;
    final failed = _failed || (plan?.failed ?? false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Switch(
          label: 'Automatische Sicherung',
          hint:
              'Einmal täglich im Hintergrund. '
              'Die letzten 7 Sicherungen werden gespeichert.',
          value: plan != null,
          onChanged: (on) =>
              _run(on ? widget.backup.choose : widget.backup.stop),
        ),
        if (failed || plan?.at != null) ...[
          const SizedBox(height: 8),
          Text(
            failed
                ? 'Die letzte Sicherung war nicht erfolgreich. '
                      'Prüfe, ob noch Speicherplatz frei ist, oder '
                      'wähle einen anderen Ordner aus.'
                : 'Letzte Sicherung: ${whenDone(plan!.at!)}',
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: failed ? c.danger : c.fgMuted,
            ),
          ),
        ],
        if (plan != null) ...[
          const SizedBox(height: 8),
          AppButton(
            label: plan.name == null
                ? 'Ordner ändern'
                : 'Ordner „${plan.name}“ ändern',
            icon: Icons.folder_outlined,
            onPressed: () => _run(widget.backup.choose),
          ),
        ],
      ],
    );
  }
}
