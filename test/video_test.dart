import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/settings.dart';
import 'package:gebaerden/ui/widgets/sign_video.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'channels.dart';
import 'fake_video.dart';
import 'harness.dart';
import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late FakeChannels channels;
  late FakeVideoPlayer player;
  late Directory tmp;

  setUp(() {
    db = testDb();
    channels = FakeChannels()..install();
    player = FakeVideoPlayer()..install();
    tmp = Directory.systemTemp.createTempSync('video_test');
  });

  tearDown(() async {
    channels.remove();
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  Future<void> open(
    WidgetTester tester, {
    ApiVideo video = sampleVideo,
    bool controls = true,
    bool? loop,
    bool compact = false,
    VoidCallback? onEnded,
  }) async {
    await tester.pumpWidget(
      await harness(
        db,
        ListView(
          children: [
            SignVideo(
              db: db,
              video: video,
              label: 'Haus',
              controls: controls,
              loop: loop,
              compact: compact,
              onEnded: onEnded,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the clip is opened muted and starts by itself', (tester) async {
    await open(tester);

    expect(player.opened.single.uri, sampleVideo.videoUrl);
    expect(player.calls, contains('setVolume:0.0'));
    expect(player.calls, contains('play'));
    expect(find.byType(VideoPlayer), findsOneWidget);
  });

  testWidgets('a clip leaves sound to others', (tester) async {
    // Android pauses every other player for one that asks for sound.
    await open(tester);
    expect(player.calls.first, 'setMixWithOthers:true');
  });

  testWidgets('a clip keeps its shape where it has to be small', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(640, 360)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    player.size = const Size(640, 480);
    await open(tester, compact: true, controls: false);

    final shown = tester.getSize(find.byType(VideoPlayer));
    expect(shown.width / shown.height, moreOrLessEquals(4 / 3, epsilon: 0.01));
    expect(shown.height, lessThan(360 * 0.4));
  });

  testWidgets('leaving while a clip starts frees its player', (tester) async {
    player.starting = Completer<void>();
    await open(tester);
    expect(player.calls, contains('play'));

    await tester.pumpWidget(const SizedBox.shrink());
    player.starting!.complete();
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }

    expect(tester.takeException(), isNull);
    expect(player.calls.last, 'dispose');
  });

  testWidgets('a clip that cannot be played says so', (tester) async {
    player.broken = true;
    await open(tester);
    await settle(tester);

    expect(
      find.textContaining('Das Video lässt sich gerade nicht abspielen.'),
      findsOneWidget,
    );
  });

  for (final controls in [true, false]) {
    testWidgets('its note has even space ${controls ? 'with' : 'without'} '
        'controls', (tester) async {
      player.broken = true;
      await open(tester, controls: controls);
      await settle(tester);

      final note = tester.getRect(find.textContaining('nicht abspielen'));
      final clip = tester.getRect(find.byType(AspectRatio));
      final next = controls
          ? tester.getRect(
              find
                  .ancestor(
                    of: find.byIcon(Icons.fullscreen),
                    matching: find.byType(DecoratedBox),
                  )
                  .first,
            )
          : tester.getRect(find.text(sampleVideo.source));
      expect(next.top - note.bottom, note.top - clip.bottom);
      await drain(tester);
    });
  }

  testWidgets('source, licence and origin stand below each other', (
    tester,
  ) async {
    await open(
      tester,
      video: const ApiVideo(
        id: 1,
        license: 'by-sa/3.0/de',
        originalHref: 'https://example.org',
        userName: 'Jemand',
      ),
    );
    final lines = [
      find.text('Jemand'),
      find.textContaining('Lizenz:'),
      find.text('Originalquelle'),
    ].map(tester.getRect).toList();

    expect(lines.map((line) => line.left).toSet(), hasLength(1));
    expect(lines[1].top, greaterThanOrEqualTo(lines[0].bottom));
    expect(lines[2].top, greaterThanOrEqualTo(lines[1].bottom));
    expect(lines[2].top - lines[1].bottom, lessThan(10));
    await drain(tester);
  });

  testWidgets('a clip that breaks off says so', (tester) async {
    await open(tester);
    player.fail(0);
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }

    expect(
      find.textContaining('Das Video lässt sich gerade nicht abspielen.'),
      findsOneWidget,
    );
    expect(player.calls.last, 'dispose');
    expect(tester.takeException(), isNull);
  });

  testWidgets('controls are as large in a browser as on a phone', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await open(tester);
    final size = tester.getSize(
      find.ancestor(
        of: find.byIcon(Icons.fullscreen),
        matching: find.byType(IconButton),
      ),
    );
    debugDefaultTargetPlatformOverride = null;

    expect(size, const Size(48, 48));
  });

  testWidgets('controls share one line in a browser', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await open(tester);
    debugDefaultTargetPlatformOverride = null;

    expect(
      tester.getCenter(find.byTooltip('Vollbild')).dy,
      tester.getCenter(find.byTooltip('Spiegeln')).dy,
    );
  });

  testWidgets('full screen keeps system icons light', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('Vollbild'));
    await tester.pumpAndSettle();

    final style = tester
        .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
        )
        .last
        .value;
    expect(style.statusBarIconBrightness, Brightness.light);
  });

  testWidgets('a clip that arrives after the word changed is dropped', (
    tester,
  ) async {
    const next = ApiVideo(
      id: 952,
      videoUrl: 'https://cdn.wishlephant.com/signdict/videos/y.mp4',
    );
    player.hold = true;
    await open(tester);
    await open(tester, video: next);
    player.release();
    // Event subscription cancellation requires real async clock before disposal.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    expect(player.opened.map((d) => d.uri), [
      sampleVideo.videoUrl,
      next.videoUrl,
    ]);
    expect(player.calls.where((c) => c == 'dispose'), hasLength(1));
    expect(find.byType(VideoPlayer), findsOneWidget);
  });

  testWidgets('a stored file is played instead of the url', (tester) async {
    final file = File('${tmp.path}/951.mp4')..writeAsStringSync('x');
    await cacheEntries(db, [
      sampleEntry(id: 1, text: 'Haus', currentVideo: sampleVideo),
    ]);
    await db
        .into(db.assets)
        .insert(
          StoredAsset(
            videoId: sampleVideo.id,
            kind: AssetKind.video,
            entryId: 1,
            localPath: file.path,
            bytes: 1,
            downloadedAt: DateTime.now(),
          ),
        );

    await open(tester);
    expect(player.opened.single.asset, isNull);
    expect(player.opened.single.uri, contains(file.path));
  });

  testWidgets('a broken clip leaves the poster up', (tester) async {
    final file = File('${tmp.path}/951.jpg')..writeAsBytesSync(onePixelPng);
    await db
        .into(db.assets)
        .insert(
          StoredAsset(
            videoId: sampleVideo.id,
            kind: AssetKind.thumbnail,
            entryId: 1,
            localPath: file.path,
            bytes: 1,
            downloadedAt: DateTime.now(),
          ),
        );

    player.broken = true;
    await open(tester);

    expect(find.byType(VideoPlayer), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('the stored loop and speed are applied', (tester) async {
    final settings = AppSettings(db);
    await settings.load();
    await settings.set('loop', false);
    await settings.set('speed', 0.5);

    await open(tester);
    expect(player.calls, contains('setLooping:false'));
    expect(player.calls, contains('setPlaybackSpeed:0.5'));
  });

  testWidgets('a drill overrides the stored loop', (tester) async {
    await open(tester, loop: false);
    expect(player.calls, contains('setLooping:false'));
  });

  testWidgets('a new video opens a new player', (tester) async {
    await open(tester);
    const other = ApiVideo(id: 42, videoUrl: 'https://example.invalid/42.mp4');

    await open(tester, video: other);

    expect(player.opened, hasLength(2));
    expect(player.opened.last.uri, other.videoUrl);
  });

  testWidgets('a variant without a file drops the clip before it', (
    tester,
  ) async {
    await open(tester);
    expect(find.byType(VideoPlayer), findsOneWidget);

    // Clears player when new variant lacks video URL.
    await open(tester, video: const ApiVideo(id: 42));

    expect(find.byType(VideoPlayer), findsNothing);
  });

  testWidgets('playing out calls back once', (tester) async {
    var ended = 0;
    await open(tester, loop: false, onEnded: () => ended++);

    player.finish(0);
    await tester.pumpAndSettle();
    player.finish(0);
    await tester.pumpAndSettle();

    expect(ended, 1);
  });

  testWidgets('a looping clip never counts as played out', (tester) async {
    var ended = 0;
    await open(tester, loop: true, onEnded: () => ended++);

    player.finish(0);
    await tester.pumpAndSettle();
    expect(ended, 0);
  });

  group('the controls', () {
    testWidgets('step back pauses and seeks', (tester) async {
      await open(tester);

      await tester.tap(find.byTooltip('Ein Bild zurück'));
      await tester.pumpAndSettle();

      expect(player.calls, contains('pause'));
      expect(player.calls, contains('seekTo:0'));
    });

    testWidgets('step forward moves one frame', (tester) async {
      await open(tester);

      await tester.tap(find.byTooltip('Ein Bild vor'));
      await tester.pumpAndSettle();

      expect(player.calls, contains('seekTo:40'));
    });

    testWidgets('play and pause switch', (tester) async {
      await open(tester);

      await tester.tap(find.byTooltip('Pause'));
      await tester.pumpAndSettle();
      expect(player.calls, contains('pause'));

      await tester.tap(find.byTooltip('Abspielen'));
      await tester.pumpAndSettle();
      expect(player.calls.where((c) => c == 'play'), hasLength(2));
    });

    testWidgets('the loop button reaches the player', (tester) async {
      await open(tester);

      await tester.tap(find.byTooltip('Endlosschleife'));
      await tester.pumpAndSettle();

      expect(player.calls, contains('setLooping:false'));

      final again = AppSettings(db);
      await again.load();
      expect(again.loop, isFalse);
    });

    testWidgets('the speed menu reaches the player', (tester) async {
      await open(tester);

      await tester.tap(find.text('1x'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('0,50x').last);
      await tester.pumpAndSettle();

      expect(player.calls, contains('setPlaybackSpeed:0.5'));
    });

    testWidgets('without a player the buttons are dead', (tester) async {
      player.broken = true;
      await open(tester, video: const ApiVideo(id: 7, videoUrl: 'x.mp4'));

      await tester.tap(find.byTooltip('Ein Bild vor'));
      await tester.pumpAndSettle();
      expect(player.calls, isNot(contains('seekTo:40')));
    });

    testWidgets('a drill can hide them', (tester) async {
      await open(tester, controls: false);
      expect(find.byTooltip('Abspielen'), findsNothing);
    });

    testWidgets('fullscreen keeps the same player', (tester) async {
      await open(tester);

      await tester.tap(find.byTooltip('Vollbild'));
      await tester.pumpAndSettle();

      expect(find.byType(FullscreenVideo), findsOneWidget);
      // Reuses controller to preserve playback position.
      expect(player.opened, hasLength(1));

      await tester.tap(find.byTooltip('Vollbild verlassen'));
      await tester.pumpAndSettle();
      expect(find.byType(FullscreenVideo), findsNothing);
    });
  });

  group('the credits', () {
    testWidgets('name the source and the license', (tester) async {
      await open(tester);
      expect(find.text('Wikisign DGS'), findsOneWidget);
      expect(find.textContaining('Lizenz:'), findsOneWidget);
    });

    testWidgets('link to the original when there is one', (tester) async {
      const video = ApiVideo(
        id: 7,
        videoUrl: 'https://example.invalid/7.mp4',
        originalHref: 'https://example.invalid/quelle',
      );
      await open(tester, video: video);
      expect(find.text('Originalquelle'), findsOneWidget);
    });

    testWidgets('stay quiet without a license', (tester) async {
      const video = ApiVideo(id: 7, videoUrl: 'https://example.invalid/7.mp4');
      await open(tester, video: video);
      expect(find.textContaining('Lizenz:'), findsNothing);
    });
  });

  testWidgets('a compact clip is capped in height', (tester) async {
    await open(tester, compact: true);

    final box = tester.widget<ConstrainedBox>(
      find
          .ancestor(
            of: find.byType(AspectRatio),
            matching: find.byType(ConstrainedBox),
          )
          .first,
    );
    expect(box.constraints.maxHeight, lessThan(double.infinity));
  });

  group('a section', () {
    RangeSlider slider(WidgetTester tester) =>
        tester.widget(find.byType(RangeSlider));

    Future<void> cut(WidgetTester tester, double start, double end) async {
      await tester.tap(find.byTooltip('Abschnitt wiederholen'));
      await tester.pumpAndSettle();
      slider(tester).onChanged!(RangeValues(start, 2000));
      await tester.pumpAndSettle();
      slider(tester).onChanged!(RangeValues(start, end));
      await tester.pumpAndSettle();
    }

    testWidgets('dragging a handle shows its frame', (tester) async {
      await open(tester);
      await cut(tester, 400, 1200);

      expect(player.calls, containsAllInOrder(['seekTo:400', 'seekTo:1200']));
      expect(player.calls.last, 'seekTo:1200');
      expect(find.text('Abschnitt von 0,4 bis 1,2 Sekunden'), findsOneWidget);
      await drain(tester);
    });

    testWidgets('a clip jumps back when its section ends', (tester) async {
      await open(tester);
      await cut(tester, 400, 1200);
      slider(tester).onChangeEnd!(slider(tester).values);
      await tester.pump();
      player.calls.clear();

      player.moveTo(0, const Duration(milliseconds: 900));
      await tester.pump(const Duration(milliseconds: 110));
      expect(player.calls, isEmpty);

      // 50 ms are left, which is less than until another report.
      player.moveTo(0, const Duration(milliseconds: 1150));
      await tester.pump(const Duration(milliseconds: 100));
      expect(player.calls, isEmpty);
      await tester.pump(const Duration(milliseconds: 60));
      expect(player.calls, ['seekTo:400']);
      await drain(tester);
    });

    testWidgets('a paused clip stays where it is', (tester) async {
      await open(tester);
      await cut(tester, 400, 1200);
      player.calls.clear();
      player.moveTo(0, const Duration(milliseconds: 1500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(player.calls, isEmpty);
      await drain(tester);
    });

    testWidgets('it repeats without endless looping and gives that back', (
      tester,
    ) async {
      await db
          .into(db.settings)
          .insert(const StoredSetting(key: 'loop', value: false));
      await open(tester);
      await tester.tap(find.byTooltip('Abschnitt wiederholen'));
      await tester.pumpAndSettle();
      expect(player.calls.last, 'setLooping:true');

      await tester.tap(find.byTooltip('Abschnitt wiederholen'));
      await tester.pumpAndSettle();
      expect(player.calls.last, 'setLooping:false');
      expect(find.byType(RangeSlider), findsNothing);
      await drain(tester);
    });

    testWidgets('it cannot shrink to nothing', (tester) async {
      await open(tester);
      await cut(tester, 400, 500);
      expect(slider(tester).values, const RangeValues(400, 2000));
      await drain(tester);
    });
  });
}
