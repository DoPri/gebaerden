import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/services.dart';
import 'package:fsrs/fsrs.dart' as f;
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../db/database.dart';
import '../db/lists.dart';
import '../db/notes.dart';
import '../db/repo.dart';
import '../media/variants.dart';
import '../settings.dart';
import '../srs/scheduler.dart';
import '../theme.dart';
import 'cards.dart';
import 'live.dart';
import 'practice_screen.dart';
import 'tour.dart';
import 'widgets/pieces.dart';

const _modes = [
  (ReviewMode.self, 'Selbst'),
  (ReviewMode.choice, 'Auswahl'),
  (ReviewMode.typing, 'Tippen'),
];

const _directions = [
  (DirectionMode.recognition, 'Gebärde → Wort'),
  (DirectionMode.production, 'Wort → Gebärde'),
  (DirectionMode.both, 'Beides'),
];

const _directionHints = {
  DirectionMode.recognition: 'Du siehst die Gebärde und errätst das Wort.',
  DirectionMode.production: 'Du liest das Wort und gebärdest es. Hier schätzt du dich immer selbst ein.',
  DirectionMode.both: 'Jedes Wort wird in beide Richtungen abgefragt.',
};

const _modeHints = {
  ReviewMode.self: 'Du siehst die Auflösung und schätzt selbst ein, wie gut du sie wusstest.',
  ReviewMode.choice: 'Multiple Choice mit vier Antwortmöglichkeiten. Bei Wort → Gebärde nutzt du weiter Selbsteinschätzung.',
  ReviewMode.typing: 'Tippe das Wort frei ein.',
};

class LearnScreen extends StatefulWidget {
  const LearnScreen({required this.db, this.listId, super.key});

  final AppDatabase db;
  final String? listId;

  @override
  State<LearnScreen> createState() => _LearnScreenState();
}

class _LearnScreenState extends State<LearnScreen>
    with LiveReload<LearnScreen> {
  List<StoredCard> _queue = [];
  Map<int, CachedEntry> _entries = {};
  Map<int, ApiVideo> _videos = {};
  Map<int, String> _notes = {};
  List<CachedEntry> _pool = [];
  List<StoredList> _lists = [];

  /// This round in order, latest answer last.
  final _answered = <StoredCard>[];
  var _running = false;
  var _due = 0;
  var _fresh = 0;
  var _playable = 0;

  var _writing = false;

  StoredCard? get _card => _queue.isEmpty ? null : _queue.first;

  int get _seen => _answered.length;

  var _loaded = false;

  @override
  AppDatabase get db => widget.db;

  @override
  TableUpdateQuery get watched => TableUpdateQuery.onAllTables([
    db.entries,
    db.cards,
    db.lists,
    db.listItems,
  ]);

  @override
  void reload() {
    unawaited(_loadLists());
    if (!_running) unawaited(_preview());
  }

  Future<void> _loadLists() async {
    final lists = await allLists(widget.db);
    if (mounted) setState(() => _lists = lists);
  }

  @override
  void didUpdateWidget(LearnScreen old) {
    super.didUpdateWidget(old);
    // Recount deck when list scope changes within existing State.
    if (old.listId != widget.listId) unawaited(_preview());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Initial preview requires SettingsScope from context.
    if (_loaded) return;
    _loaded = true;
    reload();
  }

  Future<List<int>?> _scope() async =>
      widget.listId == null ? null : listEntryIds(widget.db, widget.listId!);

  StoredList? get _list =>
      _lists.where((l) => l.id == widget.listId).firstOrNull;

  int _newPerDay(AppSettings settings) =>
      _list?.newPerDay ?? settings.newPerDay;

  int _reviewPerDay(AppSettings settings) =>
      _list?.reviewPerDay ?? settings.reviewPerDay;

  Future<void> _setLimits({int? newPerDay, int? reviewPerDay}) async {
    final id = widget.listId;
    if (id == null) return;
    await setListLimits(
      widget.db,
      id,
      newPerDay: newPerDay,
      reviewPerDay: reviewPerDay,
    );
    await _loadLists();
  }

  Future<void> _clearLimits() async {
    final id = widget.listId;
    if (id == null) return;
    await clearListLimits(widget.db, id);
    await _loadLists();
  }

  var _previews = 0;

  Future<void> _preview() async {
    // A larger list takes longer and must not end up under a newer one.
    final mine = ++_previews;
    final settings = SettingsScope.of(context);
    final scope = await _scope();
    final deck = await buildDeck(
      widget.db,
      DeckOptions(
        entryIds: scope,
        directions: settings.directions,
        newLimit: 0,
        reviewLimit: 0,
      ),
    );
    final words = await getEntries(widget.db, scope ?? const []);
    if (mounted && mine == _previews) {
      setState(() {
        _due = deck.dueCount;
        _fresh = deck.newCount;
        _playable = words.where((e) => e.hasVideo).length;
      });
    }
  }

  Future<void> _start() async {
    final settings = SettingsScope.of(context);
    final scope = await _scope();
    final today = await reviewedToday(widget.db, entryIds: scope);

    final deck = await buildDeck(
      widget.db,
      DeckOptions(
        entryIds: scope,
        directions: settings.directions,
        newLimit: (_newPerDay(settings) - today.fresh).clamp(0, 9999),
        reviewLimit: (_reviewPerDay(settings) - (today.total - today.fresh))
            .clamp(0, 9999),
      ),
    );

    final rows = await getEntries(
      widget.db,
      deck.cards.map((c) => c.entryId).toSet().toList(),
    );
    final videos = await preferredVideos(widget.db, rows);

    final notes = await getNotes(widget.db, [for (final row in rows) row.id]);
    final pool = await answerPool(widget.db, rows);

    if (!mounted) return;
    setState(() {
      _entries = {for (final row in rows) row.id: row};
      _videos = videos;
      _notes = notes;
      _pool = pool;
      _queue = deck.cards;
      _answered.clear();
      _running = true;
    });
  }

  Future<void> _answer(f.Rating rating) async {
    final card = _card;
    // Prevent duplicate grading on rapid taps while async write is inflight.
    if (card == null || _writing) return;
    _writing = true;

    unawaited(
      rating == f.Rating.again
          ? HapticFeedback.mediumImpact()
          : HapticFeedback.lightImpact(),
    );
    final StoredCard graded;
    try {
      // An import may have replaced this card since it was dealt.
      final now = await getOrCreateCard(
        widget.db,
        card.entryId,
        card.direction,
      );
      graded = await gradeCard(widget.db, now, rating);
    } finally {
      _writing = false;
    }
    final rest = _queue.skip(1).toList();
    if (!mounted) return;

    setState(() {
      _answered.add(graded);
      _queue = rating == f.Rating.again ? [...rest, graded] : rest;
      if (_queue.isEmpty) _running = false;
    });
    if (_queue.isEmpty) await _preview();
  }

  Future<void> _undo() async {
    if (_answered.isEmpty || _writing) return;
    _writing = true;
    final StoredCard? restored;
    try {
      restored = await undoLast(widget.db, _answered.last);
    } finally {
      _writing = false;
    }
    if (!mounted) return;
    setState(() {
      if (restored case final card?) {
        _queue = [card, ..._queue.where((c) => c.id != card.id)];
        _answered.removeLast();
        _running = true;
      } else {
        // An import came in between, and its answers are not from this round.
        _answered.clear();
      }
    });
  }

  Future<void> _markKnown() async {
    final card = _card;
    if (card == null || _writing) return;
    _writing = true;
    try {
      await addToList(widget.db, knownList, [card.entryId]);
    } finally {
      _writing = false;
    }
    if (!mounted) return;

    setState(() {
      _queue = _queue.where((c) => c.entryId != card.entryId).toList();
      if (_queue.isEmpty) _running = false;
    });
    if (_queue.isEmpty) await _preview();
  }

  @override
  Widget build(BuildContext context) {
    return _running ? _session(context) : _lobby(context);
  }

  Widget _lobby(BuildContext context) {
    final c = context.colors;
    final settings = SettingsScope.of(context);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        if (_seen > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '$_seen ${_seen == 1 ? 'Karte' : 'Karten'} gelernt.',
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.undo, size: 18),
                  color: c.fgMuted,
                  tooltip: 'Letzte Antwort zurücknehmen',
                  onPressed: _undo,
                ),
              ],
            ),
          ),
        if (_lists.isNotEmpty) ...[
          const SectionLabel('Umfang'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _Link(
                label: 'Alle Wörter',
                to: '/lernen',
                small: true,
                replace: true,
                selected: widget.listId == null,
              ),
              for (final list in _lists)
                _Link(
                  label: list.name,
                  to: '/lernen?liste=${list.id}',
                  small: true,
                  replace: true,
                  selected: list.id == widget.listId,
                ),
            ],
          ),
          const SizedBox(height: 22),
        ],
        TourAnchor(
          spot: TourSpot.counts,
          child: Row(
            children: [
              _Count(label: 'Fällig', value: _due),
              const SizedBox(width: 28),
              _Count(label: 'Neu', value: _fresh),
            ],
          ),
        ),
        const SizedBox(height: 22),
        const SectionLabel('Abfrage'),
        const SizedBox(height: 8),
        TourAnchor(
          spot: TourSpot.review,
          child: ChoiceRow(
            label: 'Abfrageart',
            options: _modes,
            value: settings.mode,
            onChanged: (mode) => settings.set('mode', mode.name),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          _modeHints[settings.mode]!,
          style: TextStyle(fontSize: 12, height: 1.5, color: c.fgMuted),
        ),
        const SizedBox(height: 20),
        const SectionLabel('Richtung'),
        const SizedBox(height: 8),
        ChoiceRow(
          label: 'Abfragerichtung',
          options: _directions,
          value: settings.direction,
          onChanged: (direction) async {
            await settings.set('direction', direction.name);
            await _preview();
          },
        ),
        const SizedBox(height: 6),
        Text(
          _directionHints[settings.direction]!,
          style: TextStyle(fontSize: 12, height: 1.5, color: c.fgMuted),
        ),
        const SizedBox(height: 22),
        if (_due + _fresh > 0)
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              label: 'Loslegen',
              icon: Icons.school_outlined,
              filled: true,
              onPressed: _start,
            ),
          )
        else
          Text(
            'Hier ist gerade nichts fällig. Hinweis: Der Trainer wählt nur Wörter, zu denen es auch ein Video gibt.',
            style: TextStyle(fontSize: 14, height: 1.5, color: c.fgMuted),
          ),
        if (_playable > 0) ...[
          const SizedBox(height: 14),
          PracticeButton(to: '/listen/${widget.listId}/ueben'),
          const SizedBox(height: 6),
          Text(
            'Zum Üben zwischendurch. Dein Lernplan ändert sich dadurch nicht.',
            style: TextStyle(fontSize: 12, height: 1.5, color: c.fgMuted),
          ),
        ],
        if (_list != null) ...[
          const SizedBox(height: 28),
          const SectionLabel('Tageslimits dieser Liste'),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: NumberField(
                  key: ValueKey('neu-${_list!.id}'),
                  label: 'Neue Karten',
                  value: _newPerDay(settings),
                  onChanged: (v) => _setLimits(newPerDay: v),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: NumberField(
                  key: ValueKey('wdh-${_list!.id}'),
                  label: 'Wiederholungen',
                  value: _reviewPerDay(settings),
                  onChanged: (v) => _setLimits(reviewPerDay: v),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Gilt nur für diese Liste.',
            style: TextStyle(fontSize: 12, height: 1.5, color: c.fgMuted),
          ),
          if (_list!.newPerDay != null || _list!.reviewPerDay != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton(
                label: 'Vorgabe verwenden',
                icon: Icons.settings_backup_restore,
                onPressed: _clearLimits,
              ),
            ),
          ],
        ],
        const SizedBox(height: 28),
        const SectionLabel('Weitere Übungen'),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _Link(label: 'Fingeralphabet', to: '/fingeralphabet'),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _Link(label: 'Zahlen', to: '/zahlen'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const _Link(label: 'Schwierige Gebärden', to: '/schwierig'),
      ],
    );
  }

  Widget _session(BuildContext context) {
    final c = context.colors;
    final settings = SettingsScope.of(context);
    final card = _card;
    final entry = card == null ? null : _entries[card.entryId];
    if (card == null || entry == null) return const SizedBox.shrink();

    final props = CardProps(
      db: widget.db,
      entry: entry,
      card: card,
      video: _videos[entry.id],
      note: _notes[entry.id],
      pool: _pool,
      onAnswer: _answer,
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${_queue.length} übrig',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              IconButton(
                icon: const Icon(Icons.undo, size: 18),
                color: c.fgMuted,
                tooltip: 'Letzte Antwort zurücknehmen',
                onPressed: _seen == 0 ? null : _undo,
              ),
              IconButton(
                icon: const Icon(Icons.done_all, size: 18),
                color: c.fgMuted,
                tooltip: 'Kenne ich schon',
                onPressed: _markKnown,
              ),
              TextButton(
                onPressed: () async {
                  setState(() => _running = false);
                  await _preview();
                },
                child: Text('Beenden', style: TextStyle(color: c.fgMuted)),
              ),
            ],
          ),
        ),
        const HairLine(),
        Expanded(
          child: questionCard(
            props,
            settings.mode,
            // _seen resets a card when it comes up again.
            key: ValueKey('${card.id}:$_seen'),
          ),
        ),
      ],
    );
  }
}

class _Count extends StatelessWidget {
  const _Count({required this.label, required this.value});

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionLabel(label),
        Text('$value', style: Theme.of(context).textTheme.headlineSmall),
      ],
    );
  }
}

class _Link extends StatelessWidget {
  const _Link({
    required this.label,
    required this.to,
    this.small = false,
    this.selected = false,
    this.replace = false,
  });

  final String label;
  final String to;
  final bool small;
  final bool selected;
  final bool replace;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(small ? 999 : 4),
      child: Tappable(
        selected: replace ? selected : null,
        onTap: () => replace ? context.go(to) : context.push(to),
        child: Container(
          constraints: const BoxConstraints(minHeight: minTap),
          padding: EdgeInsets.symmetric(horizontal: small ? 12 : 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(small ? 999 : 4),
            border: Border.all(color: selected ? c.accent : c.border),
          ),
          child: Center(
            // Without a factor a chip would fill its row.
            widthFactor: small ? 1 : null,
            heightFactor: 1,
            child: Text(
              label,
              style: TextStyle(fontSize: 14, color: selected ? c.accent : null),
            ),
          ),
        ),
      ),
    );
  }
}
