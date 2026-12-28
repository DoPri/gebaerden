# 0017 One Android job per package

Status: accepted

## Context

All signs together are about 9,000 files. `background_downloader` gives every file its own WorkManager job, and Dart code handed them over bit by bit. Measured on Android 16:

- Swiping DGS Lernen away ended this handover for good. One package stopped at 310 of 9,000 files.
- On battery Android allows a background app 75 jobs per hour and 20 per minute. About 150 files per minute arrived, in bursts.
- A foreground service changed neither. From Android 16 on, jobs beside a foreground service count against those same limits, and Google Play asks for a declaration and a video.

## Decision

On Android a package is one job, `PackageJob.kt`. From Android 14 on it is a user-initiated data transfer, which those limits do not cover. Older versions run it as a regular job, which rests while a device dozes and goes on afterwards.

Dart writes a package's plan to `packages/<id>.json`. Its job fetches what is missing with four connections, appends each file's outcome to `packages/<id>.json.log` and shows progress itself. While open, DGS Lernen reads that log once a second. Notification buttons write to it as well, so they work without Dart.

A file refused by its server is logged as failed. Without a network or an answering server a job ends with nothing logged, and Android starts it again later. On a full device it logs `full` and ends, and an error message says so.

iOS keeps `background_downloader`, because iOS runs a long list of transfers by itself. Both sides implement `PackageQueue`.

On every start each package that is neither finished nor paused goes on from its plan.

## Consequences

Plan and log form a contract between Dart and Kotlin. `test/jobs_test.dart` covers Dart's side, only a device covers `PackageJob.kt`.

`background_downloader` stays in Android builds without being used for transfers. Its service and WorkManager's foreground service permission are removed from our manifest.
