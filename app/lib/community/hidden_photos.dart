import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../projects/project.dart';
import 'community_scope.dart';

class HiddenPhotos extends StatefulWidget {
  const HiddenPhotos(this.project, {super.key});

  final Project project;

  @override
  State<HiddenPhotos> createState() => _HiddenPhotosState();
}

class _HiddenPhotosState extends State<HiddenPhotos> {
  bool _busy = false;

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
    final photos = scope.community.hiddenPhotoIds(project);
    final contributors = scope.community.blockedContributorIds(project);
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
            Card(
              key: ValueKey((project, scope.spots, observationId)),
              child: ListTile(
                title: Text('Photo ${_shortId(observationId)}'),
                subtitle: _Thumbnail(
                  load: () =>
                      scope.spots.hiddenPhotoPreview(project, observationId),
                ),
                trailing: TextButton(
                  onPressed: _busy
                      ? null
                      : () => _restore(
                          () => scope.community.unhide(project, observationId),
                        ),
                  child: const Text('Unhide'),
                ),
              ),
            ),
          const SizedBox(height: 16),
          Text(
            'Blocked contributors',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const Text(
            'Photos from blocked contributors stay hidden until you unblock them.',
          ),
          if (contributors.isEmpty)
            const ListTile(title: Text('No blocked contributors')),
          for (final contributorId in contributors)
            Card(
              child: ListTile(
                leading: const Icon(Icons.person_off_outlined),
                title: Text(_shortId(contributorId)),
                trailing: TextButton(
                  onPressed: _busy
                      ? null
                      : () => _restore(
                          () => scope.community.unblock(project, contributorId),
                        ),
                  child: const Text('Unblock'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _shortId(String id) => id.length <= 8 ? id : '${id.substring(0, 8)}…';

class _Thumbnail extends StatefulWidget {
  const _Thumbnail({required this.load});

  final Future<Uint8List> Function() load;

  @override
  State<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<_Thumbnail> {
  late final _image = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _image,
    builder: (context, snapshot) {
      const unavailable = Text('Preview unavailable');
      if (snapshot.hasError) return unavailable;
      return SizedBox(
        height: 112,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: snapshot.hasData
              ? Image.memory(
                  snapshot.requireData,
                  cacheWidth: 360,
                  errorBuilder: (_, _, _) => unavailable,
                )
              : const CircularProgressIndicator(),
        ),
      );
    },
  );
}
