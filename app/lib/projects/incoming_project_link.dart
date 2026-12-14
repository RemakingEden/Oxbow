class IncomingProjectLink {
  const IncomingProjectLink({required this.projectUrl, this.spotId});

  final String projectUrl;
  final String? spotId;

  static final _spotIdPattern = RegExp(
    r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
  );

  static IncomingProjectLink? fromUri(Uri link) {
    final isAppLink =
        (link.scheme == 'oxbow' || link.scheme == 'arta') &&
        link.host == 'open' &&
        (link.path.isEmpty || link.path == '/');
    final isViewerLink =
        link.scheme == 'https' &&
        link.hasAuthority &&
        link.host.isNotEmpty &&
        link.userInfo.isEmpty;
    if ((!isAppLink && !isViewerLink) ||
        link.hasFragment ||
        link.queryParametersAll.keys.any(
          (key) => key != 'projectUrl' && key != 'spotId',
        ) ||
        link.queryParametersAll['projectUrl']?.length != 1 ||
        (link.queryParametersAll['spotId']?.length ?? 0) > 1) {
      return null;
    }
    final input = link.queryParameters['projectUrl'];
    if (input == null) return null;
    final project = Uri.tryParse(input);
    if (project == null ||
        project.scheme != 'https' ||
        !project.hasAuthority ||
        project.host.isEmpty ||
        project.userInfo.isNotEmpty ||
        project.hasQuery ||
        project.hasFragment) {
      return null;
    }
    final spotId = link.queryParameters['spotId'];
    if (spotId != null && !_spotIdPattern.hasMatch(spotId)) return null;
    return IncomingProjectLink(
      projectUrl: project.toString().replaceFirst(RegExp(r'/+$'), ''),
      spotId: spotId,
    );
  }
}
