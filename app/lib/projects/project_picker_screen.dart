import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../access/project_settings_screen.dart';
import '../captures/capture_library.dart';
import '../access/administrator_secrets.dart';
import '../access/project_access_api.dart';
import '../community/community_scope.dart';
import '../community/contributor_ids.dart';
import 'project.dart';
import 'project_address.dart';
import 'project_colours.dart';
import 'project_controller.dart';

class ProjectPickerScreen extends StatefulWidget {
  const ProjectPickerScreen({
    super.key,
    required this.controller,
    required this.accessApi,
    required this.administratorSecrets,
    required this.captureLibrary,
  });
  final ProjectController controller;
  final ProjectAccessApi accessApi;
  final AdministratorSecrets administratorSecrets;
  final CaptureLibrary captureLibrary;
  @override
  State<ProjectPickerScreen> createState() => _ProjectPickerScreenState();
}

class _ProjectPickerScreenState extends State<ProjectPickerScreen> {
  static final _privacyPolicyUrl = Uri.parse(
    'https://github.com/RemakingEden/Oxbow/blob/main/PRIVACY.md',
  );
  final _url = TextEditingController();
  bool _allowInsecureHttp = false;
  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _openPrivacyPolicy() async {
    try {
      if (await launchUrl(
        _privacyPolicyUrl,
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } catch (_) {
      // The browser can be unavailable or fail to open the link.
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Could not open the privacy policy.')),
    );
  }

  Future<void> _join() async {
    await widget.controller.connect(
      _url.text,
      confirm: _confirm,
      allowInsecureHttp: _allowInsecureHttp,
    );
    if (!mounted || widget.controller.error != null) return;
    final address = _url.text.trim().replaceFirst(RegExp(r'/+$'), '');
    if (widget.controller.projects.any(
      (project) => project.baseUrl == address,
    )) {
      setState(() => _allowInsecureHttp = false);
    }
  }

  Future<bool> _confirm(ConnectionChange change) async {
    if (!mounted) return false;
    final identity = change == ConnectionChange.identity;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(
              identity ? 'Project identity changed' : 'Project address changed',
            ),
            content: Text(
              identity
                  ? 'This address now belongs to a different project. Replace the saved connection?'
                  : 'This project is already saved at another address. Update its saved address?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(identity ? 'Replace connection' : 'Update address'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _remove(Project project) async {
    if (widget.controller.busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Remove ${project.name} from this phone?'),
        content: const Text(
          'The project will disappear from your map. Saved photos stay on this phone, and pending uploads pause until you join it again. Nothing is deleted from the project server.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove project'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    String? savedSecret;
    try {
      savedSecret = await widget.administratorSecrets.read(project);
      await widget.administratorSecrets.delete(project);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not remove saved access. Try again.'),
          ),
        );
      }
      return;
    }
    final removed = await widget.controller.remove(project);
    if (removed || savedSecret == null) return;
    try {
      await widget.administratorSecrets.write(project, savedSecret);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Project is still connected, but saved access could not be restored. Sign in again.',
            ),
          ),
        );
      }
    }
  }

  Widget _projectCard(Project project) {
    final controller = widget.controller;
    final status = controller.statusFor(project);
    final statusText = switch (status) {
      ProjectConnectionStatus.unchecked => 'Not checked',
      ProjectConnectionStatus.checking => 'Checking…',
      ProjectConnectionStatus.available => 'Available',
      ProjectConnectionStatus.unavailable => 'Unavailable',
    };
    final colour = controller.colourFor(project.installationId);
    final error = controller.errorFor(project);
    return Card(
      key: ValueKey('project-${project.installationId}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Semantics(
                    label: 'Project colour: ${ProjectColours.name(colour)}',
                    child: CircleAvatar(
                      key: ValueKey('project-colour-${project.installationId}'),
                      radius: 9,
                      backgroundColor: Color(colour),
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        project.name,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        statusText,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh ${project.name}',
                  onPressed: status == ProjectConnectionStatus.checking
                      ? null
                      : () => controller.refreshProject(project),
                  icon: const Icon(Icons.refresh),
                ),
                IconButton(
                  tooltip: 'Remove ${project.name}',
                  onPressed: controller.busy ? null : () => _remove(project),
                  icon: const Icon(Icons.delete_outline),
                ),
                IconButton(
                  key: ValueKey('project-settings-${project.installationId}'),
                  tooltip: 'Settings for ${project.name}',
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => ProjectSettingsScreen(
                        project: project,
                        api: widget.accessApi,
                        secrets: widget.administratorSecrets,
                        captureLibrary: widget.captureLibrary,
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.settings_outlined),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ProjectAddress(project: project),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        error,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      return Scaffold(
        appBar: AppBar(
          title: const Text('Projects'),
          actions: [
            IconButton(
              tooltip: 'Refresh projects',
              onPressed: controller.refreshAll,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  const Text(
                    'Connected projects can be shown or hidden on the home map.',
                  ),
                  Wrap(
                    spacing: 24,
                    children: [
                      TextButton.icon(
                        style: TextButton.styleFrom(padding: EdgeInsets.zero),
                        iconAlignment: IconAlignment.end,
                        onPressed: _openPrivacyPolicy,
                        icon: const Icon(Icons.open_in_new),
                        label: const Text('Privacy policy'),
                      ),
                      if (controller.projects.isNotEmpty &&
                          CommunityScope.maybeOf(context) != null)
                        ContributorIds(projects: controller.projects.toList()),
                    ],
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    key: const ValueKey('project-url'),
                    controller: _url,
                    enabled: !controller.busy,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    textInputAction: TextInputAction.go,
                    decoration: const InputDecoration(
                      labelText: 'Project URL',
                      hintText: 'https://project.example.org',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: controller.busy ? null : (_) => _join(),
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile.adaptive(
                    key: const ValueKey('allow-insecure-http'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Allow insecure HTTP'),
                    subtitle: const Text(
                      'HTTP sends photos and administrator access without encryption. Use only with a project you trust.',
                    ),
                    value: _allowInsecureHttp,
                    onChanged: controller.busy
                        ? null
                        : (value) => setState(() => _allowInsecureHttp = value),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: controller.busy ? null : _join,
                    child: const Text('Join project'),
                  ),
                  if (controller.busy)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: LinearProgressIndicator(),
                    ),
                  if (controller.error case final error?)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          error,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                  if (controller.projects.isEmpty)
                    const Text('No projects added yet.'),
                  for (final project in controller.projects)
                    _projectCard(project),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
