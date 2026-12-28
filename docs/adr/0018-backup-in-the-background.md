# 0018 Automatic backup is a daily job

Status: accepted

## Context

Without an account all progress exists on one device only, and a manual export is easily forgotten. A backup tied to opening or leaving an app is not automatic, and an app that is swiped away gets killed while writing. On Android 16 that left an empty file in place of a good one.

## Decision

Users pick a folder in a system dialog. `BackupJob.kt` is a periodic `JobScheduler` job that runs once a day, whether DGS Lernen is open or closed. It starts a Flutter engine without a screen and calls `backgroundBackup()` in `lib/main.dart`, so there is one export format and no second implementation in Kotlin. Picking a folder writes a first backup at once.

A run writes only if content has changed or its last file is gone. It fills a new file and deletes an older one of that day afterwards. Seven days are kept. DGS Lernen remembers which files it made and never touches another one, so exports by hand and other devices can share a folder. Folder and files are stored under `device:backup`, which no backup contains.

This job opens its database next to a running app. Both connections wait for each other for up to five seconds, in a handler of their own. `busy_timeout` of our bundled SQLite 3.55.0 is of no use here. Set to 5000 ms it gave up after 75 ms on Android 16 and after 62 ms on Linux.

## Consequences

Android chooses a time and puts this job off while a device dozes. A forced stop cancels it until DGS Lernen is opened again.

A run that finds its folder gone reports this under Mehr, there is no notification.

Browsers and iOS do not offer this setting. iOS would need its own background task and nobody here can test one.
