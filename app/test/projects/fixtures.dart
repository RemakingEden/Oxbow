Map<String, Object?> discovery({
  String id = '11111111-1111-4111-8111-111111111111',
  String name = 'Meadow',
}) => {
  'installationId': id,
  'name': name,
  'apiVersion': 1,
  'allowVisitorSpotCreation': false,
  'map': {
    'tileUrl': 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    'attribution': '© OpenStreetMap contributors',
  },
};
