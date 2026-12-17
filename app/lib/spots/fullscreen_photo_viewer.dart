import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class FullscreenPhotoViewer extends StatefulWidget {
  const FullscreenPhotoViewer({
    super.key,
    required this.photograph,
    required this.title,
    this.dateLabel,
    this.value = 0,
    this.photoCount = 1,
    this.onChanged,
    this.footer,
    required this.onClose,
    this.onChangeStart,
    this.onChangeEnd,
    this.onPrevious,
    this.onNext,
    this.onRetry,
    this.photoMenu,
  });

  final Widget photograph;
  final Widget? photoMenu;
  final String title;
  final String? dateLabel;
  final Widget? footer;
  final double value;
  final int photoCount;
  final ValueChanged<double>? onChanged;
  final VoidCallback onClose;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback? onRetry;

  @override
  State<FullscreenPhotoViewer> createState() => _FullscreenPhotoViewerState();
}

class _FullscreenPhotoViewerState extends State<FullscreenPhotoViewer> {
  static const _doubleTapScale = 2.5;
  static const _maximumZoomScale = 6.0;
  static const _zoomResetThreshold = 1.1;

  final _zoom = TransformationController();
  Offset _doubleTapPosition = Offset.zero;

  @override
  void initState() {
    super.initState();
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    );
  }

  @override
  void dispose() {
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    _zoom.dispose();
    super.dispose();
  }

  void _toggleZoom() {
    if (_zoom.value.getMaxScaleOnAxis() > _zoomResetThreshold) {
      _zoom.value = Matrix4.identity();
      return;
    }
    _zoom.value = Matrix4.identity()
      ..translateByDouble(
        -_doubleTapPosition.dx * (_doubleTapScale - 1),
        -_doubleTapPosition.dy * (_doubleTapScale - 1),
        0,
        1,
      )
      ..scaleByDouble(_doubleTapScale, _doubleTapScale, 1, 1);
  }

  @override
  Widget build(BuildContext context) {
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    return Scaffold(
      key: const ValueKey('fullscreen-photo-viewer'),
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onDoubleTapDown: (details) =>
                _doubleTapPosition = details.localPosition,
            onDoubleTap: _toggleZoom,
            child: InteractiveViewer(
              key: const ValueKey('fullscreen-photo-zoom'),
              transformationController: _zoom,
              minScale: 1,
              maxScale: _maximumZoomScale,
              child: SizedBox.expand(child: widget.photograph),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black87, Colors.transparent],
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Close fullscreen',
                      color: Colors.white,
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close),
                    ),
                    Expanded(
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                    if (widget.photoMenu case final menu?)
                      IconTheme.merge(
                        data: const IconThemeData(color: Colors.white),
                        child: menu,
                      ),
                    IconButton(
                      tooltip: 'Reset zoom',
                      color: Colors.white,
                      onPressed: () => _zoom.value = Matrix4.identity(),
                      icon: const Icon(Icons.fit_screen),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (widget.photoCount > 1)
            SafeArea(
              child: Align(
                alignment: Alignment.centerLeft,
                child: IconButton.filled(
                  tooltip: 'Previous photograph',
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: widget.onPrevious,
                  icon: const Icon(Icons.chevron_left),
                ),
              ),
            ),
          if (widget.photoCount > 1)
            SafeArea(
              child: Align(
                alignment: Alignment.centerRight,
                child: IconButton.filled(
                  tooltip: 'Next photograph',
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: widget.onNext,
                  icon: const Icon(Icons.chevron_right),
                ),
              ),
            ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black87],
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, 12, 16, landscape ? 4 : 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.onRetry != null)
                        TextButton(
                          onPressed: widget.onRetry,
                          child: const Text(
                            'Retry photographs',
                            style: TextStyle(color: Colors.white),
                          ),
                        ),
                      ?widget.footer,
                      if (widget.dateLabel case final label?)
                        Text(
                          label,
                          key: const ValueKey('fullscreen-photo-date'),
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white),
                        ),
                      if (widget.onChanged != null)
                        Slider(
                          key: const ValueKey('fullscreen-photo-slider'),
                          value: widget.value,
                          max: math.max(1, widget.photoCount - 1).toDouble(),
                          activeColor: Colors.white,
                          inactiveColor: Colors.white38,
                          onChanged: widget.photoCount > 1
                              ? widget.onChanged
                              : null,
                          onChangeStart: widget.onChangeStart,
                          onChangeEnd: widget.onChangeEnd,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
