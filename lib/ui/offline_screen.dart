import 'dart:async';

// Avoid name collision with Flutter widgets.
import 'package:drift/drift.dart' hide Column, Table;
import 'package:material_ui/material_ui.dart';

import '../api/queries.dart';
import '../db/database.dart';
import '../db/lists.dart';
import '../packages/manager.dart';
import '../theme.dart';
import 'widgets/pieces.dart';

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final text = value.toStringAsFixed(value < 10 ? 1 : 0);
  return '${text.replaceAll('.', ',')} ${units[unit]}';
}

class OfflineScreen extends StatefulWidget {
  const OfflineScreen({required this.db, super.key});

  final AppDatabase db;

  @override
  State<OfflineScreen> createState() => _OfflineScreenState();
}

class _OfflineScreenState extends State<OfflineScreen> {
  List<StoredList> _lists = [];

  @override
  void initState() {
    super.initState();
    unawaited(downloads.look());
    allLists(widget.db).then((lists) {
      if (mounted) setState(() => _lists = lists);
    });
  }

  Future<void> _clear() async {
    final ok = await confirmDelete(
      context,
      'Downloads löschen?',
      'Alle heruntergeladenen Videos werden gelöscht und laufende Downloads '
          'abgebrochen. Deine Listen und dein Lernstand bleiben erhalten.',
    );
    if (ok != true) return;
    // Running packages would put their files right back.
    for (final job in await widget.db.select(widget.db.packages).get()) {
      await downloads.cancelPackage(job.id);
    }
    final entryIds = (await widget.db.select(widget.db.assets).get())
        .map((a) => a.entryId)
        .toSet()
        .toList();
    await downloads.removeDownloads(entryIds);
  }

  @override
  Widget build(BuildContext context) {
    return DetailScaffold(title: 'Offline', body: _body(context));
  }

  Widget _body(BuildContext context) {
    final c = context.colors;

    return StreamBuilder<List<StoredAsset>>(
      stream: widget.db.select(widget.db.assets).watch(),
      builder: (context, snapshot) {
        final assets = snapshot.data ?? const <StoredAsset>[];
        final bytes = assets.fold(0, (sum, a) => sum + a.bytes);
        final entries = assets.map((a) => a.entryId).toSet().length;

        return ListView(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          formatBytes(bytes),
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        Text(
                          '$entries ${entries == 1 ? 'Gebärde' : 'Gebärden'} offline verfügbar',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (bytes > 0)
                    AppButton(
                      label: 'Leeren',
                      icon: Icons.delete_outline,
                      danger: true,
                      onPressed: _clear,
                    ),
                ],
              ),
            ),
            ValueListenableBuilder(
              valueListenable: downloads.place,
              builder: (context, place, _) => place == null
                  ? const SizedBox.shrink()
                  : _Storage(place: place, assets: assets),
            ),
            const HairLine(),
            _Jobs(db: widget.db),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SectionLabel('Pakete'),
                  const SizedBox(height: 6),
                  Text(
                    'Der Download läuft im Hintergrund weiter.',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: c.fgMuted,
                    ),
                  ),
                ],
              ),
            ),
            _Package(
              label: 'Alle Gebärden',
              hint: 'Etwa 4.500 Gebärden, rund 900 MB.',
              onTap: () => downloads.startPackage(const AllPackage()),
            ),
            for (final list in _lists)
              _Package(
                label: list.name,
                onTap: () =>
                    downloads.startPackage(ListPackage(list.id, list.name)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
              child: const SectionLabel('Nach Buchstabe'),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final letter in letters)
                    SizedBox(
                      width: 52,
                      child: Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(4),
                        child: Tappable(
                          onTap: () =>
                              downloads.startPackage(LetterPackage(letter)),
                          semanticLabel: 'Buchstabe $letter herunterladen',
                          child: Container(
                            constraints: const BoxConstraints(
                              minHeight: minTap,
                            ),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: c.border),
                            ),
                            child: Text(letter),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Storage extends StatelessWidget {
  const _Storage({required this.place, required this.assets});

  final MediaPlace place;
  final List<StoredAsset> assets;

  Future<void> _choose(BuildContext context, bool onCard) async {
    final out = place.folder == null || place.waiting;
    if (out ? onCard : onCard == place.onCard && !place.stuck) return;
    if (out && !await _withoutCard(context)) return;

    final shortage = await downloads.store(onCard: onCard);
    if (shortage == null || !context.mounted) return;
    final where = onCard ? 'Auf der SD-Karte' : 'Im internen Speicher';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '$where sind nur ${formatBytes(shortage.free)} von den benötigten '
          '${formatBytes(shortage.needed)} frei.',
        ),
      ),
    );
  }

  Future<bool> _withoutCard(BuildContext context) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: context.colors.surface,
          title: const Text('Ohne SD-Karte weitermachen?'),
          content: const Text(
            'Die Downloads auf der SD-Karte gehen dann verloren. Du kannst sie '
            'später neu herunterladen.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Abbrechen'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Weitermachen'),
            ),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final all = assets.fold(0, (sum, a) => sum + a.bytes);
    final moved = assets
        .where((a) => a.localPath.startsWith('${place.folder}/'))
        .fold(0, (sum, a) => sum + a.bytes);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionLabel('Speicherort'),
          const SizedBox(height: 8),
          ChoiceRow(
            options: const [(false, 'Interner Speicher'), (true, 'SD-Karte')],
            value: place.onCard,
            onChanged: (onCard) => _choose(context, onCard),
          ),
          if (place.folder == null)
            const _Hint(
              'Die SD-Karte fehlt. Bis du sie wieder einsetzt, werden die '
              'Videos immer aus dem Internet geladen.',
            )
          else if (place.moving) ...[
            _Hint(
              'Downloads werden verschoben: ${formatBytes(moved)} von '
              '${formatBytes(all)}',
            ),
            const SizedBox(height: 8),
            _Bar(value: all > 0 ? moved / all : null),
          ] else if (place.waiting)
            const _Hint(
              'Die SD-Karte fehlt. Setze sie wieder ein, damit die übrigen '
              'Downloads verschoben werden können. Wenn du sie nicht mehr '
              'hast, tippe auf „Interner Speicher“.',
            )
          else if (place.stuck)
            const _Hint(
              'Einige Downloads konnten nicht verschoben werden. Prüfe, ob '
              'noch Speicherplatz frei ist, und versuche es erneut.',
            ),
        ],
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12,
        height: 1.5,
        color: context.colors.fgMuted,
      ),
    ),
  );
}

class _Bar extends StatelessWidget {
  const _Bar({required this.value});

  final double? value;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(999),
    child: LinearProgressIndicator(
      value: value,
      minHeight: 4,
      backgroundColor: context.colors.surface2,
    ),
  );
}

class _Jobs extends StatelessWidget {
  const _Jobs({required this.db});

  final AppDatabase db;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return StreamBuilder<List<StoredPackage>>(
      // Include error status so failed downloads can be retried.
      stream:
          (db.select(db.packages)..where(
                (t) =>
                    t.status.equalsValue(PackageStatus.running) |
                    t.status.equalsValue(PackageStatus.paused) |
                    t.status.equalsValue(PackageStatus.queued) |
                    t.status.equalsValue(PackageStatus.error),
              ))
              .watch(),
      builder: (context, snapshot) {
        final jobs = snapshot.data ?? const <StoredPackage>[];
        if (jobs.isEmpty) return const SizedBox.shrink();

        return Column(
          children: [
            for (final job in jobs) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            job.label,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Text(
                          job.total > 0 ? '${job.done} / ${job.total}' : '…',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (job.status == PackageStatus.running)
                          IconButton(
                            icon: const Icon(Icons.pause, size: 18),
                            color: c.fgMuted,
                            tooltip: 'Pausieren',
                            onPressed: () => downloads.pausePackage(job.id),
                          )
                        else
                          IconButton(
                            icon: const Icon(Icons.play_arrow, size: 18),
                            color: c.accent,
                            tooltip: 'Fortsetzen',
                            onPressed: () => downloads.resumePackage(job),
                          ),
                        IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          color: c.fgMuted,
                          tooltip: 'Abbrechen',
                          onPressed: () => downloads.cancelPackage(job.id),
                        ),
                      ],
                    ),
                    if (job.error case final reason?)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          reason,
                          style: TextStyle(fontSize: 12, color: c.fgMuted),
                        ),
                      ),
                    const SizedBox(height: 6),
                    _Bar(
                      value: job.total > 0
                          ? job.done / job.total
                          : switch (job.status) {
                              PackageStatus.paused || PackageStatus.error => 0,
                              _ => null,
                            },
                    ),
                  ],
                ),
              ),
              const HairLine(),
            ],
          ],
        );
      },
    );
  }
}

class _Package extends StatelessWidget {
  const _Package({required this.label, required this.onTap, this.hint});

  final String label;
  final VoidCallback onTap;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(4),
        child: Tappable(
          onTap: onTap,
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
                      Text(label),
                      if (hint != null)
                        Text(
                          hint!,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
