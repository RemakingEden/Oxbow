class ProjectAccess {
  const ProjectAccess({
    required this.installationId,
    required this.isAdministrator,
    required this.canCreateSpots,
  });
  final String installationId;
  final bool isAdministrator;
  final bool canCreateSpots;
}
