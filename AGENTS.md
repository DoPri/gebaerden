# DGS Lernen

Progress and lists stay on the device. No account, analytics or application
backend. The web build proxies SignDict queries. See README.md for setup,
docs/adr/ for accepted decisions and RELEASING.md for distribution.

## Decisions and scope

- Ask when requirements conflict with the code or plausible readings change
  the scope. Check whether an existing feature covers a complex request.
  In an explicitly unattended audit, leave only the disputed change open,
  record the question in the report and continue independent work.
- For research, give options, versions and trade-offs. Wait for a choice
  before proposing a plan or deciding.
- Trace the real flow and callers first. Use CodeGraph for structure when
  available, literal search for strings. Fix the shared cause. Prefer removal,
  existing helpers, standard or platform APIs and installed packages, in that
  order. Keep the smallest working change. Avoid speculative abstractions,
  dependencies and boilerplate.
- Preserve validation, data integrity, accessibility, security and requested
  behaviour. Measure before optimizing. Give the relevant numbers. When the
  cause of a fault is unclear, log the real state and read it before changing
  code.
- Fix every supported platform. Replace a stack that cannot do that. Keep
  native-only features behind their capability flags and conditional exports
  in sync. A widget test only compiles the native side.
- Use the latest stable releases. Check each dependency, action and tool at
  its official source before writing a version. Include necessary migrations.
  Document incompatibilities with evidence. Preserve checksums and lockfiles.

## Code

- Keep functions small and return early. Keep strict analysis. No suppressed
  diagnostics or casts that conceal mistakes.
- Use English for code, comments, documentation, tests and commit messages.
  Comment only a non-obvious reason, in at most two lines. Skip self-evident
  doc comments. Explain mechanisms once, here or in an ADR.
- Keep generated Drift code reproducible. After changing `lib/db/tables.dart`
  run `dart run build_runner build`. Test upgrades from existing schemas as
  well as fresh databases. When copying a live database, include
  `gebaerden.sqlite-wal` and `gebaerden.sqlite-shm`.
- Treat shared files, backups, URLs and API data as untrusted. Use `readText`
  for UTF-8. Preserve unselected backup sections and local data on failed
  imports. Keep review snapshots and timestamp precision through round trips.
- Keep learning directions separate. Grade and log the previous card in one
  transaction so undo restores it exactly. A missing list override inherits
  the global limit. Zero is a valid limit. The dart-fsrs weights and lack of
  Svelte backup compatibility are settled.
- A partial index is usable, never complete. Preserve detail videos when a
  summary omits them. Refresh offline search after updates even if the row
  count stays constant. Keep the selected variant, attribution and licence
  together across the dictionary, trainer and downloads.
- Use `compareDe` for alphabetical order and `normalizeAnswer` for typed
  answers and offline matching. Keep original spellings for display.

## Language and design

- Write idiomatic German for the interface, notifications, accessibility
  labels and German store text. Use direct, familiar language with `du`.
  Keep the names Wörterbuch, Lernen, Listen, Mehr and „Kenne ich schon“.
  Use „Gebärde“ for the sign and „Wort“ for the written word.
- Read the whole message in context. Check 0, 1 and several items, including
  verb agreement and case. Use `count` for simple noun pairs. For example,
  „Eine Karte ist fällig.“ and „Drei Karten sind fällig.“ Avoid literal
  translations, unexplained jargon and promises the app cannot keep.
  Errors tell the user what to do next. Never show raw exceptions.
- Use the existing controls built from `InkWell` and `Container`. Avoid
  `ElevatedButton` and `ListTile`. Keep warm neutrals, system type and one
  accent. Store the chosen colour and use `accented` for at least 4.5:1
  contrast in both themes. Tap targets are at least 48 px.
- Use `go` for tabs and `push` for details. Keep the tour above the router.
  Exercise navigation between screens, back and re-entry. Keep `insetSides`
  on pushed screens. A `ListView` with a `padding` loses its automatic
  vertical insets, so only lists in tab screens may set one.
- Set the system bar style explicitly, including screens without an app bar.
  Otherwise three-button navigation lays a dark band over the light theme,
  which gesture navigation hides. Check portrait and landscape after
  `cmd overlay enable com.android.internal.systemui.navbar.threebutton` and
  `cmd overlay enable com.android.internal.display.cutout.emulation.tall`.

## Platform behaviour

- Verify platform changes on an emulator. Observe delivery, playback, files,
  permissions and lifecycle transitions. A queued alarm proves only scheduling.
  After a refused permission Android shows no dialog again, the request returns
  at once and downloads show no notification.
- There is no iOS device to test on. Report iOS as unverified unless it was
  exercised on one.
- Initialize notifications before downloads. Keep reminder and download IDs
  disjoint. Check the merged manifest and protect required receivers in
  `test/manifest_test.dart`. Check the JDK Flutter actually selects. The one
  from Android Studio wins over `JAVA_HOME` until `flutter config --jdk-dir`
  names another.
- Paused or cancelled downloads must stay stopped through backgrounding and
  restart. Test during enqueue and after recovery. Include native task records
  in the check. A missing thumbnail must not fail the whole package.
- Build local days from calendar parts across daylight saving changes. Tests
  also pass under UTC. Read persisted numbers as `num` and convert at use,
  since web and native runtimes classify numbers differently.
- Check the web build with its local fonts, CanvasKit, Drift worker and SQLite
  assets. Exercise thumbnails and video separately. Keep the HTML image
  fallback for the media host that omits CORS headers.

## Tests and commits

Every fix needs a regression test. Run it with the fix removed, observe the
intended failure, then run it with the fix. Keep unrelated work intact.
Test names are lowercase English sentences. Keep `test/` offline and device
free. Use the fake clock, `tester.runAsync` followed by `drain(tester)` for
real I/O, `test/channels.dart` and `test/fake_video.dart` for plugins. Call
`resetUpdates()` in downloader setup. Check image decoding on a device.

Finish the task before committing. These checks must pass before a commit.

```bash
dart format --set-exit-if-changed .
flutter analyze
flutter test
flutter test --coverage && python3 tools/coverage.py 95
```

Analysis must say `No issues found`. Check eligible files under `lib/` against
`coverage/lcov.info`. Include files missing from LCOV in the denominator.
A green script alone cannot establish 95 percent if files are absent.

Platform behaviour also requires the live integration suite and a debug APK.

```bash
tools/integration.sh <device>
flutter build apk --debug
```

The wrapper runs `flutter test integration_test -d <device>` and grants
`POST_NOTIFICATIONS`. Test the permission request separately on a fresh install
without a grant. Never remove the condition under test.

- Keep fixes, refactors and unrelated changes in separate local commits.
  No push or pull request without a request. No `Co-Authored-By` trailer.
  A commit message is the subject line alone, at most 250 characters. German is
  allowed for the German text under discussion. Mention remaining failures in
  the reply, not in the commit.
- Use plain headings and factual prose. No em dashes, semicolons, rhetorical
  contrasts, bold emphasis, emoji, slogans or dramatic conclusions. Keep
  status tables and scorecards out of the README.
- Reply in concise, natural German. Skip filler and tool narration. Keep
  negations, qualifications, numbers and units exact. No invented abbreviations
  or causal arrows. Quote commands, code and the decisive error line verbatim.
  Use full sentences for warnings, irreversible actions and ordering that
  could be misunderstood. Report only what you observed. Name untested areas.
