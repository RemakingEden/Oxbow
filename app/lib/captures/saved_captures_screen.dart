import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../community/guidelines.dart';
import 'capture_library.dart';
import 'capture_record.dart';
import 'capture_upload.dart';
import 'capture_review_screen.dart';
import 'capture_screen.dart';
import 'repeat_capture.dart';
import 'spot_location_screen.dart';
import 'upload_status_card.dart';
import '../spots/shared_spot.dart';
import '../projects/project.dart';

String captureStatus(CaptureRecord record, {bool uploadActive = true}) =>
    record.isCorrupt
    ? 'Damaged capture metadata — original retained for recovery'
    : record.upload?.kind == UploadFailureKind.spotRemoved
    ? const CaptureUploadFailure(UploadFailureKind.spotRemoved).message
    : record.upload?.cancelled == true
    ? 'Upload cancelled — original saved on this phone'
    : switch (record.state) {
        CaptureState.complete => switch (record.upload?.state) {
          UploadState.pending => 'Saved on this phone — pending upload',
          UploadState.uploading =>
            uploadActive
                ? 'Uploading — original saved on this phone'
                : 'Upload needs confirmation — original saved on this phone',
          UploadState.uploaded =>
            _processingReceipt(record.upload?.receiptJson)
                ? 'Uploaded — processing for timeline; original kept on this phone'
                : 'Uploaded — original kept on this phone',
          UploadState.failed => 'Upload failed — original saved on this phone',
          null => 'Saved on this phone — not uploaded',
        },
        CaptureState.recovered => 'Recovered image — needs attention',
        CaptureState.awaitingLocation => 'Photograph saved — set spot location',
        CaptureState.review => 'Photograph saved — awaiting your review',
        CaptureState.discarded =>
          'Review canceled — original kept on this phone',
        CaptureState.capturing => 'Capture incomplete — needs attention',
        CaptureState.saving => 'Save incomplete — needs attention',
        CaptureState.attention => 'Needs attention — check saved original',
      };

bool _processingReceipt(String? receiptJson) {
  if (receiptJson == null) return false;
  try {
    final receipt = jsonDecode(receiptJson);
    return receipt is Map<String, dynamic> &&
        receipt['publicationState'] == 'processing';
  } catch (_) {
    return false;
  }
}

class SavedCapturesScreen extends StatelessWidget {
  const SavedCapturesScreen({
    super.key,
    required this.library,
    this.spots = const [],
    this.projects = const [],
    this.onSpotCreated,
    this.createTileProvider,
  });
  final CaptureLibrary library;
  final List<ScopedSpot> spots;
  final List<Project> projects;
  final ValueChanged<CaptureRecord>? onSpotCreated;
  final TileProvider Function()? createTileProvider;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Saved captures')),
    body: SafeArea(
      child: AnimatedBuilder(
        animation: library,
        builder: (context, _) {
          if (!library.ready) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(library.error ?? 'Opening saved captures…'),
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
          final records = library.repository!.records;
          if (records.isEmpty) {
            return const Center(
              child: Text('No photographs saved on this phone yet.'),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(12),
            children: [
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  Platform.isAndroid
                      ? 'Gallery copies are in Pictures/Oxbow. Originals stay in the app for recovery and upload.'
                      : library.uploads == null
                      ? 'These photographs are on this phone only.'
                      : 'Originals stay on this phone. Uploads go to the project shown for each photograph.',
                ),
              ),
              if (library.uploads != null) ...[
                TextButton.icon(
                  onPressed: library.uploads!.busy
                      ? null
                      : () => retryCaptureUploads(context, library.uploads!),
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('Retry uploads'),
                ),
                if (library.uploads!.error != null)
                  Text(library.uploads!.error!),
              ],
              for (final record in records)
                Card(
                  child: ListTile(
                    title: Text(
                      record.isCorrupt
                          ? 'Damaged capture metadata'
                          : record.intent?.spotName ?? 'Recovered photograph',
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          record.intent?.projectName ??
                              'Not assigned to a project',
                        ),
                        Text(
                          captureStatus(
                            record,
                            uploadActive: library.uploads?.busy ?? false,
                          ),
                        ),
                      ],
                    ),
                    isThreeLine: true,
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => CaptureDetailScreen(
                          library: library,
                          id: record.id,
                          spots: spots,
                          projects: projects,
                          onSpotCreated: onSpotCreated,
                          createTileProvider: createTileProvider,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}

class CaptureDetailScreen extends StatefulWidget {
  const CaptureDetailScreen({
    super.key,
    required this.library,
    required this.id,
    this.spots = const [],
    this.projects = const [],
    this.onSpotCreated,
    this.createTileProvider,
  });
  final CaptureLibrary library;
  final String id;
  final List<ScopedSpot> spots;
  final List<Project> projects;
  final ValueChanged<CaptureRecord>? onSpotCreated;
  final TileProvider Function()? createTileProvider;
  @override
  State<CaptureDetailScreen> createState() => _CaptureDetailScreenState();
}

class _CaptureDetailScreenState extends State<CaptureDetailScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _cancelUpload(CaptureRecord record) async {
    final uploads = widget.library.uploads;
    if (uploads == null || _busy) return;
    setState(() => _busy = true);
    try {
      await uploads.cancel(record.id);
      if (!mounted) return;
      final cancelled = widget.library.repository?.records
          .where((item) => item.id == record.id)
          .firstOrNull
          ?.upload
          ?.cancelled;
      if (cancelled == true &&
          record.intent?.isRepeat == false &&
          Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not cancel this upload. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resumeRetake(CaptureRecord record) async {
    final intent = record.intent;
    final project = widget.projects
        .where(
          (item) =>
              item.installationId == intent?.projectId &&
              item.baseUrl == intent?.baseUrl,
        )
        .firstOrNull;
    if (intent == null || project == null) {
      setState(
        () => _error = 'Reopen this project before retaking the photograph.',
      );
      return;
    }
    try {
      if (intent.reference == null) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => CaptureScreen(
              project: project,
              library: widget.library,
              spots: widget.spots,
              createTileProvider: widget.createTileProvider,
              onSpotCreated: widget.onSpotCreated,
            ),
          ),
        );
      } else {
        final path = intent.reviewReferencePath;
        if (path == null) {
          throw const CaptureFailure(
            'The reference photograph is unavailable.',
          );
        }
        final image = await widget.library.repository!.files.inspect(path);
        final target = await RepeatCaptureTarget.open(
          project: project,
          spotId: intent.spotId,
          name: intent.spotName,
          reference: intent.reference!,
          file: File(path),
          image: image,
        );
        if (!mounted) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) =>
                CaptureScreen.repeat(library: widget.library, target: target),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Could not reopen the camera. Reopen the project and try again.',
        );
      }
    }
  }

  Future<void> _rotateView() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.library.repository!.rotateView(widget.id);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Could not save view rotation. Check phone storage and retry.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _retry() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.library.repository!.retry(widget.id);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is CaptureFailure
              ? error.message
              : 'Could not retry save. Check phone storage.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _newSpotDetail(CaptureRecord record, File file) {
    final intent = record.intent!;
    final colours = Theme.of(context).colorScheme;
    final upload = record.upload;
    final isFailed = upload?.state == UploadState.failed;
    final canRetry =
        widget.library.uploads != null &&
        upload?.cancelled != true &&
        upload?.state != UploadState.uploaded;
    final description = intent.descriptionMarkdown?.trim() ?? '';
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.circle, size: 14, color: Color(0xFF777E78)),
              const SizedBox(width: 8),
              Text(
                intent.projectName,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            intent.spotName,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: AspectRatio(
              aspectRatio: 1.25,
              child: ColoredBox(
                color: Colors.black,
                child: RotatedBox(
                  quarterTurns: record.viewQuarterTurns,
                  child: Image.file(
                    file,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => const Center(
                      child: Text('This photo could not be displayed.'),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            MaterialLocalizations.of(context)
                .formatMediumDate(intent.capturedAt.toLocal()),
          ),
          const SizedBox(height: 12),
          UploadStatusCard(
            isFailed: isFailed,
            title: isFailed ? 'Spot upload failed' : 'Spot upload',
            message: isFailed
                ? upload?.error ?? 'Could not upload this spot. The photo is saved on your phone.'
                : captureStatus(
                    record,
                    uploadActive: widget.library.uploads?.busy ?? false,
                  ),
            showRetry: canRetry,
            showCancel: canRetry && upload != null,
            onRetry:
                widget.library.uploads == null ||
                    widget.library.uploads!.busy ||
                    _busy
                ? null
                : () => retryCaptureUploads(
                    context,
                    widget.library.uploads!,
                    retryId: record.id,
                  ),
            onCancel: _busy ? null : () => _cancelUpload(record),
          ),
          Container(
            margin: const EdgeInsets.only(top: 10, bottom: 12),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            decoration: BoxDecoration(
              color: colours.surface,
              border: Border.all(color: colours.outlineVariant),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'About this spot',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                if (description.isEmpty)
                  const Text('No description yet.')
                else
                  MarkdownBody(data: description),
              ],
            ),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_error != null) Text(_error!),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: AnimatedBuilder(
        animation: widget.library,
        builder: (context, _) {
          final record = widget.library.repository?.records
              .where((item) => item.id == widget.id)
              .firstOrNull;
          return Text(
            record?.state == CaptureState.complete &&
                    record?.intent?.isRepeat == false
                ? 'Photo spot'
                : 'Saved photograph',
          );
        },
      ),
      actions: [
        IconButton(
          tooltip: 'Rotate view',
          onPressed: _busy ? null : _rotateView,
          icon: const Icon(Icons.rotate_left),
        ),
      ],
    ),
    body: SafeArea(
      child: AnimatedBuilder(
        animation: widget.library,
        builder: (context, _) {
          final records = widget.library.repository?.records.where(
            (record) => record.id == widget.id,
          );
          if (records == null || records.isEmpty) {
            return const Center(
              child: Text(
                'Could not open this saved capture. Existing files were retained.',
              ),
            );
          }
          final record = records.single;
          final intent = record.intent;
          final file = record.relativePath == null
              ? (record.sourcePath == null ? null : File(record.sourcePath!))
              : widget.library.repository!.files.file(record.relativePath!);
          if (record.state == CaptureState.complete &&
              !record.isCorrupt &&
              intent?.isRepeat == false &&
              file != null) {
            return _newSpotDetail(record, file);
          }
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                record.isCorrupt
                    ? 'Damaged capture metadata'
                    : intent?.spotName ?? 'Recovered photograph',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text(
                record.upload?.state == UploadState.failed
                    ? record.upload?.error ??
                          'Upload failed. This photo is saved on your phone.'
                    : captureStatus(
                        record,
                        uploadActive: widget.library.uploads?.busy ?? false,
                      ),
              ),
              if (intent?.reference == null &&
                  record.state == CaptureState.complete &&
                  record.upload?.state != UploadState.uploaded &&
                  record.upload?.state != UploadState.failed)
                const Text(
                  'This spot will appear on the shared map after its upload succeeds.',
                ),
              if (record.state == CaptureState.review)
                FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          if (!await ensureGuidelinesAccepted(context) ||
                              !context.mounted) {
                            return;
                          }
                          final decision = await Navigator.of(context)
                              .push<CaptureReviewDecision>(
                                MaterialPageRoute(
                                  builder: (_) => CaptureReviewScreen(
                                    library: widget.library,
                                    record: record,
                                    enabledMethods:
                                        widget.projects
                                            .where(
                                              (project) =>
                                                  project.installationId ==
                                                      intent?.projectId &&
                                                  project.baseUrl ==
                                                      intent?.baseUrl,
                                            )
                                            .firstOrNull
                                            ?.stabilisation
                                            .methods ??
                                        const [],
                                  ),
                                ),
                              );
                          if (mounted &&
                              decision == CaptureReviewDecision.retake) {
                            await _resumeRetake(record);
                            return;
                          }
                          if (!mounted ||
                              decision != CaptureReviewDecision.confirm) {
                            return;
                          }
                          final updated = widget.library.repository?.records
                              .where((item) => item.id == record.id)
                              .firstOrNull;
                          if (updated?.state != CaptureState.awaitingLocation) {
                            return;
                          }
                          final confirmed = await Navigator.of(this.context)
                              .push<bool>(
                                MaterialPageRoute(
                                  builder: (_) => SpotLocationScreen(
                                    library: widget.library,
                                    record: updated!,
                                    spots: widget.spots,
                                    createTileProvider:
                                        widget.createTileProvider,
                                    project: widget.projects
                                        .where(
                                          (project) =>
                                              project.installationId ==
                                                  updated.intent?.projectId &&
                                              project.baseUrl ==
                                                  updated.intent?.baseUrl,
                                        )
                                        .firstOrNull,
                                  ),
                                ),
                              );
                          if (!mounted || confirmed != true) return;
                          final completed = widget.library.repository?.records
                              .where((item) => item.id == record.id)
                              .firstOrNull;
                          if (completed?.state != CaptureState.complete) {
                            return;
                          }
                          widget.onSpotCreated?.call(completed!);
                          if (widget.onSpotCreated != null) {
                            Navigator.of(this.context)
                                .popUntil((route) => route.isFirst);
                          }
                        },
                  icon: const Icon(Icons.rate_review_outlined),
                  label: const Text('Review photograph'),
                ),
              if (record.state == CaptureState.awaitingLocation)
                FilledButton.icon(
                  onPressed: () async {
                    final confirmed = await Navigator.of(context).push<bool>(
                      MaterialPageRoute<bool>(
                        builder: (_) => SpotLocationScreen(
                          library: widget.library,
                          record: record,
                          spots: widget.spots,
                          createTileProvider: widget.createTileProvider,
                          project: widget.projects
                              .where(
                                (project) =>
                                    project.installationId ==
                                        record.intent?.projectId &&
                                    project.baseUrl == record.intent?.baseUrl,
                              )
                              .firstOrNull,
                        ),
                      ),
                    );
                    if (!mounted || confirmed != true) return;
                    final callback = widget.onSpotCreated;
                    if (callback == null) return;
                    final completed = widget.library.repository?.records
                        .where((item) => item.id == record.id)
                        .firstOrNull;
                    if (completed == null ||
                        completed.state != CaptureState.complete) {
                      return;
                    }
                    callback(completed);
                    Navigator.of(this.context)
                        .popUntil((route) => route.isFirst);
                  },
                  icon: const Icon(Icons.place),
                  label: const Text('Set spot location'),
                ),
              if (widget.library.uploads?.error != null &&
                  record.upload?.state != UploadState.failed)
                Text(widget.library.uploads!.error!),
              if (widget.library.uploads != null &&
                  record.state == CaptureState.complete &&
                  record.intent != null &&
                  record.upload?.cancelled != true &&
                  record.upload?.state != UploadState.uploaded)
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: widget.library.uploads!.busy || _busy
                          ? null
                          : () => retryCaptureUploads(
                              context,
                              widget.library.uploads!,
                              retryId: record.id,
                            ),
                      icon: const Icon(Icons.cloud_upload_outlined),
                      label: const Text('Retry'),
                    ),
                    if (record.upload != null) ...[
                      const SizedBox(width: 12),
                      TextButton(
                        onPressed: _busy ? null : () => _cancelUpload(record),
                        child: const Text('Cancel'),
                      ),
                    ],
                  ],
                ),
              if (record.isCorrupt)
                const Text(
                  'Saved metadata cannot be read. The original and database record were retained for recovery.',
                )
              else if (intent == null)
                const Text(
                  'This image is not assigned to a project. Its original has been preserved for recovery.',
                )
              else ...[
                Text(intent.projectName),
                Text(intent.baseUrl),
              ],
              if (file != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: RotatedBox(
                    quarterTurns: record.viewQuarterTurns,
                    child: Image.file(
                      file,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Text(
                        'The image is missing or cannot be displayed. Existing records and files were retained.',
                      ),
                    ),
                  ),
                ),
              if (record.viewQuarterTurns != 0) ...[
                Text(
                  'View rotated ${(4 - record.viewQuarterTurns) % 4 * 90}° counterclockwise',
                ),
                const Text(
                  'Viewing rotation only; the original photograph is unchanged.',
                ),
              ],
              if (record.error != null) Text(record.error!),
              if (intent != null) ...[
                Text('Capture time: ${intent.capturedAt.toIso8601String()}'),
                Text(
                  'Timezone offset: ${intent.timezoneOffsetMinutes} minutes',
                ),
                if (intent.position != null) ...[
                  Text(
                    'Capture position: ${intent.position!.latitude}, ${intent.position!.longitude}',
                  ),
                  Text(
                    'Reported accuracy: ${intent.position!.accuracy.toStringAsFixed(1)} metres',
                  ),
                ] else
                  const Text('Capture location unavailable'),
                if (intent.reference != null) ...[
                  const Text('Repeat photograph of an existing spot'),
                  Text(
                    'Spot position: ${intent.reference!.latitude}, ${intent.reference!.longitude}',
                  ),
                ],
                Text('Orientation: ${intent.settings.orientation.name}'),
                const Text('Compass and tilt: not collected'),
              ],
              if (!record.isCorrupt &&
                  record.state != CaptureState.complete &&
                  record.state != CaptureState.awaitingLocation &&
                  record.sourcePath != null)
                TextButton(
                  onPressed: _busy ? null : _retry,
                  child: const Text('Retry save'),
                ),
              if (_busy) const LinearProgressIndicator(),
              if (_error != null) Text(_error!),
            ],
          );
        },
      ),
    ),
  );
}
