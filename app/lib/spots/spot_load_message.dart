import 'shared_spot.dart';

String spotLoadMessage(Object error, {required String fallback}) {
  if (error is SpotReadFailure && error.kind == SpotFailureKind.unavailable) {
    return 'Could not connect to this project.';
  }
  return fallback;
}
