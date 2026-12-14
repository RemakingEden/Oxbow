import 'package:flutter/material.dart';

import '../projects/project.dart';
import '../projects/project_address.dart';
import '../captures/capture_library.dart';
import '../captures/capture_screen.dart';
import 'administrator_secrets.dart';
import 'project_access_api.dart';
import 'project_access_panel.dart';

class AdministratorScreen extends StatelessWidget {
  const AdministratorScreen({
    super.key,
    required this.project,
    required this.api,
    required this.secrets,
    this.captureLibrary,
  });

  final Project project;
  final ProjectAccessApi api;
  final AdministratorSecrets secrets;
  final CaptureLibrary? captureLibrary;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Administrator access')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                project.name,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              ProjectAddress(project: project),
              const SizedBox(height: 16),
              ProjectAccessPanel(
                project: project,
                api: api,
                secrets: secrets,
                onPrepareLocalSpot: captureLibrary == null
                    ? null
                    : () async {
                        await captureLibrary!.open();
                        if (!context.mounted) return;
                        if (!captureLibrary!.ready) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                captureLibrary!.error ?? 'Could not open capture storage. Try again.',
                              ),
                            ),
                          );
                          return;
                        }
                        await Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => CaptureScreen(
                              project: project,
                              library: captureLibrary!,
                            ),
                          ),
                        );
                      },
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
