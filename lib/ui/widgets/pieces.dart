import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../theme.dart';

// Android minimum touch target requirement.
const minTap = 48.0;

class Tappable extends StatelessWidget {
  const Tappable({
    required this.child,
    this.onTap,
    this.semanticLabel,
    this.selected,
    super.key,
  });

  final Widget child;
  final VoidCallback? onTap;
  final String? semanticLabel;
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      // Its own node, or a button runs together with text around it.
      container: onTap != null,
      label: semanticLabel,
      selected: selected,
      button: onTap != null,
      child: InkWell(
        onTap: onTap,
        highlightColor: context.colors.surface2,
        splashFactory: NoSplash.splashFactory,
        child: child,
      ),
    );
  }
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: Theme.of(context).textTheme.labelSmall,
    );
  }
}

class AppButton extends StatelessWidget {
  const AppButton({
    required this.label,
    this.onPressed,
    this.icon,
    this.filled = false,
    this.danger = false,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool filled;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = danger ? c.danger : c.accent;
    final enabled = onPressed != null;

    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Material(
        color: filled ? tint : Colors.transparent,
        borderRadius: BorderRadius.circular(4),
        child: Tappable(
          onTap: onPressed,
          child: Container(
            constraints: const BoxConstraints(minHeight: minTap),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              border: filled ? null : Border.all(color: c.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 17, color: filled ? c.accentFg : tint),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: filled ? c.accentFg : tint,
                      fontSize: 15,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ChoiceRow<T> extends StatelessWidget {
  const ChoiceRow({
    required this.options,
    required this.value,
    required this.onChanged,
    this.label,
    super.key,
  });

  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      label: label,
      child: Row(
        children: [
          for (final (option, text) in options) ...[
            Expanded(
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(4),
                child: Tappable(
                  selected: option == value,
                  onTap: () => onChanged(option),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: minTap),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: option == value ? c.accent : c.border,
                      ),
                    ),
                    child: Text(
                      text,
                      style: TextStyle(
                        fontSize: 14,
                        color: option == value ? c.accent : c.fgMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (option != options.last.$1) const SizedBox(width: 5),
          ],
        ],
      ),
    );
  }
}

class Note extends StatelessWidget {
  const Note(this.text, {this.problem = false, super.key});

  final String text;
  final bool problem;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 14,
          height: 1.5,
          color: problem ? context.colors.danger : context.colors.fgMuted,
        ),
      ),
    );
  }
}

/// Asks before something is gone for good. True only for an explicit yes.
Future<bool?> confirmDelete(BuildContext context, String title, String body) {
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: context.colors.surface,
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Abbrechen'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(
            'Löschen',
            style: TextStyle(color: context.colors.danger),
          ),
        ),
      ],
    ),
  );
}

Future<String?> askText(
  BuildContext context,
  String title,
  String initial, {
  String? hint,
  int lines = 1,
}) {
  return showDialog<String>(
    context: context,
    // A tap beside this dialog must not throw away a longer text.
    barrierDismissible: lines == 1,
    builder: (context) =>
        _AskDialog(title: title, initial: initial, hint: hint, lines: lines),
  );
}

// State owns controller to outlive dialog dismiss animation.
class _AskDialog extends StatefulWidget {
  const _AskDialog({
    required this.title,
    required this.initial,
    required this.hint,
    required this.lines,
  });

  final String title;
  final String initial;
  final String? hint;
  final int lines;

  @override
  State<_AskDialog> createState() => _AskDialogState();
}

class _AskDialogState extends State<_AskDialog> {
  late final _field = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: context.colors.surface,
      scrollable: true,
      title: Text(widget.title),
      content: TextField(
        controller: _field,
        autofocus: true,
        minLines: widget.lines,
        maxLines: widget.lines == 1 ? 1 : 8,
        decoration: InputDecoration(hintText: widget.hint),
        onSubmitted: (value) => Navigator.pop(context, value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Abbrechen'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _field.text),
          child: const Text('Speichern'),
        ),
      ],
    );
  }
}

/// A pushed screen: a bar with a way back and a body clear of any cutout.
class DetailScaffold extends StatelessWidget {
  const DetailScaffold({
    required this.title,
    required this.body,
    this.actions,
    super.key,
  });

  final String title;
  final Widget body;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        backgroundColor: c.bg,
        surfaceTintColor: Colors.transparent,
        title: Text(title, style: Theme.of(context).textTheme.titleMedium),
        actions: actions,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: c.border),
        ),
      ),
      body: insetSides(body),
    );
  }
}

Widget insetSides(Widget child) =>
    SafeArea(top: false, bottom: false, child: child);

OutlineInputBorder outline(Color color) => OutlineInputBorder(
  borderRadius: BorderRadius.circular(4),
  borderSide: BorderSide(color: color),
);

class HairLine extends StatelessWidget {
  const HairLine({super.key});

  @override
  Widget build(BuildContext context) =>
      Container(height: 1, color: context.colors.border);
}

class LinkText extends StatelessWidget {
  const LinkText({
    required this.label,
    required this.url,
    this.dense = false,
    super.key,
  });

  final String label;
  final String url;

  /// For lines that belong together. They stay below our usual tap height.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      label,
      style: TextStyle(
        fontSize: 13,
        color: context.colors.fgMuted,
        decoration: TextDecoration.underline,
        decorationColor: context.colors.fgMuted,
      ),
    );

    return Tappable(
      onTap: () => launchExternal(url),
      child: dense
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: text,
            )
          : ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: minTap,
                minHeight: minTap,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                widthFactor: 1,
                heightFactor: 1,
                child: text,
              ),
            ),
    );
  }
}

/// Some addresses come from SignDict, so only web pages are opened.
Future<void> launchExternal(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.isScheme('https') && !uri.isScheme('http')) return;
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}

class WordChip extends StatelessWidget {
  const WordChip(
    this.label, {
    required this.onTap,
    this.muted = false,
    super.key,
  });

  final String label;
  final VoidCallback? onTap;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: Tappable(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: minTap),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: c.border),
          ),
          // Prevents Center from expanding horizontally.
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              style: TextStyle(fontSize: 14, color: muted ? c.fgMuted : null),
            ),
          ),
        ),
      ),
    );
  }
}

class NumberField extends StatefulWidget {
  const NumberField({
    required this.label,
    required this.value,
    required this.onChanged,
    super.key,
  });

  final String label;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  State<NumberField> createState() => _NumberFieldState();
}

class _NumberFieldState extends State<NumberField> {
  late final _text = TextEditingController(text: '${widget.value}');

  /// Typed numbers that have not come back as [NumberField.value] yet.
  final _typed = <int>{};

  @override
  void didUpdateWidget(NumberField old) {
    super.didUpdateWidget(old);
    if (widget.value == int.tryParse(_text.text)) return _typed.clear();
    if (widget.value == old.value) return;
    // Only a change from outside. Typing already shows its own value.
    if (!_typed.remove(widget.value)) _text.text = '${widget.value}';
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(
          child: Text(widget.label, style: const TextStyle(fontSize: 14)),
        ),
        const SizedBox(height: 4),
        Semantics(
          label: widget.label,
          child: TextFormField(
            controller: _text,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(isDense: true),
            onChanged: (raw) {
              final parsed = int.tryParse(raw);
              if (parsed == null || parsed < 0) return;
              _typed.add(parsed);
              widget.onChanged(parsed);
            },
          ),
        ),
      ],
    );
  }
}
