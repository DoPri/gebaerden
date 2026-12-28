import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/media/variants.dart';
import 'package:gebaerden/ui/router.dart';
import 'package:go_router/go_router.dart';

import 'channels.dart';
import 'fake_video.dart';
import 'harness.dart';
import 'support.dart';

ApiVideo clip(int id) => ApiVideo(
  id: id,
  videoUrl: 'https://cdn.wishlephant.com/signdict/videos/$id.mp4',
  license: 'by-sa/3.0/de',
  userName: 'Quelle $id',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late FakeChannels channels;
  late FakeVideoPlayer player;
  late GoRouter router;

  setUp(() async {
    db = testDb();
    channels = FakeChannels()..install();
    player = FakeVideoPlayer()..install();
    router = buildRouter(db);
    await cacheEntries(db, [
      sampleEntry(
        id: 1,
        text: 'Brot',
        currentVideo: clip(10),
        videos: [clip(10), clip(11), clip(12)],
      ),
    ]);
  });

  tearDown(() async {
    router.dispose();
    channels.remove();
    await db.close();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(await routed(db, router));
    router.push('/eintrag/1/vergleich').ignore();
    await settle(tester, steps: 4);
  }

  List<String> opened() => [
    for (final source in player.opened) source.uri!.split('/').last,
  ];

  testWidgets('a chosen variant stands next to another one', (tester) async {
    await setPreferred(db, 1, clip(12));
    await open(tester);

    expect(opened(), ['12.mp4', '10.mp4']);
    expect(find.text('Variante 3 von 3'), findsOneWidget);
    expect(find.text('Variante 1 von 3'), findsOneWidget);
    // Both keep their credits.
    expect(find.text('Quelle 12'), findsOneWidget);
    expect(find.text('Quelle 10'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('both start together once both are ready', (tester) async {
    await open(tester);
    for (final id in [0, 1]) {
      expect(player.perPlayer[id]!.reversed.take(2), ['play', 'seekTo:0']);
    }
    await drain(tester);
  });

  testWidgets('a shorter clip waits for a longer one', (tester) async {
    await open(tester);
    player.perPlayer.clear();

    player.finish(0);
    await settle(tester, steps: 2);
    expect(player.perPlayer[0], isNot(contains('play')));

    player.finish(1);
    await settle(tester, steps: 2);
    for (final id in [0, 1]) {
      expect(player.perPlayer[id]!.last, 'play');
      expect(player.perPlayer[id], contains('seekTo:0'));
    }
    await drain(tester);
  });

  testWidgets('without endless looping both stop when they end', (
    tester,
  ) async {
    await db
        .into(db.settings)
        .insert(const StoredSetting(key: 'loop', value: false));
    await open(tester);
    player.perPlayer.clear();
    player
      ..finish(0)
      ..finish(1);
    await settle(tester, steps: 2);
    expect(player.perPlayer[0], isNot(contains('play')));

    await tester.tap(find.byTooltip('Abspielen'));
    await settle(tester, steps: 2);
    expect(player.perPlayer[0]!.last, 'play');
    expect(player.perPlayer[1]!.last, 'play');
    await drain(tester);
  });

  testWidgets('going on leaves a waiting clip where it is', (tester) async {
    await open(tester);
    player.finish(0);
    await settle(tester, steps: 2);
    await tester.tap(find.byTooltip('Pause'));
    await settle(tester, steps: 1);
    player.perPlayer.clear();

    await tester.tap(find.byTooltip('Abspielen'));
    await settle(tester, steps: 1);
    expect(player.perPlayer[0], isNull);
    expect(player.perPlayer[1], ['play']);
    await drain(tester);
  });

  testWidgets('a clip that breaks off lets its neighbour go on', (
    tester,
  ) async {
    await open(tester);
    player.fail(1);
    await settle(tester, steps: 2);
    expect(find.textContaining('nicht abspielen'), findsOneWidget);
    player.perPlayer.clear();

    player.finish(0);
    await settle(tester, steps: 2);
    expect(player.perPlayer[0], containsAllInOrder(['seekTo:0', 'play']));
    await drain(tester);
  });

  testWidgets('a clip that arrives during a restart starts in step', (
    tester,
  ) async {
    await open(tester);
    player.hold = true;
    await tester.tap(find.text('Variante 2 von 3'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Variante 3, Quelle 12'));
    await settle(tester, steps: 2);

    // Clips on screen start over just as a new one is ready.
    player
      ..finish(0)
      ..finish(1);
    await tester.pump(const Duration(milliseconds: 60));
    player.release();
    await settle(tester, steps: 3);
    expect(player.perPlayer[2]!.reversed.take(2), ['play', 'seekTo:0']);
    await drain(tester);
  });

  testWidgets('one speed drives both', (tester) async {
    await open(tester);
    player.calls.clear();
    await tester.tap(find.byTooltip('Tempo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('0,50x'));
    await settle(tester, steps: 2);
    expect(player.calls.where((c) => c == 'setPlaybackSpeed:0.5').length, 2);
    await drain(tester);
  });

  testWidgets('picking a clip already on screen swaps both', (tester) async {
    await open(tester);
    await tester.tap(find.text('Variante 1 von 3'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Variante 2, Quelle 11'));
    await settle(tester, steps: 4);

    expect(opened().skip(2), unorderedEquals(['11.mp4', '10.mp4']));
    expect(find.text('Variante 1 von 3'), findsOneWidget);
    expect(find.text('Variante 2 von 3'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('an entry leads here and an address without details loads', (
    tester,
  ) async {
    await cacheEntries(db, [
      sampleEntry(id: 2, text: 'Neu', currentVideo: clip(20)),
    ]);
    stubApi({
      'search': <Object>[],
      'entry': {
        'id': 2,
        'text': 'Neu',
        'currentVideo': clip(20).toJson(),
        'videos': [clip(20).toJson(), clip(21).toJson()],
      },
    });
    await tester.pumpWidget(await routed(db, router));
    router.push('/eintrag/2/vergleich').ignore();
    await settle(tester);
    expect(find.text('Variante 2 von 2'), findsOneWidget);

    router.go('/eintrag/2');
    await settle(tester);
    await tester.scrollUntilVisible(find.text('Varianten vergleichen'), 100);
    await tester.ensureVisible(find.text('Varianten vergleichen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Varianten vergleichen'));
    await settle(tester);
    expect(find.text('Variante 2 von 2'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('one recording is nothing to compare', (tester) async {
    await cacheEntries(db, [
      sampleEntry(
        id: 1,
        text: 'Brot',
        currentVideo: clip(10),
        videos: [clip(10)],
      ),
    ]);
    await open(tester);
    expect(
      find.text('Zu dieser Gebärde gibt es nur ein Video.'),
      findsOneWidget,
    );
    await drain(tester);
  });

  testWidgets('without a connection it says what to do', (tester) async {
    stubApiFailure();
    await tester.pumpWidget(await routed(db, router));
    router.push('/eintrag/99/vergleich').ignore();
    await settle(tester, steps: 20);
    expect(
      find.textContaining('Bitte überprüfe deine Verbindung.'),
      findsOneWidget,
    );
    await drain(tester);
  });
}
