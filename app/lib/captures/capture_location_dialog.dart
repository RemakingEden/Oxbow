import 'dart:async';

import 'package:flutter/material.dart';

import '../api_contract_limits.dart';
import 'capture_location.dart';
import 'capture_record.dart';

class CaptureLocationDialog extends StatefulWidget {
  const CaptureLocationDialog({super.key, required this.location});
  final CaptureLocation location;

  static Future<CapturePosition?> acquire(
    BuildContext context,
    CaptureLocation location,
  ) => showDialog<CapturePosition>(
    context: context,
    barrierDismissible: false,
    builder: (_) => CaptureLocationDialog(location: location),
  );

  @override
  State<CaptureLocationDialog> createState() => _CaptureLocationDialogState();
}

class _CaptureLocationDialogState extends State<CaptureLocationDialog>
    with WidgetsBindingObserver {
  StreamSubscription<CapturePosition>? _subscription;
  Timer? _deadline;
  Future<void>? _cancellation;
  int _session = 0;
  bool _running = true;
  bool _finished = false;
  CapturePosition? _latest;
  String? _error;
  String? _readingNote;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_start());
  }

  Future<void> _stop() async {
    _deadline?.cancel();
    _deadline = null;
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) _cancellation = subscription.cancel();
    try {
      await _cancellation;
    } catch (_) {
      // This session is invalidated before cancellation; it cannot publish a fix.
    }
  }

  Future<void> _start() async {
    final session = ++_session;
    await _stop();
    if (!mounted || _finished || session != _session) return;
    setState(() {
      _running = true;
      _latest = null;
      _error = null;
      _readingNote = null;
    });
    _deadline = Timer(locationAcquisitionTimeout, () {
      if (session == _session) {
        _fail('Location timed out. Move where GPS is available and retry.');
      }
    });
    try {
      _subscription = widget.location.readings().listen(
        (position) {
          if (!mounted || _finished || !_running || session != _session) return;
          try {
            position.validate(DateTime.now());
            _finish(position);
          } on CaptureFailure catch (failure) {
            setState(() {
              _latest = position;
              _readingNote =
                  position.accuracy.isFinite &&
                      position.accuracy > maxFirstCaptureAccuracyMetres
                  ? 'Waiting for a more accurate GPS reading…'
                  : failure.message;
            });
          }
        },
        onError: (Object error) {
          if (session == _session) {
            _fail(
              error is CaptureFailure ? error.message : 'Could not obtain location. Check location settings and retry.',
            );
          }
        },
        onDone: () {
          if (session == _session) {
            _fail(
              'Location updates stopped before an accurate fix. Retry location.',
            );
          }
        },
        cancelOnError: true,
      );
    } catch (_) {
      _fail('Could not obtain location. Check location settings and retry.');
    }
  }

  void _fail(String message) {
    if (!mounted || _finished || !_running) return;
    setState(() {
      _running = false;
      _error = message;
    });
    unawaited(_stop());
  }

  void _endAcquisition() {
    if (_finished) return;
    _finished = true;
    _session++;
    unawaited(_stop());
  }

  void _finish(CapturePosition? position) {
    if (!mounted || _finished) return;
    _endAcquisition();
    Navigator.pop(context, position);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _finish(null);
    }
  }

  @override
  void dispose() {
    _endAcquisition();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<CapturePosition>(
    onPopInvokedWithResult: (didPop, result) {
      if (didPop) _endAcquisition();
    },
    child: AlertDialog(
      title: const Text('Getting GPS location'),
      content: SingleChildScrollView(
        child: Semantics(
          liveRegion: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'A new spot needs GPS accuracy of 25 metres or better. Accuracy is an estimate, not a guarantee of the exact position.',
              ),
              const SizedBox(height: 16),
              if (_running) const Center(child: CircularProgressIndicator()),
              const SizedBox(height: 12),
              if (_latest == null && _running)
                const Text('Waiting for the first GPS reading…'),
              if (_latest != null &&
                  _latest!.accuracy.isFinite &&
                  _latest!.accuracy >= 0)
                Text(
                  'Reported accuracy: ${_latest!.accuracy.toStringAsFixed(1)} metres',
                ),
              if (_readingNote != null) Text(_readingNote!),
              if (_error != null) Text(_error!),
            ],
          ),
        ),
      ),
      actions: [
        if (!_running)
          TextButton(
            onPressed: () async {
              try {
                await widget.location.openSettings();
              } catch (_) {
                if (mounted) {
                  setState(
                    () => _error = 'Could not open location settings. Open them from your phone settings and retry.',
                  );
                }
              }
            },
            child: const Text('Open settings'),
          ),
        TextButton(onPressed: () => _finish(null), child: const Text('Cancel')),
        if (!_running)
          FilledButton(onPressed: _start, child: const Text('Retry location')),
      ],
    ),
  );
}
