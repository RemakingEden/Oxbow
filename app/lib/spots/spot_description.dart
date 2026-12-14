import '../api_contract_limits.dart';
import '../captures/capture_record.dart';
import '../projects/project.dart';
import 'shared_spot.dart';

class SpotDescription {
  const SpotDescription({required this.markdown, required this.revision});
  final String markdown;
  final int revision;

  factory SpotDescription.fromJson(
    Map<String, dynamic> json,
    Project project,
    String spotId,
  ) {
    final markdown = json['descriptionMarkdown'];
    final revision = json['revision'];
    if (json['installationId'] != project.installationId ||
        json['spotId'] != spotId ||
        !isCaptureId(spotId) ||
        markdown is! String ||
        markdown.length > maxSpotDescriptionLength ||
        revision is! int ||
        revision < 0) {
      throw const SpotReadFailure(SpotFailureKind.malformed);
    }
    return SpotDescription(markdown: markdown, revision: revision);
  }
}
