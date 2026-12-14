import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';

import '../access/administrator_secrets.dart';
import '../access/project_access_api.dart';
import '../map/project_map.dart';
import '../captures/capture_library.dart';
import '../captures/capture_record.dart';
import '../captures/capture_upload.dart';
import '../captures/spot_creation_access.dart';
import '../captures/capture_project_screen.dart';
import '../captures/saved_captures_screen.dart';
import 'project_controller.dart';
import 'project.dart';
import 'project_picker_screen.dart';
import 'project_spot_sheets.dart';
import '../spots/shared_spot.dart';
import '../spots/shared_spots.dart';
import '../spots/spot_detail_screen.dart';

List<LocalSpotMarker> localSpotMarkersForProjects(
  List<CaptureRecord> records,
  List<Project> projects,
) => [
  for (final record in records)
    if (!record.isCorrupt &&
        record.state == CaptureState.complete &&
        record.upload?.state != UploadState.uploaded &&
        record.upload?.cancelled != true &&
        record.intent != null &&
        !record.intent!.isRepeat &&
        record.intent!.spotLatitude != null &&
        record.intent!.spotLongitude != null &&
        projects.any(
          (project) =>
              project.installationId == record.intent!.projectId &&
              project.baseUrl == record.intent!.baseUrl,
        ))
      LocalSpotMarker(
        captureId: record.id,
        spotId: record.intent!.spotId,
        projectId: record.intent!.projectId,
        projectName: record.intent!.projectName,
        baseUrl: record.intent!.baseUrl,
        name: record.intent!.spotName,
        latitude: record.intent!.spotLatitude!,
        longitude: record.intent!.spotLongitude!,
        uploadFailed: record.upload?.state == UploadState.failed,
      ),
];

Set<String> spotKeysWithFailedUploads(List<CaptureRecord> records) => {
  for (final record in records)
    if (record.state == CaptureState.complete &&
        record.upload?.state == UploadState.failed &&
        record.upload?.cancelled != true &&
        record.intent != null)
      '${record.intent!.projectId}|${record.intent!.baseUrl}|${record.intent!.spotId}',
};

List<CaptureRecord> capturesNeedingAttention(List<CaptureRecord> records) => [
  for (final record in records)
    if (record.isCorrupt ||
        record.state == CaptureState.attention ||
        record.state == CaptureState.recovered)
      record,
];

class ProjectScreen extends StatefulWidget {
  const ProjectScreen({
    super.key,
    required this.controller,
    required this.accessApi,
    required this.administratorSecrets,
    required this.captureLibrary,
    this.createTileProvider,
    this.sharedSpots,
  });
  final SharedSpots? sharedSpots;
  final ProjectController controller;
  final ProjectAccessApi accessApi;
  final AdministratorSecrets administratorSecrets;
  final CaptureLibrary captureLibrary;
  final TileProvider Function()? createTileProvider;

  @override
  State<ProjectScreen> createState() => _ProjectScreenState();
}

class _ProjectScreenState extends State<ProjectScreen>
    with WidgetsBindingObserver {
  late SpotCreationAccess _creationAccess;
  String? _focusedLocalSpotId;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bind();
  }

  void _bind() {
    _creationAccess = SpotCreationAccess(widget.administratorSecrets);
    widget.controller.addListener(_projectsChanged);
    _projectsChanged();
  }

  void _projectsChanged() {
    _creationAccess.updateProjects(widget.controller.projects);
    widget.sharedSpots?.updateProjects(widget.controller.projects);
    unawaited(_refreshRemoved());
  }

  Future<void> _refreshRemoved() async {
    final library = widget.sharedSpots;
    if (library == null) return;
    await Future.wait(
      widget.controller.projects.map((project) async {
        try {
          final secret = await widget.administratorSecrets.read(project);
          if (secret == null) {
            library.clearRemoved(project);
            return;
          }
          final access = await widget.accessApi.check(project, secret: secret);
          if (!access.isAdministrator) {
            library.clearRemoved(project);
            return;
          }
          await library.refreshRemoved(project, secret);
        } catch (_) {
          library.clearRemoved(project);
        }
      }),
    );
  }

  @override
  void didUpdateWidget(ProjectScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sharedSpots != widget.sharedSpots) _projectsChanged();
    if (oldWidget.controller != widget.controller ||
        oldWidget.administratorSecrets != widget.administratorSecrets) {
      oldWidget.controller.removeListener(_projectsChanged);
      _creationAccess.dispose();
      _bind();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _creationAccess.refresh();
      widget.sharedSpots?.refreshAll();
      unawaited(_refreshRemoved());
    }
  }

  Future<void> _refreshAll() async {
    await Future.wait([
      widget.controller.refreshAll(),
      widget.sharedSpots?.refreshAll() ?? Future<void>.value(),
      _refreshRemoved(),
    ]);
  }

  Future<void> _selectSpots(List<SpotMarkerItem> spots) async {
    if (spots.isEmpty) return;
    final selected = spots.length == 1
        ? spots.single
        : await showModalBottomSheet<SpotMarkerItem>(
            context: context,
            builder: (context) => SpotChoiceSheet(
              spots: spots,
              colourFor: widget.controller.colourFor,
            ),
          );
    if (!mounted || selected == null) return;
    if (selected.local case final local?) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => CaptureDetailScreen(
            library: widget.captureLibrary,
            id: local.captureId,
          ),
        ),
      );
      return;
    }
    final shared = selected.shared!;
    if (widget.sharedSpots == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SpotDetailScreen(
          library: widget.sharedSpots!,
          accessApi: widget.accessApi,
          administratorSecrets: widget.administratorSecrets,
          captureLibrary: widget.captureLibrary,
          selected: shared,
          colour: widget.controller.colourFor(shared.project.installationId),
        ),
      ),
    );
  }

  void _projectSpotStatus() {
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => ProjectSpotStatusSheet(
        controller: widget.controller,
        library: widget.sharedSpots,
      ),
    );
  }

  List<ScopedSpot> _visibleSharedSpots() => [
    for (final spot in widget.sharedSpots?.spots ?? const <ScopedSpot>[])
      if (!(widget.sharedSpots?.removedSpots.any(
            (removed) => removed.key == spot.key,
          ) ??
          false))
        spot,
    ...?widget.sharedSpots?.removedSpots,
  ].where((spot) => widget.controller.isEnabled(spot.project)).toList();

  String _sharedSpotSummary(SharedSpots? library) {
    final projects = widget.controller.enabledProjects;
    final total = widget.controller.projects.length;
    final enabledSummary = projects.length == total
        ? 'All $total projects enabled'
        : '${projects.length} of $total projects enabled';
    if (library == null) return enabledSummary;
    final projectsNeedingAttention = projects
        .where((project) => library.errorFor(project) != null)
        .length;
    if (projectsNeedingAttention > 0) {
      final attentionSummary = projectsNeedingAttention == 1
          ? '1 project needs attention'
          : '$projectsNeedingAttention projects need attention';
      return '$enabledSummary · $attentionSummary';
    }
    if (projects.any(library.loadingFor) || library.opening) {
      return '$enabledSummary · Refreshing spots…';
    }
    return enabledSummary;
  }

  void _newSpot() {
    if (!_creationAccess.canCreateAnywhere) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CaptureProjectScreen(
          creationAccess: _creationAccess,
          library: widget.captureLibrary,
          spots: widget.sharedSpots?.spots ?? const [],
          onSpotCreated: _spotCreated,
        ),
      ),
    );
  }

  void _spotCreated(CaptureRecord record) {
    if (mounted) setState(() => _focusedLocalSpotId = record.id);
  }

  Future<void> _openAttentionCaptures() async {
    final records = capturesNeedingAttention(
      widget.captureLibrary.repository?.records ?? const [],
    );
    if (records.isEmpty) return;
    final id = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final record in records)
              ListTile(
                title: Text(record.intent?.spotName ?? 'Recovered photograph'),
                subtitle: const Text('Saved photograph needs attention'),
                onTap: () => Navigator.of(sheetContext).pop(record.id),
              ),
          ],
        ),
      ),
    );
    if (!mounted || id == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CaptureDetailScreen(
          library: widget.captureLibrary,
          id: id,
          spots: widget.sharedSpots?.spots ?? const [],
          projects: widget.controller.projects,
          onSpotCreated: _spotCreated,
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_projectsChanged);
    _creationAccess.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([
      widget.controller,
      _creationAccess,
      widget.captureLibrary,
      if (widget.sharedSpots != null) widget.sharedSpots!,
    ]),
    builder: (context, map) => Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Oxbow', style: TextStyle(fontWeight: FontWeight.w700)),
            Text(
              'Same place, different time.',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w400),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh projects',
            onPressed: _refreshAll,
            icon: const Icon(Icons.refresh),
          ),
          TextButton.icon(
            key: const ValueKey('projects-picker'),
            onPressed: () => Navigator.of(context)
                .push<void>(
                  MaterialPageRoute(
                    builder: (_) => ProjectPickerScreen(
                      controller: widget.controller,
                      accessApi: widget.accessApi,
                      administratorSecrets: widget.administratorSecrets,
                      captureLibrary: widget.captureLibrary,
                    ),
                  ),
                )
                .then((_) => _refreshRemoved()),
            icon: const Icon(Icons.layers_outlined),
            label: Text('Projects (${widget.controller.projects.length})'),
          ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: Stack(
          children: [
            Positioned.fill(
              child: ProjectMap(
                createTileProvider: widget.createTileProvider,
                location: widget.captureLibrary.location,
                spots: _visibleSharedSpots(),
                removedSpotKeys:
                    widget.sharedSpots?.removedSpots
                        .map((spot) => spot.key)
                        .toSet() ??
                    const {},
                localSpots: localSpotMarkersForProjects(
                  widget.captureLibrary.repository?.records ?? const [],
                  widget.controller.enabledProjects,
                ),
                failedSpotKeys: spotKeysWithFailedUploads(
                  widget.captureLibrary.repository?.records ?? const [],
                ),
                focusedLocalSpotId: _focusedLocalSpotId,
                controlsBottomInset:
                    MediaQuery.paddingOf(context).bottom +
                    (_creationAccess.canCreateAnywhere ? 68 : 0),
                onSelectLocalSpot: (id) => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => CaptureDetailScreen(
                      library: widget.captureLibrary,
                      id: id,
                    ),
                  ),
                ),
                colourFor: widget.controller.colourFor,
                onSelectGroup: _selectSpots,
              ),
            ),
            if (_creationAccess.canCreateAnywhere)
              Positioned(
                bottom: MediaQuery.paddingOf(context).bottom + 8,
                right: 12,
                child: FloatingActionButton.extended(
                  heroTag: null,
                  onPressed: _newSpot,
                  icon: const Icon(Icons.add_a_photo_outlined),
                  label: const Text('New spot'),
                ),
              ),
            Positioned(
              top: 12,
              left: 12,
              right: 12,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.sharedSpots == null
                            ? 'Your saved photographs'
                            : '${_visibleSharedSpots().length} shared spots',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (capturesNeedingAttention(
                        widget.captureLibrary.repository?.records ?? const [],
                      ).isNotEmpty)
                        TextButton.icon(
                          onPressed: _openAttentionCaptures,
                          icon: const Icon(Icons.warning_amber_outlined),
                          label: const Text('Saved photos need attention'),
                        ),
                      if (widget.controller.projects.isEmpty)
                        const Text(
                          'Add a project using Projects to get started.',
                        )
                      else ...[
                        TextButton(
                          key: const ValueKey('project-status-picker'),
                          onPressed: _projectSpotStatus,
                          child: Text(_sharedSpotSummary(widget.sharedSpots)),
                        ),
                        if (widget.sharedSpots?.error case final error?) ...[
                          Text(error),
                          TextButton(
                            onPressed: widget.sharedSpots!.refreshAll,
                            child: const Text('Retry spots'),
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
