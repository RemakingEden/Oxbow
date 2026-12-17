import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../access/administrator_secrets.dart';
import '../projects/project.dart';
import 'moderation_page.dart';
import 'community_scope.dart';
import 'photo_report.dart';
import 'report_service.dart';

Future<bool> _confirm(
  BuildContext context,
  String title,
  String message,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

enum _PhotoAction {
  report('Report photo'),
  hide('Hide photo'),
  reportContributor('Report contributor'),
  hideUser('Hide user');

  const _PhotoAction(this.label);
  final String label;
}

class PhotoMenu extends StatelessWidget {
  const PhotoMenu(
    this.project,
    this.id,
    this.author,
    this.refresh, {
    this.enabled = true,
    super.key,
  });
  final Project project;
  final String id;
  final String? author;
  final VoidCallback refresh;
  final bool enabled;

  Future<void> _act(BuildContext context, _PhotoAction action) async {
    final scope = CommunityScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    String result;
    try {
      if (action == _PhotoAction.report) {
        final reason = await showDialog<ReportReason>(
          context: context,
          builder: (c) => SimpleDialog(
            title: const Text('Report photo'),
            children: [
              for (final reason in ReportReason.values)
                if (reason != ReportReason.contributor)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(c, reason),
                    child: Text(reason.label),
                  ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(c),
                child: const Text('Cancel'),
              ),
            ],
          ),
        );
        if (reason == null) return;
        if (!context.mounted) return;
        await scope.spots.reportPhoto(project, id, reason);
        result = 'Photo reported to the project administrator.';
      } else if (action == _PhotoAction.reportContributor) {
        if (!await _confirm(
          context,
          'Report contributor?',
          'Send this photo to the project administrator as evidence of abuse.',
          'Report',
        )) {
          return;
        }
        if (!context.mounted) return;
        await scope.spots.reportPhoto(project, id, ReportReason.contributor);
        result = 'Contributor reported.';
      } else {
        final hideUser = action == _PhotoAction.hideUser;
        if (hideUser &&
            !await _confirm(
              context,
              'Hide user?',
              'Hide this user’s photos in this project on this device. You can show them again in Hidden photos.',
              'Hide',
            )) {
          return;
        }
        if (!context.mounted) return;
        await scope.community.hide(project, id, hideUser ? author : null);
        if (context.mounted) refresh();
        result = hideUser ? 'User hidden.' : 'Photo hidden.';
      }
    } catch (_) {
      result = 'Could not complete this action. Check your connection and that the project supports reporting.';
    }
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(result)));
    }
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<_PhotoAction>(
    key: ValueKey((project.baseUrl, project.installationId, id, author)),
    tooltip: 'Photo options',
    enabled: enabled,
    icon: Icon(Icons.more_vert, color: IconTheme.of(context).color),
    onSelected: (value) => _act(context, value),
    itemBuilder: (menuContext) {
      final ownPhoto = CommunityScope.of(menuContext).community
          .ownsPhoto(project, id, author);
      return [
        for (final action in [
          if (!ownPhoto) _PhotoAction.report,
          _PhotoAction.hide,
          if (!ownPhoto && author != null) ...[
            _PhotoAction.reportContributor,
            _PhotoAction.hideUser,
          ],
        ])
          PopupMenuItem(value: action, child: Text(action.label)),
      ];
    },
  );
}

class ReportQueue extends StatelessWidget {
  const ReportQueue(this.project, this.secrets, {super.key});
  final Project project;
  final AdministratorSecrets secrets;
  @override
  Widget build(BuildContext context) {
    final spots = CommunityScope.of(context).spots;
    return _QueueView(
      key: ValueKey((project, spots, secrets)),
      service: spots.reportQueue(project, secrets),
    );
  }
}

class _QueueView extends StatefulWidget {
  const _QueueView({required super.key, required this.service});
  final ReportService service;
  @override
  State<_QueueView> createState() => _QueueViewState();
}

class _QueueViewState extends State<_QueueView> {
  late Future<List<PhotoReport>> reports = widget.service.load();
  bool busy = false;

  void _reload() => setState(() {
    reports = widget.service.load();
  });
  Future<void> _resolve(PhotoReport row, ReportAction action) async {
    if (busy) return;
    final warning = switch (action) {
      ReportAction.dismiss => null,
      ReportAction.blockUploads => 'This user will no longer be able to upload photos to this project. The report will stay open.',
      ReportAction.removeSpot => 'This is the first photo of the spot. Removing the spot hides its entire timeline and schedules it for deletion.',
      ReportAction.deletePhoto =>
        'This permanently deletes the reported photo.',
    };
    if (warning != null &&
        !await _confirm(context, '${action.label}?', warning, action.label)) {
      return;
    }
    if (!mounted || busy) return;
    setState(() => busy = true);
    try {
      await widget.service.resolve(row, action);
      if (mounted) _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Action failed. Refresh and check your access.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<PhotoReport>>(
    future: reports,
    builder: (context, snapshot) {
      final rows = snapshot.data;
      return ModerationPage(
        title: 'Reported photos',
        description: 'Review photos reported in this project. Dismissing a report leaves the photo visible.',
        actions: [
          IconButton(
            onPressed: busy ? null : _reload,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
          ),
        ],
        children: [
          if (snapshot.connectionState != ConnectionState.done)
            const LinearProgressIndicator()
          else if (rows == null)
            const ModerationNotice(
              'Could not load reported photos. Check your connection and administrator access, then refresh.',
            )
          else if (rows.isEmpty)
            const ModerationNotice('No reported photos')
          else
            for (final row in rows) _reportCard(context, row),
        ],
      );
    },
  );

  Widget _reportCard(BuildContext context, PhotoReport row) => Card(
    key: ObjectKey(row),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            row.reasons.map((reason) => reason.label).join(', '),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          _Preview(service: widget.service, report: row),
          const SizedBox(height: 8),
          const Divider(),
          Wrap(
            alignment: WrapAlignment.end,
            children: [
              for (final action in row.actions)
                TextButton(
                  style:
                      action == ReportAction.deletePhoto ||
                          action == ReportAction.removeSpot
                      ? TextButton.styleFrom(
                          foregroundColor: Theme.of(context).colorScheme.error,
                        )
                      : null,
                  onPressed: busy ? null : () => _resolve(row, action),
                  child: Text(action.label),
                ),
            ],
          ),
        ],
      ),
    ),
  );
}

class _Preview extends StatefulWidget {
  const _Preview({required this.service, required this.report});
  final ReportService service;
  final PhotoReport report;
  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  late final _image = widget.service.image(widget.report);

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _image,
    builder: (context, image) => SizedBox(
      height: image.hasError ? 72 : 220,
      child: image.hasData
          ? Image.memory(
              image.requireData,
              fit: BoxFit.contain,
              cacheWidth: 720,
              errorBuilder: (_, _, _) =>
                  const Center(child: Text('Preview unavailable')),
            )
          : Center(
              child: image.hasError
                  ? const Text('Preview unavailable')
                  : const CircularProgressIndicator(),
            ),
    ),
  );
}
