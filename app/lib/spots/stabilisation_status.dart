import '../projects/project.dart';

class MethodStatus {
  const MethodStatus({
    required this.state,
    required this.version,
    required this.generation,
    this.checksum,
    this.failureCode,
  });

  final String state;
  final int version;
  final int generation;
  final String? checksum;
  final String? failureCode;

  factory MethodStatus.fromJson(Object? value) {
    if (value is! Map<String, dynamic>) throw const FormatException();
    final state = value['state'];
    final version = value['version'];
    final generation = value['generation'];
    final checksum = value['checksum'];
    final failureCode = value['failureCode'];
    if (!{'ready', 'failed', 'processing'}.contains(state) ||
        version is! int ||
        version < 1 ||
        generation is! int ||
        generation < 1 ||
        (checksum != null &&
            (checksum is! String ||
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum))) ||
        (failureCode != null && failureCode is! String) ||
        (state == 'ready' && checksum == null)) {
      throw const FormatException('Invalid stabilisation method status');
    }
    return MethodStatus(
      state: state as String,
      version: version,
      generation: generation,
      checksum: checksum as String?,
      failureCode: failureCode as String?,
    );
  }
}

class StabilisationStatus {
  const StabilisationStatus({
    required this.methods,
    required this.defaultMethod,
    required this.observations,
  });

  static const disabled = StabilisationStatus(
    methods: [],
    defaultMethod: 'original',
    observations: {},
  );

  final List<String> methods;
  final String defaultMethod;
  final Map<String, Map<String, MethodStatus>> observations;

  MethodStatus? forObservation(String observationId, String method) =>
      observations[observationId]?[method];

  factory StabilisationStatus.fromJson(
    Map<String, dynamic> json,
    String installationId,
    String spotId,
  ) {
    if (json['installationId'] != installationId ||
        json['spotId'] != spotId ||
        json['methods'] is! List ||
        json['defaultMethod'] is! String ||
        json['observations'] is! List ||
        !json.containsKey('nextCursor')) {
      throw const FormatException('Invalid stabilisation status');
    }
    final values = json['methods'] as List;
    if (values.any(
          (value) =>
              value is! String ||
              !StabilisationConfiguration.supportedMethods.contains(value),
        ) ||
        values.toSet().length != values.length) {
      throw const FormatException('Invalid stabilisation methods');
    }
    final methods = List<String>.unmodifiable(values.cast<String>());
    final defaultMethod = json['defaultMethod'] as String;
    if (defaultMethod != 'original' && !methods.contains(defaultMethod)) {
      throw const FormatException('Invalid stabilisation default');
    }
    final observations = <String, Map<String, MethodStatus>>{};
    String? previousObservationId;
    for (final value in json['observations'] as List) {
      if (value is! Map<String, dynamic> ||
          value['observationId'] is! String ||
          value['methods'] is! Map<String, dynamic>) {
        throw const FormatException('Invalid observation status');
      }
      final observationId = value['observationId'] as String;
      if (!RegExp(
            r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
          ).hasMatch(observationId) ||
          (previousObservationId != null &&
              observationId.compareTo(previousObservationId) <= 0)) {
        throw const FormatException();
      }
      previousObservationId = observationId;
      final states = <String, MethodStatus>{};
      for (final entry in (value['methods'] as Map<String, dynamic>).entries) {
        if (!methods.contains(entry.key)) throw const FormatException();
        states[entry.key] = MethodStatus.fromJson(entry.value);
      }
      observations[observationId] = Map.unmodifiable(states);
    }
    return StabilisationStatus(
      methods: methods,
      defaultMethod: defaultMethod,
      observations: Map.unmodifiable(observations),
    );
  }
}
