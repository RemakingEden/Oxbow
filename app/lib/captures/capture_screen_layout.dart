part of 'capture_screen.dart';

// Layout stays in the capture screen's library so it can use its private state.
extension _CaptureScreenLayout on _CaptureScreenState {
  Widget _preview({double? aspectRatio}) {
    final target = widget.repeatTarget;
    return LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _busy || !_ready
            ? null
            : (details) {
                final point = details.localPosition;
                _refreshView(() {
                  _focusPoint = point;
                  _focusUnavailable = false;
                });
                _focusTimer?.cancel();
                _focusTimer = Timer(const Duration(seconds: 2), () {
                  if (mounted) _refreshView(() => _focusPoint = null);
                });
                unawaited(_focusAt(point, constraints.biggest));
              },
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              _camera!.preview(aspectRatio: aspectRatio),
              if (target != null)
                IgnorePointer(
                  child: Opacity(
                    key: const ValueKey('reference-overlay'),
                    opacity: 1 - _opacity,
                    child: Image.file(target.file, fit: BoxFit.cover),
                  ),
                ),
              if (_focusPoint case final point?)
                Positioned(
                  left: point.dx - 24,
                  top: point.dy - 24,
                  child: IgnorePointer(
                    child: Container(
                      key: const ValueKey('focus-indicator'),
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.yellowAccent,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
                ),
              if (_focusUnavailable)
                const Positioned(
                  left: 16,
                  right: 16,
                  bottom: 100,
                  child: Text(
                    'Could not set focus here. You can still take the photo.',
                    style: _CaptureScreenState._previewTextStyle,
                    textAlign: TextAlign.center,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget? _projectHeader() {
    if (widget.repeatTarget != null || (_opened && _ready)) return null;
    return PreferredSize(
      preferredSize: Size.fromHeight(_projectHeaderHeight),
      child: SizedBox(
        height: _projectHeaderHeight,
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.project.name,
                style: Theme.of(context).textTheme.bodyMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                widget.project.baseUrl,
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget? _captureAction() {
    if (!_opened || (_saved == null && _attempt != null && !_busy)) return null;
    final fullscreen = _ready && _attempt == null;
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final sidePadding = fullscreen
        ? math.max(viewPadding.left, viewPadding.right)
        : 0.0;
    return SafeArea(
      left: !fullscreen,
      right: !fullscreen,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16 + sidePadding, 4, 16 + sidePadding, 8),
        child: FilledButton(
          onPressed: _saved != null
              ? () => Navigator.pop(context)
              : (!_ready || _busy ? null : _takePhotograph),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (_busy) ...[
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  _saved != null
                      ? 'Done'
                      : _busy
                      ? _savingPhoto
                            ? 'Saving photograph…'
                            : 'Hold still'
                      : 'Take photograph',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fullscreenPreview(CaptureOrientation? orientation) => LayoutBuilder(
    builder: (context, constraints) => Stack(
      fit: StackFit.expand,
      children: [
        if (_capturedPhotoPath case final path?)
          Image.file(
            File(path),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const ColoredBox(color: Colors.black),
          )
        else if (_camera == null)
          const ColoredBox(color: Colors.black)
        else if (widget.repeatTarget == null ||
            widget.repeatTarget!.matchesOrientation(orientation))
          _preview(aspectRatio: constraints.maxWidth / constraints.maxHeight)
        else
          _TurnPhonePrompt(
            orientationLabel: widget.repeatTarget!.orientationLabel!,
          ),
        if (_busy)
          Center(
            child: Container(
              key: const ValueKey('capture-hold-still'),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(color: Colors.white),
                  const SizedBox(height: 12),
                  Text(
                    _savingPhoto ? 'Saving photograph…' : 'Hold still',
                    style: _CaptureScreenState._previewTextStyle,
                  ),
                ],
              ),
            ),
          ),
        if (!_busy)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Container(
              key: const ValueKey('capture-top-bar'),
              color: Colors.transparent,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 16, 8),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'Back',
                        onPressed: _busy
                            ? null
                            : () => Navigator.maybePop(context),
                        color: Colors.white,
                        icon: const Icon(
                          Icons.arrow_back,
                          shadows: [Shadow(color: Colors.black, blurRadius: 4)],
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${_name.text.trim()} — ${widget.project.name}',
                              style: _CaptureScreenState._previewTextStyle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              widget.repeatTarget?.orientationLabel == null
                                  ? 'Frame your photo in portrait or landscape'
                                  : 'Hold phone ${widget.repeatTarget!.orientationLabel} to match reference',
                              style: _CaptureScreenState._previewTextStyle,
                              maxLines: 2,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (!_busy &&
            (widget.repeatTarget == null ||
                widget.repeatTarget!.matchesOrientation(orientation)))
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              key: const ValueKey('capture-bottom-controls'),
              color: Colors.transparent,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.repeatTarget != null) ...[
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            usableRepeatPosition(_position) == null
                                ? _locationNote ??
                                      'Location guidance is optional'
                                : 'About ${repeatDistance(_position!, widget.repeatTarget!.reference).round()} m from this spot',
                            style: _CaptureScreenState._previewTextStyle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (!_locationBusy && !_guidanceEnabled)
                          IconButton(
                            tooltip: 'Retry location guidance',
                            onPressed: _retryGuidance,
                            color: Colors.white,
                            icon: const Icon(Icons.my_location),
                          ),
                      ],
                    ),
                    Slider(
                      value: _opacity,
                      min: 0,
                      max: 1,
                      onChanged: _busy
                          ? null
                          : (value) => _refreshView(() => _opacity = value),
                    ),
                  ] else
                    Text(
                      _hasFreshFirstPosition
                          ? 'GPS accuracy ${_position!.accuracy.round()} m'
                          : _locationNote ?? 'Waiting for a fresh GPS fix…',
                      style: _CaptureScreenState._previewTextStyle,
                    ),
                  if (_error != null)
                    Text(_error!, style: _CaptureScreenState._previewTextStyle),
                  if (widget.repeatTarget == null && !_hasFreshFirstPosition)
                    TextButton(
                      onPressed: () => unawaited(_startFirstLocationUpdates()),
                      child: const Text('Retry location'),
                    ),
                  if (widget.repeatTarget == null && _locationFailed)
                    TextButton(
                      onPressed: _openLocationSettings,
                      child: const Text('Open settings'),
                    ),
                  _captureAction()!,
                ],
              ),
            ),
          ),
      ],
    ),
  );

  Widget _captureFlowContent(BoxConstraints constraints) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      if (!_opened) ...[
        if (widget.repeatTarget != null) ...[
          Text(
            widget.repeatTarget!.name,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const Text(
            'Use the reference overlay to line up this existing spot. Location is optional.',
          ),
        ] else
          _newSpotDetails(),
        if (widget.repeatTarget != null)
          FilledButton(
            onPressed: _initializing ? null : _openCamera,
            child: const Text('Open camera'),
          ),
        if (_initializing) const Center(child: CircularProgressIndicator()),
        const Text(
          'Your photograph is saved on this phone first. Uploads are attempted while the app is open.',
        ),
      ] else ...[
        Text(_name.text.trim(), maxLines: 1, overflow: TextOverflow.ellipsis),
        if (widget.repeatTarget != null) ...[
          if (usableRepeatPosition(_position) != null)
            Text(
              'About ${repeatDistance(_position!, widget.repeatTarget!.reference).round()} metres from this spot (GPS accuracy ${_position!.accuracy.round()} m)',
            ),
          if (_locationNote != null) Text(_locationNote!),
          if (!_locationBusy && !_guidanceEnabled && _attempt == null)
            TextButton(
              onPressed: _retryGuidance,
              child: const Text('Retry location guidance'),
            ),
        ],
        if (_position != null)
          Text(
            'Reported location accuracy: ${_position!.accuracy.toStringAsFixed(1)} metres',
          ),
        SizedBox(
          height: math.max(120.0, constraints.maxHeight * 0.6),
          child: Center(
            child: _saved != null
                ? Image.file(
                    File(
                      widget.library.repository!.files
                          .file(_saved!.relativePath!)
                          .path,
                    ),
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => const Text(
                      'Could not display the saved original. The original remains on this phone.',
                    ),
                  )
                : _ready
                ? _preview()
                : _initializing
                ? const CircularProgressIndicator()
                : const Text('Camera unavailable. Retry camera.'),
          ),
        ),
        if (_saved != null) ...[
          Text(
            captureStatus(
              widget.library.repository!.records.firstWhere(
                (record) => record.id == _saved!.id,
              ),
              uploadActive: widget.library.uploads?.busy ?? false,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ],
      if (_error != null && (_opened || widget.repeatTarget != null))
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Semantics(
            liveRegion: true,
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ),
      if (_opened && !_ready && !_initializing && !_busy && _attempt == null)
        TextButton(onPressed: _openCamera, child: const Text('Retry camera')),
      if (_error != null && !_busy && _attempt == null)
        TextButton(
          onPressed: _sensorsPermissionDenied
              ? _openAppSettings
              : _openLocationSettings,
          child: Text(
            _sensorsPermissionDenied ? 'Open app settings' : 'Open settings',
          ),
        ),
    ],
  );

  Widget _newSpotDetails() {
    final theme = Theme.of(context);
    final colours = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Create a photo spot', style: theme.textTheme.headlineSmall),
        const SizedBox(height: 8),
        Row(
          children: [
            Icon(Icons.circle, size: 10, color: colours.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                widget.project.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colours.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Semantics(
              liveRegion: true,
              child: Text(_error!, style: TextStyle(color: colours.error)),
            ),
          ),
        TextField(
          key: const ValueKey('spot-name'),
          controller: _name,
          enabled: !_initializing,
          maxLength: maxSpotNameLength,
          decoration: const InputDecoration(
            labelText: 'Spot name',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Text('Description (optional)', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('Write')),
            ButtonSegment(value: true, label: Text('Preview')),
          ],
          selected: {_descriptionPreview},
          onSelectionChanged: (selection) =>
              _refreshView(() => _descriptionPreview = selection.single),
        ),
        const SizedBox(height: 8),
        const SpotDescriptionHint(),
        const SizedBox(height: 12),
        if (_descriptionPreview)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 150),
            child: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _description,
              builder: (context, value, _) => MarkdownBody(
                data: value.text.isEmpty
                    ? '*Nothing to preview yet.*'
                    : value.text,
                imageBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
          )
        else
          TextField(
            key: const ValueKey('spot-description'),
            controller: _description,
            enabled: !_initializing,
            maxLength: maxSpotDescriptionLength,
            minLines: 4,
            maxLines: 6,
            decoration: const InputDecoration(
              hintText: 'What should people notice here?',
              border: OutlineInputBorder(),
            ),
          ),
        const SizedBox(height: 18),
      ],
    );
  }

  Widget _newSpotAction() => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: FilledButton.icon(
        onPressed: _initializing ? null : _openCamera,
        icon: const Icon(Icons.camera_alt_outlined),
        label: const Text('Open camera'),
      ),
    ),
  );
}

class _TurnPhonePrompt extends StatefulWidget {
  const _TurnPhonePrompt({required this.orientationLabel});

  final String orientationLabel;

  @override
  State<_TurnPhonePrompt> createState() => _TurnPhonePromptState();
}

class _TurnPhonePromptState extends State<_TurnPhonePrompt>
    with SingleTickerProviderStateMixin {
  late final AnimationController _turn = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xFF10221A),
    child: SafeArea(
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedBuilder(
              animation: _turn,
              builder: (context, child) => Transform.rotate(
                key: const ValueKey('turn-phone-animation'),
                angle:
                    (widget.orientationLabel == 'landscape'
                        ? _turn.value
                        : 1 - _turn.value) *
                    math.pi /
                    2,
                child: child,
              ),
              child: const Icon(
                Icons.smartphone,
                color: Colors.white,
                size: 80,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              'Turn your phone to ${widget.orientationLabel}',
              style: Theme.of(context).textTheme.headlineSmall
                  ?.copyWith(color: Colors.white),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            const Text(
              'Match the reference photograph to continue',
              style: TextStyle(color: Colors.white),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    ),
  );
}
