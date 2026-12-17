import '../captures/capture_record.dart';
import '../spots/shared_spot.dart';

enum ReportReason {
  inappropriate('Inappropriate content'),
  privacy('Privacy concern'),
  spam('Spam or unrelated photo'),
  other('Other'),
  contributor('Contributor abuse');

  const ReportReason(this.label);
  final String label;
}

enum ReportAction {
  dismiss('Dismiss'),
  blockUploads('Block uploads'),
  removeSpot('Remove spot'),
  deletePhoto('Delete photo');

  const ReportAction(this.label);
  final String label;
}

class PhotoReport {
  const PhotoReport._(
    this.observationId,
    this.spotId,
    this.reasons,
    this.actions,
  );
  final String observationId;
  final String spotId;
  final List<ReportReason> reasons;
  final List<ReportAction> actions;

  static List<PhotoReport> parseQueue(Object? value) {
    const maxReports = 50;
    const malformed = SpotReadFailure(SpotFailureKind.malformed);
    if (value is! List || value.length > maxReports) throw malformed;
    final seen = <String>{};
    final reports = <PhotoReport>[];
    for (final row in value) {
      if (row is! Map<String, dynamic>) throw malformed;
      final id = row['id'];
      final spot = row['spot'];
      final kind = row['kind'];
      final reasons = row['reasons'];
      final blockable = row['blockable'];
      if (id is! String ||
          !isCaptureId(id) ||
          !seen.add(id) ||
          spot is! String ||
          !isCaptureId(spot) ||
          (kind != 'baseline' && kind != 'repeat') ||
          blockable is! bool ||
          reasons is! List ||
          reasons.isEmpty ||
          reasons.length > ReportReason.values.length) {
        throw malformed;
      }
      final parsed = <ReportReason>{};
      for (final value in reasons) {
        final reason = ReportReason.values.firstWhere(
          (candidate) => candidate.label == value,
          orElse: () => throw malformed,
        );
        if (!parsed.add(reason)) throw malformed;
      }
      reports.add(
        PhotoReport._(
          id,
          spot,
          List.unmodifiable(parsed),
          List.unmodifiable([
            ReportAction.dismiss,
            if (blockable) ReportAction.blockUploads,
            kind == 'baseline'
                ? ReportAction.removeSpot
                : ReportAction.deletePhoto,
          ]),
        ),
      );
    }
    return List.unmodifiable(reports);
  }
}
