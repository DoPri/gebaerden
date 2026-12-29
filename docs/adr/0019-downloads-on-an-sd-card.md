# 0019 Downloads can move to an SD card

Status: accepted

## Context

All clips together take about 900 MB, which is a lot for a phone with little internal storage. A review on Google Play asked for an SD card.

`android:installLocation` does not solve this. On a regular card it only moves our APK, clips stay internal. Android also advises against it for apps with alarms, which are cancelled once a card is removed.

## Decision

Offline has a choice between internal storage and SD card, shown only while a card is in. Clips go to `media/<id>/` in our own folder on that card, which needs no permission. Its id is random and belongs to one installation, because a card may already hold clips of another phone. Only our own folder is ever cleared. Database, plans and logs stay internal.

Choosing a place takes existing downloads along. Every file is copied, flushed, noted in our database and only then deleted at its old place, so a kill costs nothing. Each start and each return goes on with whatever is still elsewhere. Without enough room nothing moves.

A card that fills up loses data without any error. On Android 16 85 of 360 moved files were gone, and even with a flush after every file one download was cut from 233,312 to 196,608 bytes. Moving therefore stops with 50 MB left and downloads with 20 MB, and both flush every file so that free space is up to date.

Rows of a card that is out are kept, and its clips are streamed meanwhile. That includes a card pulled out during a move to internal storage. They are dropped once another card is in or a user goes on without it. Packages stop with a message, `PackageJob.kt` logs `away` for that. They go on by themselves at a start, a return or a new choice, as soon as there is a place.

This choice is stored under `device:card` and that id under `device:folder`, which no exported backup contains.

## Consequences

Copying runs in Dart and pauses while Android freezes a closed app.

If our app is removed while its card is out, its folder stays on that card, since a new installation has another id.

Browsers and iOS do not offer this choice.
