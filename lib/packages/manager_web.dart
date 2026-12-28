// Offline downloads are native-only.

import 'package:flutter/foundation.dart';

import '../db/database.dart';
import 'spec.dart';

export 'spec.dart';

const downloadsAvailable = false;

class Downloads {
  Downloads(AppDatabase db);

  final place = ValueNotifier<MediaPlace?>(null);

  Future<void> start() async {}

  Future<void> dispose() async {}

  Future<void> reconcile() async {}

  Future<void> look() async {}

  Future<Shortage?> store({required bool onCard}) async => null;

  Future<void> startPackage(PackageSpec spec) async {}

  Future<void> pausePackage(String id) async {}

  Future<void> resumeById(String id) async {}

  Future<void> resumePackage(StoredPackage row) async {}

  Future<void> cancelPackage(String id) async {}

  Future<void> removeDownloads(List<int> entryIds) async {}

  Future<bool> isDownloaded(int entryId) async => false;
}

late Downloads downloads;

Future<void> refreshDownloadFor(AppDatabase db, int entryId) async {}
