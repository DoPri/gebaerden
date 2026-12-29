import 'package:drift/drift.dart';
import 'package:video_player/video_player.dart';

import '../db/database.dart';
import '../platform/local.dart';
import 'variants.dart';

/// Clips have no use for sound. Asking for it would stop any music and any
/// second clip.
final mutedVideo = VideoPlayerOptions(mixWithOthers: true);

class MediaSource {
  /// With a [url] for when that file is gone.
  const MediaSource.file(String this.path, {this.url});
  const MediaSource.network(String this.url) : path = null;

  final String? path;
  final String? url;

  bool get isFile => path != null;
}

Future<Map<int, String>> _localPaths(
  AppDatabase db,
  List<int> videoIds,
  AssetKind kind,
) async {
  if (videoIds.isEmpty) return {};
  final rows = await (db.select(
    db.assets,
  )..where((t) => t.videoId.isIn(videoIds) & t.kind.equalsValue(kind))).get();
  return {for (final row in rows) row.videoId: row.localPath};
}

Future<MediaSource?> resolveMedia(
  AppDatabase db,
  ApiVideo? video,
  AssetKind kind,
) async {
  if (video == null) return null;
  final remote = kind == AssetKind.video ? video.videoUrl : video.thumbnailUrl;

  final local = (await _localPaths(db, [video.id], kind))[video.id];
  // Verifies file exists on disk before resolving as local source.
  if (local != null && localExists(local)) return MediaSource.file(local);

  return remote == null ? null : MediaSource.network(remote);
}

Future<Map<int, MediaSource>> thumbnailsFor(
  AppDatabase db,
  List<CachedEntry> entries,
) async {
  final videos = await preferredVideos(db, entries);
  if (videos.isEmpty) return {};

  final local = await _localPaths(
    db,
    videos.values.map((v) => v.id).toList(),
    AssetKind.thumbnail,
  );

  final sources = <int, MediaSource>{};
  for (final entry in entries) {
    final video = videos[entry.id];
    if (video == null) continue;

    final path = local[video.id];
    if (path != null) {
      // Not looked up here, an SD card takes up to a second for 500 files.
      sources[entry.id] = MediaSource.file(path, url: video.thumbnailUrl);
    } else if (video.thumbnailUrl != null) {
      sources[entry.id] = MediaSource.network(video.thumbnailUrl!);
    }
  }
  return sources;
}
