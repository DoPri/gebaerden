import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// This gate has to notice a file that no test ever loads.
void main() {
  late Directory project;

  setUp(() {
    project = Directory.systemTemp.createTempSync('coverage_test');
    for (final folder in ['lib', 'coverage']) {
      Directory('${project.path}/$folder').createSync();
    }
    File('${project.path}/lib/seen.dart').writeAsStringSync('int a() => 1;\n');
    File('${project.path}/coverage/lcov.info')
        .writeAsStringSync('SF:lib/seen.dart\nDA:1,3\nend_of_record\n');
  });

  tearDown(() => project.deleteSync(recursive: true));

  ProcessResult gate() => Process.runSync('python3', [
    File('tools/coverage.py').absolute.path,
    '95',
  ], workingDirectory: project.path);

  test('covered code passes', () {
    expect(gate().exitCode, 0);
  });

  test('a file that only exports others needs no test', () {
    File('${project.path}/lib/exports.dart').writeAsStringSync(
      "// Both sides.\n\nexport 'seen.dart'\n    if (dart.library.io) 'seen.dart';\n",
    );
    expect(gate().exitCode, 0);
  });

  test('a file no test loads counts as uncovered', () {
    File('${project.path}/lib/unseen.dart')
        .writeAsStringSync('int b() {\n  return 2;\n}\n');

    final result = gate();
    expect(result.exitCode, isNot(0));
    expect(result.stdout, contains('lib/unseen.dart'));
  });
}
