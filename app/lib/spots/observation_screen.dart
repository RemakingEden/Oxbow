import 'dart:io';

import 'package:flutter/material.dart';

import 'published_observation.dart';
import 'shared_spot.dart';
import 'shared_spots.dart';

String photoTime(String timestamp) =>
    DateTime.parse(timestamp)
        .toLocal()
        .toIso8601String()
        .substring(0, 16)
        .replaceFirst('T', ' ');

class ObservationScreen extends StatefulWidget {
  const ObservationScreen({
    super.key,
    required this.library,
    required this.selected,
    required this.observation,
  });
  final SharedSpots library;
  final ScopedSpot selected;
  final PublishedObservation observation;
  @override
  State<ObservationScreen> createState() => _ObservationScreenState();
}

class _ObservationScreenState extends State<ObservationScreen> {
  File? _file;
  bool _loading = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final file = await widget.library.observationImage(
        widget.selected,
        widget.observation,
      );
      if (mounted) setState(() => _file = file);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error =
              'Could not open this photograph. ${error is SpotReadFailure ? error.message : 'Check phone storage and retry.'}',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Photograph')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(widget.selected.project.name),
          Text(
            widget.selected.spot.name,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          if (widget.observation.observationId ==
              widget.selected.spot.observationId)
            const Text('Reference photograph'),
          Text(
            'Captured: ${photoTime(widget.observation.capturedAt)} (phone time)',
          ),
          Text('Received: ${photoTime(widget.observation.receivedAt)}'),
          if (_loading) const Center(child: CircularProgressIndicator()),
          if (_file != null) ...[
            Image.file(
              _file!,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => const Text(
                'This original cannot be displayed. Its saved bytes have been retained.',
              ),
            ),
            const Text('Photograph saved on this phone for offline viewing.'),
          ],
          if (_error != null) ...[
            Text(_error!),
            TextButton(
              onPressed: _loading ? null : _load,
              child: const Text('Retry photograph'),
            ),
          ],
        ],
      ),
    ),
  );
}
