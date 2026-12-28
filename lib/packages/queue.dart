import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../api/client.dart';
import '../db/database.dart';

class MediaFile {
  const MediaFile({
    required this.videoId,
    required this.kind,
    required this.entryId,
    required this.url,
  });

  factory MediaFile.fromJson(Map<String, dynamic> json) => MediaFile(
    videoId: (json['videoId'] as num).toInt(),
    kind: AssetKind.values.byName(json['kind'] as String),
    entryId: (json['entryId'] as num).toInt(),
    url: json['url'] as String,
  );

  final int videoId;
  final AssetKind kind;
  final int entryId;
  final String url;

  String get id => '$videoId-${kind.name}';

  String get name => kind == AssetKind.video ? '$videoId.mp4' : '$videoId.jpg';

  Map<String, dynamic> toJson() => {
    'videoId': videoId,
    'kind': kind.name,
    'entryId': entryId,
    'url': url,
    'name': name,
  };
}

const mediaFolder = 'media';

/// Everything a package has to fetch. It lies on disk, so that whoever carries
/// on later knows what is left.
class PackagePlan {
  const PackagePlan(this.id, this.label, this.files);

  final String id;
  final String label;
  final List<MediaFile> files;

  static Future<File> file(String id) async {
    final support = await getApplicationSupportDirectory();
    return File('${support.path}/packages/${Uri.encodeComponent(id)}.json');
  }

  static Future<PackagePlan?> read(String id) async {
    final source = await file(id);
    if (!source.existsSync()) return null;
    try {
      final json = jsonDecode(await source.readAsString()) as Map;
      return PackagePlan(id, json['label'] as String, [
        for (final file in json['files'] as List)
          MediaFile.fromJson(file as Map<String, dynamic>),
      ]);
      // An unreadable plan is worth no more than a missing one.
    } on Object {
      return null;
    }
  }

  static Future<void> remove(String id) async {
    final source = await file(id);
    if (source.existsSync()) await source.delete();
  }

  Future<void> save() async {
    final support = await getApplicationSupportDirectory();
    final target = await file(id);
    await target.parent.create(recursive: true);
    // Renamed into place, a killed app must not leave half a plan.
    final draft = File('${target.path}.neu');
    await draft.writeAsString(
      jsonEncode({
        'label': label,
        'folder': '${support.path}/$mediaFolder',
        'files': files,
      }),
      flush: true,
    );
    await draft.rename(target.path);
  }
}

enum FileState { open, done, failed, stopped }

/// Fetches packages, whether or not DGS Lernen is open.
abstract interface class PackageQueue {
  /// Ids of packages whose files got somewhere.
  Stream<String> get changes;

  /// True when a platform shows a notification for running packages itself.
  bool get showsProgress;

  /// Drops what an earlier start left behind for any other package.
  Future<void> start(Set<String> running);

  /// Adds only what is missing. For a new plan, [stop] and [forget] come first.
  Future<void> put(PackagePlan plan, CancelToken run);

  /// By [MediaFile.name]. Files nobody has heard of are missing.
  Future<Map<String, FileState>> states(String id);

  Future<void> stop(String id);

  Future<void> forget(String id);

  Future<void> dispose();
}
