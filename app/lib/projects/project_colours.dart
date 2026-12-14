import 'package:flutter/painting.dart';

class ProjectColours {
  static const _palette = <int, String>{
    0xff0072b2: 'Blue',
    0xffd55e00: 'Vermilion',
    0xff009e73: 'Green',
    0xffcc79a7: 'Purple',
    0xffe69f00: 'Orange',
    0xff56b4e9: 'Sky blue',
    0xff6a3d9a: 'Violet',
    0xff666666: 'Grey',
  };
  static const _goldenAngle = 137.50776405;

  static int next(Iterable<int> assigned) {
    final used = assigned.toSet();
    for (final colour in _palette.keys) {
      if (!used.contains(colour)) return colour;
    }
    for (var index = 1; ; index++) {
      final colour = HSLColor.fromAHSL(
        1,
        (index * _goldenAngle) % 360,
        .65,
        .42,
      ).toColor().toARGB32();
      if (!used.contains(colour)) return colour;
    }
  }

  static String name(int colour) =>
      _palette[colour] ??
      'Colour #${(colour & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';
}
