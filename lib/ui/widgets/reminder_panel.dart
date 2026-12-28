import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../db/database.dart';
import '../../db/reminders.dart';
import '../../platform/notify.dart';
import '../../settings.dart';
import '../../theme.dart';
import 'pieces.dart';

class ReminderPanel extends StatefulWidget {
  const ReminderPanel({required this.db, required this.listId, super.key});

  final AppDatabase db;
  final String listId;

  @override
  State<ReminderPanel> createState() => _ReminderPanelState();
}

class _ReminderPanelState extends State<ReminderPanel> {
  List<ScopedReminder> _reminders = [];
  String? _note;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final rows = await remindersFor(widget.db, widget.listId);
    if (mounted) setState(() => _reminders = rows);
  }

  // Rewrites all device alarms because IDs are shared globally.
  Future<void> _apply({bool ask = true}) async {
    await _load();
    if (!mounted) return;

    final directions = SettingsScope.of(context).directions;
    // Only prompt for permissions on initial creation.
    final ok = ask
        ? await scheduleReminders(await dueReminders(widget.db, directions))
        : await syncReminders(widget.db, directions);
    if (mounted) {
      setState(
        () => _note = ok
            ? null
            : 'Erlaube Benachrichtigungen für DGS Lernen in den '
                  'Systemeinstellungen, damit dich die App erinnern kann.',
      );
    }
  }

  Future<void> _add() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 19, minute: 0),
    );
    if (picked == null) return;

    await addReminder(
      widget.db,
      widget.listId,
      Reminder(
        days: const {1, 2, 3, 4, 5, 6, 7},
        hour: picked.hour,
        minute: picked.minute,
      ),
    );
    await _apply();
  }

  Future<void> _time(ScopedReminder scoped) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: scoped.reminder.hour,
        minute: scoped.reminder.minute,
      ),
    );
    if (picked == null) return;

    await setReminder(
      widget.db,
      scoped.id,
      scoped.reminder.copyWith(hour: picked.hour, minute: picked.minute),
    );
    await _apply(ask: false);
  }

  Future<void> _toggle(ScopedReminder scoped, int day) async {
    final days = {...scoped.reminder.days};
    if (!days.remove(day)) days.add(day);
    // Require at least one active day.
    if (days.isEmpty) return;

    await setReminder(
      widget.db,
      scoped.id,
      scoped.reminder.copyWith(days: days),
    );
    await _apply(ask: false);
  }

  Future<void> _remove(ScopedReminder scoped) async {
    await removeReminder(widget.db, scoped.id);
    await _apply(ask: false);
  }

  /// Days and time share a right edge, and bins line up with those of words.
  /// On a narrow phone days give way for that.
  Widget _row(ScopedReminder scoped) => LayoutBuilder(
    builder: (context, constraints) {
      final width = min(7 * minTap + 6 * _gap, constraints.maxWidth - minTap);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: width,
            child: Row(
              spacing: _gap,
              children: [
                for (var day = 1; day <= 7; day++)
                  Expanded(
                    child: _Day(
                      label: weekdayNames[day - 1],
                      name: weekdayLongNames[day - 1],
                      on: scoped.reminder.days.contains(day),
                      onTap: () => _toggle(scoped, day),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              SizedBox(
                width: width,
                child: AppButton(
                  label: 'Um ${scoped.reminder.time} Uhr',
                  icon: Icons.schedule,
                  onPressed: () => _time(scoped),
                ),
              ),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.delete_outline, size: 18),
                color: context.colors.fgMuted,
                tooltip: 'Erinnerung entfernen',
                onPressed: () => _remove(scoped),
              ),
            ],
          ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final scoped in _reminders)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _row(scoped),
          ),
        Padding(
          padding: const EdgeInsets.only(right: 16),
          child: AppButton(
            label: _reminders.isEmpty
                ? 'Erinnerung einrichten'
                : 'Erinnerung hinzufügen',
            icon: Icons.notifications_none,
            onPressed: _add,
          ),
        ),
        if (_note != null)
          Padding(
            padding: const EdgeInsets.only(top: 6, right: 16),
            child: Text(
              _note!,
              style: TextStyle(fontSize: 12, color: c.fgMuted),
            ),
          ),
      ],
    );
  }
}

const _gap = 2.0;

class _Day extends StatelessWidget {
  const _Day({
    required this.label,
    required this.name,
    required this.on,
    required this.onTap,
  });

  final String label;
  final String name;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Tappable(
      onTap: onTap,
      semanticLabel: name,
      selected: on,
      child: Container(
        height: minTap,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: on ? c.accent : c.border),
          color: on ? c.accent : null,
        ),
        child: ExcludeSemantics(
          child: Text(
            label,
            style: TextStyle(fontSize: 13, color: on ? c.accentFg : c.fgMuted),
          ),
        ),
      ),
    );
  }
}
