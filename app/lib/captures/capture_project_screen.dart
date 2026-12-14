import 'package:flutter/material.dart';

import 'capture_library.dart';
import 'capture_record.dart';
import 'capture_screen.dart';
import 'spot_creation_access.dart';
import '../spots/shared_spot.dart';

class CaptureProjectScreen extends StatelessWidget {
  const CaptureProjectScreen({
    super.key,
    required this.creationAccess,
    required this.library,
    this.spots = const [],
    this.onSpotCreated,
  });
  final SpotCreationAccess creationAccess;
  final CaptureLibrary library;
  final List<ScopedSpot> spots;
  final ValueChanged<CaptureRecord>? onSpotCreated;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Choose a project')),
    body: SafeArea(
      child: AnimatedBuilder(
        animation: Listenable.merge([library, creationAccess]),
        builder: (context, _) {
          if (!library.ready) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(library.error ?? 'Opening capture storage…'),
                    if (library.loading)
                      const CircularProgressIndicator()
                    else
                      TextButton(
                        onPressed: library.open,
                        child: const Text('Retry capture storage'),
                      ),
                  ],
                ),
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                'Choose where this new spot belongs. The original photograph will be saved on this phone.',
              ),
              if (creationAccess.projects.isEmpty)
                const Text('Add a project using Projects first.'),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('Administrator access is managed in Projects.'),
              ),
              if (creationAccess.hasReadError)
                const Text(
                  'Could not read saved administrator access. Check access in Projects.',
                ),
              for (final project in creationAccess.projects)
                Card(
                  child: ListTile(
                    enabled: creationAccess.canCreate(project),
                    title: Text(
                      project.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${project.baseUrl}\n${creationAccess.canCreate(project)
                          ? project.allowVisitorSpotCreation
                                ? 'Visitor creation allowed'
                                : 'Saved administrator access'
                          : 'Administrator access required'}',
                    ),
                    isThreeLine: true,
                    trailing: Icon(
                      creationAccess.canCreate(project)
                          ? Icons.chevron_right
                          : Icons.lock_outline,
                    ),
                    onTap: creationAccess.canCreate(project)
                        ? () {
                            if (!creationAccess.canCreate(project)) return;
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => CaptureScreen(
                                  project: project,
                                  library: library,
                                  spots: spots,
                                  onSpotCreated: onSpotCreated,
                                ),
                              ),
                            );
                          }
                        : null,
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}
