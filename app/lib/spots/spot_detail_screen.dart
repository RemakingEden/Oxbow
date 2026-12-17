import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../access/administrator_secrets.dart';
import '../access/project_access_api.dart';
import '../captures/capture_blocked_dialog.dart';
import '../captures/capture_library.dart';
import '../captures/capture_record.dart';
import '../captures/capture_screen.dart';
import '../captures/capture_upload.dart';
import '../captures/repeat_capture.dart';
import '../community/community_scope.dart';
import '../community/guidelines.dart';
import 'published_observation.dart';
import 'removed_spot.dart';
import 'shared_spot.dart';
import 'shared_spots.dart';
import 'spot_description.dart';
import 'spot_description_editor.dart';
import 'spot_load_message.dart';
import 'spot_photo_timeline.dart';

class SpotDetailScreen extends StatefulWidget {
  const SpotDetailScreen({
    super.key,
    required this.library,
    required this.selected,
    required this.colour,
    this.accessApi,
    this.administratorSecrets,
    this.captureLibrary,
  });
  final CaptureLibrary? captureLibrary;
  final SharedSpots library;
  final ScopedSpot selected;
  final int colour;
  final ProjectAccessApi? accessApi;
  final AdministratorSecrets? administratorSecrets;
  @override
  State<SpotDetailScreen> createState() => _SpotDetailScreenState();
}

class _SpotDetailScreenState extends State<SpotDetailScreen> {
  final _timelineController = SpotPhotoTimelineController();
  File? _reference;
  String? _error;
  bool _loading = false;
  int _revision = 0;
  bool _starting = false;
  String? _captureError;
  SpotDescription? _description;
  String? _administratorSecret;
  RemovedSpot? _removed;
  bool _removalBusy = false;
  bool _returningAfterRemoval = false;
  bool _photoRemovalBusy = false;
  @override
  void initState() {
    super.initState();
    widget.captureLibrary?.addListener(_captureChanged);
    widget.library.addListener(_libraryChanged);
    _removed = widget.library.removalFor(widget.selected);
    _load();
    _loadDescription();
    _checkAdministrator();
  }

  void _captureChanged() {
    if (mounted) setState(() {});
  }

  void _libraryChanged() {
    if (!mounted) return;
    final current = widget.library.removalFor(widget.selected);
    if (current != _removed) setState(() => _removed = current);
  }

  @override
  void dispose() {
    widget.captureLibrary?.removeListener(_captureChanged);
    widget.library.removeListener(_libraryChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(SpotDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.captureLibrary != widget.captureLibrary) {
      oldWidget.captureLibrary?.removeListener(_captureChanged);
      widget.captureLibrary?.addListener(_captureChanged);
    }
    if (oldWidget.library != widget.library) {
      oldWidget.library.removeListener(_libraryChanged);
      widget.library.addListener(_libraryChanged);
      _removed = widget.library.removalFor(widget.selected);
    }
    if (photoTimelineSource(oldWidget.library, oldWidget.selected) !=
        photoTimelineSource(widget.library, widget.selected)) {
      _reference = null;
      _starting = false;
      _captureError = null;
      _load();
      _description = null;
      _administratorSecret = null;
      _loadDescription();
      _checkAdministrator();
    }
  }

  Future<void> _checkAdministrator() async {
    final secrets = widget.administratorSecrets;
    final accessApi = widget.accessApi;
    if (secrets == null || accessApi == null) return;
    final selected = widget.selected;
    try {
      final secret = await secrets.read(selected.project);
      if (secret == null) return;
      final access = await accessApi.check(selected.project, secret: secret);
      if (mounted &&
          widget.selected.key == selected.key &&
          access.isAdministrator) {
        setState(() => _administratorSecret = secret);
      }
    } catch (_) {
      // The pencil is available only after current administrator access is verified.
    }
  }

  Future<void> _loadDescription() async {
    final selected = widget.selected;
    try {
      final cached = await widget.library.cachedDescription(selected);
      if (mounted && widget.selected.key == selected.key && cached != null) {
        setState(() => _description = cached);
      }
      final current = await widget.library.refreshDescription(selected);
      if (mounted && widget.selected.key == selected.key) {
        setState(() => _description = current);
      }
    } catch (_) {
      // Description is optional; keep any cached version and retry on refresh.
    }
  }

  Future<void> _editDescription() async {
    final secret = _administratorSecret;
    final current = _description;
    if (secret == null || current == null) return;
    final updated = await Navigator.of(context).push<SpotDescription>(
      MaterialPageRoute(
        builder: (_) => SpotDescriptionEditor(
          library: widget.library,
          selected: widget.selected,
          current: current,
          secret: secret,
        ),
      ),
    );
    if (mounted && updated != null) setState(() => _description = updated);
  }

  Widget _aboutSection() {
    final markdown = _description?.markdown ?? '';
    final colours = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(top: 10, bottom: 12),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        border: Border.all(color: colours.outlineVariant),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'About this spot',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (_administratorSecret != null && _removed == null)
                IconButton(
                  key: const ValueKey('edit-spot-description'),
                  tooltip: 'Edit description',
                  onPressed: _description == null ? null : _editDescription,
                  icon: const Icon(Icons.edit_outlined),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (markdown.trim().isNotEmpty)
            MarkdownBody(
              data: markdown,
              imageBuilder: (_, _, _) => const SizedBox.shrink(),
              onTapLink: (_, href, _) {
                final uri = Uri.tryParse(href ?? '');
                if (uri != null &&
                    (uri.scheme == 'https' || uri.scheme == 'http')) {
                  launchUrl(uri, mode: LaunchMode.externalApplication);
                }
              },
            )
          else if (_administratorSecret != null && _removed == null)
            TextButton.icon(
              onPressed: _description == null ? null : _editDescription,
              icon: const Icon(Icons.add),
              label: const Text('Add a description'),
            )
          else
            Text(
              'No description has been added yet.',
              style: TextStyle(color: colours.onSurfaceVariant),
            ),
        ],
      ),
    );
  }

  List<CaptureRecord> get _localRepeats {
    final records = widget.captureLibrary?.repository?.records;
    if (records == null) return const [];
    return records.where((record) {
      final intent = record.intent;
      return intent != null &&
          intent.isRepeat &&
          intent.spotId == widget.selected.spot.spotId &&
          intent.projectId == widget.selected.project.installationId &&
          intent.baseUrl == widget.selected.project.baseUrl &&
          record.state == CaptureState.complete &&
          record.relativePath != null &&
          record.image != null &&
          record.upload?.state != UploadState.uploaded &&
          record.upload?.cancelled != true;
    }).toList();
  }

  bool get _hasProcessingRepeat =>
      widget.captureLibrary?.repository?.records.any((record) {
        final intent = record.intent;
        if (intent == null ||
            !intent.isRepeat ||
            intent.spotId != widget.selected.spot.spotId ||
            intent.projectId != widget.selected.project.installationId ||
            intent.baseUrl != widget.selected.project.baseUrl ||
            record.upload?.state != UploadState.uploaded) {
          return false;
        }
        try {
          final receipt = jsonDecode(record.upload?.receiptJson ?? '');
          return receipt is Map<String, dynamic> &&
              receipt['publicationState'] == 'processing';
        } catch (_) {
          return false;
        }
      }) ??
      false;

  Future<void> _cancelRepeat(CaptureRecord record) async {
    try {
      setState(() => _captureError = null);
      await widget.captureLibrary?.uploads?.cancel(record.id);
    } catch (_) {
      if (mounted) {
        setState(
          () => _captureError = 'Could not cancel this upload. Try again.',
        );
      }
    }
  }

  Future<void> _load() async {
    final revision = ++_revision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final file = await widget.library.reference(widget.selected);
      if (mounted && revision == _revision) setState(() => _reference = file);
    } catch (error) {
      if (mounted && revision == _revision) {
        setState(
          () => _error = spotLoadMessage(error, fallback: 'Photo unavailable.'),
        );
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _loading = false);
    }
  }

  Future<void> _takeAnotherPhoto() async {
    final captures = widget.captureLibrary;
    final file = _reference;
    if (CommunityScope.maybeOf(context)?.community.hidden(
          widget.selected.project,
          widget.selected.spot.observationId,
          widget.selected.spot.contributorId,
        ) ==
        true) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('The reference photo is hidden.')),
      );
      return;
    }
    if (captures == null || file == null || _starting) return;
    final revision = _revision;
    final selected = widget.selected;
    setState(() {
      _starting = true;
      _captureError = null;
    });
    try {
      final retryAfterSeconds = await widget.library.captureAvailability(
        selected,
        administratorSecret: _administratorSecret,
      );
      if (!mounted || revision != _revision) return;
      if (retryAfterSeconds > 0) {
        final minutes = (retryAfterSeconds / 60).ceil();
        final hours = minutes ~/ 60;
        final remainingMinutes = minutes % 60;
        final wait = hours == 0
            ? '$minutes ${minutes == 1 ? 'minute' : 'minutes'}'
            : '$hours ${hours == 1 ? 'hour' : 'hours'}${remainingMinutes == 0 ? '' : ' and $remainingMinutes ${remainingMinutes == 1 ? 'minute' : 'minutes'}'}';
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('A little time between photos'),
            content: Text(
              'This project spaces out photos at each spot to keep the timeline useful and avoid too many uploads at once. You can take another photo here in about $wait.',
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('OK'),
              ),
            ],
          ),
        );
        return;
      }
      await captures.open();
      if (!mounted || revision != _revision) return;
      if (!captures.ready) {
        throw const CaptureFailure(
          'Could not open capture storage. Check phone storage and try Take another photo again.',
        );
      }
      final target = await RepeatCaptureTarget.open(
        project: selected.project,
        spotId: selected.spot.spotId,
        name: selected.spot.name,
        reference: CaptureReference(
          observationId: selected.spot.observationId,
          latitude: selected.spot.latitude,
          longitude: selected.spot.longitude,
        ),
        file: file,
        image: selected.spot.image,
      );
      if (!mounted || revision != _revision) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => CaptureScreen.repeat(
            library: captures,
            target: target,
            accessChecked: true,
          ),
        ),
      );
    } catch (error) {
      if (mounted && revision == _revision) {
        if (error is SpotReadFailure &&
            error.kind == SpotFailureKind.contributorBlocked) {
          await showCaptureBlockedDialog(context, widget.selected.project);
          return;
        }
        setState(
          () => _captureError = error is CaptureFailure ? error.message : 'Could not start repeat capture. Existing photographs were retained.',
        );
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _starting = false);
    }
  }

  Future<bool> _confirmRemoval(
    String title,
    String message,
    String action,
  ) async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(action),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _changeRemoval(String action) async {
    final secret = _administratorSecret;
    if (secret == null || _removalBusy) return;
    final (title, message, label) = switch (action) {
      'mark' => (
        'Delete this spot?',
        'Visitors will no longer see this spot. You can restore it before its removal date.',
        'Delete spot',
      ),
      'restore' => (
        'Restore this spot?',
        'Visitors will be able to see this spot and its photos again.',
        'Restore',
      ),
      _ => (
        'Delete permanently?',
        'This spot and its photos will be permanently removed. This cannot be undone in the app.',
        'Delete permanently',
      ),
    };
    if (!await _confirmRemoval(title, message, label) || !mounted) return;
    setState(() {
      _removalBusy = true;
      _returningAfterRemoval = action == 'mark';
      _captureError = null;
    });
    try {
      if (action == 'mark') {
        await widget.library.markRemoved(widget.selected, secret);
        if (mounted) Navigator.of(context).pop();
      } else if (action == 'restore') {
        await widget.library.restoreRemoved(widget.selected, secret);
        if (mounted) setState(() => _removed = null);
      } else {
        await widget.library.permanentlyRemove(widget.selected, secret);
        if (mounted) Navigator.of(context).pop();
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _returningAfterRemoval = false;
          _captureError = spotLoadMessage(
            error,
            fallback: 'Could not update this spot. Try again.',
          );
        });
      }
    } finally {
      if (mounted) setState(() => _removalBusy = false);
    }
  }

  Future<void> _deletePhotograph(PublishedObservation observation) async {
    final secret = _administratorSecret;
    if (secret == null || _removed != null || _photoRemovalBusy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Permanently delete this photo?'),
        content: const Text(
          'This photo will be removed from the spot and cannot be restored. The first photo and the rest of the spot will stay.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete permanently'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _photoRemovalBusy = true;
      _captureError = null;
    });
    try {
      await widget.library.deletePhotograph(
        widget.selected,
        observation,
        secret,
      );
      await _timelineController.refresh();
    } catch (error) {
      if (mounted) {
        setState(
          () => _captureError = spotLoadMessage(
            error,
            fallback: 'Could not delete this photo. Try again.',
          ),
        );
        await _timelineController.refresh();
      }
    } finally {
      if (mounted) setState(() => _photoRemovalBusy = false);
    }
  }

  Widget _removedOverlay(RemovedSpot removed) {
    final remaining = removed.purgeAfter.difference(DateTime.now());
    final days = remaining.inDays + (remaining.inSeconds % 86400 > 0 ? 1 : 0);
    final date = MaterialLocalizations.of(context)
        .formatMediumDate(removed.purgeAfter.toLocal());
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Card(
          margin: const EdgeInsets.all(20),
          color: Theme.of(context).colorScheme.surface,
          elevation: 8,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.delete_outline,
                  color: Color(0xFFB53B36),
                  size: 34,
                ),
                const SizedBox(height: 12),
                Text(
                  'This spot is being deleted',
                  style: Theme.of(context).textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  'It will be permanently removed ${days <= 1 ? 'soon' : 'in $days days'} ($date).',
                  textAlign: TextAlign.center,
                ),
                if (_captureError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_captureError!, textAlign: TextAlign.center),
                  ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: _removalBusy
                      ? null
                      : () => _changeRemoval('restore'),
                  child: const Text('Restore'),
                ),
                TextButton(
                  onPressed: _removalBusy
                      ? null
                      : () => _changeRemoval('purge'),
                  child: const Text('Delete permanently'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _refreshPage() async {
    await Future.wait([
      _load(),
      _loadDescription(),
      _timelineController.refresh(),
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Photo spot'),
      actions: [
        if (_administratorSecret != null && _removed == null)
          IconButton(
            key: const ValueKey('delete-spot'),
            tooltip: 'Delete spot',
            icon: const Icon(Icons.delete_outline),
            onPressed: _removalBusy ? null : () => _changeRemoval('mark'),
          ),
      ],
    ),
    body: Stack(
      children: [
        SafeArea(
          child: RefreshIndicator(
            onRefresh: _refreshPage,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  children: [
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: Color(widget.colour),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.selected.project.name,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  widget.selected.spot.name,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                Builder(
                  builder: (context) {
                    final localRepeats = _localRepeats;
                    final uploads = widget.captureLibrary?.uploads;
                    return SpotPhotoTimeline(
                      key: ValueKey((
                        photoTimelineSource(widget.library, widget.selected),
                        localRepeats
                            .map(
                              (record) =>
                                  '${record.id}:${record.upload?.state.name}:${record.upload?.cancelled}',
                            )
                            .join('|'),
                      )),
                      library: widget.library,
                      selected: widget.selected,
                      reference: _reference,
                      referenceLoading: _loading,
                      referenceError: _error,
                      controller: _timelineController,
                      localCaptures: localRepeats,
                      localFiles: widget.captureLibrary?.repository?.files,
                      uploadBusy: uploads?.busy ?? false,
                      onRetryUpload: uploads == null
                          ? null
                          : (record) => retryCaptureUploads(
                              context,
                              uploads,
                              retryId: record.id,
                            ),
                      onCancelUpload: uploads == null ? null : _cancelRepeat,
                      onDeletePhoto:
                          _administratorSecret != null &&
                              _removed == null &&
                              !_photoRemovalBusy
                          ? _deletePhotograph
                          : null,
                      onTakePhoto:
                          _removed != null ||
                              widget.captureLibrary == null ||
                              _reference == null ||
                              _starting
                          ? null
                          : _takeAnotherPhoto,
                    );
                  },
                ),
                if (_captureError != null) Text(_captureError!),
                if (_hasProcessingRepeat)
                  const Text(
                    'Your photo is processing and will appear in the timeline when ready.',
                  ),
                if (_description != null) _aboutSection(),
              ],
            ),
          ),
        ),
        if (!_returningAfterRemoval && _removed != null)
          Positioned.fill(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 2.5, sigmaY: 2.5),
              child: ColoredBox(
                color: const Color(0x55000000),
                child: _removedOverlay(_removed!),
              ),
            ),
          ),
      ],
    ),
  );
}
