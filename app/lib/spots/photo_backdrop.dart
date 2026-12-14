import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

class PhotoBackdrop extends StatelessWidget {
  const PhotoBackdrop({super.key, required this.file});

  final File file;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      ImageFiltered(
        imageFilter: ui.ImageFilter.blur(
          sigmaX: 18,
          sigmaY: 18,
          tileMode: TileMode.clamp,
        ),
        child: Image.file(
          file,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xff18251d)),
        ),
      ),
      const ColoredBox(color: Color(0x40000000)),
    ],
  );
}
