import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../spots/fullscreen_photo_viewer.dart';
import 'capture_blocked_dialog.dart';
import 'capture_library.dart';
import 'capture_record.dart';
import 'capture_review_api.dart';

enum CaptureReviewDecision { retake, cancel, confirm }

class CaptureReviewScreen extends StatefulWidget {
  const CaptureReviewScreen({
    super.key,
    required this.library,
    required this.record,
    this.enabledMethods = const [],
  });

  final CaptureLibrary library;
  final CaptureRecord record;
  final List<String> enabledMethods;

  @override
  State<CaptureReviewScreen> createState() => _CaptureReviewScreenState();
}

class _CaptureReviewScreenState extends State<CaptureReviewScreen> {
  static const _reviewWait = Duration(seconds: 15);
  static const _portraitOrientations = [DeviceOrientation.portraitUp];
  Timer? _waitTimer;
  double _newPhotoOpacity = 0.5;
  bool _canConfirm = false;
  bool _alignmentWaitPassed = false;
  bool _moderationPassed = false;
  bool _flagged = false;
  bool _flaggedDiscarded = false;
  bool _checking = false;
  bool _busy = false;
  String? _error;
  ReviewStatus? _status;
  bool _checkUnavailable = false;
  bool _blocked = false;

  CaptureRecord get _record => widget.record;
  File get _photo =>
      widget.library.repository!.files.file(_record.relativePath!);
  File? get _reference {
    final path = _record.intent?.reviewReferencePath;
    return path == null ? null : File(path);
  }

  @override
  void initState() {
    super.initState();
    unawaited(SystemChrome.setPreferredOrientations(_portraitOrientations));
    _moderationPassed = widget.library.reviewApi == null;
    _canConfirm = _moderationPassed && _record.intent?.reference == null;
    if (_record.intent?.reference != null) {
      _waitTimer = Timer(_reviewWait, () {
        if (mounted) {
          setState(() {
            _alignmentWaitPassed = true;
            if (_moderationPassed) _canConfirm = true;
          });
        }
      });
    }
    if (widget.library.reviewApi != null) {
      unawaited(_runChecks());
    }
  }

  Future<void> _runChecks() async {
    if (_checking || _flagged) return;
    setState(() {
      _checking = true;
      _checkUnavailable = false;
      _blocked = false;
    });
    final api = widget.library.reviewApi!;
    try {
      var status = await api.stage(_record, widget.library.repository!.files);
      if (!mounted) return;
      setState(() {
        _moderationPassed = true;
        _canConfirm =
            _record.intent?.reference == null ||
            _alignmentWaitPassed ||
            status.finished;
      });
      while (mounted) {
        setState(() {
          _status = status;
          if (status.finished) _canConfirm = true;
        });
        if (status.finished) return;
        await Future<void>.delayed(const Duration(seconds: 2));
        if (!mounted) return;
        status = await api.status(_record.intent!);
      }
    } on ContributorBlockedFailure {
      if (mounted) {
        setState(() {
          _blocked = true;
          _checkUnavailable = true;
          _moderationPassed = false;
          _canConfirm = false;
        });
      }
    } on PhotoFlaggedFailure {
      try {
        await widget.library.repository!.discardReview(_record.id);
        _flaggedDiscarded = true;
        unawaited(widget.library.cleanupReviews());
      } catch (_) {
        if (mounted) {
          setState(
            () => _error = 'Could not discard this photo. Please try again.',
          );
        }
      }
      if (mounted) {
        setState(() {
          _flagged = true;
          _canConfirm = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _checkUnavailable = true;
          _canConfirm =
              _moderationPassed &&
              (_record.intent?.reference == null || _alignmentWaitPassed);
        });
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  String _methodName(String method) => method.replaceAll('_', ' ');

  String _checkMessage() {
    if (_flagged) {
      return 'This photo was flagged as potentially explicit and cannot be uploaded. Please take another photo.';
    }
    if (!_moderationPassed) {
      return _checkUnavailable
          ? 'Could not send the photo to the project. Try again.'
          : 'Sending a copy to the project…';
    }
    if (_record.intent?.reference == null) {
      return 'Your original is saved on this phone.';
    }
    final status = _status;
    if (status == null) {
      return _checkUnavailable
          ? 'Checks are unavailable. Compare the photos yourself before confirming.'
          : _canConfirm
          ? 'Checks are still processing. You can confirm if the photo looks right.'
          : 'Checking alignment… You can confirm after 15 seconds.';
    }
    if (status.methods.isEmpty) {
      return 'No comparison checks are enabled. Compare the photos yourself.';
    }
    if (!status.finished) {
      return _canConfirm
          ? 'Checks are still processing. You can confirm if the photo looks right.'
          : 'Checking alignment… You can confirm after 15 seconds.';
    }
    if (status.methods.any((method) => method.status == 'succeeded')) {
      return 'At least one alignment check worked. Compare the photos before confirming.';
    }
    return 'No alignment checks worked. Try matching the reference viewpoint and including clear, detailed features.';
  }

  @override
  void dispose() {
    _waitTimer?.cancel();
    unawaited(SystemChrome.setPreferredOrientations([]));
    super.dispose();
  }

  Future<void> _openFullscreen() async {
    final reference = _reference;
    var opacity = _newPhotoOpacity;
    await SystemChrome.setPreferredOrientations([]);
    if (!mounted) return;
    try {
      final selectedOpacity = await Navigator.of(context).push<double>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => StatefulBuilder(
            builder: (viewerContext, updateViewer) => FullscreenPhotoViewer(
              photograph: Stack(
                fit: StackFit.expand,
                children: [
                  if (reference != null)
                    Image.file(reference, fit: BoxFit.contain),
                  Opacity(
                    opacity: reference == null ? 1 : opacity,
                    child: Image.file(_photo, fit: BoxFit.contain),
                  ),
                ],
              ),
              title: _record.intent?.spotName ?? 'Review photograph',
              dateLabel: reference == null
                  ? 'Your photo'
                  : opacity == 0
                  ? 'Existing spot photo'
                  : opacity == 1
                  ? 'Your new photo'
                  : 'Existing spot photo and your new photo',
              value: reference == null ? 0 : opacity,
              photoCount: reference == null ? 1 : 2,
              onChanged: (value) => updateViewer(() => opacity = value),
              onPrevious: reference != null && opacity > 0
                  ? () => updateViewer(() => opacity = 0)
                  : null,
              onNext: reference != null && opacity < 1
                  ? () => updateViewer(() => opacity = 1)
                  : null,
              onClose: () => Navigator.pop(viewerContext, opacity),
            ),
          ),
        ),
      );
      if (mounted && selectedOpacity != null && reference != null) {
        setState(() => _newPhotoOpacity = selectedOpacity);
      }
    } finally {
      if (mounted) {
        await SystemChrome.setPreferredOrientations(_portraitOrientations);
      }
    }
  }

  Future<void> _decide(CaptureReviewDecision decision) async {
    if (_busy || (decision == CaptureReviewDecision.confirm && !_canConfirm)) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repository = widget.library.repository!;
      if (_flagged) {
        if (!_flaggedDiscarded) {
          await repository.discardReview(_record.id);
          _flaggedDiscarded = true;
          unawaited(widget.library.cleanupReviews());
        }
        if (mounted) Navigator.of(context).pop(decision);
        return;
      } else if (decision == CaptureReviewDecision.confirm) {
        await repository.confirmReview(_record.id);
      } else {
        await repository.discardReview(_record.id);
      }
      unawaited(widget.library.cleanupReviews());
      if (decision == CaptureReviewDecision.confirm) {
        unawaited(widget.library.uploads?.sync() ?? Future<void>.value());
      }
      if (mounted) Navigator.of(context).pop(decision);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not save your choice. The original is still on this phone. Retry.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_blocked) {
      final intent = _record.intent!;
      return Scaffold(
        appBar: AppBar(title: const Text('Photos blocked for this project')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              CaptureBlockedMessage(
                intent.projectName,
                intent.baseUrl,
                intent.projectId,
              ),
              const SizedBox(height: 16),
              const Text(
                'Your photo is saved on this phone and has not been published.',
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      );
    }
    final reference = _reference;
    final methods = _flagged
        ? <ReviewMethodResult>[]
        : _status?.methods ??
              [
                if (_record.intent?.reference != null)
                  for (final method in widget.enabledMethods)
                    ReviewMethodResult(
                      method,
                      _checkUnavailable ? 'unavailable' : 'processing',
                      null,
                    ),
              ];
    return Scaffold(
      appBar: AppBar(title: const Text('Review photograph')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Semantics(
                    button: true,
                    label: 'Open photograph fullscreen',
                    child: GestureDetector(
                      key: const ValueKey('review-open-fullscreen'),
                      onTap: _busy ? null : _openFullscreen,
                      child: ColoredBox(
                        color: Colors.black,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (reference != null)
                              Image.file(
                                reference,
                                key: const ValueKey('review-reference-photo'),
                                fit: BoxFit.contain,
                                errorBuilder: (_, _, _) => const SizedBox(),
                              ),
                            IgnorePointer(
                              child: Opacity(
                                key: const ValueKey('review-new-photo-overlay'),
                                opacity: reference == null
                                    ? 1
                                    : _newPhotoOpacity,
                                child: Image.file(
                                  _photo,
                                  key: const ValueKey('review-photo'),
                                  fit: BoxFit.contain,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (reference != null) ...[
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    Expanded(child: Text('Existing spot photo')),
                    Expanded(
                      child: Text('Your new photo', textAlign: TextAlign.end),
                    ),
                  ],
                ),
              ),
              Slider(
                key: const ValueKey('review-reference-slider'),
                value: _newPhotoOpacity,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _newPhotoOpacity = value),
              ),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _checkMessage(),
                  key: const ValueKey('review-check-status'),
                ),
              ),
            ),
            if (_checkUnavailable && !_moderationPassed && !_flagged)
              TextButton(
                onPressed: _checking ? null : _runChecks,
                child: const Text('Retry upload'),
              ),
            for (final method in methods)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    if (method.status == 'processing') ...[
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        '${_methodName(method.method)}: ${switch (method.status) {
                          'succeeded' => 'worked',
                          'rejected' => 'did not match',
                          'unavailable' => 'unavailable',
                          _ => 'processing',
                        }}',
                      ),
                    ),
                  ],
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _busy
                              ? null
                              : () => _decide(CaptureReviewDecision.retake),
                          child: const Text('Retake'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _busy
                              ? null
                              : () => _decide(CaptureReviewDecision.cancel),
                          child: const Text('Cancel'),
                        ),
                      ),
                    ],
                  ),
                  FilledButton(
                    onPressed: _busy || !_canConfirm
                        ? null
                        : () => _decide(CaptureReviewDecision.confirm),
                    child: const Text('Confirm photo'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
