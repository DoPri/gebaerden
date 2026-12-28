import 'package:material_ui/material_ui.dart';

import '../../db/database.dart';
import '../../theme.dart';
import '../../transfer/backup.dart';
import '../../util/text.dart';

enum ListSide { device, backup }

/// Null when going back without an answer.
Future<ListSide?> askWhichList(BuildContext context, ListConflict conflict) =>
    showDialog<ListSide>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _ListConflictDialog(conflict),
    );

String _describe(StoredList list) => [
  list.name,
  if (list.newPerDay case final n?)
    '${count(n, 'neue Karte', 'neue Karten')} am Tag',
  if (list.reviewPerDay case final n?)
    '${count(n, 'Wiederholung', 'Wiederholungen')} am Tag',
  if (list.newPerDay == null && list.reviewPerDay == null)
    'ohne eigene Tageslimits',
].join(', ');

class _ListConflictDialog extends StatelessWidget {
  const _ListConflictDialog(this.conflict);

  final ListConflict conflict;

  @override
  Widget build(BuildContext context) {
    final (:here, :there) = conflict;

    return AlertDialog(
      scrollable: true,
      title: const Text('Welche Liste behalten?'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Die Liste „${here.name}“ ist auf diesem Gerät anders als in der '
            'Sicherung.',
          ),
          for (final (side, list) in [
            ('Auf diesem Gerät:', here),
            ('In der Sicherung:', there),
          ]) ...[
            const SizedBox(height: 12),
            Text(
              side,
              style: TextStyle(fontSize: 12, color: context.colors.fgMuted),
            ),
            Text(_describe(list)),
          ],
          const SizedBox(height: 12),
          const Text('Die Wörter aus beiden Listen bleiben erhalten.'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, ListSide.device),
          child: const Text('Vom Gerät'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, ListSide.backup),
          child: const Text('Aus der Sicherung'),
        ),
      ],
    );
  }
}
