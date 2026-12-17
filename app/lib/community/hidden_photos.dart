import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../projects/project.dart';
import '../spots/fullscreen_photo_viewer.dart';
import '../spots/shared_spot.dart';
import 'community_scope.dart';

class HiddenPhotos extends StatefulWidget {
  const HiddenPhotos(this.project, {super.key});

  final Project project;

  @override
  State<HiddenPhotos> createState() => _HiddenPhotosState();
}

class _HiddenPhotosState extends State<HiddenPhotos> {
  bool _busy = false;
  final _missing = <String>{};

  Future<Uint8List> _preview(CommunityScope scope, String id) async {
    final project = widget.project;
    Uint8List bytes;
    try {
      bytes = await scope.spots.hiddenPhotoPreview(project, id);
    } catch (error) {
      final missing =
          error is SpotReadFailure && error.kind == SpotFailureKind.expired;
      if (mounted && (missing || scope.community.photoMissing(project, id))) {
        setState(() => _missing.add(id));
        if (missing) await scope.community.setPhotoMissing(project, id, true);
      }
      rethrow;
    }
    await scope.community.setPhotoMissing(project, id, false);
    return bytes;
  }

  Future<void> _restore(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not save this change. Try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = CommunityScope.of(context);
    final project = widget.project;
    final photos = scope.community
        .hiddenPhotoIds(project)
        .where((id) => !_missing.contains(id));
    final contributors = scope.community.hiddenContributorIds(project);
    return Scaffold(
      appBar: AppBar(title: const Text('Hidden photos')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'These settings apply only to this project on this device.',
          ),
          const SizedBox(height: 12),
          if (photos.isEmpty) const ListTile(title: Text('No hidden photos')),
          for (final observationId in photos)
            _HiddenPhoto(
              key: ValueKey((project, scope.spots, observationId)),
              load: () => _preview(scope, observationId),
              onUnhide: _busy
                  ? null
                  : () => _restore(
                      () => scope.community.unhide(project, observationId),
                    ),
            ),
          const SizedBox(height: 16),
          Text('Hidden users', style: Theme.of(context).textTheme.titleMedium),
          const Text(
            'Hiding a user removes their photos from your timeline on this device.',
          ),
          if (contributors.isEmpty)
            const ListTile(title: Text('No hidden users')),
          for (final contributorId in contributors)
            Card(
              child: ListTile(
                leading: const Icon(Icons.person_off_outlined),
                title: Text(_shortId(contributorId)),
                trailing: TextButton(
                  onPressed: _busy
                      ? null
                      : () => _restore(
                          () => scope.community.unhideContributor(
                            project,
                            contributorId,
                          ),
                        ),
                  child: const Text('Unhide user'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _shortId(String id) => id.length <= 8 ? id : '${id.substring(0, 8)}…';

class _HiddenPhoto extends StatefulWidget {
  const _HiddenPhoto({super.key, required this.load, required this.onUnhide});

  final Future<Uint8List> Function() load;
  final VoidCallback? onUnhide;

  @override
  State<_HiddenPhoto> createState() => _HiddenPhotoState();
}

class _HiddenPhotoState extends State<_HiddenPhoto> {
  late final _image = widget.load();

  Future<void> _openFullscreen(Uint8List bytes) async {
    final unhide = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (viewerContext) => FullscreenPhotoViewer(
          title: 'Hidden photos',
          photograph: Image.memory(
            bytes,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const Center(
              child: Text(
                'Preview unavailable',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ),
          onClose: () => Navigator.pop(viewerContext),
          footer: FilledButton(
            onPressed: () => Navigator.pop(viewerContext, true),
            child: const Text('Unhide'),
          ),
        ),
      ),
    );
    if (mounted && unhide == true) widget.onUnhide?.call();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _image,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Padding(
          padding: EdgeInsets.all(16),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      const unavailable = Text('Preview unavailable');
      return Card(
        child: ListTile(
          title: snapshot.hasData
              ? Semantics(
                  button: true,
                  label: 'View hidden photo fullscreen',
                  child: InkWell(
                    onTap: widget.onUnhide == null
                        ? null
                        : () => _openFullscreen(snapshot.requireData),
                    child: SizedBox(
                      height: 112,
                      child: Image.memory(
                        snapshot.requireData,
                        fit: BoxFit.contain,
                        cacheWidth: 360,
                        errorBuilder: (_, _, _) => unavailable,
                      ),
                    ),
                  ),
                )
              : unavailable,
          trailing: TextButton(
            onPressed: widget.onUnhide,
            child: const Text('Unhide'),
          ),
        ),
      );
    },
  );
}
