import 'dart:async';

import 'package:flutter/services.dart';
import 'package:fsrs/fsrs.dart' as f;
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../db/database.dart';
import '../db/notes.dart';
import '../db/repo.dart';
import '../media/variants.dart';
import '../settings.dart';
import '../theme.dart';
import '../util/text.dart';
import 'cards.dart';
import 'widgets/pieces.dart';

class PracticeButton extends StatelessWidget {
  const PracticeButton({required this.to, super.key});

  final String to;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: AppButton(
      label: 'Frei üben',
      icon: Icons.shuffle,
      onPressed: () => context.push(to),
    ),
  );
}

/// Goes through every card once. Nothing here writes to a database, so due
/// dates, limits and statistics stay as they are.
class PracticeScreen extends StatefulWidget {
  const PracticeScreen({required this.db, required this.deal, super.key});

  final AppDatabase db;

  /// Cards to go through, with directions from settings.
  final Future<List<StoredCard>> Function(List<Direction>) deal;

  @override
  State<PracticeScreen> createState() => _PracticeScreenState();
}

class _PracticeScreenState extends State<PracticeScreen> {
  Map<int, CachedEntry> _entries = {};
  Map<int, ApiVideo> _videos = {};
  Map<int, String> _notes = {};
  List<CachedEntry> _pool = [];
  List<StoredCard>? _queue;
  var _total = 0;
  var _seen = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Directions come from settings, which need a context.
    if (_queue == null) unawaited(_start());
  }

  Future<void> _start() async {
    final cards = await widget.deal(SettingsScope.of(context).directions);
    final rows = (await getEntries(
      widget.db,
      {for (final card in cards) card.entryId}.toList(),
    )).where((e) => e.hasVideo).toList();
    final videos = await preferredVideos(widget.db, rows);
    final notes = await getNotes(widget.db, [for (final row in rows) row.id]);
    final pool = await answerPool(widget.db, rows);
    if (!mounted) return;

    setState(() {
      _entries = {for (final row in rows) row.id: row};
      _videos = videos;
      _notes = notes;
      _pool = pool;
      _queue = shuffled(cards.where((c) => _entries.containsKey(c.entryId)));
      _total = _queue!.length;
      _seen = 0;
    });
  }

  void _answer(f.Rating rating) {
    final again = rating == f.Rating.again;
    unawaited(
      again ? HapticFeedback.mediumImpact() : HapticFeedback.lightImpact(),
    );
    setState(() {
      _seen++;
      final card = _queue!.removeAt(0);
      if (again) _queue!.add(card);
    });
  }

  @override
  Widget build(BuildContext context) => DetailScaffold(
    title: 'Frei üben',
    body: switch (_queue) {
      null => const SizedBox.shrink(),
      [] when _total == 0 => const Note('Hier gibt es noch nichts zu üben.'),
      [] => _finished(),
      [final card, ...] => _question(card),
    },
  );

  Widget _finished() => ListView(
    children: [
      Note('Fertig! Du hast ${count(_total, 'Karte', 'Karten')} geübt.'),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: AppButton(
          label: 'Noch einmal',
          icon: Icons.replay,
          onPressed: _start,
        ),
      ),
    ],
  );

  Widget _question(StoredCard card) {
    final entry = _entries[card.entryId]!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Text(
            '${_queue!.length} übrig',
            style: TextStyle(fontSize: 13, color: context.colors.fgMuted),
          ),
        ),
        const HairLine(),
        Expanded(
          // Below these answers there is only a system bar.
          child: SafeArea(
            top: false,
            child: questionCard(
              CardProps(
                db: widget.db,
                entry: entry,
                card: card,
                video: _videos[entry.id],
                note: _notes[entry.id],
                pool: _pool,
                onAnswer: _answer,
                practice: true,
              ),
              SettingsScope.of(context).mode,
              key: ValueKey('${card.id}:$_seen'),
            ),
          ),
        ),
      ],
    );
  }
}
