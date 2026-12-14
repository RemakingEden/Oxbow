import 'shared_spot.dart';

class RemovedSpot {
  const RemovedSpot({
    required this.spot,
    required this.recycledAt,
    required this.purgeAfter,
  });
  final PublishedSpot spot;
  final DateTime recycledAt;
  final DateTime purgeAfter;

  factory RemovedSpot.fromJson(Map<String, dynamic> json) {
    final spot = PublishedSpot.fromJson(json);
    final recycledAt = json['recycledAt'];
    final purgeAfter = json['purgeAfter'];
    if (recycledAt is! String ||
        purgeAfter is! String ||
        !validSpotTimestamp(recycledAt) ||
        !validSpotTimestamp(purgeAfter)) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    final start = DateTime.parse(recycledAt);
    final end = DateTime.parse(purgeAfter);
    if (!end.isAfter(start)) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    return RemovedSpot(spot: spot, recycledAt: start, purgeAfter: end);
  }
}
