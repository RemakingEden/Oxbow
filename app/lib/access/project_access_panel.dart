import 'package:flutter/material.dart';

import '../projects/project.dart';
import '../community/blocked_users.dart';
import '../community/community_scope.dart';
import '../community/hidden_photos.dart';
import '../community/reports.dart';
import 'administrator_secrets.dart';
import 'project_access_api.dart';
import 'project_access_controller.dart';

class ProjectAccessPanel extends StatefulWidget {
  const ProjectAccessPanel({
    super.key,
    required this.project,
    required this.api,
    required this.secrets,
    this.onPrepareLocalSpot,
  });
  final Project project;
  final ProjectAccessApi api;
  final AdministratorSecrets secrets;
  final VoidCallback? onPrepareLocalSpot;
  @override
  State<ProjectAccessPanel> createState() => _ProjectAccessPanelState();
}

class _ProjectAccessPanelState extends State<ProjectAccessPanel>
    with WidgetsBindingObserver {
  final _secret = TextEditingController();
  late ProjectAccessController _controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bind();
  }

  void _bind() {
    _controller = ProjectAccessController(
      widget.project,
      widget.api,
      widget.secrets,
    );
    _controller.refresh();
  }

  @override
  void didUpdateWidget(ProjectAccessPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project.installationId != widget.project.installationId ||
        oldWidget.project.baseUrl != widget.project.baseUrl ||
        oldWidget.api != widget.api ||
        oldWidget.secrets != widget.secrets) {
      _controller.dispose();
      _secret.clear();
      _bind();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _controller.refresh();
  }

  Future<void> _unlock() async {
    final candidate = _secret.text;
    _secret.clear();
    await _controller.unlock(candidate);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    _secret.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, _) {
      final access = _controller.access;
      final status = access == null
          ? 'Access not verified'
          : access.isAdministrator
          ? 'Administrator access verified'
          : 'Visitor access';
      final credentials = Semantics(
        container: true,
        explicitChildNodes: true,
        child: Card(
          semanticContainer: false,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Administrator access',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Semantics(liveRegion: true, child: Text(status)),
                if (access != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      access.canCreateSpots
                          ? 'Spot creation permitted'
                          : 'Spot creation restricted to administrators',
                    ),
                  ),
                const SizedBox(height: 16),
                TextField(
                  controller: _secret,
                  enabled: !_controller.busy,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: const InputDecoration(
                    labelText: 'Administrator password',
                    helperText: 'Enter the password set during deployment',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: _controller.busy ? null : (_) => _unlock(),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: _controller.busy ? null : _unlock,
                      child: const Text('Unlock'),
                    ),
                    if (_controller.hasSavedSecret)
                      TextButton(
                        onPressed: _controller.busy ? null : _controller.forget,
                        child: const Text('Forget administrator access'),
                      ),
                  ],
                ),
                if (widget.onPrepareLocalSpot != null &&
                    !_controller.busy &&
                    (access?.isAdministrator == true ||
                        (access == null && _controller.hasSavedSecret))) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'The original is saved on this phone first. Creation permission is checked again on upload.',
                  ),
                  if (access == null)
                    const Text('Administrator access is currently unverified.'),
                  FilledButton(
                    onPressed: widget.onPrepareLocalSpot,
                    child: const Text('Prepare local spot'),
                  ),
                ],
                if (_controller.busy) const LinearProgressIndicator(),
                if (_controller.error case final error?)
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
              ],
            ),
          ),
        ),
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.visibility_off_outlined),
                  iconColor: Theme.of(context).colorScheme.primary,
                  title: const Text('Hidden photos'),
                  subtitle: const Text(
                    'Photos and users hidden on this device',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => HiddenPhotos(widget.project),
                    ),
                  ),
                ),
                if (access?.isAdministrator == true) ...[
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: const Icon(Icons.flag_outlined),
                    iconColor: Theme.of(context).colorScheme.primary,
                    title: const Text('Reported photos'),
                    subtitle: const Text('Review reports for this project'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            ReportQueue(widget.project, widget.secrets),
                      ),
                    ),
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: const Icon(Icons.person_off_outlined),
                    iconColor: Theme.of(context).colorScheme.primary,
                    title: const Text('Blocked users'),
                    subtitle: const Text(
                      'Users blocked from uploading to this project',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      final service = CommunityScope.of(context).spots
                          .reportQueue(widget.project, widget.secrets);
                      Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => BlockedUsers(service),
                        ),
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          credentials,
        ],
      );
    },
  );
}
