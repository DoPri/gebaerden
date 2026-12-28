import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../db/database.dart';
import '../../media/license.dart';
import '../../media/media.dart';
import '../../platform/local.dart';
import '../../settings.dart';
import '../../theme.dart';
import '../tour.dart';
import 'pieces.dart';

const _speeds = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5];

// Frame duration at 25 fps.
const _step = Duration(milliseconds: 40);

const _shortest = Duration(milliseconds: 200);

Duration _millis(double value) => Duration(milliseconds: value.round());

class SignVideo extends StatefulWidget {
  const SignVideo({
    required this.db,
    required this.video,
    required this.label,
    this.controls = true,
    this.loop,
    this.compact = false,
    this.onEnded,
    this.onPlayer,
    super.key,
  });

  final AppDatabase db;
  final ApiVideo video;
  final String label;
  final bool controls;
  final bool? loop;
  final bool compact;
  final VoidCallback? onEnded;

  /// Hands out a player for every clip that opens, and null for a broken one.
  final ValueChanged<VideoPlayerController?>? onPlayer;

  @override
  State<SignVideo> createState() => _SignVideoState();
}

class _SignVideoState extends State<SignVideo> {
  VideoPlayerController? _player;
  MediaSource? _poster;
  var _ended = false;
  var _broken = false;

  /// Which part to repeat, in milliseconds.
  RangeValues? _section;
  Timer? _cut;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void didUpdateWidget(SignVideo old) {
    super.didUpdateWidget(old);
    if (old.video.id != widget.video.id) _open();
  }

  @override
  void dispose() {
    _cut?.cancel();
    _player?.removeListener(_onTick);
    _player?.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final wanted = widget.video.id;
    final old = _player;
    old?.removeListener(_onTick);

    final source = await resolveMedia(widget.db, widget.video, AssetKind.video);
    final poster = await resolveMedia(
      widget.db,
      widget.video,
      AssetKind.thumbnail,
    );
    if (!mounted || widget.video.id != wanted) return;
    final remote = Uri.tryParse(source?.url ?? '');
    if (source == null || remote == null) return _giveUp(wanted, old, poster);

    final next = source.isFile
        ? localVideo(source.path!)
        : VideoPlayerController.networkUrl(
            remote,
            videoPlayerOptions: mutedVideo,
          );

    try {
      await next.initialize();
    } on Object {
      // Corrupt files and dead addresses end here. Cleanup must not delay a note.
      unawaited(next.dispose());
      return _giveUp(wanted, old, poster);
    }

    if (!mounted || widget.video.id != wanted) {
      await next.dispose();
      return;
    }

    final settings = SettingsScope.of(context);
    await next.setLooping(widget.loop ?? settings.loop);
    await next.setPlaybackSpeed(settings.speed);
    await next.setVolume(0);
    await next.play();
    // This screen may be gone by now, and nobody else would stop its player.
    if (!mounted || widget.video.id != wanted) {
      await next.dispose();
      return;
    }
    next.addListener(_onTick);

    final shown = _player;
    setState(() {
      _player = next;
      _poster = poster;
      _ended = false;
      _broken = false;
      _section = null;
    });
    widget.onPlayer?.call(next);
    await shown?.dispose();
  }

  // Dispose old player to avoid showing stale media across words.
  Future<void> _giveUp(
    int wanted,
    VideoPlayerController? old,
    MediaSource? poster,
  ) async {
    if (!mounted || widget.video.id != wanted) return;
    setState(() {
      _player = null;
      _poster = poster;
      _broken = true;
      _section = null;
    });
    widget.onPlayer?.call(null);
    await old?.dispose();
  }

  void _onTick() {
    final player = _player;
    if (player == null) return;
    if (player.value.hasError) {
      player.removeListener(_onTick);
      unawaited(_giveUp(widget.video.id, player, _poster));
      return;
    }
    if (!player.value.isInitialized) return;

    final done =
        !player.value.isLooping &&
        player.value.position >= player.value.duration &&
        player.value.duration > Duration.zero;
    if (done && !_ended) {
      _ended = true;
      widget.onEnded?.call();
    }
    _repeat(player);
  }

  // Positions arrive every 100 ms, so a last stretch runs on a timer.
  void _repeat(VideoPlayerController player) {
    final section = _section;
    if (section == null || _cut != null || !player.value.isPlaying) return;

    final at = player.value.position.inMilliseconds;
    final left = at < section.start - _step.inMilliseconds
        ? 0
        : (section.end - at) / player.value.playbackSpeed;
    if (left > 150) return;
    _cut = Timer(Duration(milliseconds: max(0, left.round())), () async {
      if (identical(player, _player) && player.value.isPlaying) {
        await player.seekTo(_millis(_section?.start ?? 0));
      }
      _cut = null;
    });
  }

  Future<void> _toggleSection() async {
    final player = _player;
    if (player == null) return;
    final loop = widget.loop ?? SettingsScope.of(context).loop;
    setState(
      () => _section = _section == null
          ? RangeValues(0, player.value.duration.inMilliseconds.toDouble())
          : null,
    );
    // Without looping a player would stop when its clip ends.
    await player.setLooping(_section != null || loop);
  }

  // Shows which frame a moved handle is on until it is let go.
  Future<void> _dragSection(RangeValues next) async {
    final old = _section;
    final player = _player;
    if (old == null || player == null) return;
    if (next.end - next.start < _shortest.inMilliseconds) return;
    setState(() => _section = next);
    await player.pause();
    await player.seekTo(_millis(next.end != old.end ? next.end : next.start));
  }

  Future<void> _playSection(RangeValues _) async {
    final player = _player;
    final section = _section;
    if (player == null || section == null) return;
    await player.seekTo(_millis(section.start));
    await player.play();
  }

  Future<void> _seekBy(Duration delta) async {
    final player = _player;
    if (player == null) return;
    await player.pause();
    final target = player.value.position + delta;
    await player.seekTo(target < Duration.zero ? Duration.zero : target);
  }

  @override
  Widget build(BuildContext context) {
    final settings = SettingsScope.of(context);
    final player = _player;
    final license = parseLicense(widget.video.license);

    return TourAnchor(
      spot: TourSpot.video,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: widget.compact
                  ? MediaQuery.sizeOf(context).height * 0.38
                  : double.infinity,
            ),
            // A list forces its full width on children and would stretch this clip.
            child: Align(
              heightFactor: 1,
              child: Semantics(
                label: widget.label,
                child: AspectRatio(
                  aspectRatio: player?.value.aspectRatio ?? 16 / 9,
                  child: ColoredBox(
                    color: Colors.black,
                    child: player == null || !player.value.isInitialized
                        ? _Poster(_poster)
                        : Transform.flip(
                            flipX: settings.mirror,
                            child: VideoPlayer(player),
                          ),
                  ),
                ),
              ),
            ),
          ),
          if (_broken)
            Padding(
              // Without controls credits follow and bring their own space.
              padding: EdgeInsets.fromLTRB(
                16,
                10,
                16,
                widget.controls ? 10 : 0,
              ),
              child: Text(
                'Das Video lässt sich gerade nicht abspielen. '
                'Bitte überprüfe deine Verbindung.',
                style: TextStyle(fontSize: 13, color: context.colors.danger),
              ),
            ),
          if (widget.controls)
            if (player == null)
              const _Controls(player: null)
            else
              ValueListenableBuilder(
                valueListenable: player,
                builder: (context, _, _) => _Controls(
                  player: player,
                  onStep: _seekBy,
                  section: _section != null,
                  onSection: _toggleSection,
                ),
              ),
          if (_section case final section?)
            _Section(
              section: section,
              length: player!.value.duration,
              onChanged: _dragSection,
              onChangeEnd: _playSection,
            ),
          _Credits(video: widget.video, license: license),
        ],
      ),
    );
  }
}

class _Poster extends StatelessWidget {
  const _Poster(this.source);

  final MediaSource? source;

  @override
  Widget build(BuildContext context) {
    return switch (source) {
      MediaSource(isFile: true, :final path?) => Image(
        image: localImage(path),
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      ),
      MediaSource(:final url?) => Image.network(
        url,
        fit: BoxFit.contain,
        webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      ),
      _ => const SizedBox.shrink(),
    };
  }
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.player,
    this.onStep,
    this.section = false,
    this.onSection,
  });

  final VideoPlayerController? player;
  final Future<void> Function(Duration)? onStep;
  final bool section;
  final VoidCallback? onSection;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final settings = SettingsScope.of(context);
    final playing = player?.value.isPlaying ?? false;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      // Two groups, so a narrow screen breaks between them.
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              VideoButton(
                icon: Icons.skip_previous_outlined,
                label: 'Ein Bild zurück',
                onTap: player == null ? null : () => onStep!(-_step),
              ),
              VideoButton(
                icon: playing ? Icons.pause : Icons.play_arrow,
                label: playing ? 'Pause' : 'Abspielen',
                onTap: player == null
                    ? null
                    : () => playing ? player!.pause() : player!.play(),
              ),
              VideoButton(
                icon: Icons.skip_next_outlined,
                label: 'Ein Bild vor',
                onTap: player == null ? null : () => onStep!(_step),
              ),
              VideoButton(
                icon: Icons.fullscreen,
                label: 'Vollbild',
                onTap: player == null
                    ? null
                    : () => Navigator.of(context, rootNavigator: true).push(
                        MaterialPageRoute<void>(
                          builder: (_) => FullscreenVideo(
                            player: player!,
                            mirror: settings.mirror,
                          ),
                        ),
                      ),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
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
                // A section always repeats.
                onTap: section
                    ? null
                    : () async {
                        await settings.set('loop', !settings.loop);
                        await player?.setLooping(settings.loop);
                      },
              ),
              VideoButton(
                icon: Icons.content_cut,
                label: 'Abschnitt wiederholen',
                active: section,
                onTap: onSection,
              ),
              SpeedMenu(players: [?player]),
            ],
          ),
        ],
      ),
    );
  }
}

class VideoButton extends StatelessWidget {
  const VideoButton({
    required this.icon,
    required this.label,
    this.onTap,
    this.active = false,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return IconButton(
      icon: Icon(icon, size: 19),
      color: active ? c.accent : c.fgMuted,
      tooltip: label,
      onPressed: onTap,
    );
  }
}

class SpeedMenu extends StatelessWidget {
  const SpeedMenu({required this.players, super.key});

  final List<VideoPlayerController> players;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final settings = SettingsScope.of(context);

    return PopupMenuButton<double>(
      tooltip: 'Tempo',
      initialValue: settings.speed,
      color: c.surface,
      onSelected: (speed) async {
        await settings.set('speed', speed);
        for (final player in players) {
          await player.setPlaybackSpeed(speed);
        }
      },
      itemBuilder: (context) => [
        for (final speed in _speeds)
          PopupMenuItem(value: speed, child: Text(_label(speed))),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: minTap, minHeight: minTap),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            _label(settings.speed),
            style: TextStyle(
              fontSize: 13,
              color: settings.speed == 1.0 ? c.fgMuted : c.accent,
            ),
          ),
        ),
      ),
    );
  }

  static String _label(double speed) =>
      '${speed.toStringAsFixed(speed == speed.roundToDouble() ? 0 : 2).replaceAll('.', ',')}x';
}

class _Section extends StatelessWidget {
  const _Section({
    required this.section,
    required this.length,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final RangeValues section;
  final Duration length;
  final ValueChanged<RangeValues> onChanged;
  final ValueChanged<RangeValues> onChangeEnd;

  static String _seconds(double millis) =>
      (millis / 1000).toStringAsFixed(1).replaceAll('.', ',');

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final end = length.inMilliseconds;

    return Column(
      children: [
        SliderTheme(
          data: SliderThemeData(
            activeTrackColor: c.accent,
            inactiveTrackColor: c.surface2,
            thumbColor: c.accent,
            activeTickMarkColor: Colors.transparent,
            inactiveTickMarkColor: Colors.transparent,
          ),
          child: RangeSlider(
            values: section,
            max: end.toDouble(),
            divisions: max(1, end ~/ _step.inMilliseconds),
            semanticFormatterCallback: (value) => '${_seconds(value)} Sekunden',
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ),
        Text(
          section.start == 0 && section.end == end
              ? 'Bewege die Punkte, um Anfang und Ende festzulegen.'
              : 'Abschnitt von ${_seconds(section.start)} bis '
                    '${_seconds(section.end)} Sekunden',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, height: 1.5, color: c.fgMuted),
        ),
      ],
    );
  }
}

class _Credits extends StatelessWidget {
  const _Credits({required this.video, required this.license});

  final ApiVideo video;
  final License? license;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(video.source, style: small),
          if (license != null)
            LinkText(
              label: 'Lizenz: ${license!.label}',
              url: license!.url,
              dense: true,
            ),
          if (video.originalHref != null)
            LinkText(
              label: 'Originalquelle',
              url: video.originalHref!,
              dense: true,
            ),
        ],
      ),
    );
  }
}

// Shares controller with inline player to preserve playback state.
class FullscreenVideo extends StatelessWidget {
  const FullscreenVideo({
    required this.player,
    required this.mirror,
    super.key,
  });

  final VideoPlayerController player;
  final bool mirror;

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      // Black in either theme, so system icons have to be light.
      value: systemOverlay(Brightness.dark),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: player.value.aspectRatio,
                child: Transform.flip(
                  flipX: mirror,
                  child: VideoPlayer(player),
                ),
              ),
            ),
            SafeArea(
              child: IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                tooltip: 'Vollbild verlassen',
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
