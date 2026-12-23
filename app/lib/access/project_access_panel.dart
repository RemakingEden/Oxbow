import 'dart:async';

import 'package:flutter/material.dart';

import '../projects/project.dart';
import '../community/blocked_users.dart';
import '../community/community_scope.dart';
import '../community/hidden_photos.dart';
import '../community/reports.dart';
import 'administrator_password.dart';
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
    this.authenticate = authenticateAdministrator,
  });
  final Project project;
  final ProjectAccessApi api;
  final AdministratorSecrets secrets;
  final VoidCallback? onPrepareLocalSpot;
  final Future<bool> Function(String) authenticate;
  @override
  State<ProjectAccessPanel> createState() => _ProjectAccessPanelState();
}

class _ProjectAccessPanelState extends State<ProjectAccessPanel>
    with WidgetsBindingObserver {
  final _secret = TextEditingController();
  late ProjectAccessController _controller;
  String? _visiblePassword;
  Timer? _expiry;
  bool _authenticating = false;
  int _generation = 0;
  Completer<void>? _resume;
  Future<void>? _verification;

  void _conceal() {
    _expiry?.cancel();
    _visiblePassword = null;
  }

  void _invalidate() {
    _generation++;
    _authenticating = false;
    _conceal();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) _invalidate();
  }

  Future<void> _passwordAction({required bool copy}) async {
    if (_authenticating || _controller.access?.isAdministrator != true) return;
    if (!copy && _visiblePassword != null) {
      setState(_conceal);
      return;
    }
    final generation = _generation;
    setState(() => _authenticating = true);
    bool current() =>
        mounted &&
        generation == _generation &&
        ModalRoute.of(context)?.isCurrent == true;
    bool verified() =>
        current() &&
        _resume == null &&
        _controller.access?.isAdministrator == true &&
        _controller.hasSavedSecret;
    try {
      // Copy the currently displayed value without restarting the reveal timer.
      var password = _visiblePassword;
      if (password == null) {
        final approved = await widget.authenticate(
          copy
              ? 'Verify your identity to copy the administrator password.'
              : 'Verify your identity to show the administrator password.',
        );
        if (!approved || !current()) return;
        // A system PIN prompt can briefly put the app in the background.
        // Wait for the existing access recheck before reading the saved password.
        await _resume?.future.timeout(const Duration(seconds: 5));
        await _verification;
        if (!verified()) return;
        password = await widget.secrets.read(widget.project);
      }
      if (!verified()) return;
      if (password == null) throw StateError('Password unavailable');
      if (copy) {
        if (!await copyAdministratorPassword(password)) {
          throw StateError('Copy failed');
        }
        if (mounted && verified()) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Administrator password copied.')),
          );
        }
      } else {
        setState(() => _visiblePassword = password);
        _expiry = Timer(const Duration(seconds: 30), () {
          if (mounted) setState(_conceal);
        });
      }
    } catch (_) {
      if (mounted && current()) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not access the password. Check your device screen lock and try again.',
            ),
          ),
        );
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _authenticating = false);
      }
    }
  }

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
      _invalidate();
      _controller.dispose();
      _secret.clear();
      _bind();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // A busy controller queues another check on the current operation.
      // Keep waiting for that operation, even if refresh itself returns early.
      if (_controller.busy) {
        unawaited(_controller.refresh());
      } else {
        _verification = _controller.refresh();
      }
      _resume?.complete();
      _resume = null;
    } else {
      _resume ??= Completer<void>();
      if (_visiblePassword != null) setState(_conceal);
    }
  }

  Future<void> _unlock() async {
    final candidate = _secret.text;
    _secret.clear();
    await _controller.unlock(candidate);
  }

  @override
  void dispose() {
    _invalidate();
    _resume?.complete();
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
          : null;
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
                if (status != null)
                  Semantics(liveRegion: true, child: Text(status)),
                if (access != null)
                  Padding(
                    padding: EdgeInsets.only(top: status == null ? 0 : 4),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        access.canCreateSpots
                            ? access.isAdministrator
                                  ? 'You can create spots.'
                                  : 'Anyone can create spots.'
                            : 'Only administrators can create spots.',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                if (access?.isAdministrator == true &&
                    _controller.hasSavedSecret)
                  AdministratorPassword(
                    password: _visiblePassword,
                    onToggle: _authenticating
                        ? null
                        : () => _passwordAction(copy: false),
                    onCopy: _authenticating
                        ? null
                        : () => _passwordAction(copy: true),
                  )
                else
                  TextField(
                    controller: _secret,
                    enabled: !_controller.busy,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    decoration: const InputDecoration(
                      labelText: 'Administrator password',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: _controller.busy ? null : (_) => _unlock(),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (access?.isAdministrator != true)
                      FilledButton(
                        onPressed: _controller.busy ? null : _unlock,
                        child: const Text('Unlock'),
                      ),
                    if (_controller.hasSavedSecret)
                      TextButton(
                        onPressed: _controller.busy || _authenticating
                            ? null
                            : () {
                                _invalidate();
                                _controller.forget();
                              },
                        child: const Text('Forget administrator access'),
                      ),
                  ],
                ),
                if (widget.onPrepareLocalSpot != null &&
                    !_controller.busy &&
                    access == null &&
                    _controller.hasSavedSecret) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'The original is saved on this phone first. Creation permission is checked again on upload.',
                  ),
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
                  subtitle: const Text('Manage what you see on this device'),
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
                    subtitle: const Text('Review photos reported by users'),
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
                    subtitle: const Text('Review and lift upload blocks'),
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
