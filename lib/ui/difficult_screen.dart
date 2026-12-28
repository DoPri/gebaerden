import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../db/database.dart';
import '../db/repo.dart';
import '../srs/scheduler.dart';
import '../theme.dart';
import 'live.dart';
import 'practice_screen.dart';
import 'widgets/entry_list.dart';
import 'widgets/pieces.dart';

const _directions = {
  Direction.recognition: 'Gebärde → Wort',
  Direction.production: 'Wort → Gebärde',
};

class DifficultScreen extends StatefulWidget {
  const DifficultScreen({required this.db, super.key});

  final AppDatabase db;

  @override
  State<DifficultScreen> createState() => _DifficultScreenState();
}

class _DifficultScreenState extends State<DifficultScreen>
    with LiveReload<DifficultScreen> {
  Map<int, List<StoredCard>> _cards = {};
  List<CachedEntry>? _entries;

  @override
  AppDatabase get db => widget.db;

  @override
  TableUpdateQuery get watched =>
      TableUpdateQuery.onAllTables([db.cards, db.listItems, db.entries]);

  @override
  void initState() {
    super.initState();
    reload();
  }

  @override
  Future<void> reload() async {
    final cards = <int, List<StoredCard>>{};
    for (final card in await difficultCards(db)) {
      cards.putIfAbsent(card.entryId, () => []).add(card);
    }
    final entries = await getEntries(db, cards.keys.toList());
    if (!mounted) return;
    setState(() {
      _cards = cards;
      _entries = entries;
    });
  }

  String _hint(CachedEntry entry) => [
    for (final card in _cards[entry.id]!)
      '${_directions[card.direction]}: ${card.lapses}-mal vergessen'
          '${card.suspended ? ', pausiert' : ''}',
  ].join('\n');

  Widget? _resume(CachedEntry entry) {
    if (!_cards[entry.id]!.any((c) => c.suspended)) return null;
    return IconButton(
      icon: const Icon(Icons.restart_alt, size: 20),
      color: context.colors.accent,
      tooltip: '${entry.word} wieder lernen',
      onPressed: () async {
        await resumeCards(db, entry.id);
        await reload();
      },
    );
  }

  @override
  Widget build(BuildContext context) => DetailScaffold(
    title: 'Schwierige Gebärden',
    body: switch (_entries) {
      null => const SizedBox.shrink(),
      [] => const Note(
        'Hier landen Wörter, die du mindestens dreimal vergessen hast. '
        'Im Moment keine.',
      ),
      final entries => EntryListView(
        db: db,
        entries: entries,
        header: _header(),
        hint: _hint,
        trailing: _resume,
        onOpen: (entry) => context.push('/eintrag/${entry.id}'),
      ),
    },
  );

  Widget _header() => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PracticeButton(to: '/schwierig/ueben'),
        if (_cards.values.any((cards) => cards.any((c) => c.suspended))) ...[
          const SizedBox(height: 10),
          Text(
            'Pausierte Wörter werden nicht mehr abgefragt. Tippe auf den '
            'Pfeil, um ein Wort wieder zu lernen.',
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: context.colors.fgMuted,
            ),
          ),
        ],
      ],
    ),
  );
}
