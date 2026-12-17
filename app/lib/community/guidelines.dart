import 'package:flutter/material.dart';

import '../captures/capture_uploads.dart';
import 'community_scope.dart';

Future<bool> ensureGuidelinesAccepted(BuildContext context) async {
  final community = CommunityScope.maybeOf(context)?.community;
  if (community == null || community.guidelinesAccepted) return true;
  final agreed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Community guidelines'),
      scrollable: true,
      content: const Text(
        'Only share photos and descriptions relevant to the project. Respect privacy, get permission and only share material you have the right to use.\n\nNo harassment, hate, exploitation, sexual or violent content, illegal material or spam. Administrators can remove posts and block contributors.\n\nThe project receives a copy of your photo before you confirm publication. Some projects use automated screening. Published photos and spot locations may be public. A project-specific identifier lets people block contributions from this installation.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Accept and continue'),
        ),
      ],
    ),
  );
  if (agreed != true) return false;
  try {
    await community.acceptGuidelines();
    return true;
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save your choice. Please try again.'),
        ),
      );
    }
    return false;
  }
}

Future<void> retryCaptureUploads(
  BuildContext context,
  CaptureUploads uploads, {
  String? retryId,
}) async {
  if (!await ensureGuidelinesAccepted(context) || !context.mounted) return;
  await uploads.sync(retryId: retryId, force: retryId == null);
}
