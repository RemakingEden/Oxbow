import 'package:flutter/material.dart';

class ModerationPage extends StatelessWidget {
  const ModerationPage({
    super.key,
    required this.title,
    required this.description,
    required this.children,
    this.actions,
  });

  final String title;
  final String description;
  final List<Widget> children;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title), actions: actions),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [ModerationDescription(description), ...children],
          ),
        ),
      ),
    ),
  );
}

class ModerationDescription extends StatelessWidget {
  const ModerationDescription(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}

class ModerationNotice extends StatelessWidget {
  const ModerationNotice(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
    ),
  );
}

String userLabel(String id) =>
    'User ${id.length <= 8 ? id : '${id.substring(0, 8)}…'}';

class ModerationUserCard extends StatelessWidget {
  const ModerationUserCard({
    super.key,
    required this.id,
    required this.action,
    required this.onPressed,
  });
  final String id;
  final String action;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text(userLabel(id), style: Theme.of(context).textTheme.titleSmall),
          TextButton(onPressed: onPressed, child: Text(action)),
        ],
      ),
    ),
  );
}
