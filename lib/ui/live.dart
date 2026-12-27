import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:material_ui/material_ui.dart';

import '../db/database.dart';

/// Keeps a screen current that stays alive behind its tabs: [reload] runs after
/// a write to [watched] and on return, since due dates pass by themselves.
mixin LiveReload<T extends StatefulWidget> on State<T> {
  AppDatabase get db;
  TableUpdateQuery get watched;
  void reload();

  StreamSubscription<void>? _writes;
  AppLifecycleListener? _lifecycle;
  Timer? _settle;

  @override
  void initState() {
    super.initState();
    _writes = db.tableUpdates(watched).listen((_) {
      // A first sync writes page after page.
      _settle?.cancel();
      _settle = Timer(const Duration(milliseconds: 400), reload);
    });
    _lifecycle = AppLifecycleListener(onResume: reload);
  }

  @override
  void dispose() {
    _settle?.cancel();
    _lifecycle?.dispose();
    unawaited(_writes?.cancel());
    super.dispose();
  }
}
