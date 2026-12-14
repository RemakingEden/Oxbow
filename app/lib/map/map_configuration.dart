class MapConfiguration {
  const MapConfiguration({
    this.tileUrl = const String.fromEnvironment(
      'MAP_TILE_URL',
      defaultValue: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    ),
    this.attribution = const String.fromEnvironment(
      'MAP_ATTRIBUTION',
      defaultValue: '© OpenStreetMap contributors',
    ),
    this.attributionUrl = const String.fromEnvironment(
      'MAP_ATTRIBUTION_URL',
      defaultValue: 'https://www.openstreetmap.org/copyright',
    ),
  });
  final String tileUrl;
  final String attribution;
  final String attributionUrl;

  bool get isValid {
    bool safe(String input) {
      final uri = Uri.tryParse(input);
      return uri != null &&
          uri.scheme == 'https' &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty &&
          !uri.host.contains(RegExp(r'[\s%]'));
    }

    return safe(tileUrl) &&
        safe(attributionUrl) &&
        attribution.trim().isNotEmpty &&
        ['{z}', '{x}', '{y}'].every(tileUrl.contains);
  }
}
