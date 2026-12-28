import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/lists.dart';
import 'package:gebaerden/db/notes.dart';
import 'package:gebaerden/db/recent.dart';
import 'package:gebaerden/db/reminders.dart';
import 'package:gebaerden/db/repo.dart';
import 'package:gebaerden/main.dart';
import 'package:gebaerden/packages/manager.dart';
import 'package:gebaerden/platform/folder.dart';
import 'package:gebaerden/platform/network.dart';
import 'package:gebaerden/platform/notify.dart';
import 'package:gebaerden/settings.dart';
import 'package:gebaerden/srs/scheduler.dart';
import 'package:gebaerden/transfer/auto_backup.dart';
import 'package:gebaerden/transfer/backup.dart';
import 'package:gebaerden/ui/router.dart';
import 'package:gebaerden/ui/shell.dart';
import 'package:gebaerden/ui/widgets/pieces.dart';
import 'package:gebaerden/ui/widgets/section_dialog.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'channels.dart';
import 'fake_storage.dart';
import 'fake_video.dart';
import 'harness.dart';
import 'support.dart';

const _word = 'Entschuldigungsschreiben';

/// 48 px for everything but links under a clip and, on a narrow phone, a
/// weekday's width. Both are wanted that way.
class _TapTargets extends MinimumTapTargetGuideline {
  const _TapTargets()
    : super(
        size: const Size(minTap, minTap),
        link: 'https://support.google.com/accessibility/android/answer/7101858',
      );

  @override
  bool shouldSkipNode(SemanticsNode node) =>
      super.shouldSkipNode(node) ||
      node.label.startsWith('Lizenz: ') ||
      node.label == 'Originalquelle' ||
      weekdayLongNames.contains(node.label) &&
          node.rect.height >= minTap &&
          node.rect.width >= 40;
}

/// Puts every screen on a small phone, on its side and under large type.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late FakeChannels channels;

  setUpAll(() async {
    await fakeDownloader();
    // Its test font is twice as wide as what a phone draws.
    final cache = File(Platform.resolvedExecutable).parent.parent.parent;
    final roboto = File('${cache.path}/material_fonts/Roboto-Regular.ttf');
    final bytes = ByteData.sublistView(roboto.readAsBytesSync());
    await (FontLoader('Roboto')..addFont(Future.value(bytes))).load();
  });

  setUp(() async {
    db = testDb();
    channels = FakeChannels()..install();
    FakeVideoPlayer().install();
    await initNotifications();

    const other = ApiVideo(
      id: 952,
      videoUrl: 'https://cdn.wishlephant.com/signdict/videos/y.mp4',
      license: 'by-sa/3.0/de',
      originalHref: 'http://dgs.wikisign.org/y',
      userName: 'Eine Person mit einem sehr langen Namen',
    );
    await cacheEntries(db, [
      for (var i = 1; i <= 14; i++)
        sampleEntry(
          id: i,
          text: i == 1 ? _word : 'Wort $i',
          currentVideo: other,
          videos: [other, sampleVideo],
        ),
    ]);
    final list = await createList(db, 'Küche');
    await addToList(db, list.id, [1, 2, 3]);
    for (final hour in [8, 19]) {
      await addReminder(
        db,
        list.id,
        Reminder(days: const {1, 2, 3, 4, 5}, hour: hour, minute: 0),
      );
    }
    await remember(db, RecentKind.entry, '1', _word);
    final card = await getOrCreateCard(db, 1, Direction.recognition);
    await db
        .into(db.cards)
        .insertOnConflictUpdate(
          card.copyWith(
            state: 2,
            stability: const Value(4),
            difficulty: const Value(5),
            due: DateTime.now().subtract(const Duration(days: 1)),
            lastReview: Value(DateTime.now().subtract(const Duration(days: 2))),
            reps: 1,
          ),
        );
    final forgotten = await getOrCreateCard(db, 2, Direction.production);
    await db
        .into(db.cards)
        .insertOnConflictUpdate(
          forgotten.copyWith(
            stability: const Value(1),
            difficulty: const Value(9),
            lapses: leechLapses,
            suspended: true,
          ),
        );
    autoBackup = AutoBackup(db, const BackupFolder());
    const plan = BackupPlan(
      folder: 'content://ordner',
      name: 'Sicherungen vom Vokabeltrainer',
      failed: true,
    );
    await db
        .into(db.settings)
        .insert(StoredSetting(key: 'device:backup', value: plan.toJson()));
    await saveNote(db, 1, 'Erst schreiben, dann entschuldigen');
    await db
        .into(db.packages)
        .insert(
          StoredPackage(
            id: 'all',
            label: 'Alle Gebärden',
            spec: jsonEncode(const AllPackage().toJson()),
            status: PackageStatus.paused,
            done: 1200,
            total: 8000,
            bytes: 0,
            error: '3 Dateien fehlen.',
            updatedAt: DateTime.now(),
          ),
        );
    await db
        .into(db.settings)
        .insert(const StoredSetting(key: 'index:synced', value: true));
    final words = [
      for (var i = 1; i < 5; i++)
        {'id': i, 'text': 'Wort $i', 'currentVideo': other.toJson()},
    ];
    stubPer(
      (body) => {
        'entry': {
          'id': 1,
          'text': _word,
          'description': 'Ein Brief',
          'currentVideo': other.toJson(),
          'videos': [other.toJson(), sampleVideo.toJson()],
        },
        'search': words,
        'index': words,
      },
    );
  });

  tearDown(() async {
    autoBackup = null;
    channels.remove();
    await db.close();
  });

  Future<void> open(WidgetTester tester, String screen) async {
    if (screen != 'tour') await tourSeen(db);
    downloads = Downloads(db);
    final settings = AppSettings(db);
    await settings.load();
    if (screen.startsWith('card ')) {
      await settings.set('mode', screen.substring(5));
    }
    await tester.pumpWidget(
      GebaerdenApp(db: db, settings: settings, network: NetworkStatus()),
    );
    await settle(tester);
    if (screen == 'tour') return;

    final context = rootKey.currentContext!;
    final router = GoRouter.of(context);
    if (screen == 'import') {
      pickSections(
        context,
        title: 'Was soll importiert werden?',
        action: 'Importieren',
        offered: {...BackupSection.values},
        withMode: true,
      ).ignore();
    } else if (screen.startsWith('card ')) {
      router.go('/lernen');
      await settle(tester);
      await tester.scrollUntilVisible(
        find.text('Loslegen'),
        100,
        scrollable: find.byType(Scrollable).hitTestable().first,
      );
      await tester.ensureVisible(find.text('Loslegen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Loslegen'));
      await settle(tester);
      expect(find.text('Beenden'), findsOneWidget);
      if (screen == 'card self') await tester.tap(find.text('Auflösen'));
    } else {
      final list = (await allLists(db)).last;
      final path = screen.replaceFirst('LISTE', list.id);
      final tab = tabs.any((t) => t.path == path.split('?').first);
      tab ? router.go(path) : router.push(path).ignore();
    }
    await settle(tester);
  }

  for (final width in const [360.0, 393.0, 411.0]) {
    testWidgets('a reminder keeps its edges at $width', (tester) async {
      tester.view
        ..physicalSize = Size(width, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester, '/listen/LISTE');

      Rect button(String label) => tester.getRect(
        find
            .ancestor(of: find.text(label), matching: find.byType(AppButton))
            .first,
      );
      final sunday = tester.getRect(
        find
            .ancestor(of: find.text('So'), matching: find.byType(Tappable))
            .first,
      );
      final time = button('Um 08:00 Uhr');
      final bin = tester.getRect(
        find.descendant(
          of: find.byTooltip('Erinnerung entfernen').first,
          matching: find.byType(Icon),
        ),
      );
      final below = tester.getRect(
        find.descendant(
          of: find.byTooltip('Wort 2 aus der Liste entfernen'),
          matching: find.byType(Icon),
        ),
      );
      expect(time.right, moreOrLessEquals(sunday.right));
      expect((bin.left, bin.right), (below.left, below.right));
      expect(bin.left, greaterThan(sunday.right));
      expect(button('Erinnerung hinzufügen').right, width - 16);
      await drain(tester);
      await tester.pump(const Duration(seconds: 5));
    });
  }

  for (final (name, size, scale) in const [
    ('a small phone', Size(360, 640), 1.0),
    ('a phone on its side', Size(640, 360), 1.0),
    ('large type', Size(360, 640), 2.0),
  ]) {
    group(name, () {
      for (final screen in const [
        '/',
        '/lernen',
        '/lernen?liste=LISTE',
        '/listen',
        '/listen/LISTE',
        '/listen/LISTE/ueben',
        '/schwierig',
        '/kalender',
        '/mehr',
        '/offline',
        '/eintrag/1',
        '/eintrag/1/vergleich',
        '/buchstabe/W',
        'card self',
        'card choice',
        'card typing',
        'import',
        'tour',
      ]) {
        testWidgets('holds $screen', (tester) async {
          tester.view
            ..physicalSize = size
            ..devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearAllTestValues);
          final semantics = tester.ensureSemantics();

          // An overflow fails a test by itself.
          await open(tester, screen);

          await expectLater(tester, meetsGuideline(const _TapTargets()));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          semantics.dispose();
          await drain(tester);
          await tester.pump(const Duration(seconds: 5));
        });
      }
    });
  }
}
