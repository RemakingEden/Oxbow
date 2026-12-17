import 'dart:typed_data';

import '../access/administrator_secrets.dart';
import '../projects/project.dart';
import '../spots/shared_spot.dart';
import '../spots/spot_api.dart';
import 'photo_report.dart';

class ReportService {
  ReportService(
    this._project,
    this._secrets,
    this._api, {
    required this._removeSpot,
    required this._deletePhoto,
  });
  final Project _project;
  final AdministratorSecrets _secrets;
  final SpotApi _api;
  final Future<void> Function(PhotoReport, String) _removeSpot;
  final Future<void> Function(PhotoReport, String) _deletePhoto;

  Future<String> _secret() async =>
      await _secrets.read(_project) ??
      (throw const SpotReadFailure(SpotFailureKind.access));

  Future<BlockedContributorPage> blockedUsers({String? after}) async =>
      _api.blockedContributors(_project, await _secret(), after: after);

  Future<void> unblockUploads(String contributorId) async =>
      _api.unblockUploads(_project, contributorId, await _secret());

  Future<List<PhotoReport>> load() async =>
      _api.reports(_project, await _secret());

  Future<Uint8List> image(PhotoReport report) async =>
      _api.reportImage(_project, report, await _secret());

  Future<void> resolve(PhotoReport report, ReportAction action) async {
    if (!report.actions.contains(action)) {
      throw const SpotReadFailure(SpotFailureKind.conflict);
    }
    final secret = await _secret();
    return switch (action) {
      ReportAction.dismiss => _api.dismissReport(_project, report, secret),
      ReportAction.blockUploads => _api.blockUploads(_project, report, secret),
      ReportAction.removeSpot => _removeSpot(report, secret),
      ReportAction.deletePhoto => _deletePhoto(report, secret),
    };
  }
}
