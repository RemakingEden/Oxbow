import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rewilding_app/captures/capture_focus.dart';

void main() {
  test('portrait cover crop maps visible edge inside the camera image', () {
    expect(
      mapVisibleFocusPoint(
        const Offset(0, 300),
        const Size(300, 600),
        const Size(300, 400),
      ).dx,
      closeTo(1 / 6, 0.001),
    );
    expect(
      mapVisibleFocusPoint(
        const Offset(150, 300),
        const Size(300, 600),
        const Size(300, 400),
      ),
      const Offset(0.5, 0.5),
    );
  });

  test('landscape cover crop maps visible top below preview edge', () {
    final point = mapVisibleFocusPoint(
      const Offset(300, 0),
      const Size(600, 300),
      const Size(400, 300),
    );
    expect(point.dx, 0.5);
    expect(point.dy, closeTo(1 / 6, 0.001));
  });
}
