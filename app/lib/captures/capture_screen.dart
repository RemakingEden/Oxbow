import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:geolocator/geolocator.dart';

import '../api_contract_limits.dart';
import '../community/guidelines.dart';
import '../community/community_scope.dart';
import '../projects/project.dart';
import '../spots/shared_spot.dart';
import '../spots/spot_description_hint.dart';
import 'capture_camera.dart';
import 'capture_blocked_dialog.dart';
import 'capture_library.dart';
import 'capture_record.dart';
import 'capture_review_screen.dart';
import 'capture_session.dart';
import 'repeat_capture.dart';
import 'saved_captures_screen.dart';
import 'spot_location_screen.dart';

part 'capture_screen_layout.dart';

class CaptureScreen extends StatefulWidget {
  const CaptureScreen({
    super.key,
    required this.project,
    required this.library,
    this.now,
    this.spots = const [],
    this.createTileProvider,
    this.onSpotCreated,
  }) : repeatTarget = null,
       accessChecked = false;
  CaptureScreen.repeat({
    super.key,
    required this.library,
    required RepeatCaptureTarget target,
    this.accessChecked = false,
  }) : project = target.project,
       repeatTarget = target,
       spots = const [],
       createTileProvider = null,
       onSpotCreated = null,
       now = null;
  final List<ScopedSpot> spots;
  final TileProvider Function()? createTileProvider;
  final ValueChanged<CaptureRecord>? onSpotCreated;
  final RepeatCaptureTarget? repeatTarget;
  final bool accessChecked;
  final Project project;
  final CaptureLibrary library;
  final DateTime Function()? now;
  @override
  State<CaptureScreen> createState() => _CaptureScreenState();
}

class _CaptureScreenState extends State<CaptureScreen>
    with WidgetsBindingObserver {
  void _refreshView(VoidCallback change) => setState(change);

  static const _previewTextStyle = TextStyle(
    color: Colors.white,
    shadows: [Shadow(color: Colors.black, blurRadius: 4)],
  );
  final _name = TextEditingController();
  final _description = TextEditingController();
  bool _descriptionPreview = false;
  CaptureCamera? _camera;
  bool _opened = false;
  bool _ready = false;
  bool _initializing = false;
  bool _busy = false;
  bool _savingPhoto = false;
  String? _capturedPhotoPath;
  bool _active = true;
  bool _resumeCamera = false;
  int _revision = 0;
  String? _error;
  bool _sensorsPermissionDenied = false;
  String? _attempt;
  CaptureRecord? _saved;
  CapturePosition? _position;
  Timer? _guidanceTimer;
  Timer? _focusTimer;
  Offset? _focusPoint;
  bool _focusUnavailable = false;
  Timer? _locationFreshnessTimer;
  StreamSubscription<CapturePosition>? _locationSubscription;
  Future<void>? _locationCancellation;
  int _locationSession = 0;
  bool _locationBusy = false;
  bool _locationFailed = false;
  bool _guidanceEnabled = true;
  double _opacity = 0.5;
  String? _locationNote;
  DateTime _now() => widget.now?.call() ?? DateTime.now();
  bool get _hasFreshFirstPosition {
    final position = _position;
    if (position == null) return false;
    try {
      position.validateReading(_now());
      return true;
    } on CaptureFailure {
      return false;
    }
  }

  void _stopFirstLocationUpdates() {
    _locationSession++;
    _locationFreshnessTimer?.cancel();
    _locationFreshnessTimer = null;
    final subscription = _locationSubscription;
    _locationSubscription = null;
    if (subscription != null) {
      // The detached session cannot publish a fix after its listener is removed.
      _locationCancellation = subscription.cancel().catchError((Object _) {});
    }
  }

  Future<void> _startFirstLocationUpdates() async {
    if (widget.repeatTarget != null || !_active || !_opened || _saved != null) {
      return;
    }
    _stopFirstLocationUpdates();
    final session = _locationSession;
    await _locationCancellation;
    if (!mounted || !_active || !_opened || session != _locationSession) {
      return;
    }
    setState(() {
      _locationFailed = false;
      if (!_hasFreshFirstPosition) _locationNote = 'Getting GPS location…';
    });
    _locationFreshnessTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted &&
          _active &&
          !_busy &&
          !_hasFreshFirstPosition &&
          !_locationFailed &&
          _locationNote != 'Waiting for a fresh GPS fix…') {
        setState(() => _locationNote = 'Waiting for a fresh GPS fix…');
      }
    });
    try {
      _locationSubscription = widget.library.location.readings().listen(
        (position) {
          if (!mounted || !_active || _busy) return;
          try {
            position.validateReading(_now());
            setState(() {
              if (_position == null ||
                  !_hasFreshFirstPosition ||
                  position.accuracy < _position!.accuracy) {
                _position = position;
              }
              _locationFailed = false;
              _locationNote = null;
            });
          } on CaptureFailure {
            if (!_hasFreshFirstPosition) {
              setState(() {
                _locationFailed = false;
                _locationNote = 'Waiting for a more accurate GPS fix…';
              });
            }
          }
        },
        onError: (Object error) {
          if (mounted && _active && !_busy) {
            setState(() {
              _locationFailed = true;
              _locationNote = _message(error);
            });
          }
        },
      );
    } catch (error) {
      if (mounted && _active && session == _locationSession) {
        setState(() {
          _locationFailed = true;
          _locationNote = _message(error);
        });
      }
    }
  }

  double get _projectHeaderHeight =>
      52 * MediaQuery.textScalerOf(context).scale(14) / 14;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.repeatTarget != null) {
      _name.text = widget.repeatTarget!.name;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _active) unawaited(_openCamera());
      });
      _startGuidanceTimer();
    }
  }

  void _startGuidanceTimer() {
    if (widget.repeatTarget == null || _guidanceTimer?.isActive == true) return;
    _guidanceTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && _active && _ready && !_busy && _attempt == null) {
        if (_position != null && usableRepeatPosition(_position) == null) {
          setState(() => _position = null);
        }
        if (_guidanceEnabled) unawaited(_readGuidance());
      }
    });
  }

  Future<void> _readGuidance() async {
    if (_locationBusy || !_guidanceEnabled || !_active || _attempt != null) {
      return;
    }
    _locationBusy = true;
    if (mounted) {
      setState(() => _locationNote = 'Getting optional location guidance…');
    }
    try {
      final reading = await widget.library.location.current();
      final usable = usableRepeatPosition(reading);
      if (usable == null) throw const CaptureFailure('Location is not usable.');
      if (mounted && _active && _attempt == null) {
        setState(() {
          _position = usable;
          _locationNote = null;
        });
      }
    } catch (_) {
      _guidanceEnabled = false;
      if (mounted && _attempt == null) {
        setState(() {
          _position = null;
          _locationNote =
              'Location unavailable. You can still take another photo.';
        });
      }
    } finally {
      _locationBusy = false;
    }
  }

  void _retryGuidance() {
    _guidanceEnabled = true;
    unawaited(_readGuidance());
  }

  Future<void> _openLocationSettings() async {
    try {
      await widget.library.location.openSettings();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not open location settings. Open them from your phone settings and retry.',
        );
      }
    }
  }

  Future<void> _openAppSettings() async {
    try {
      await Geolocator.openAppSettings();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not open app settings. Open Oxbow permissions in phone settings.',
        );
      }
    }
  }

  Future<void> _focusAt(Offset point, Size viewport) async {
    try {
      final focused = await _camera!.focusAt(point, viewport);
      if (mounted) setState(() => _focusUnavailable = !focused);
    } catch (_) {
      if (mounted) setState(() => _focusUnavailable = true);
    }
  }

  Future<void> _openCamera() async {
    if (_initializing || _busy) return;
    FocusScope.of(context).unfocus();
    final name = _name.text.trim();
    if (name.isEmpty || name.length > maxSpotNameLength) {
      setState(
        () => _error = 'Enter a spot name between 1 and 200 characters.',
      );
      return;
    }
    setState(() {
      _initializing = true;
      _error = null;
      _sensorsPermissionDenied = false;
    });
    try {
      final scope = CommunityScope.maybeOf(context);
      if (scope != null && (!widget.accessChecked || _opened)) {
        try {
          await scope.spots.checkCaptureAccess(widget.project);
        } on SpotReadFailure catch (error) {
          if (!mounted || !_active) return;
          if (error.kind == SpotFailureKind.contributorBlocked) {
            await showCaptureBlockedDialog(context, widget.project);
            if (mounted && widget.repeatTarget != null) {
              Navigator.of(context).pop();
            }
            return;
          }
          // Preserve offline capture. The server checks again before publication.
          if (error.kind != SpotFailureKind.unavailable) rethrow;
        }
      }
      if (!mounted || !_active) return;
      _opened = true;
      _camera ??= widget.library.createCamera();
      if (widget.repeatTarget == null) unawaited(_startFirstLocationUpdates());
      await _initializeCamera();
      if (widget.repeatTarget != null && _ready && _guidanceEnabled) {
        unawaited(_readGuidance());
      }
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _initializing = false);
    }
  }

  Future<void> _initializeCamera() async {
    final revision = ++_revision;
    _ready = false;
    if (mounted) setState(() => _initializing = true);
    try {
      await _camera!.initialize();
      if (mounted && _active && revision == _revision) {
        setState(() {
          _ready = true;
          _error = null;
          _sensorsPermissionDenied = false;
        });
        if (_opened &&
            widget.repeatTarget == null &&
            _locationSubscription == null) {
          unawaited(_startFirstLocationUpdates());
        }
      }
    } catch (error) {
      if (mounted && revision == _revision) {
        _stopFirstLocationUpdates();
        setState(() {
          _error = _message(error);
          _sensorsPermissionDenied = error is CaptureSensorsPermissionDenied;
        });
      }
    } finally {
      if (mounted && revision == _revision) {
        setState(() => _initializing = false);
      }
    }
  }

  Future<void> _takePhotograph() async {
    if (_busy || !_ready || _attempt != null || !widget.library.ready) {
      return;
    }
    if (!await ensureGuidelinesAccepted(context)) return;
    if (!mounted) return;
    setState(() {
      _error = null;
    });
    final repository = widget.library.repository!;
    var photoSaved = false;
    try {
      CapturePosition? position;
      if (widget.repeatTarget == null) {
        position = _position;
        if (!_hasFreshFirstPosition) position = null;
      } else {
        position = usableRepeatPosition(_position);
      }
      if (!_active || !mounted || !_ready) {
        throw const CaptureFailure(
          'Capture was interrupted before the shutter. Retry.',
        );
      }
      setState(() {
        _busy = true;
        _savingPhoto = false;
        _capturedPhotoPath = null;
      });
      _stopFirstLocationUpdates();
      _position = position;
      final observationId = await saveCameraCapture(
        camera: _camera!,
        repository: repository,
        project: widget.project,
        spotName: _name.text,
        descriptionMarkdown: _description.text,
        position: position,
        repeatTarget: widget.repeatTarget,
        onIntentPrepared: (id) {
          _attempt = id;
          _guidanceTimer?.cancel();
        },
        onPhotoTaken: (sourcePath) {
          if (mounted) {
            setState(() {
              _savingPhoto = true;
              _capturedPhotoPath = sourcePath;
            });
          }
        },
      );
      photoSaved = true;
      if (mounted) {
        final saved = repository.records.singleWhere(
          (record) => record.id == observationId,
        );
        setState(() {
          _capturedPhotoPath = repository.files.file(saved.relativePath!).path;
        });
        try {
          await _camera?.close();
        } catch (_) {
          // The saved original remains ready even if camera release fails.
        }
        _camera = null;
        if (!mounted) return;
        setState(() => _ready = false);
        final decision = await Navigator.of(context)
            .push<CaptureReviewDecision>(
              MaterialPageRoute(
                builder: (_) => CaptureReviewScreen(
                  library: widget.library,
                  record: saved,
                  enabledMethods: widget.project.stabilisation.methods,
                ),
              ),
            );
        if (!mounted) return;
        if (decision == CaptureReviewDecision.retake) {
          setState(() {
            _saved = null;
            _attempt = null;
            _capturedPhotoPath = null;
          });
          _startGuidanceTimer();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_openCamera());
          });
          return;
        }
        if (decision == null || decision == CaptureReviewDecision.cancel) {
          Navigator.of(context).pop();
          return;
        }
        final confirmedRecord = repository.records.singleWhere(
          (record) => record.id == observationId,
        );
        setState(() => _saved = confirmedRecord);
        if (widget.repeatTarget == null) {
          final confirmed = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => SpotLocationScreen(
                library: widget.library,
                record: confirmedRecord,
                spots: widget.spots,
                initialGps: position,
                createTileProvider: widget.createTileProvider,
                project: widget.project,
              ),
            ),
          );
          if (mounted && confirmed == true) {
            final callback = widget.onSpotCreated;
            if (callback != null) {
              callback(
                repository.records.singleWhere(
                  (record) => record.id == saved.id,
                ),
              );
              Navigator.of(context).popUntil((route) => route.isFirst);
            } else {
              unawaited(
                Navigator.of(context).pushReplacement<void, void>(
                  MaterialPageRoute(
                    builder: (_) => CaptureDetailScreen(
                      library: widget.library,
                      id: saved.id,
                    ),
                  ),
                ),
              );
            }
          }
        } else {
          Navigator.of(context).pop();
        }
      }
    } catch (error) {
      var failureMessage = _message(error);
      if (_attempt != null && !photoSaved) {
        try {
          await repository.interrupted(_attempt!, error);
        } catch (_) {
          failureMessage =
              '$failureMessage Could not save the interrupted status. Check phone storage before retrying.';
        }
      }
      if (mounted) setState(() => _error = failureMessage);
    } finally {
      try {
        await _camera?.releaseOrientation();
      } catch (_) {
        // Keep the capture result; closing the camera also releases its orientation.
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _savingPhoto = false;
        });
        if (_attempt == null && _active && _ready) {
          unawaited(_startFirstLocationUpdates());
        }
        if (_active &&
            _resumeCamera &&
            !_ready &&
            _opened &&
            _attempt == null) {
          _resumeCamera = false;
          _initializeCamera();
        }
      }
    }
  }

  String _message(Object error) => error is CaptureFailure
      ? error.message
      : 'Could not complete capture. Check permissions and phone storage, then retry. Existing files were retained.';

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _active = true;
      if (widget.repeatTarget != null &&
          !_opened &&
          !_initializing &&
          _error == null) {
        unawaited(_openCamera());
      }
      if (_resumeCamera &&
          _opened &&
          !_busy &&
          _saved == null &&
          _attempt == null) {
        _resumeCamera = false;
        _initializeCamera();
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        (state == AppLifecycleState.inactive && !_initializing)) {
      _active = false;
      _resumeCamera = _resumeCamera || _ready;
      _initializing = false;
      _revision++;
      _stopFirstLocationUpdates();
      if (mounted) setState(() => _ready = false);
      _camera?.close().catchError((Object _) {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _revision++;
    _guidanceTimer?.cancel();
    _focusTimer?.cancel();
    _stopFirstLocationUpdates();
    _camera?.close().catchError((Object _) {});
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.library,
    builder: (context, _) {
      final takingPhotograph = _opened && _busy;
      final openingRepeatCamera =
          widget.repeatTarget != null &&
          !_ready &&
          _error == null &&
          _attempt == null &&
          !_busy;
      return PopScope(
        canPop: !_busy,
        child: Scaffold(
          appBar:
              openingRepeatCamera ||
                  takingPhotograph ||
                  (_opened && _ready && _attempt == null)
              ? null
              : AppBar(
                  title: Text(
                    widget.repeatTarget == null
                        ? 'New photo spot'
                        : 'Take another photo',
                  ),
                  bottom: !_opened && widget.repeatTarget == null
                      ? null
                      : _projectHeader(),
                ),
          bottomNavigationBar:
              openingRepeatCamera ||
                  takingPhotograph ||
                  (_opened && _ready && _attempt == null)
              ? null
              : !_opened && widget.repeatTarget == null
              ? _newSpotAction()
              : _captureAction(),
          body: openingRepeatCamera
              ? const Center(child: CircularProgressIndicator())
              : takingPhotograph && _camera == null
              ? _fullscreenPreview(null)
              : takingPhotograph || (_opened && _ready && _attempt == null)
              ? ValueListenableBuilder<CaptureOrientation?>(
                  valueListenable: _camera!.orientationChanges,
                  builder: (context, orientation, _) =>
                      _fullscreenPreview(orientation),
                )
              : SafeArea(
                  child: LayoutBuilder(
                    builder: (context, constraints) =>
                        _captureFlowContent(constraints),
                  ),
                ),
        ),
      );
    },
  );
}
