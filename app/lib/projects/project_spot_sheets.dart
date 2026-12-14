import 'package:flutter/material.dart';

import '../spots/shared_spot.dart';
import '../spots/shared_spots.dart';
import '../map/project_map.dart';
import 'project_controller.dart';

class SpotChoiceSheet extends StatelessWidget {
  const SpotChoiceSheet({
    super.key,
    required this.spots,
    required this.colourFor,
  });

  final List<SpotMarkerItem> spots;
  final int Function(String installationId) colourFor;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        const ListTile(title: Text('Choose a photo spot')),
        for (final selected in spots)
          ListTile(
            leading: Icon(
              Icons.circle,
              color: selected.isGray
                  ? const Color(0xFF777E78)
                  : Color(colourFor(selected.projectId)),
            ),
            title: Text(
              selected.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              selected.local != null || selected.isGray
                  ? '${selected.projectName} · ${selected.uploadLabel}'
                  : selected.projectName,
            ),
            onTap: () => Navigator.pop(context, selected),
          ),
      ],
    ),
  );
}

class ProjectSpotStatusSheet extends StatelessWidget {
  const ProjectSpotStatusSheet({
    super.key,
    required this.controller,
    required this.library,
  });

  final ProjectController controller;
  final SharedSpots? library;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, ?library]),
    builder: (context, _) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          const ListTile(
            title: Text('Projects on the map'),
            subtitle: Text(
              'Uncheck a project to hide its spots on the home map. Saved photos and uploads are unchanged.',
            ),
          ),
          if (controller.error case final error?)
            ListTile(
              title: Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          for (final project in controller.projects)
            ListTile(
              leading: Icon(
                Icons.circle,
                color: Color(controller.colourFor(project.installationId)),
              ),
              title: Text(project.name),
              subtitle: library == null
                  ? null
                  : Text(
                      library!.errorFor(project) ??
                          (library!.loadingFor(project)
                              ? 'Refreshing spots…'
                              : '${library!.spots.where((spot) => spotScope(spot.project) == spotScope(project)).length} shared spots'),
                    ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (library != null)
                    IconButton(
                      tooltip: 'Refresh ${project.name} spots',
                      onPressed: library!.loadingFor(project)
                          ? null
                          : () => library!.refreshProject(project),
                      icon: const Icon(Icons.refresh),
                    ),
                  Checkbox(
                    key: ValueKey('project-enabled-${project.installationId}'),
                    value: controller.isEnabled(project),
                    onChanged: controller.busy
                        ? null
                        : (enabled) =>
                              controller.setEnabled(project, enabled ?? false),
                  ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}
