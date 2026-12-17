import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../captures/capture_files.dart';
import '../captures/capture_record.dart';
import '../captures/capture_upload.dart';
import '../captures/upload_status_card.dart';
import '../community/community_scope.dart';
import '../community/reports.dart';
import 'fullscreen_photo_viewer.dart';
import 'masked_alignment_blend.dart';
import 'observation_screen.dart';
import 'photo_backdrop.dart';
import 'published_observation.dart';
import 'shared_spot.dart';
import 'shared_spots.dart';
import 'spot_load_message.dart';
import 'stabilisation_status.dart';
import 'timeline_photographs.dart';

part 'spot_photo_timeline_layout.dart';

Object photoTimelineSource(SharedSpots library, ScopedSpot selected) => (
  library,
  selected.key,
  selected.spot.observationId,
  selected.spot.capturedAt,
  selected.spot.image.checksum,
  selected.spot.image.length,
  selected.spot.image.mediaType,
);

List<PublishedObservation> visibleTimelineRows(
  List<PublishedObservation> rows, {
  required String referenceId,
  required String method,
  required StabilisationStatus status,
  required bool onlyReady,
}) {
  if (!onlyReady || method == 'original') return rows;
  return rows
      .where(
        (row) =>
            row.observationId == referenceId ||
            status.forObservation(row.observationId, method)?.state == 'ready',
      )
      .toList();
}

String _photoDate(String capturedAt) {
  final date = DateTime.parse(capturedAt).toLocal();
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${date.day} ${months[date.month - 1]} ${date.year}';
}

class SpotPhotoTimelineController {
  Future<void> Function()? _refresh;

  Future<void> refresh() async {
    final refresh = _refresh;
    if (refresh != null) await refresh();
  }
}

class SpotPhotoTimeline extends StatelessWidget {
  const SpotPhotoTimeline({
    super.key,
    required this.library,
    required this.selected,
    this.reference,
    this.referenceLoading = false,
    this.referenceError,
    this.onTakePhoto,
    this.controller,
    this.localCaptures = const [],
    this.localFiles,
    this.onRetryUpload,
    this.onCancelUpload,
    this.onDeletePhoto,
    this.uploadBusy = false,
  });
  final SharedSpots library;
  final ScopedSpot selected;
  final File? reference;
  final bool referenceLoading;
  final String? referenceError;
  final VoidCallback? onTakePhoto;
  final SpotPhotoTimelineController? controller;
  final List<CaptureRecord> localCaptures;
  final CaptureFiles? localFiles;
  final ValueChanged<CaptureRecord>? onRetryUpload;
  final ValueChanged<CaptureRecord>? onCancelUpload;
  final ValueChanged<PublishedObservation>? onDeletePhoto;
  final bool uploadBusy;

  @override
  Widget build(BuildContext context) => _ScopedPhotoTimeline(
    key: ValueKey(photoTimelineSource(library, selected)),
    library: library,
    selected: selected,
    reference: reference,
    referenceLoading: referenceLoading,
    referenceError: referenceError,
    onTakePhoto: onTakePhoto,
    controller: controller,
    localCaptures: localCaptures,
    localFiles: localFiles,
    onRetryUpload: onRetryUpload,
    onCancelUpload: onCancelUpload,
    onDeletePhoto: onDeletePhoto,
    uploadBusy: uploadBusy,
  );
}

class _ScopedPhotoTimeline extends StatefulWidget {
  const _ScopedPhotoTimeline({
    super.key,
    required this.library,
    required this.selected,
    this.reference,
    this.referenceLoading = false,
    this.referenceError,
    this.onTakePhoto,
    this.controller,
    this.fullscreen = false,
    this.initialValue = 0,
    this.initialMethod,
    this.initialRows,
    this.initialStatus,
    this.localCaptures = const [],
    this.localFiles,
    this.onRetryUpload,
    this.onCancelUpload,
    this.onDeletePhoto,
    this.uploadBusy = false,
  });
  final SharedSpots library;
  final ScopedSpot selected;
  final File? reference;
  final bool referenceLoading;
  final String? referenceError;
  final VoidCallback? onTakePhoto;
  final SpotPhotoTimelineController? controller;
  final bool fullscreen;
  final double initialValue;
  final String? initialMethod;
  final List<PublishedObservation>? initialRows;
  final StabilisationStatus? initialStatus;
  final List<CaptureRecord> localCaptures;
  final CaptureFiles? localFiles;
  final ValueChanged<CaptureRecord>? onRetryUpload;
  final ValueChanged<CaptureRecord>? onCancelUpload;
  final ValueChanged<PublishedObservation>? onDeletePhoto;
  final bool uploadBusy;
  @override
  State<_ScopedPhotoTimeline> createState() => _ScopedPhotoTimelineState();
}

class _ScopedPhotoTimelineState extends State<_ScopedPhotoTimeline> {
  bool _hidden(String id, String? author) =>
      context.getInheritedWidgetOfExactType<CommunityScope>()?.community.hidden(
        widget.selected.project,
        id,
        author,
      ) ??
      false;
  bool get _referenceHidden => _hidden(
    widget.selected.spot.observationId,
    widget.selected.spot.contributorId,
  );
  bool _rowHidden(PublishedObservation row) =>
      _hidden(row.observationId, row.contributorId);

  List<PublishedObservation> _visibleRows(List<PublishedObservation> rows) =>
      visibleTimelineRows(
        rows.where((row) => !_rowHidden(row)).toList(),
        referenceId: widget.selected.spot.observationId,
        method: _selectedMethod,
        status: _status,
        onlyReady: _showOnlyReady && !widget.fullscreen,
      );

  void _visibilityChanged() {
    _acceptRows(_allRows);
    if (widget.fullscreen && _rows.isEmpty) Navigator.pop(context);
  }

  Widget get _hiddenPhoto => const ColoredBox(
    color: Colors.black87,
    child: Center(
      child: Text('No visible photos', style: TextStyle(color: Colors.white)),
    ),
  );
  void _refreshView(VoidCallback change) => setState(change);
  List<PublishedObservation> _allRows = [];
  List<PublishedObservation> _rows = [];
  List<PublishedObservation>? _pendingRows;
  final _frames = <String, TimelinePhotograph>{};
  final _loadingFrames = <TimelinePhotograph>{};
  final _pendingImageFiles = <String, Future<File>>{};
  TimelinePhotograph? _reference;
  double? _referenceAspect;
  double? _firstAspect;
  bool _referenceLoading = false;
  String? _referenceError;
  String? _historyError;
  String? _imageError;
  String? _shownPair;
  PublishedObservation? _shownEarlierRow;
  PublishedObservation? _shownLaterRow;
  double _shownFraction = 0;
  String _shownMethod = 'original';
  StabilisationStatus _shownStatus = StabilisationStatus.disabled;
  bool _refreshing = false;
  bool _preloading = false;
  bool _initialPrefetchPending = true;
  bool _initialPrefetching = false;
  bool _dragging = false;
  bool _working = false;
  double _value = 0;
  int _referenceRevision = 0;
  int _prefetchRevision = 0;
  StabilisationStatus _status = StabilisationStatus.disabled;
  String _selectedMethod = 'original';
  bool _methodChosen = false;
  bool get _showOnlyReady =>
      widget.library.onlyStabilisedPhotosOverride ??
      widget.selected.project.stabilisation.showOnlyReadyDefault;

  bool get _navigationBlocked => _preloading || _initialPrefetching;

  CaptureRecord? _localCapture(PublishedObservation row) => widget.localCaptures
      .where((record) => record.id == row.observationId)
      .firstOrNull;

  List<PublishedObservation> _withLocalCaptures(
    List<PublishedObservation> remote,
  ) {
    final rows = <PublishedObservation>[...remote];
    if (widget.localCaptures.isNotEmpty &&
        !rows.any(
          (row) => row.observationId == widget.selected.spot.observationId,
        )) {
      rows.add(
        PublishedObservation.fromJson({
          'observationId': widget.selected.spot.observationId,
          'contributorId': widget.selected.spot.contributorId,
          'capturedAt': widget.selected.spot.capturedAt,
          'receivedAt': widget.selected.spot.capturedAt,
          'image': widget.selected.spot.image.toJson(),
        }),
      );
    }
    for (final record in widget.localCaptures) {
      rows.add(PublishedObservation.fromLocalCapture(record));
    }
    rows.sort(compareObservations);
    return rows;
  }

  int _firstFailedIndex(List<PublishedObservation> rows) => rows.indexWhere(
    (row) => _localCapture(row)?.upload?.state == UploadState.failed,
  );

  bool get _pairHasLocal =>
      _rows.isNotEmpty &&
      (_localCapture(_rows[_earlier]) != null ||
          _localCapture(_rows[_later]) != null);

  CaptureRecord? get _selectedLocal =>
      _earlier == _later ? _localCapture(_rows[_earlier]) : null;

  String get _effectiveMethod => _pairHasLocal ? 'original' : _selectedMethod;

  int get _earlier => _value.floor();
  int get _later => _value.ceil();
  String _frameKey(PublishedObservation row) =>
      '${row.observationId}|${row.image.checksum}|${row.contributorId}|'
      '${_status.forObservation(row.observationId, _effectiveMethod)?.checksum}';

  String get _wantedPair =>
      '${_frameKey(_rows[_earlier])}|${_frameKey(_rows[_later])}|$_effectiveMethod';

  bool get _laterDominates => _shownFraction > 0.5;
  int get _photoNumber => (_laterDominates ? _later : _earlier) + 1;

  bool get _shownPairHidden => [
    _shownEarlierRow,
    _shownLaterRow,
  ].any((row) => row != null && _hidden(row.observationId, row.contributorId));

  bool get _photoActionsReady =>
      _rows.isNotEmpty &&
      !_refreshing &&
      !_navigationBlocked &&
      _shownPair == _wantedPair;

  PublishedObservation? get _displayedPhoto {
    final photo = _laterDominates ? _shownLaterRow : _shownEarlierRow;
    if (photo == null ||
        _rows.isEmpty ||
        _shownPair == null ||
        _imageError != null ||
        _localCapture(photo) != null ||
        _shownPairHidden) {
      return null;
    }
    return photo;
  }

  @override
  void initState() {
    super.initState();
    widget.controller?._refresh = _refresh;
    _selectedMethod =
        widget.initialMethod ??
        widget.selected.project.stabilisation.defaultMethod;
    _methodChosen = widget.initialMethod != null;
    if (widget.fullscreen && widget.initialRows != null) {
      _rows = List.unmodifiable(widget.initialRows!);
      _allRows = _rows;
      _status = widget.initialStatus ?? StabilisationStatus.disabled;
      _value = _rows.isEmpty
          ? 0
          : widget.initialValue.clamp(0, _rows.length - 1).toDouble();
      if (_rows.isNotEmpty) {
        unawaited(_loadPair());
      } else {
        unawaited(_loadReference());
      }
      return;
    }
    _allRows = _withLocalCaptures(const []);
    _rows = _visibleRows(_allRows);
    final firstFailed = _firstFailedIndex(_rows);
    if (firstFailed >= 0) _value = firstFailed.toDouble();
    unawaited(_loadReference());
    if (_rows.isNotEmpty) unawaited(_loadPair());
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(_ScopedPhotoTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._refresh = null;
      widget.controller?._refresh = _refresh;
    }
    if (oldWidget.reference?.path != widget.reference?.path) {
      unawaited(_loadReference());
    }
  }

  @override
  void dispose() {
    widget.controller?._refresh = null;
    _referenceRevision++;
    _prefetchRevision++;
    _reference?.dispose();
    _releaseFrames();
    for (final frame in _loadingFrames) {
      frame.dispose();
    }
    _loadingFrames.clear();
    super.dispose();
  }

  Future<void> _loadReference({bool revalidate = false}) async {
    if (revalidate && _referenceLoading) return;
    final revision = ++_referenceRevision;
    var file = widget.reference;
    _reference?.dispose();
    _reference = null;
    if (file == null) {
      setState(() {
        _reference = null;
        _referenceError = null;
        _referenceLoading = false;
      });
      return;
    }
    setState(() {
      _referenceLoading = true;
      _referenceError = null;
    });
    try {
      if (revalidate) {
        file = await widget.library.reference(widget.selected);
        await FileImage(file).evict();
      }
      final frame = await TimelinePhotograph.open(file);
      if (mounted && revision == _referenceRevision) {
        setState(() {
          _reference = frame;
          _referenceAspect = frame.aspectRatio;
          _referenceError = null;
        });
        if (_rows.isNotEmpty) frame.dispose();
      } else {
        frame.dispose();
      }
    } catch (_) {
      if (mounted && revision == _referenceRevision) {
        setState(
          () =>
              _referenceError = 'The reference photograph cannot be displayed.',
        );
      }
    } finally {
      if (mounted && revision == _referenceRevision) {
        setState(() => _referenceLoading = false);
      }
    }
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _historyError = null;
    });
    try {
      try {
        final cached = await widget.library.cachedHistory(widget.selected);
        if (!mounted) return;
        if (cached.isNotEmpty) _acceptRows(_withLocalCaptures(cached));
      } catch (_) {
        // Refresh can still load the timeline when the offline cache is unreadable.
      }
      if (!mounted) return;
      final rows = await widget.library.refreshHistory(widget.selected);
      if (mounted) _acceptRows(_withLocalCaptures(rows));
      final status = await widget.library.stabilisation(widget.selected);
      if (mounted) {
        setState(() {
          _status = status;
          if (!_methodChosen) {
            _selectedMethod = status.defaultMethod;
          }
        });
        _acceptRows(_pendingRows ?? _allRows);
        _requestPair();
        _schedulePrefetch();
      }
    } catch (error) {
      if (mounted &&
          !(widget.localCaptures.isNotEmpty &&
              error is SpotReadFailure &&
              error.kind == SpotFailureKind.unavailable)) {
        setState(
          () => _historyError = spotLoadMessage(
            error,
            fallback: 'Could not load more photos.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  void _acceptRows(List<PublishedObservation> rows) {
    if (_dragging) {
      _pendingRows = rows;
      return;
    }
    final visible = _visibleRows(rows);
    final lower = _rows.isEmpty ? null : _rows[_earlier].observationId;
    final upper = _rows.isEmpty ? null : _rows[_later].observationId;
    final lowerHidden = _rows.isNotEmpty && _rowHidden(_rows[_earlier]);
    final fraction = _value - _value.floor();
    final lowerIndex = visible.indexWhere((row) => row.observationId == lower);
    final upperIndex = visible.indexWhere((row) => row.observationId == upper);
    final shownPhotoRemoved =
        (_shownEarlierRow != null &&
            !visible.any(
              (row) => row.observationId == _shownEarlierRow!.observationId,
            )) ||
        (_shownLaterRow != null &&
            !visible.any(
              (row) => row.observationId == _shownLaterRow!.observationId,
            ));
    setState(() {
      _allRows = List.unmodifiable(rows);
      _rows = List.unmodifiable(visible);
      if (shownPhotoRemoved) {
        _shownPair = null;
        _shownEarlierRow = null;
        _shownLaterRow = null;
        _releaseFrames();
      }
      if (lowerIndex >= 0) {
        _value = lowerIndex.toDouble();
      } else if (upperIndex >= 0) {
        _value = upperIndex.toDouble();
      } else if (visible.isNotEmpty && lowerHidden) {
        _value = math.min(_earlier, visible.length - 1).toDouble();
      } else {
        _value = math.max(0, _firstFailedIndex(visible)).toDouble();
      }
      if (lowerIndex >= 0 && upperIndex == lowerIndex + 1) _value += fraction;
      _imageError = null;
    });
    if (_rows.isNotEmpty) _reference?.dispose();
    _requestPair();
  }

  void _select(double value) {
    setState(() => _value = value.clamp(0, _rows.length - 1).toDouble());
    _requestPair();
  }

  void _finishDrag() {
    _dragging = false;
    final rows = _pendingRows;
    _pendingRows = null;
    if (rows != null) _acceptRows(rows);
  }

  void _requestPair() {
    if (_rows.isEmpty) return;
    if (_shownPair == _wantedPair && _imageError == null) {
      setState(() => _shownFraction = _value - _earlier);
      return;
    }
    setState(() => _imageError = null);
    if (!_working) unawaited(_loadPair());
  }

  void _releaseFrames() {
    for (final frame in _frames.values) {
      frame.dispose();
    }
    _frames.clear();
  }

  Future<File> _imageFile(
    PublishedObservation row,
    String method,
    StabilisationStatus status,
  ) {
    if (widget.localCaptures.isNotEmpty && _isReference(row)) {
      return widget.reference != null
          ? Future.value(widget.reference!)
          : widget.library.reference(widget.selected);
    }
    final local = _localCapture(row);
    if (local != null) {
      return Future.value(widget.localFiles!.file(local.relativePath!));
    }
    final result = status.forObservation(row.observationId, method);
    final previewReady = method != 'original' && result?.state == 'ready';
    final fileKey =
        '${row.observationId}|${row.image.checksum}|${previewReady ? method : 'original'}|${previewReady ? result!.checksum : ''}';
    return _pendingImageFiles.putIfAbsent(fileKey, () async {
      try {
        return previewReady
            ? await widget.library.stabilisedImage(
                widget.selected,
                row,
                method,
                result!,
              )
            : await widget.library.observationImage(widget.selected, row);
      } finally {
        _pendingImageFiles.remove(fileKey);
      }
    });
  }

  void _schedulePrefetch() {
    final revision = ++_prefetchRevision;
    final rows = List<PublishedObservation>.of(_rows);
    final method = _selectedMethod;
    final status = _status;
    if (_initialPrefetchPending && rows.length > 1 && !widget.fullscreen) {
      setState(() => _initialPrefetching = true);
    }
    unawaited(_prefetchImages(rows, method, status, revision));
  }

  Future<void> _prefetchImages(
    List<PublishedObservation> rows,
    String method,
    StabilisationStatus status,
    int revision,
  ) async {
    Future<File?> download(PublishedObservation row) async {
      try {
        return await _imageFile(row, method, status);
      } catch (_) {
        // A failed background read remains retryable when viewed.
        return null;
      }
    }

    const maxConcurrentDownloads = 8;
    for (var start = 0; start < rows.length; start += maxConcurrentDownloads) {
      if (!mounted || revision != _prefetchRevision) return;
      final files = await Future.wait(
        rows.skip(start).take(maxConcurrentDownloads).map(download),
      );
      for (final file in files) {
        if (!mounted || revision != _prefetchRevision) return;
        if (file == null) continue;
        try {
          // Flutter's image cache can evict older decodes; the file stays cached.
          await precacheImage(
            FileImage(file),
            context,
            onError: (_, _) {
              // The viewed-photo path reports a bad image and offers a retry.
            },
          );
        } catch (_) {
          // A failed background decode remains retryable when viewed.
        }
      }
    }
    if (mounted && revision == _prefetchRevision) {
      setState(() {
        _initialPrefetchPending = false;
        _initialPrefetching = false;
        _preloading = false;
      });
    }
  }

  Future<TimelinePhotograph> _loadFrame(PublishedObservation row) async {
    final file = await _imageFile(row, _effectiveMethod, _status);
    final frame = await TimelinePhotograph.open(file);
    if (mounted) {
      _loadingFrames.add(frame);
    } else {
      frame.dispose();
    }
    return frame;
  }

  Future<void> _loadPair() async {
    _working = true;
    try {
      while (mounted && _rows.isNotEmpty) {
        final key = _wantedPair;
        final lower = _rows[_earlier];
        final upper = _rows[_later];
        final loaded = <String, TimelinePhotograph>{};
        var retained = false;
        try {
          await Future.wait(
            [lower, if (lower.observationId != upper.observationId) upper].map((
              row,
            ) async {
              loaded[row.observationId] = await _loadFrame(row);
            }),
          );
          if (!mounted) return;
          if (_rows.isEmpty || key != _wantedPair) continue;
          setState(() {
            _releaseFrames();
            _frames.addAll(loaded);
            _firstAspect ??= loaded.values.first.aspectRatio;
            _shownPair = key;
            _shownEarlierRow = lower;
            _shownLaterRow = upper;
            _shownFraction = _value - _earlier;
            _shownMethod = _effectiveMethod;
            _shownStatus = _status;
            _imageError = null;
          });
          retained = true;
          return;
        } catch (error) {
          if (!mounted) return;
          if (_rows.isEmpty || key != _wantedPair) continue;
          setState(
            () => _imageError = spotLoadMessage(
              error,
              fallback: 'Photo unavailable.',
            ),
          );
          return;
        } finally {
          _loadingFrames.removeAll(loaded.values);
          if (!retained) {
            for (final frame in loaded.values) {
              frame.dispose();
            }
          }
        }
      }
    } finally {
      _working = false;
    }
  }

  void _retryImages() {
    if (_rows.isEmpty) return;
    _shownPair = null;
    _requestPair();
  }

  void _renderFailed(String pair) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _rows.isNotEmpty &&
          pair == _wantedPair &&
          _imageError == null) {
        setState(() {
          _shownPair = null;
          _imageError = 'Photo unavailable.';
        });
      }
    });
  }

  Future<void> _openFullscreen() async {
    final selectedValue = await Navigator.of(context).push<double>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _ScopedPhotoTimeline(
          library: widget.library,
          selected: widget.selected,
          reference: widget.reference,
          fullscreen: true,
          initialValue: _value,
          initialMethod: _selectedMethod,
          initialRows: _rows,
          initialStatus: _status,
          localCaptures: widget.localCaptures,
          localFiles: widget.localFiles,
        ),
      ),
    );
    if (!mounted) return;
    if (_rows.any(_rowHidden)) _acceptRows(_allRows);
    if (selectedValue != null && _rows.isNotEmpty) {
      _select(selectedValue);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.fullscreen) return _fullscreenContent();
    if (_rows.isEmpty &&
        _referenceHidden &&
        !_refreshing &&
        _allRows.every(_rowHidden)) {
      return const Center(child: Text('No visible photos'));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _photoHeader(),
        if ((_status.methods.isNotEmpty ||
                widget.selected.project.stabilisation.methods.isNotEmpty) &&
            _selectedMethod != 'original')
          SwitchListTile.adaptive(
            key: const ValueKey('only-stabilised-photos'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            visualDensity: VisualDensity.compact,
            title: const Text('Only stabilised photos'),
            value: _showOnlyReady,
            onChanged: (value) async {
              try {
                await widget.library.setOnlyStabilisedPhotos(value);
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Could not save photo filter.'),
                    ),
                  );
                }
              }
              if (!mounted) return;
              setState(() {});
              _acceptRows(_allRows);
              _schedulePrefetch();
            },
          ),
        const SizedBox(height: 8),
        if (_rows.isEmpty) ...[
          if (_referenceHidden)
            _viewport(_hiddenPhoto)
          else if (_reference != null)
            _viewport(
              Stack(
                fit: StackFit.expand,
                children: [
                  PhotoBackdrop(file: _reference!.file),
                  Image.file(
                    _reference!.file,
                    key: const ValueKey('reference-photo-image'),
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => const Center(
                      child: Text(
                        'The reference photograph cannot be displayed.',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (_reference != null &&
              !_referenceHidden &&
              !_refreshing &&
              !widget.referenceLoading &&
              widget.referenceError == null &&
              CommunityScope.maybeOf(context) != null)
            Align(
              alignment: Alignment.centerRight,
              child: PhotoMenu(
                widget.selected.project,
                widget.selected.spot.observationId,
                widget.selected.spot.contributorId,
                () => setState(() {}),
              ),
            ),
          if (_reference == null && !_referenceHidden)
            _viewport(
              ColoredBox(
                key: const ValueKey('uncached-photo-placeholder'),
                color: const Color(0xFF909792),
                child: Center(
                  child: const Icon(
                    Icons.photo_outlined,
                    size: 56,
                    color: Colors.white70,
                  ),
                ),
              ),
            ),
          if (_reference != null) const SizedBox(height: 8),
          _timelineTools(),
          if (_refreshing || widget.referenceLoading || _referenceLoading)
            const LinearProgressIndicator(
              key: ValueKey('timeline-preload-progress'),
            ),
          if (_reference == null &&
              !_refreshing &&
              !widget.referenceLoading &&
              !_referenceLoading &&
              (widget.referenceError != null ||
                  _referenceError != null ||
                  _historyError != null))
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.referenceError ??
                          _referenceError ??
                          _historyError!,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (_referenceError != null &&
                        widget.referenceError == null)
                      TextButton(
                        onPressed: () => _loadReference(revalidate: true),
                        child: const Text('Retry reference photograph'),
                      ),
                  ],
                ),
              ),
            ),
        ] else
          ..._timelineContent(),
        if (_historyError != null && _rows.isEmpty && _reference != null)
          Card(
            color: Theme.of(context).colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                _historyError!,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
      ],
    );
  }
}
