import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../api/queries.dart';
import '../db/database.dart';
import '../db/repo.dart';
import '../media/variants.dart';
import '../settings.dart';
import '../theme.dart';
import 'widgets/pieces.dart';
import 'widgets/sign_video.dart';

/// Plays two recordings of one sign in step.
class CompareScreen extends StatefulWidget {
  const CompareScreen({required this.db, required this.id, super.key});

  final AppDatabase db;
  final int id;

  @override
  State<CompareScreen> createState() => _CompareScreenState();
}

class _CompareScreenState extends State<CompareScreen> {
  CachedEntry? _entry;
  var _failed = false;
  var _shown = [0, 1];

  final _players = <VideoPlayerController?>[null, null];
  final _settled = [false, false];
  var _starting = false;
  var _arrived = false;

  List<ApiVideo> get _videos => _entry?.videos ?? const [];
  List<VideoPlayerController> get _live => [..._players.nonNulls];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final player in _live) {
      player.removeListener(_onTick);
    }
    super.dispose();
  }

  Future<void> _load() async {
    var entry = await getEntry(widget.db, widget.id);
    try {
      // Only an entry's details name all of its recordings.
      if (entry?.videos == null) {
        final fresh = await fetchEntry(widget.id);
        if (fresh != null) {
          entry = (await cacheEntries(widget.db, [fresh])).single;
        }
      }
    } on Exception {
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (entry == null) {
      if (mounted) setState(() => _failed = true);
      return;
    }

    final chosen = await preferredVideo(widget.db, entry);
    if (!mounted) return;
    setState(() {
      _entry = entry;
      final first = _videos.indexWhere((v) => v.id == chosen?.id);
      if (first > 0) _shown = [first, 0];
    });
  }

  void _onPlayer(int slot, VideoPlayerController? player) {
    _players[slot]?.removeListener(_onTick);
    setState(() => _players[slot] = player);
    player?.addListener(_onTick);
    _settled[slot] = true;
    if (_settled.contains(false)) return;
    _arrived = true;
    unawaited(_restart());
  }

  // A shorter clip waits on its last frame for a longer one.
  void _onTick() {
    if (!mounted || !SettingsScope.of(context).loop) return;
    if (_live.every(_done)) unawaited(_restart());
  }

  bool _done(VideoPlayerController player) =>
      player.value.isCompleted &&
      !player.value.isPlaying &&
      player.value.position >= player.value.duration;

  Future<void> _restart() async {
    if (_starting) return;
    _starting = true;
    // Once more for a clip that arrived meanwhile.
    do {
      _arrived = false;
      await Future.wait([for (final p in _live) p.pause()]);
      await Future.wait([for (final p in _live) p.seekTo(Duration.zero)]);
      await _loaded();
    } while (_arrived && mounted);
    if (mounted) await Future.wait([for (final p in _live) p.play()]);
    _starting = false;
  }

  // Each clip takes its own time after a jump and reports that a little late.
  Future<void> _loaded() async {
    var calm = 0;
    for (var i = 0; i < 40 && calm < 3 && mounted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      calm = _live.any((p) => p.value.isBuffering) ? 0 : calm + 1;
    }
  }

  Future<void> _toggle({required bool playing}) async {
    if (playing) {
      await Future.wait([for (final p in _live) p.pause()]);
      return;
    }
    if (_live.every(_done)) return _restart();
    // play() would send a waiting clip back to its start.
    await Future.wait([
      for (final p in _live)
        if (!_done(p)) p.play(),
    ]);
  }

  void _choose(int slot, int index) {
    if (_shown[slot] == index) return;
    final other = 1 - slot;
    setState(() {
      // Picking a clip that is already on screen swaps both.
      if (_shown[other] == index) {
        _shown[other] = _shown[slot];
        _settled[other] = false;
      }
      _shown[slot] = index;
      _settled[slot] = false;
    });
  }

  @override
  Widget build(BuildContext context) => DetailScaffold(
    title: _entry?.word ?? '…',
    body: switch (_entry) {
      _ when _failed => const Note(
        'Die Gebärde konnte nicht geladen werden. '
        'Bitte überprüfe deine Verbindung.',
        problem: true,
      ),
      null => const SizedBox.shrink(),
      _ when _videos.length < 2 => const Note(
        'Zu dieser Gebärde gibt es nur ein Video.',
      ),
      final entry => Column(
        children: [
          Expanded(child: _pair(entry)),
          const HairLine(),
          SafeArea(top: false, child: _controls()),
        ],
      ),
    },
  );

  Widget _pair(CachedEntry entry) => LayoutBuilder(
    builder: (context, constraints) {
      // Stacked they are larger, if both fit.
      final wide = constraints.maxHeight < constraints.maxWidth * 1.75;
      return ListView(
        // A bar below already keeps clear of system buttons.
        padding: EdgeInsets.zero,
        children: [
          Flex(
            direction: wide ? Axis.horizontal : Axis.vertical,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final slot in const [0, 1])
                Flexible(
                  flex: wide ? 1 : 0,
                  child: _side(entry, slot, compact: !wide),
                ),
            ],
          ),
        ],
      );
    },
  );

  Widget _side(CachedEntry entry, int slot, {required bool compact}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SignVideo(
        db: widget.db,
        video: _videos[_shown[slot]],
        label: 'Variante ${_shown[slot] + 1} für ${entry.word}',
        controls: false,
        loop: false,
        compact: compact,
        onPlayer: (player) => _onPlayer(slot, player),
      ),
      _VariantMenu(
        videos: _videos,
        value: _shown[slot],
        onChanged: (index) => _choose(slot, index),
      ),
    ],
  );

  Widget _controls() {
    final settings = SettingsScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge(_live),
      builder: (context, _) {
        final playing = _live.any((p) => p.value.isPlaying);
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            VideoButton(
              icon: playing ? Icons.pause : Icons.play_arrow,
              label: playing ? 'Pause' : 'Abspielen',
              onTap: _live.isEmpty ? null : () => _toggle(playing: playing),
            ),
            VideoButton(
              icon: Icons.replay,
              label: 'Von vorn',
              onTap: _live.isEmpty ? null : _restart,
            ),
            VideoButton(
              icon: Icons.flip,
              label: 'Spiegeln',
              active: settings.mirror,
              onTap: () => settings.set('mirror', !settings.mirror),
            ),
            VideoButton(
              icon: Icons.repeat,
              label: 'Endlosschleife',
              active: settings.loop,
              onTap: () => settings.set('loop', !settings.loop),
            ),
            SpeedMenu(players: _live),
          ],
        );
      },
    );
  }
}

class _VariantMenu extends StatelessWidget {
  const _VariantMenu({
    required this.videos,
    required this.value,
    required this.onChanged,
  });

  final List<ApiVideo> videos;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return PopupMenuButton<int>(
      tooltip: 'Andere Variante wählen',
      initialValue: value,
      color: c.surface,
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (final (index, video) in videos.indexed)
          PopupMenuItem(
            value: index,
            child: Text('Variante ${index + 1}, ${video.source}'),
          ),
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: minTap),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Flexible(
              child: Text(
                'Variante ${value + 1} von ${videos.length}',
                style: TextStyle(color: c.accent),
              ),
            ),
            Icon(Icons.arrow_drop_down, color: c.accent),
          ],
        ),
      ),
    );
  }
}
