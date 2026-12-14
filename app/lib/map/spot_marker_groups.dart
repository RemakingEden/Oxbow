import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

const spotMarkerWidthPixels = 80.0;
const spotMarkerHeightPixels = 72.0;

LatLng centerOfSpotGroup<T>(
  List<T> group,
  MapCamera camera,
  LatLng Function(T) pointOf,
) {
  if (group.length == 1) return pointOf(group.first);

  // Average screen positions so the marker stays centered after zoom or rotation.
  var screenCenter = Offset.zero;
  for (final selected in group) {
    screenCenter += camera.latLngToScreenOffset(pointOf(selected));
  }
  return camera.screenOffsetToLatLng(screenCenter / group.length.toDouble());
}

List<List<T>> groupSpotsByMarkerOverlap<T>(
  List<T> spots,
  MapCamera camera,
  LatLng Function(T) pointOf,
) {
  final screenPositions = [
    for (final selected in spots)
      camera.latLngToScreenOffset(pointOf(selected)),
  ];
  final parents = List<int>.generate(spots.length, (index) => index);
  int rootOf(int index) {
    while (parents[index] != index) {
      parents[index] = parents[parents[index]];
      index = parents[index];
    }
    return index;
  }

  void join(int firstIndex, int secondIndex) {
    final firstRoot = rootOf(firstIndex);
    final secondRoot = rootOf(secondIndex);
    parents[math.max(firstRoot, secondRoot)] = math.min(firstRoot, secondRoot);
  }

  final spotIndexesByCell = <(int, int), List<int>>{};
  for (var index = 0; index < screenPositions.length; index++) {
    final position = screenPositions[index];
    final cellX = (position.dx / spotMarkerWidthPixels).floor();
    final cellY = (position.dy / spotMarkerHeightPixels).floor();
    for (var nearbyX = cellX - 1; nearbyX <= cellX + 1; nearbyX++) {
      for (var nearbyY = cellY - 1; nearbyY <= cellY + 1; nearbyY++) {
        final candidates = spotIndexesByCell[(nearbyX, nearbyY)];
        if (candidates == null) continue;
        if (nearbyX == cellX && nearbyY == cellY) {
          // Every pair in one cell overlaps, so one spot represents it.
          join(index, candidates.first);
          continue;
        }
        for (final candidateIndex in candidates) {
          final difference = position - screenPositions[candidateIndex];
          if (difference.dx.abs() < spotMarkerWidthPixels &&
              difference.dy.abs() < spotMarkerHeightPixels) {
            join(index, candidateIndex);
            break;
          }
        }
      }
    }
    spotIndexesByCell.putIfAbsent((cellX, cellY), () => []).add(index);
  }
  final groupsByRoot = <int, List<T>>{};
  for (var index = 0; index < spots.length; index++) {
    groupsByRoot.putIfAbsent(rootOf(index), () => []).add(spots[index]);
  }
  return groupsByRoot.values.toList();
}
