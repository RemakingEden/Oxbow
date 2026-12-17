part of 'spot_photo_timeline.dart';

// Rendering remains in the timeline's library to use its private state.
extension _SpotPhotoTimelineLayout on _ScopedPhotoTimelineState {
  Widget _image(TimelinePhotograph frame, Key key, String pair) => Image.file(
    frame.file,
    key: key,
    fit: BoxFit.contain,
    gaplessPlayback: true,
    errorBuilder: (_, _, _) {
      _renderFailed(pair);
      return const SizedBox();
    },
  );

  Widget _photoLayer(TimelinePhotograph frame, Key key, String pair) => Stack(
    fit: StackFit.expand,
    children: [
      PhotoBackdrop(file: frame.file),
      _image(frame, key, pair),
    ],
  );

  Widget _viewport(Widget child) => LayoutBuilder(
    builder: (context, constraints) {
      final ratio =
          _referenceAspect ??
          _firstAspect ??
          (widget.fullscreen ? 4 / 3 : 1.25);
      final height = math.min(
        constraints.maxWidth / ratio,
        MediaQuery.sizeOf(context).height * .6,
      );
      return SizedBox(
        height: height,
        width: double.infinity,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Semantics(
                button: true,
                label: 'Open photograph fullscreen',
                child: GestureDetector(
                  key: const ValueKey('timeline-open-fullscreen'),
                  onTap:
                      _rows.isNotEmpty ||
                          (_reference != null && !_referenceHidden)
                      ? _openFullscreen
                      : null,
                  child: ColoredBox(color: Colors.black, child: child),
                ),
              ),
              if (!widget.fullscreen && _rows.length > 1) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton.filled(
                    tooltip: 'Previous photograph',
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black54,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _navigationBlocked || _value <= 0
                        ? null
                        : () => _select((_value.ceil() - 1).toDouble()),
                    icon: const Icon(Icons.chevron_left),
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: IconButton.filled(
                    tooltip: 'Next photograph',
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black54,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _navigationBlocked || _value >= _rows.length - 1
                        ? null
                        : () => _select((_value.floor() + 1).toDouble()),
                    icon: const Icon(Icons.chevron_right),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );

  bool _pairAligned(
    PublishedObservation earlierRow,
    PublishedObservation laterRow,
    String method,
    StabilisationStatus status,
  ) =>
      method != 'original' &&
      earlierRow.observationId != laterRow.observationId &&
      _isAligned(earlierRow, method, status) &&
      _isAligned(laterRow, method, status) &&
      (_isReference(earlierRow) ||
          _isReference(laterRow) ||
          status.forObservation(earlierRow.observationId, method)?.version ==
              status.forObservation(laterRow.observationId, method)?.version);

  Widget _photograph() {
    if (_shownPair == null ||
        _shownEarlierRow == null ||
        _shownLaterRow == null ||
        _imageError != null) {
      return ColoredBox(
        color: const Color(0xFF909792),
        child: Center(
          child: const Icon(
            Icons.photo_outlined,
            size: 56,
            color: Colors.white70,
          ),
        ),
      );
    }

    final earlierRow = _shownEarlierRow!;
    final laterRow = _shownLaterRow!;
    if (_shownPairHidden) {
      return _hiddenPhoto;
    }
    final earlierFrame = _frames[earlierRow.observationId]!;
    final laterFrame = _frames[laterRow.observationId]!;
    if (_pairAligned(earlierRow, laterRow, _shownMethod, _shownStatus)) {
      return Stack(
        fit: StackFit.expand,
        children: [
          PhotoBackdrop(file: earlierFrame.file),
          Opacity(
            opacity: _shownFraction,
            child: PhotoBackdrop(file: laterFrame.file),
          ),
          MaskedAlignmentBlend(
            earlier: earlierFrame.decoded,
            later: laterFrame.decoded,
            fraction: _shownFraction,
            fit: BoxFit.contain,
          ),
        ],
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        _photoLayer(
          earlierFrame,
          const ValueKey('timeline-earlier-image'),
          _shownPair!,
        ),
        if (earlierRow.observationId != laterRow.observationId)
          Opacity(
            key: const ValueKey('timeline-blend'),
            opacity: _shownFraction,
            child: _photoLayer(
              laterFrame,
              const ValueKey('timeline-later-image'),
              _shownPair!,
            ),
          ),
      ],
    );
  }

  List<Widget> _timelineContent() {
    final isPreparing = _refreshing || _preloading || _initialPrefetching;
    final showPair =
        _shownPair != null &&
        _shownEarlierRow != null &&
        _shownLaterRow != null &&
        _imageError == null;
    final earlierRow = showPair ? _shownEarlierRow! : _rows[_earlier];
    final laterRow = showPair ? _shownLaterRow! : _rows[_later];
    final dateLabel = earlierRow.observationId == laterRow.observationId
        ? 'Captured: ${photoTime(earlierRow.capturedAt)} (phone time)'
        : 'Blend: ${photoTime(earlierRow.capturedAt)} ↔ ${photoTime(laterRow.capturedAt)} (phone times)';
    return [
      _viewport(_photograph()),
      const SizedBox(height: 8),
      Semantics(
        key: const ValueKey('timeline-dates'),
        label: dateLabel,
        child: SizedBox(height: 48, child: _timelineTools()),
      ),
      if (isPreparing)
        Semantics(
          label: 'Preparing ${_methodLabel(_selectedMethod)} photos',
          child: const LinearProgressIndicator(
            key: ValueKey('timeline-preload-progress'),
          ),
        ),
      if (_initialPrefetching || _preloading)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'Getting photos ready. A large project can take up to a minute the first time; opening them later should be quicker.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      SizedBox(
        height: 40,
        child: Slider(
          key: const ValueKey('photo-timeline-slider'),
          value: _value,
          max: math.max(1, _rows.length - 1).toDouble(),
          semanticFormatterCallback: (value) =>
              'Photo ${(value + 1).toStringAsFixed(1)} of ${_rows.length}',
          onChanged: _rows.length < 2 || _navigationBlocked ? null : _select,
          onChangeStart: _rows.length < 2 || _navigationBlocked
              ? null
              : (_) => _dragging = true,
          onChangeEnd: _rows.length < 2 || _navigationBlocked
              ? null
              : (_) => _finishDrag(),
        ),
      ),
      if (_selectedLocal case final local?) ..._localUploadControls(local),
      ?_alignmentNote(),
      if (_imageError != null)
        Card(
          color: Theme.of(context).colorScheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _imageError!,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                TextButton(
                  onPressed: _retryImages,
                  child: const Text('Retry photographs'),
                ),
              ],
            ),
          ),
        ),
    ];
  }

  List<Widget> _localUploadControls(CaptureRecord record) {
    final upload = record.upload;
    final isFailed = upload?.state == UploadState.failed;
    final message = switch (upload?.state) {
      UploadState.failed =>
        upload?.error ??
            'Could not upload this image. The photo is saved on your phone.',
      UploadState.uploading =>
        'Uploading this photo. The original is saved on your phone.',
      _ => 'This photo is saved on your phone and waiting to upload.',
    };
    return [
      UploadStatusCard(
        key: const ValueKey('repeat-photo-progress'),
        isFailed: isFailed,
        title: isFailed ? 'Image upload failed' : 'Image upload',
        message: message,
        showRetry: isFailed,
        showCancel: upload != null,
        onRetry: widget.uploadBusy || widget.onRetryUpload == null
            ? null
            : () => widget.onRetryUpload!(record),
        onCancel: widget.onCancelUpload == null
            ? null
            : () => widget.onCancelUpload!(record),
      ),
    ];
  }

  PhotoMenu? _photoMenu(PublishedObservation? photo) {
    if (photo == null || CommunityScope.maybeOf(context) == null) return null;
    return PhotoMenu(
      widget.selected.project,
      photo.observationId,
      photo.contributorId,
      _visibilityChanged,
      enabled: _photoActionsReady,
    );
  }

  Widget _timelineTools() => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Expanded(
        child: Text(
          _rows.isEmpty
              ? (_referenceHidden ? '0 photos' : '1 photo')
              : '$_photoNumber of ${_rows.length} photos',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
      if (_displayedPhoto case final photo?) ...[
        if (widget.onDeletePhoto case final delete?
            when _photoActionsReady &&
                _earlier == _later &&
                photo.observationId != widget.selected.spot.observationId)
          IconButton(
            key: const ValueKey('delete-spot-photo'),
            tooltip: 'Delete this photo',
            onPressed: () => delete(photo),
            icon: const Icon(Icons.delete_outline),
          ),
        ?_photoMenu(photo),
      ],
      if (widget.onTakePhoto != null)
        Tooltip(
          message: 'Take another photo',
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.primary,
              foregroundColor: Theme.of(context).colorScheme.onPrimary,
              elevation: 0,
              shadowColor: Colors.transparent,
              side: BorderSide.none,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              shape: const StadiumBorder(),
            ),
            onPressed: widget.onTakePhoto,
            icon: const Icon(Icons.camera_alt_outlined, size: 20),
            label: const Text(
              'Take photo',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ),
    ],
  );

  Widget _photoHeader() {
    final earlierDate = _rows.isEmpty
        ? _photoDate(widget.selected.spot.capturedAt)
        : _photoDate(_rows[_earlier].capturedAt);
    final laterDate = _rows.isEmpty
        ? earlierDate
        : _photoDate(_rows[_later].capturedAt);
    final dates = earlierDate == laterDate
        ? earlierDate
        : '$earlierDate → $laterDate';
    return SizedBox(
      height: 40,
      child: Row(
        children: [
          Expanded(
            child: Text(
              dates,
              key: const ValueKey('selected-photo-label'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (_status.methods.isNotEmpty && !_pairHasLocal) ...[
            const SizedBox(width: 8),
            DropdownButton<String>(
              key: const ValueKey('stabilisation-method'),
              value: _selectedMethod,
              underline: const SizedBox.shrink(),
              isDense: true,
              items: [
                const DropdownMenuItem(
                  value: 'original',
                  child: Text('Original'),
                ),
                for (final method in _status.methods)
                  DropdownMenuItem(
                    value: method,
                    child: Text(_methodLabel(method)),
                  ),
                if (_selectedMethod != 'original' &&
                    !_status.methods.contains(_selectedMethod))
                  DropdownMenuItem(
                    value: _selectedMethod,
                    enabled: false,
                    child: Text(_methodLabel(_selectedMethod)),
                  ),
              ],
              onChanged: (method) {
                if (method == null) return;
                _refreshView(() {
                  _selectedMethod = method;
                  _methodChosen = true;
                  _preloading = true;
                });
                _acceptRows(_allRows);
                _requestPair();
                _schedulePrefetch();
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget? _alignmentNote() {
    if (_rows.isEmpty ||
        _selectedMethod == 'original' ||
        _pairHasLocal ||
        _shownPair == null ||
        _imageError != null) {
      return null;
    }
    final failed = {_earlier, _later}.where(
      (index) =>
          _status
              .forObservation(_rows[index].observationId, _selectedMethod)
              ?.state ==
          'failed',
    );
    if (failed.isEmpty &&
        _isAligned(_rows[_earlier], _selectedMethod, _status) &&
        _isAligned(_rows[_later], _selectedMethod, _status)) {
      return null;
    }
    final message = failed.isNotEmpty
        ? '${_methodLabel(_selectedMethod)} could not stabilise photo ${failed.first + 1}. Showing its original.'
        : 'Alignment is processing or unavailable. Showing the original.';
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        message,
        key: const ValueKey('alignment-preview-label'),
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
  }

  bool _isReference(PublishedObservation row) =>
      row.observationId == widget.selected.spot.observationId;

  bool _isAligned(
    PublishedObservation row,
    String method,
    StabilisationStatus status,
  ) =>
      _isReference(row) ||
      status.forObservation(row.observationId, method)?.state == 'ready';

  String _methodLabel(String method) => switch (method) {
    'sift_similarity' => 'SIFT similarity',
    'ecc_rigid' => 'ECC rigid',
    'sift_perspective' => 'SIFT perspective',
    _ => method,
  };

  Widget _fullscreenContent() {
    final hasRows = _rows.isNotEmpty;
    final earlier = hasRows ? _earlier : 0;
    final later = hasRows ? _later : 0;
    final dateLabel = !hasRows
        ? 'Reference photograph'
        : earlier == later
        ? '${photoTime(_rows[earlier].capturedAt)} · Photo ${earlier + 1} of ${_rows.length}'
        : '${photoTime(_rows[earlier].capturedAt)} to ${photoTime(_rows[later].capturedAt)} · Photos ${earlier + 1}–${later + 1} of ${_rows.length}';
    return FullscreenPhotoViewer(
      photoMenu: _photoMenu(_displayedPhoto),
      photograph: hasRows
          ? _photograph()
          : _referenceHidden
          ? _hiddenPhoto
          : _reference != null
          ? Stack(
              fit: StackFit.expand,
              children: [
                PhotoBackdrop(file: _reference!.file),
                Image.file(_reference!.file, fit: BoxFit.contain),
              ],
            )
          : const Center(child: CircularProgressIndicator()),
      title: widget.selected.spot.name,
      dateLabel: dateLabel,
      value: _value,
      photoCount: _rows.length,
      onChanged: _select,
      onChangeStart: (_) => _dragging = true,
      onChangeEnd: (_) => _finishDrag(),
      onPrevious: hasRows && _value > 0
          ? () => _select((_value.ceil() - 1).toDouble())
          : null,
      onNext: hasRows && _value < _rows.length - 1
          ? () => _select((_value.floor() + 1).toDouble())
          : null,
      onRetry: _imageError != null
          ? _retryImages
          : _historyError != null
          ? _refresh
          : null,
      onClose: () => Navigator.pop(context, _value),
    );
  }
}
