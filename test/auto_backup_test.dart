import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gebaerden/db/database.dart';
import 'package:gebaerden/db/notes.dart';
import 'package:gebaerden/main.dart';
import 'package:gebaerden/packages/manager.dart';
import 'package:gebaerden/platform/folder.dart';
import 'package:gebaerden/platform/network.dart';
import 'package:gebaerden/settings.dart';
import 'package:gebaerden/transfer/auto_backup.dart';
import 'package:gebaerden/transfer/backup.dart';
import 'package:gebaerden/ui/more_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'channels.dart';
import 'fake_storage.dart';
import 'fake_video.dart';
import 'harness.dart';
import 'support.dart';

class _FakeFolder implements BackupFolder {
  String? picked = 'tree/dgs';
  var gone = false;
  var full = false;
  var stuck = false;
  Completer<void>? _waiting;

  void unstick() {
    stuck = false;
    _waiting!.complete();
  }

  final files = <String, String>{};
  final released = <String>[];
  var scheduled = false;

  void _reach() {
    if (gone) throw PlatformException(code: 'folder');
  }

  @override
  Future<String?> pick() async => picked;

  @override
  Future<String?> name(String address) async {
    _reach();
    final known = address == picked || files.containsKey(address);
    return known ? address.split('/').last : null;
  }

  @override
  Future<String> create(String folder, String name) async {
    _reach();
    var free = name;
    for (var i = 1; files.containsKey('$folder/$free'); i++) {
      free = '$name ($i)';
    }
    files['$folder/$free'] = '';
    return '$folder/$free';
  }

  @override
  Future<void> write(String file, Uint8List bytes) async {
    _reach();
    if (stuck) await (_waiting = Completer()).future;
    if (full || !files.containsKey(file)) {
      throw PlatformException(code: 'folder');
    }
    files[file] = utf8.decode(bytes);
  }

  @override
  Future<void> delete(String file) async {
    _reach();
    if (files.remove(file) == null) throw PlatformException(code: 'folder');
  }

  @override
  Future<void> release(String folder) async => released.add(folder);

  @override
  Future<void> schedule() async => scheduled = true;

  @override
  Future<void> cancel() async => scheduled = false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _FakeFolder folder;
  late AutoBackup backup;

  setUp(() {
    db = testDb();
    folder = _FakeFolder();
    backup = AutoBackup(db, folder);
  });

  tearDown(() => db.close());

  Future<BackupPlan?> plan() => backup.read();

  /// Rewrites a stored plan, as if other days or an interrupted run had left it.
  Future<void> store(BackupPlan plan) => db
      .into(db.settings)
      .insertOnConflictUpdate(
        StoredSetting(key: 'device:backup', value: plan.toJson()),
      );

  Future<void> change(String text) => saveNote(db, 1, text);

  test('choosing a folder saves at once to a readable file', () async {
    await change('Merkhilfe');
    expect(await backup.choose(), isTrue);

    expect(
      folder.files.keys.single,
      matches(r'^tree/dgs/dgs-lernen-\d{4}-\d\d-\d\d-\d{6}\.dgsbackup$'),
    );
    final text = folder.files.values.single;
    expect(sectionsIn(text), contains(BackupSection.notes));
    // Nobody else should learn where this device puts its files.
    expect(text, isNot(contains('tree/dgs')));

    final now = (await plan())!;
    expect(now.name, 'dgs');
    expect(now.failed, isFalse);
    expect(now.at, isNotNull);
    expect(folder.scheduled, isTrue);
  });

  test('backing out of a picker changes nothing', () async {
    folder.picked = null;
    expect(await backup.choose(), isFalse);
    expect(await plan(), isNull);
    await backup.save();
    expect(folder.files, isEmpty);
  });

  test('a day keeps one file and nothing new writes nothing', () async {
    await backup.choose();
    final first = folder.files.keys.single;
    await backup.save();
    expect(folder.files.keys.single, first);

    await change('Neu');
    await backup.save();
    expect(folder.files, hasLength(1));
    expect(folder.files.values.single, contains('Neu'));
    expect((await plan())!.files.values, folder.files.keys);
  });

  test('a good file outlives a run that is cut short', () async {
    await change('Gut');
    await backup.choose();
    final good = folder.files.keys.single;

    // Killed while a new file is still empty.
    folder.stuck = true;
    await change('Neu');
    unawaited(backup.save());
    await pumpEventQueue();
    expect(folder.files, hasLength(2));
    expect(folder.files[good], contains('Gut'));

    folder.stuck = false;
    await backup.save();
    expect(folder.files.values.single, contains('Neu'));
    expect((await plan())!.stale, isEmpty);
  });

  test('seven days stay and nothing foreign is ever deleted', () async {
    await backup.choose();
    const exported = 'tree/dgs/dgs-lernen-2026-01-01.dgsbackup';
    folder.files[exported] = 'von Hand exportiert';
    final old = {
      for (var day = 1; day <= 7; day++) '2026-02-0$day': 'tree/dgs/$day',
    };
    folder.files.addAll({for (final file in old.values) file: 'alt'});
    final now = (await plan())!;
    await store(now.copyWith(files: {...now.files, ...old}));

    await change('Neu');
    await backup.save();

    expect(folder.files, isNot(contains('tree/dgs/1')));
    expect(folder.files, contains('tree/dgs/2'));
    expect(folder.files, contains(exported));
    expect((await plan())!.files, hasLength(keptBackups));
    expect(folder.files, hasLength(keptBackups + 1));
  });

  test('a deleted file comes back', () async {
    await backup.choose();
    folder.files.clear();
    // Even if nothing has been learned since.
    await backup.save();
    expect(folder.files, hasLength(1));
  });

  test('a lost folder is reported and tried again', () async {
    await backup.choose();
    folder.gone = true;
    await backup.save();
    expect((await plan())!.failed, isTrue);

    folder.gone = false;
    await change('Neu');
    await backup.save();
    expect((await plan())!.failed, isFalse);
    expect(folder.files.values.single, contains('Neu'));
  });

  test('a folder that comes back needs no news to be fine again', () async {
    await backup.choose();
    folder.gone = true;
    await backup.save();
    expect((await plan())!.failed, isTrue);

    folder.gone = false;
    await backup.save();
    expect((await plan())!.failed, isFalse);
    expect(folder.files, hasLength(1));
  });

  test('a full disk keeps an older good file and leaves no scraps', () async {
    await change('Gut');
    await backup.choose();
    folder.full = true;
    await change('Neu');
    await backup.save();
    await backup.save();
    expect(folder.files.values.single, contains('Gut'));
    expect((await plan())!.failed, isTrue);
  });

  test('switching off gives up access and keeps all files', () async {
    await backup.choose();
    await backup.stop();
    expect(await plan(), isNull);
    expect(folder.released, ['tree/dgs']);
    expect(folder.scheduled, isFalse);
    expect(folder.files, hasLength(1));

    await change('Neu');
    await backup.save();
    expect(folder.files.values.single, isNot(contains('Neu')));
  });

  test('switching off during a run is final', () async {
    await backup.choose();
    await change('Neu');
    folder.stuck = true;
    final run = backup.save();
    await pumpEventQueue();
    await backup.stop();
    folder.unstick();
    await run;
    expect(await plan(), isNull);
  });

  test('a run for an old folder does not undo another choice', () async {
    await backup.choose();
    await change('Neu');
    folder.stuck = true;
    final run = backup.save();
    await pumpEventQueue();
    folder
      ..stuck = false
      ..picked = 'tree/karte';
    await backup.choose();
    folder.unstick();
    await run;
    expect((await plan())!.folder, 'tree/karte');
    expect((await plan())!.files.values.single, startsWith('tree/karte/'));
  });

  test('a folder that does not answer leaves an old one in place', () async {
    await backup.choose();
    folder
      ..gone = true
      ..picked = 'tree/weg';
    await expectLater(backup.choose(), throwsA(isA<PlatformException>()));
    expect(folder.released, isEmpty);
    expect((await plan())!.folder, 'tree/dgs');
  });

  test('a stopped job is arranged again, but only with a folder', () async {
    await backup.reschedule();
    expect(folder.scheduled, isFalse);
    await backup.choose();
    folder.scheduled = false;
    await backup.reschedule();
    expect(folder.scheduled, isTrue);
  });

  test('another folder starts over and lets an old one go', () async {
    await backup.choose();
    folder.picked = 'tree/karte';
    await backup.choose();
    expect(folder.released, ['tree/dgs']);
    expect(folder.files, hasLength(2));
    expect((await plan())!.files.values.single, startsWith('tree/karte/'));
  });

  group('on screen', () {
    late FakeChannels channels;

    setUpAll(fakeDownloader);

    setUp(() {
      channels = FakeChannels()..install();
      FakeVideoPlayer().install();
      autoBackup = backup;
    });

    tearDown(() {
      autoBackup = null;
      channels.remove();
    });

    testWidgets('neither opening nor leaving writes anything', (tester) async {
      stubApiFailure();
      await tourSeen(db);
      await backup.choose();
      final before = {...folder.files};
      await change('Gelernt');

      downloads = Downloads(db);
      final settings = AppSettings(db);
      await settings.load();
      await tester.pumpWidget(
        GebaerdenApp(db: db, settings: settings, network: NetworkStatus()),
      );
      await settle(tester);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await settle(tester, steps: 1);
      }
      expect(folder.files, before);
      await drain(tester);
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('a switch picks, reports and stops', (tester) async {
      await tester.pumpWidget(await harness(db, MoreScreen(db: db)));
      await settle(tester);
      final label = find.text('Automatische Sicherung');
      await tester.scrollUntilVisible(
        label,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(label);
      await tester.pumpAndSettle();
      final toggle = find.descendant(
        of: find.ancestor(of: label, matching: find.byType(Row)).first,
        matching: find.byType(Switch),
      );
      expect(find.textContaining('Ordner „'), findsNothing);

      await tester.tap(toggle);
      await settle(tester);
      expect(find.text('Ordner „dgs“ ändern'), findsOne);
      expect(find.textContaining('Letzte Sicherung: heute um '), findsOne);

      // A job runs beside an open app, which looks again when it returns.
      folder.gone = true;
      await change('Neu');
      await backup.save();
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(find.textContaining('war nicht erfolgreich'), findsOne);

      await tester.tap(toggle);
      await settle(tester);
      expect(find.textContaining('Ordner „'), findsNothing);
      expect(await db.select(db.settings).get(), isEmpty);
      await drain(tester);
    });

    testWidgets('without folders there is no switch', (tester) async {
      autoBackup = null;
      await tester.pumpWidget(await harness(db, MoreScreen(db: db)));
      await settle(tester);
      await tester.scrollUntilVisible(
        find.text('Suchverlauf löschen'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Automatische Sicherung'), findsNothing);
      await drain(tester);
    });
  });

  group('native code', () {
    test('only Android offers it', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(platformFolder(), isNotNull);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(platformFolder(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });

    test('files are addressed one by one', () async {
      final calls = <String>[];
      const channel = MethodChannel('gg.prinz.gebaerden/folder');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            ..setMockMethodCallHandler(channel, (call) async {
              calls.add('${call.method} ${(call.arguments as Map?)?['uri']}');
              return switch (call.method) {
                'name' => 'DGS',
                'create' => 'content://datei',
                _ => null,
              };
            });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      const android = BackupFolder();
      expect(await android.name('content://ordner'), 'DGS');
      final file = await android.create('content://ordner', 'a.dgsbackup');
      await android.write(file, Uint8List(3));
      await android.delete(file);
      await android.release('content://ordner');
      await android.schedule();
      await android.cancel();
      expect(calls, [
        'name content://ordner',
        'create content://ordner',
        'write content://datei',
        'delete content://datei',
        'release content://ordner',
        'schedule null',
        'cancel null',
      ]);
    });
  });
}
