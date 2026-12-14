import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/spots/masked_alignment_blend.dart';

Future<ui.Image> pixels(List<int> rgba, {int width = 2, int height = 1}) {
  final result = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    Uint8List.fromList(rgba),
    width,
    height,
    ui.PixelFormat.rgba8888,
    result.complete,
  );
  return result.future;
}

void main() {
  testWidgets('alignment blend uses only pixels covered by both images', (
    tester,
  ) async {
    final earlier = (await tester.runAsync(
      () => pixels([255, 0, 0, 255, 0, 255, 0, 255]),
    ))!;
    final later = (await tester.runAsync(
      () => pixels([0, 0, 255, 255, 0, 0, 255, 0]),
    ))!;
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: const ValueKey('blend-capture'),
              child: SizedBox(
                width: 2,
                height: 1,
                child: ColoredBox(
                  color: Colors.black,
                  child: MaskedAlignmentBlend(
                    earlier: earlier,
                    later: later,
                    fraction: .5,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('blend-capture')),
      );
      final image = (await tester.runAsync(
        () => boundary.toImage(pixelRatio: 1),
      ))!;
      final data = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      image.dispose();
      final values = data!.buffer.asUint8List();
      expect(values[0], inInclusiveRange(120, 135));
      expect(values[2], inInclusiveRange(120, 135));
      expect(values.sublist(4, 8), [0, 0, 0, 255]);
    } finally {
      earlier.dispose();
      later.dispose();
    }
  });

  testWidgets('different image ratios keep their shape in a fixed frame', (
    tester,
  ) async {
    final earlier = (await tester.runAsync(
      () => pixels(
        List.filled(4 * 2, 0).expand((_) => [255, 0, 0, 255]).toList(),
        width: 4,
        height: 2,
      ),
    ))!;
    final later = (await tester.runAsync(
      () => pixels(
        List.filled(2 * 4, 0).expand((_) => [0, 0, 255, 255]).toList(),
        width: 2,
        height: 4,
      ),
    ))!;
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: const ValueKey('blend-ratio-capture'),
              child: SizedBox(
                width: 4,
                height: 4,
                child: ColoredBox(
                  color: Colors.black,
                  child: MaskedAlignmentBlend(
                    earlier: earlier,
                    later: later,
                    fraction: .5,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('blend-ratio-capture')),
      );
      final image = (await tester.runAsync(
        () => boundary.toImage(pixelRatio: 1),
      ))!;
      final data = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      image.dispose();
      final values = data!.buffer.asUint8List();
      List<int> pixel(int x, int y) =>
          values.sublist((y * 4 + x) * 4, (y * 4 + x + 1) * 4);
      expect(pixel(0, 1), [0, 0, 0, 255]);
      expect(pixel(1, 1)[0], inInclusiveRange(120, 135));
      expect(pixel(1, 1)[2], inInclusiveRange(120, 135));
      expect(pixel(3, 2), [0, 0, 0, 255]);
    } finally {
      earlier.dispose();
      later.dispose();
    }
  });
}
