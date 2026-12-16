class StabilisationConfiguration {
  const StabilisationConfiguration({
    required this.enabled,
    required this.methods,
    required this.defaultMethod,
    this.showOnlyReadyDefault = false,
  });

  static const disabled = StabilisationConfiguration(
    enabled: false,
    methods: [],
    defaultMethod: 'original',
    showOnlyReadyDefault: false,
  );

  static const supportedMethods = {
    'sift_similarity',
    'ecc_rigid',
    'sift_perspective',
  };

  final bool enabled;
  final List<String> methods;
  final String defaultMethod;
  final bool showOnlyReadyDefault;

  factory StabilisationConfiguration.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['enabled'] is! bool ||
        value['methods'] is! List ||
        value['defaultMethod'] is! String ||
        (value.containsKey('showOnlyReadyDefault') &&
            value['showOnlyReadyDefault'] is! bool)) {
      throw const FormatException('Invalid stabilisation configuration');
    }
    final enabled = value['enabled'] as bool;
    final methodValues = value['methods'] as List;
    if (methodValues.any(
          (method) => method is! String || !supportedMethods.contains(method),
        ) ||
        methodValues.toSet().length != methodValues.length) {
      throw const FormatException('Invalid stabilisation methods');
    }
    final methods = List<String>.unmodifiable(methodValues.cast<String>());
    final defaultMethod = value['defaultMethod'] as String;
    final showOnlyReadyDefault =
        value['showOnlyReadyDefault'] as bool? ?? false;
    if ((!enabled && (methods.isNotEmpty || defaultMethod != 'original')) ||
        (enabled &&
            (methods.isEmpty ||
                (defaultMethod != 'original' &&
                    !methods.contains(defaultMethod)))) ||
        (showOnlyReadyDefault && (!enabled || defaultMethod == 'original'))) {
      throw const FormatException('Invalid stabilisation default');
    }
    return StabilisationConfiguration(
      enabled: enabled,
      methods: methods,
      defaultMethod: defaultMethod,
      showOnlyReadyDefault: showOnlyReadyDefault,
    );
  }

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'methods': methods,
    'defaultMethod': defaultMethod,
    'showOnlyReadyDefault': showOnlyReadyDefault,
  };
}

class UploadImagePolicy {
  const UploadImagePolicy({
    required this.maxEdge,
    required this.quality,
    this.maxBytes,
  });

  final int maxEdge;
  final int quality;
  final int? maxBytes;

  factory UploadImagePolicy.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        (value.length != 2 && value.length != 3) ||
        value.keys.any(
          (key) => !['maxEdge', 'quality', 'maxBytes'].contains(key),
        ) ||
        value['maxEdge'] is! int ||
        value['quality'] is! int ||
        (value['maxEdge'] as int) < 320 ||
        (value['maxEdge'] as int) > 4096 ||
        (value['quality'] as int) < 40 ||
        (value['quality'] as int) > 95 ||
        (value.containsKey('maxBytes') &&
            (value['maxBytes'] is! int ||
                (value['maxBytes'] as int) < 1 ||
                (value['maxBytes'] as int) > 25 * 1024 * 1024))) {
      throw const FormatException('Invalid upload image policy');
    }
    return UploadImagePolicy(
      maxEdge: value['maxEdge'] as int,
      quality: value['quality'] as int,
      maxBytes: value['maxBytes'] as int?,
    );
  }

  Map<String, int> toJson() {
    final result = {'maxEdge': maxEdge, 'quality': quality};
    if (maxBytes != null) result['maxBytes'] = maxBytes!;
    return result;
  }
}

class Project {
  const Project({
    required this.installationId,
    required this.name,
    required this.baseUrl,
    required this.allowVisitorSpotCreation,
    required this.tileUrl,
    required this.attribution,
    this.stabilisation = StabilisationConfiguration.disabled,
    this.uploadImage,
  });

  final String installationId;
  final String name;
  final String baseUrl;
  final bool allowVisitorSpotCreation;
  final String tileUrl;
  final String attribution;
  final StabilisationConfiguration stabilisation;
  final UploadImagePolicy? uploadImage;

  // Existing local caches use this exact installation-and-address key.
  static String connectionScopeFor(String installationId, String baseUrl) =>
      '$installationId|$baseUrl';

  String get connectionScope => connectionScopeFor(installationId, baseUrl);

  static final _uuid = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  factory Project.fromJson(Map<String, dynamic> json, String baseUrl) {
    final installationId = json['installationId'];
    final name = json['name'];
    final policy = json['allowVisitorSpotCreation'];
    final map = json['map'];
    if (installationId is! String ||
        !_uuid.hasMatch(installationId) ||
        name is! String ||
        name.trim().isEmpty ||
        name.length > 200 ||
        policy is! bool ||
        map is! Map<String, dynamic>) {
      throw const FormatException('Invalid project details');
    }
    final tileUrl = map['tileUrl'];
    final attribution = map['attribution'];
    if (tileUrl is! String ||
        attribution is! String ||
        attribution.trim().isEmpty ||
        attribution.length > 1000) {
      throw const FormatException('Invalid map details');
    }
    final tiles = Uri.tryParse(tileUrl);
    if (tiles == null ||
        tiles.scheme != 'https' ||
        tiles.host.isEmpty ||
        tiles.userInfo.isNotEmpty ||
        !['{z}', '{x}', '{y}'].every(tileUrl.contains)) {
      throw const FormatException('Invalid map provider');
    }
    return Project(
      installationId: installationId.toLowerCase(),
      name: name.trim(),
      baseUrl: baseUrl,
      allowVisitorSpotCreation: policy,
      tileUrl: tileUrl,
      attribution: attribution,
      stabilisation: !json.containsKey('stabilisation')
          ? StabilisationConfiguration.disabled
          : StabilisationConfiguration.fromJson(json['stabilisation']),
      uploadImage: json['uploadImage'] == null
          ? null
          : UploadImagePolicy.fromJson(json['uploadImage']),
    );
  }

  Map<String, Object?> toJson() => {
    'installationId': installationId,
    'name': name,
    'apiVersion': 1,
    'allowVisitorSpotCreation': allowVisitorSpotCreation,
    'map': {'tileUrl': tileUrl, 'attribution': attribution},
    'stabilisation': stabilisation.toJson(),
    'uploadImage': uploadImage?.toJson(),
  };
}
