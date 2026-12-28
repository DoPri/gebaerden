import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import '../media/media.dart' show mutedVideo;

bool localExists(String path) => File(path).existsSync();

ImageProvider localImage(String path) => FileImage(File(path));

VideoPlayerController localVideo(String path) =>
    VideoPlayerController.file(File(path), videoPlayerOptions: mutedVideo);

// Share sheet requires a cached file path.
Future<XFile> textFile(String name, String text) async {
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$name');
  await file.writeAsString(text);
  return XFile(file.path);
}
