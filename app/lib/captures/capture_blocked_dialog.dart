import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../community/community_scope.dart';
import '../community/contributor_ids.dart';
import '../projects/project.dart';
import 'capture_upload.dart';

Uri blockedSupportEmail(String projectName, String? id) {
  final body = [
    'Please review the photo block for this installation.',
    'Project: $projectName',
    if (id != null) 'Contributor ID: $id',
  ].join('\n');
  return Uri(
    scheme: 'mailto',
    path: supportEmail,
    query: 'subject=Oxbow%20photo%20block&body=${Uri.encodeComponent(body)}',
  );
}

Future<void> showCaptureBlockedDialog(BuildContext context, Project project) =>
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('Photos blocked for this project'),
        content: CaptureBlockedMessage(
          project.name,
          project.baseUrl,
          project.installationId,
          showContributorId: false,
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('OK'),
          ),
        ],
      ),
    );

class CaptureBlockedMessage extends StatelessWidget {
  const CaptureBlockedMessage(
    this.name,
    this.baseUrl,
    this.installationId, {
    this.showContributorId = true,
    super.key,
  });
  final String name;
  final String baseUrl;
  final String installationId;
  final bool showContributorId;

  Future<void> _email(BuildContext context, String? id) async {
    try {
      if (await launchUrl(
        blockedSupportEmail(name, id),
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } catch (_) {
      // A device may not have an email app.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not open email. Copy your ID from Projects → Contributor IDs and email $supportEmail.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final id = CommunityScope.maybeOf(context)?.community
        .contributorId(baseUrl, installationId);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(blockedExplanation),
        const SizedBox(height: 12),
        if (showContributorId && id != null) ...[
          const Text('Your contributor ID'),
          ContributorIdRow(id),
        ],
        const Text('For help, email'),
        TextButton(
          style: TextButton.styleFrom(padding: EdgeInsets.zero),
          onPressed: () => _email(context, id),
          child: const Text(supportEmail),
        ),
      ],
    );
  }
}
