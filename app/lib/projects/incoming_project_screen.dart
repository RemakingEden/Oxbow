import 'package:flutter/material.dart';

import '../access/administrator_secrets.dart';
import '../access/project_access_api.dart';
import '../captures/capture_library.dart';
import '../spots/shared_spot.dart';
import '../spots/shared_spots.dart';
import '../spots/spot_detail_screen.dart';
import 'incoming_project_link.dart';
import 'project.dart';
import 'project_controller.dart';

class IncomingProjectScreen extends StatefulWidget {
  const IncomingProjectScreen({
    super.key,
    required this.link,
    required this.controller,
    required this.sharedSpots,
    required this.accessApi,
    required this.administratorSecrets,
    required this.captureLibrary,
    this.autoOpen = false,
  });

  final IncomingProjectLink link;
  final ProjectController controller;
  final SharedSpots sharedSpots;
  final ProjectAccessApi accessApi;
  final AdministratorSecrets administratorSecrets;
  final CaptureLibrary captureLibrary;
  final bool autoOpen;

  @override
  State<IncomingProjectScreen> createState() => _IncomingProjectScreenState();
}

class _IncomingProjectScreenState extends State<IncomingProjectScreen> {
  late Future<Project> _preview;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _preview = widget.autoOpen
        ? Future.value(
            widget.controller.projects.firstWhere(
              (project) => project.baseUrl == widget.link.projectUrl,
            ),
          )
        : widget.controller.preview(widget.link.projectUrl);
    if (widget.autoOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _confirm();
      });
    }
  }

  Future<bool> _confirmConnectionChange(ConnectionChange change) async {
    if (!mounted) return false;
    final identityChanged = change == ConnectionChange.identity;
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(
              identityChanged
                  ? 'Project identity changed'
                  : 'Project address changed',
            ),
            content: Text(
              identityChanged
                  ? 'This address now belongs to a different project. Replace the saved connection?'
                  : 'This project is already saved at another address. Update its saved address?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Update connection'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _confirm() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final alreadySaved = widget.controller.projects.any(
        (project) => project.baseUrl == widget.link.projectUrl,
      );
      if (!alreadySaved) {
        await widget.controller.connect(
          widget.link.projectUrl,
          confirm: _confirmConnectionChange,
        );
      }
      if (!mounted) return;
      final project = widget.controller.projects
          .where((saved) => saved.baseUrl == widget.link.projectUrl)
          .firstOrNull;
      if (project == null) {
        setState(
          () => _error = widget.controller.error ?? 'Project was not added.',
        );
        return;
      }
      if (!widget.controller.isEnabled(project)) {
        await widget.controller.setEnabled(project, true);
      }
      if (!mounted) return;
      final navigator = Navigator.of(context);
      final spotId = widget.link.spotId;
      if (spotId == null) {
        navigator.popUntil((route) => route.isFirst);
        return;
      }
      await widget.sharedSpots.updateProjects(widget.controller.projects);
      await widget.sharedSpots.refreshProject(project);
      if (!mounted) return;
      final selected = widget.sharedSpots.spots
          .where(
            (spot) =>
                spotScope(spot.project) == spotScope(project) &&
                spot.spot.spotId == spotId,
          )
          .firstOrNull;
      if (selected == null) {
        setState(
          () => _error = widget.sharedSpots.errorFor(project) ?? 'This photo spot is unavailable. You can open the project map instead.',
        );
        return;
      }
      navigator.popUntil((route) => route.isFirst);
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => SpotDetailScreen(
            library: widget.sharedSpots,
            accessApi: widget.accessApi,
            administratorSecrets: widget.administratorSecrets,
            captureLibrary: widget.captureLibrary,
            selected: selected,
            colour: widget.controller.colourFor(project.installationId),
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not open this project. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.autoOpen ? 'Opening project' : 'Add project'),
    ),
    body: SafeArea(
      child: FutureBuilder<Project>(
        future: _preview,
        builder: (context, snapshot) {
          final project = snapshot.data;
          if (project == null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: snapshot.hasError
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Could not load this project.'),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: () => setState(
                              () => _preview = widget.controller.preview(
                                widget.link.projectUrl,
                              ),
                            ),
                            child: const Text('Retry'),
                          ),
                        ],
                      )
                    : const CircularProgressIndicator(),
              ),
            );
          }
          if (widget.autoOpen && _error == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            project.name,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          SelectableText(
                            project.baseUrl,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (!widget.autoOpen) ...[
                    const SizedBox(height: 16),
                    const Text(
                      'Adding a project brings its photo spots into the app, where you can see how each place changes over time.',
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: _busy ? null : _confirm,
                    child: Text(
                      _busy
                          ? 'Opening…'
                          : widget.autoOpen
                          ? 'Retry'
                          : 'Confirm',
                    ),
                  ),
                  if (_error != null && widget.link.spotId != null)
                    TextButton(
                      onPressed: () =>
                          Navigator.of(context)
                              .popUntil((route) => route.isFirst),
                      child: const Text('Go to map'),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}
