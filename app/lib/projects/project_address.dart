import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'project.dart';

class ProjectAddress extends StatelessWidget {
  const ProjectAddress({super.key, required this.project});

  final Project project;

  Future<void> _copy(BuildContext context) async {
    try {
      await Clipboard.setData(ClipboardData(text: project.baseUrl));
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Project address copied')));
    } on Exception {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not copy project address.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Flexible(child: Text(project.baseUrl)),
      IconButton(
        tooltip: 'Copy project address for ${project.name}',
        onPressed: () => _copy(context),
        icon: const Icon(Icons.copy_outlined, size: 18),
      ),
    ],
  );
}
