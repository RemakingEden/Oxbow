const supportEmail = 'support@oxbowapp.io';
const blockedExplanation =
    'This installation of Oxbow has been blocked from taking photos for this project.';
const contributorBlockedMessage =
    '$blockedExplanation For help, email $supportEmail.';

enum UploadState { pending, uploading, uploaded, failed }

enum UploadFailureKind {
  network,
  credentials,
  permission,
  identity,
  conflict,
  unsupported,
  invalid,
  original,
  receipt,
  storage,
  cancelled,
  spotUnavailable,
  spotRemoved,
  quota,
  cooldown,
  flagged,
  contributorBlocked,
}

class CaptureUploadFailure implements Exception {
  const CaptureUploadFailure(this.kind);
  final UploadFailureKind kind;
  bool get retryable => [
    UploadFailureKind.network,
    UploadFailureKind.receipt,
    UploadFailureKind.storage,
    UploadFailureKind.quota,
    UploadFailureKind.cooldown,
  ].contains(kind);
  String get message => switch (kind) {
    UploadFailureKind.network => 'Could not reach this project. Your original is safe on this phone. Retry when connected.',
    UploadFailureKind.credentials => 'Administrator access is required or was rejected. Open Project settings, then retry.',
    UploadFailureKind.permission => 'This project currently requires administrator access to create spots. Open Project settings, then retry.',
    UploadFailureKind.identity => 'The project identity or address changed. Check its connection before retrying. This photograph has not been redirected.',
    UploadFailureKind.conflict => 'The project identity or saved spot conflicts with this capture. Check the project before retrying.',
    UploadFailureKind.spotUnavailable => 'This spot or its repeat-upload endpoint is unavailable. Check the project or update its backend, then retry.',
    UploadFailureKind.spotRemoved => 'This spot is being deleted. This photo remains on your phone and cannot be uploaded.',
    UploadFailureKind.quota => 'This project has reached its daily photo limit. Your original is safe on this phone. Retry after the limit resets.',
    UploadFailureKind.cooldown => 'This spot needs a little more time before another photo can be added. Your photo is saved on this phone; try again later.',
    UploadFailureKind.contributorBlocked => contributorBlockedMessage,
    UploadFailureKind.flagged => 'This photo was flagged as potentially explicit and was not uploaded. Please take another photo.',
    UploadFailureKind.unsupported =>
      'This project backend needs an update to accept photo uploads.',
    UploadFailureKind.invalid => 'The project cannot accept this photograph or its metadata. The original has been retained.',
    UploadFailureKind.original => 'Could not verify the original JPEG for upload. It must be intact and no larger than 25 MiB. Existing files were retained.',
    UploadFailureKind.receipt => 'The project did not confirm this exact photograph. Retry safely with the original retained.',
    UploadFailureKind.storage => 'Could not read or save upload status. Check phone storage and retry. Original files were retained.',
    UploadFailureKind.cancelled =>
      'Upload interrupted. The original is retained for retry.',
  };
}

class CaptureUpload {
  const CaptureUpload({
    required this.state,
    required this.metadataJson,
    this.error,
    this.kind,
    this.retryable = false,
    this.receiptJson,
    this.cancelled = false,
  });
  final UploadState state;
  final String metadataJson;
  final String? error;
  final UploadFailureKind? kind;
  final bool retryable;
  final String? receiptJson;
  final bool cancelled;
}

class UploadReceipt {
  const UploadReceipt({
    required this.installationId,
    required this.spotId,
    required this.observationId,
    required this.checksum,
    required this.length,
    required this.mediaType,
    required this.receivedAt,
    this.publicationState = 'visible',
  });
  final String installationId;
  final String spotId;
  final String observationId;
  final String checksum;
  final int length;
  final String mediaType;
  final String receivedAt;
  final String publicationState;
  Map<String, Object> toJson() => {
    'installationId': installationId,
    'spotId': spotId,
    'observationId': observationId,
    'checksum': checksum,
    'length': length,
    'mediaType': mediaType,
    'receivedAt': receivedAt,
    'state': 'complete',
    if (publicationState == 'processing') 'publicationState': publicationState,
  };
}
