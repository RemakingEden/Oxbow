import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';

class TestTileProvider extends TileProvider {
  TestTileProvider({this.fail = false});
  final bool fail;
  static final _image = File('test/fixtures/map_tile.png').readAsBytesSync();
  @override
  ImageProvider<Object> getImage(
    TileCoordinates coordinates,
    TileLayer options,
  ) => MemoryImage(fail ? Uint8List.fromList([0, 1, 2]) : _image);
}
