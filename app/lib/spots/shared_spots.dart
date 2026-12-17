import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:http/http.dart' as http;

import '../access/administrator_secrets.dart';
import '../community/photo_report.dart';
import '../community/report_service.dart';
import '../projects/project.dart';
import 'shared_spot.dart';
import 'published_observation.dart';
import 'spot_api.dart';
import 'spot_cache.dart';
import 'spot_history_library.dart';
import 'spot_description.dart';
import 'removed_spot.dart';
import 'stabilisation_status.dart';

class SharedSpots extends ChangeNotifier {
  SharedSpots({
    required this._openCache,
    required this._api,
    this.prewarmReferences = true,
  });
  factory SharedSpots.device({
    required bool allowLocalHttp,
    String? Function(Project)? contributorToken,
  }) => SharedSpots(
    api: SpotApi(
      createClient: http.Client.new,
      allowLocalHttp: allowLocalHttp,
      contributorToken: contributorToken,
    ),
    openCache: () async {
      final support = await getApplicationSupportDirectory();
      final root = await Directory(path.join(support.path, 'shared_spots'))
          .create(recursive: true);
      return SpotCache.open(
        databaseFactory,
        path.join(root.path, 'spots.sqlite'),
        Directory(path.join(root.path, 'references')),
      );
    },
  );
  final Future<SpotCache> Function() _openCache;
  final SpotApi _api;
  final bool prewarmReferences;
  SpotCache? _cache;
  Future<void>? _opening;
  List<Project> _projects = [];
  final _summaries = <String, List<PublishedSpot>>{};
  final _errors = <String, String>{};
  final _flights = <String, Future<void>>{};
  final _referenceWrites = <Future<void>>{};
  final _referenceFlights = <String, Future<File>>{};
  final _versions = <String, int>{};
  final _again = <String>{};
  final _loading = <String>{};
  late final SpotHistoryLibrary _history = SpotHistoryLibrary(
    openCache: () async {
      await _ensureOpen();
      if (_cache == null) throw const SpotReadFailure(SpotFailureKind.storage);
      return _cache!;
    },
    api: _api,
    isCurrent: _current,
    isClosed: () => _closed,
  );
  bool _closed = false;
  bool? _onlyStabilisedPhotosOverride;
  Future<void> Function(bool)? _saveOnlyStabilisedPhotos;
  bool? get onlyStabilisedPhotosOverride => _onlyStabilisedPhotosOverride;

  void configureOnlyStabilisedPhotos(
    bool? savedValue, {
    required Future<void> Function(bool) save,
  }) {
    _onlyStabilisedPhotosOverride = savedValue;
    _saveOnlyStabilisedPhotos = save;
    _changed();
  }

  Future<void> setOnlyStabilisedPhotos(bool value) async {
    final previous = _onlyStabilisedPhotosOverride;
    _onlyStabilisedPhotosOverride = value;
    _changed();
    try {
      await _saveOnlyStabilisedPhotos?.call(value);
    } catch (_) {
      _onlyStabilisedPhotosOverride = previous;
      _changed();
      rethrow;
    }
  }

  String? _error;
  String? get error => _error;
  bool get opening => _opening != null;
  bool get ready => _cache != null;
  List<Project> get projects => List.unmodifiable(_projects);
  List<ScopedSpot> get spots => [
    for (final project in _projects)
      for (final spot in _summaries[spotScope(project)] ?? <PublishedSpot>[])
        ScopedSpot(project, spot),
  ];
  final _removedByScope = <String, List<RemovedSpot>>{};
  List<ScopedSpot> get removedSpots => [
    for (final project in _projects)
      for (final removed
          in _removedByScope[spotScope(project)] ?? const <RemovedSpot>[])
        ScopedSpot(project, removed.spot),
  ];
  RemovedSpot? removalFor(ScopedSpot selected) {
    for (final removed
        in _removedByScope[spotScope(selected.project)] ??
            const <RemovedSpot>[]) {
      if (removed.spot.spotId == selected.spot.spotId) return removed;
    }
    return null;
  }

  Future<void> refreshRemoved(Project project, String secret) async {
    if (!_current(project)) return;
    try {
      final removed = await _api.removedSpots(project, secret);
      if (!_current(project)) return;
      _removedByScope[spotScope(project)] = removed;
      _changed();
    } catch (_) {
      clearRemoved(project);
    }
  }

  void clearRemoved(Project project) {
    _api.setAdministratorSecret(project, null);
    if (_removedByScope.remove(spotScope(project)) != null) _changed();
  }

  ReportService reportQueue(Project project, AdministratorSecrets secrets) =>
      ReportService(
        project,
        secrets,
        _api,
        removeSpot: (report, secret) async {
          final selected = await _reportedSpot(project, report);
          if (selected.spot.observationId != report.observationId) {
            throw const SpotReadFailure(SpotFailureKind.conflict);
          }
          await _markRemoved(selected, secret);
          await refreshProject(project);
        },
        deletePhoto: (report, secret) async {
          final selected = await _reportedSpot(project, report);
          await _deletePhotograph(selected, report.observationId, secret);
        },
      );

  Future<ScopedSpot> _reportedSpot(Project project, PhotoReport report) async {
    final scope = spotScope(project);
    PublishedSpot? findSpot() => _summaries[scope]
        ?.where((spot) => spot.spotId == report.spotId)
        .firstOrNull;
    if (findSpot() == null) await refreshProject(project);
    final spot = findSpot();
    if (spot == null) throw const SpotReadFailure(SpotFailureKind.expired);
    return ScopedSpot(project, spot);
  }

  Future<Uint8List> hiddenPhotoPreview(Project project, String observationId) =>
      _api.photoPreview(project, observationId);

  Future<void> reportPhoto(
    Project project,
    String observationId,
    ReportReason reason,
  ) => _api.reportPhoto(project, observationId, reason);

  Future<RemovedSpot> markRemoved(ScopedSpot selected, String secret) async {
    final removed = await _markRemoved(selected, secret);
    unawaited(refreshProject(selected.project));
    return removed;
  }

  Future<RemovedSpot> _markRemoved(ScopedSpot selected, String secret) async {
    final removed = await _api.markRemoved(
      selected.project,
      selected.spot.spotId,
      secret,
    );
    final scope = spotScope(selected.project);
    _removedByScope[scope] = [
      for (final row in _removedByScope[scope] ?? const <RemovedSpot>[])
        if (row.spot.spotId != selected.spot.spotId) row,
      removed,
    ];
    _summaries[scope] = [
      for (final spot in _summaries[scope] ?? const <PublishedSpot>[])
        if (spot.spotId != selected.spot.spotId) spot,
    ];
    _changed();
    _history.removeScope(scope);
    return removed;
  }

  Future<void> restoreRemoved(ScopedSpot selected, String secret) async {
    await _api.restore(selected.project, selected.spot.spotId, secret);
    _removedByScope[spotScope(selected.project)]?.removeWhere(
      (row) => row.spot.spotId == selected.spot.spotId,
    );
    _changed();
    unawaited(refreshProject(selected.project));
  }

  Future<void> permanentlyRemove(ScopedSpot selected, String secret) async {
    await _api.permanentlyRemove(
      selected.project,
      selected.spot.spotId,
      secret,
    );
    _removedByScope[spotScope(selected.project)]?.removeWhere(
      (row) => row.spot.spotId == selected.spot.spotId,
    );
    _changed();
    unawaited(refreshProject(selected.project));
  }

  Future<void> deletePhotograph(
    ScopedSpot selected,
    PublishedObservation observation,
    String secret,
  ) => _deletePhotograph(selected, observation.observationId, secret);

  Future<void> _deletePhotograph(
    ScopedSpot selected,
    String observationId,
    String secret,
  ) async {
    if (observationId == selected.spot.observationId) {
      throw const SpotReadFailure(SpotFailureKind.conflict);
    }
    await _api.deletePhotograph(
      selected.project,
      selected.spot.spotId,
      observationId,
      secret,
    );
    _history.removeScope(spotScope(selected.project));
    await _cache?.removeObservation(selected, observationId);
    _changed();
  }

  String? errorFor(Project project) => _errors[spotScope(project)];
  bool loadingFor(Project project) => _loading.contains(spotScope(project));
  bool _current(Project project) =>
      !_closed &&
      _projects.any((candidate) => spotScope(candidate) == spotScope(project));
  bool _valid(Project project, int version) =>
      _current(project) && _versions[spotScope(project)] == version;
  void _changed() {
    if (!_closed) notifyListeners();
  }

  Future<void> _ensureOpen() async {
    if (_closed || _cache != null) return;
    if (_opening != null) return _opening!;
    late final Future<void> opening;
    opening =
        (() async {
          try {
            final cache = await _openCache();
            if (_closed) {
              await cache.close();
              return;
            }
            _cache = cache;
            _error = null;
          } catch (_) {
            if (!_closed) {
              _error = const SpotReadFailure(SpotFailureKind.storage).message;
            }
          }
        })().whenComplete(() {
          if (identical(_opening, opening)) _opening = null;
          _changed();
        });
    _opening = opening;
    _changed();
    return opening;
  }

  Future<void> updateProjects(List<Project> projects) async {
    if (_closed) return;
    final oldScopes = _projects.map(spotScope).toSet();
    final nextScopes = projects.map(spotScope).toSet();
    _projects = List.unmodifiable(projects);
    for (final scope in oldScopes.difference(nextScopes)) {
      _history.removeScope(scope);

      _versions[scope] = (_versions[scope] ?? 0) + 1;
      _flights.remove(scope);
      _loading.remove(scope);
      _summaries.remove(scope);
      _removedByScope.remove(scope);
      _errors.remove(scope);
      _again.remove(scope);
    }
    _changed();
    final added = nextScopes.difference(oldScopes);
    if (added.isEmpty && (_cache != null || _opening != null)) return;
    final needsHydration = _cache == null;
    await _ensureOpen();
    if (_closed || _cache == null) return;
    await Future.wait(
      _projects
          .where(
            (project) => needsHydration || added.contains(spotScope(project)),
          )
          .map((project) async {
            final scope = spotScope(project);
            final version = _versions[scope] ?? 0;
            _versions[scope] = version;
            try {
              final saved = await _cache!.list(project);
              if (_valid(project, version)) {
                _summaries[scope] = saved;
                _changed();
              }
            } catch (_) {
              if (_current(project)) {
                _errors[scope] = const SpotReadFailure(SpotFailureKind.storage)
                    .message;
              }
            }
            if (_current(project)) await refreshProject(project, again: false);
          }),
    );
  }

  Future<void> refreshAll() async {
    final needsHydration = _cache == null;
    await _ensureOpen();
    if (_closed || _cache == null) return;
    if (needsHydration) {
      await Future.wait(
        _projects.toList().map((project) async {
          try {
            final saved = await _cache!.list(project);
            if (_current(project)) {
              _summaries[spotScope(project)] = saved;
              _changed();
            }
          } catch (_) {
            if (_current(project)) {
              _errors[spotScope(project)] = const SpotReadFailure(
                SpotFailureKind.storage,
              ).message;
            }
          }
        }),
      );
    }
    await Future.wait(_projects.toList().map(refreshProject));
  }

  Future<void> refreshProject(Project project, {bool again = true}) {
    if (!_current(project) || _cache == null) return Future.value();
    final scope = spotScope(project);
    final active = _flights[scope];
    if (active != null) {
      if (again) _again.add(scope);
      return active;
    }
    final version = (_versions[scope] ?? 0) + 1;
    _versions[scope] = version;
    late final Future<void> flight;
    flight =
        (() async {
          do {
            _again.remove(scope);
            _loading.add(scope);
            _errors.remove(scope);
            _changed();
            try {
              final fetched = await _api.list(project);
              if (!_valid(project, version)) return;
              await _cache!.merge(project, fetched);
              if (!_valid(project, version)) return;
              if ((_summaries[scope] ?? const <PublishedSpot>[]).any(
                (old) => !fetched.any((spot) => spot.spotId == old.spotId),
              )) {
                _history.removeScope(scope);
              }
              final saved = await _cache!.list(project);
              if (!_valid(project, version)) return;
              _summaries[scope] = saved;
              if (prewarmReferences) unawaited(_warmReferences(project, saved));
            } catch (error) {
              if (_valid(project, version)) {
                _errors[scope] =
                    (error is SpotReadFailure
                            ? error
                            : const SpotReadFailure(SpotFailureKind.storage))
                        .message;
              }
            } finally {
              if (_valid(project, version)) {
                _loading.remove(scope);
                _changed();
              }
            }
          } while (_valid(project, version) && _again.remove(scope));
        })().whenComplete(() {
          if (identical(_flights[scope], flight)) _flights.remove(scope);
        });
    _flights[scope] = flight;
    return flight;
  }

  Future<File> reference(ScopedSpot selected) {
    final key = '${selected.key}|${selected.spot.image.checksum}';
    final active = _referenceFlights[key];
    if (active != null) return active;
    late final Future<File> flight;
    flight = _readReference(selected).whenComplete(() {
      if (identical(_referenceFlights[key], flight)) {
        _referenceFlights.remove(key);
      }
    });
    _referenceFlights[key] = flight;
    return flight;
  }

  Future<void> _warmReferences(
    Project project,
    List<PublishedSpot> spots,
  ) async {
    const maxReferences = 8;
    const maxOriginalBytes = 32 * 1024 * 1024;
    final selected = <PublishedSpot>[];
    var selectedBytes = 0;
    for (final spot in spots) {
      if (selected.length == maxReferences) break;
      if (selectedBytes + spot.image.length > maxOriginalBytes) continue;
      selected.add(spot);
      selectedBytes += spot.image.length;
    }
    if (!_current(project)) return;
    await Future.wait(
      selected.map((spot) async {
        try {
          await reference(ScopedSpot(project, spot));
        } catch (_) {
          // A failed background read remains retryable when this spot opens.
        }
      }),
    );
  }

  Future<File> _readReference(ScopedSpot selected) async {
    if (_closed) throw const SpotReadFailure(SpotFailureKind.cancelled);
    await _ensureOpen();
    if (_cache == null) throw const SpotReadFailure(SpotFailureKind.storage);
    try {
      final cached = await _cache!.cachedReference(
        selected.project,
        selected.spot,
      );
      if (cached != null) return cached;
      if (!_current(selected.project)) {
        throw const SpotReadFailure(SpotFailureKind.identity);
      }
      final bytes = await _api.reference(selected.project, selected.spot);
      if (!_current(selected.project)) {
        throw const SpotReadFailure(SpotFailureKind.identity);
      }
      final write = Completer<void>();
      _referenceWrites.add(write.future);
      try {
        return await _cache!.saveReference(
          selected.project,
          selected.spot,
          bytes,
        );
      } finally {
        _referenceWrites.remove(write.future);
        write.complete();
      }
    } on SpotReadFailure {
      rethrow;
    } catch (_) {
      throw const SpotReadFailure(SpotFailureKind.storage);
    }
  }

  Future<void> checkCaptureAccess(Project project) =>
      _api.checkCaptureAccess(project);

  Future<int> captureAvailability(
    ScopedSpot selected, {
    String? administratorSecret,
  }) async {
    if (!_current(selected.project)) {
      throw const SpotReadFailure(SpotFailureKind.identity);
    }
    return _api.captureAvailability(
      selected.project,
      selected.spot.spotId,
      administratorSecret: administratorSecret,
    );
  }

  Future<SpotDescription?> cachedDescription(ScopedSpot selected) async {
    await _ensureOpen();
    if (_cache == null) throw const SpotReadFailure(SpotFailureKind.storage);
    return _cache!.description(selected);
  }

  Future<SpotDescription> refreshDescription(ScopedSpot selected) async {
    if (!_current(selected.project)) {
      throw const SpotReadFailure(SpotFailureKind.identity);
    }
    final result = await _api.description(
      selected.project,
      selected.spot.spotId,
    );
    if (!_current(selected.project)) {
      throw const SpotReadFailure(SpotFailureKind.identity);
    }
    await _ensureOpen();
    if (_cache == null) throw const SpotReadFailure(SpotFailureKind.storage);
    return _cache!.saveDescription(selected, result);
  }

  Future<SpotDescription> updateDescription(
    ScopedSpot selected,
    SpotDescription current,
    String markdown,
    String secret,
  ) async {
    if (!_current(selected.project)) {
      throw const SpotReadFailure(SpotFailureKind.identity);
    }
    late final SpotDescription result;
    try {
      result = await _api.updateDescription(
        selected.project,
        selected.spot.spotId,
        current,
        markdown,
        secret,
      );
    } on SpotReadFailure catch (error) {
      if (error.kind != SpotFailureKind.conflict &&
          error.kind != SpotFailureKind.unavailable) {
        rethrow;
      }
      try {
        final fetched = await refreshDescription(selected);
        if (fetched.markdown == markdown &&
            fetched.revision > current.revision) {
          return fetched;
        }
      } catch (_) {
        // Keep the original edit error if reconciliation cannot load the spot.
      }
      rethrow;
    }
    if (!_current(selected.project)) {
      throw const SpotReadFailure(SpotFailureKind.identity);
    }
    await _ensureOpen();
    if (_cache == null) throw const SpotReadFailure(SpotFailureKind.storage);
    return _cache!.saveDescription(selected, result);
  }

  Future<List<PublishedObservation>> cachedHistory(ScopedSpot selected) =>
      _history.cachedHistory(selected);

  Future<List<PublishedObservation>> refreshHistory(ScopedSpot selected) =>
      _history.refreshHistory(selected);

  Future<File> observationImage(
    ScopedSpot selected,
    PublishedObservation observation,
  ) => observation.matchesReference(selected.spot)
      ? reference(selected)
      : _history.observationImage(selected, observation);

  Future<StabilisationStatus> stabilisation(ScopedSpot selected) async {
    if (!_current(selected.project)) {
      throw const SpotReadFailure(SpotFailureKind.identity);
    }
    return _api.stabilisation(selected.project, selected.spot);
  }

  Future<File> stabilisedImage(
    ScopedSpot selected,
    PublishedObservation observation,
    String method,
    MethodStatus status,
  ) async {
    if (!_current(selected.project) || status.checksum == null) {
      throw const SpotReadFailure(SpotFailureKind.identity);
    }
    await _ensureOpen();
    if (_cache == null) throw const SpotReadFailure(SpotFailureKind.storage);
    final scope = sha256
        .convert(spotScope(selected.project).codeUnits)
        .toString();
    final directory = await Directory(
      path.join(_cache!.root.path, 'stabilised', scope),
    ).create(recursive: true);
    final prefix =
        '${observation.observationId}-${selected.spot.observationId}-$method-${status.version}-${status.generation}-${status.checksum}';
    await for (final entity in directory.list()) {
      if (entity is! File) continue;
      final name = path.basename(entity.path);
      if (!name.startsWith('$prefix-') || !name.endsWith('.webp')) continue;
      final checksum = name.substring(prefix.length + 1, name.length - 5);
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum)) continue;
      final cached = await entity.readAsBytes();
      if (sha256.convert(cached).toString() == checksum) return entity;
      await entity.delete();
    }
    final file = File(path.join(directory.path, '$prefix.png'));
    if (await file.exists()) {
      final cached = await file.readAsBytes();
      if (sha256.convert(cached).toString() == status.checksum) return file;
      await file.delete();
    }
    final bytes = await _api.stabilisedImage(
      selected.project,
      observation,
      method,
      status,
    );
    if (!_current(selected.project)) {
      throw const SpotReadFailure(SpotFailureKind.identity);
    }
    final isWebp =
        bytes.length >= 12 &&
        bytes[0] == 82 &&
        bytes[1] == 73 &&
        bytes[2] == 70 &&
        bytes[3] == 70 &&
        bytes[8] == 87 &&
        bytes[9] == 69 &&
        bytes[10] == 66 &&
        bytes[11] == 80;
    final destination = isWebp
        ? File(
            path.join(directory.path, '$prefix-${sha256.convert(bytes)}.webp'),
          )
        : file;
    final temporary = File('${destination.path}.part');
    await temporary.writeAsBytes(bytes, flush: true);
    return temporary.rename(destination.path);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _api.close();
    await _opening;
    await Future.wait(_flights.values.toList());
    // Late downloads fail the _current check before they can start a write.
    await Future.wait(_referenceWrites.toList());
    await _history.close();
    await _cache?.close();
    super.dispose();
  }
}
