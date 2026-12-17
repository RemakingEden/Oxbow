import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../projects/project.dart';
import 'community_scope.dart';

class ContributorIds extends StatelessWidget {
  const ContributorIds({super.key, required this.projects});
  final List<Project> projects;

  @override
  Widget build(BuildContext context) {
    final community = CommunityScope.of(context).community;
    return TextButton.icon(
      style: TextButton.styleFrom(padding: EdgeInsets.zero),
      iconAlignment: IconAlignment.end,
      icon: const Icon(Icons.badge_outlined),
      label: const Text('Contributor IDs'),
      onPressed: () => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('Your contributor IDs'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This installation has a different ID for each project.',
              ),
              for (final project in projects) ...[
                const Divider(height: 24),
                Text(
                  project.name,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(project.baseUrl),
                ContributorIdRow(
                  community.contributorId(
                    project.baseUrl,
                    project.installationId,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }
}

class ContributorIdRow extends StatelessWidget {
  const ContributorIdRow(this.id, {super.key});
  final String id;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(id, style: Theme.of(context).textTheme.bodySmall)),
      IconButton(
        tooltip: 'Copy contributor ID',
        icon: const Icon(Icons.copy_outlined),
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: id));
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Contributor ID copied.')),
            );
          }
        },
      ),
    ],
  );
}
