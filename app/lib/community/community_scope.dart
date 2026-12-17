import 'package:flutter/widgets.dart';

import '../spots/shared_spots.dart';
import 'community.dart';

class CommunityScope extends InheritedWidget {
  const CommunityScope({
    super.key,
    required this.community,
    required this.spots,
    required super.child,
  });

  final Community community;
  final SharedSpots spots;

  static CommunityScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CommunityScope>();

  static CommunityScope of(BuildContext context) => maybeOf(context)!;

  @override
  bool updateShouldNotify(CommunityScope oldWidget) =>
      community != oldWidget.community || spots != oldWidget.spots;
}
