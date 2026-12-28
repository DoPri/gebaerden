# 0011 Four distribution channels

Status: accepted

## Context

Users obtain the app from Google Play, GitHub releases, F-Droid, or as a web app. Updates must reach all channels.

## Decision

One tag drives all channels. GitHub releases carry split APKs signed with
`release.jks`. Play gets an AAB signed with that key, which serves as upload
key. F-Droid builds each tag itself and signs with its own key. A container
image carries our web app.

A tag with a suffix like `v1.0.1-rc1` stays a pre-release and never reaches
Play. A tag without one goes to closed testing, and promotion to production is
a manual step in Play Console.

Store listings live once, in `fastlane/metadata/android/`. F-Droid reads them
from this repository, Fastlane's `supply` pushes them to Play.

`dependenciesInfo` stays off. F-Droid needs that, Play only loses the
dependency advisories in the console.

## Consequences

A user cannot switch between GitHub, Play and F-Droid without uninstalling
first, which deletes progress, lists and downloaded videos. The release notes
have to say so.

The versionCode has to rise on every release, because Play refuses one it has
already seen. F-Droid builds the same tag, so the code cannot be derived from
a CI run number.

Fastlane and Ruby enter the repository for `supply` and nothing else. They come
from mise like every other tool. Neither is needed to build, run or test the app.

A Play release can be halted but not withdrawn. That is why a tag stops at
closed testing rather than going out to everyone.
