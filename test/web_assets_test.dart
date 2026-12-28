import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Python around tools/web_assets.py, which is not a package.
const _load = '''
import importlib.util
spec = importlib.util.spec_from_file_location("assets", "tools/web_assets.py")
assets = importlib.util.module_from_spec(spec)
spec.loader.exec_module(assets)
''';

void main() {
  late Directory folder;

  setUp(() => folder = Directory.systemTemp.createTempSync('web_assets'));
  tearDown(() => folder.deleteSync(recursive: true));

  ProcessResult python(String code) => Process.runSync(
    'python3',
    ['-B', '-c', '$_load$code'],
    environment: {'PATH': '${folder.path}:${Platform.environment['PATH']}'},
  );

  test('a shim outside its SDK still leads to it', () {
    final shim = File('${folder.path}/flutter')
      ..writeAsStringSync('#!/bin/sh\necho \'{"flutterRoot": "/sdk"}\'\n');
    Process.runSync('chmod', ['+x', shim.path]);
    final result = python('print(assets.sdk())');
    expect(result.stdout, '/sdk\n', reason: '${result.stderr}');
  });

  test('a file whose content differs from its pin is refused', () {
    final result = python('''
import pathlib
assets.WEB = pathlib.Path("${folder.path}")
assets.fetch = lambda url, into: into.write_bytes(b"something else")
assets.main()
''');
    expect(result.exitCode, isNot(0));
    expect(result.stderr, contains('does not match its hash'));
    expect(File('${folder.path}/sqlite3.wasm').existsSync(), isFalse);
  });
}
