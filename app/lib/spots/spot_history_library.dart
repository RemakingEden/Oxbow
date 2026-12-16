import 'dart:convert';
import 'dart:io';

import '../projects/project.dart';
import 'published_observation.dart';
import 'shared_spot.dart';
import 'spot_api.dart';
import 'spot_cache.dart';

class SpotHistoryLibrary {
  SpotHistoryLibrary({
    required this.openCache,
    required this.api,
    required this.isCurrent,
    required this.isClosed,
  });

  final Future<SpotCache> Function() openCache;
  final SpotApi api;
  final bool Function(Project) isCurrent;
  final bool Function() isClosed;
  final _historyLifetimes = <String, int>{};
  final _historyFlights = <String, Future<List<PublishedObservation>>>{};
  final _pendingFlights = <Future<List<PublishedObservation>>>{};
  final _pendingImageCacheOperations = <Future<dynamic>>{};
  final _knownHistory = <String, List<PublishedObservation>>{};

  void removeScope(String scope) {
    _historyLifetimes[scope] = (_historyLifetimes[scope] ?? 0) + 1;
    _historyFlights.removeWhere((key, _) => key.startsWith('$scope|'));
    _knownHistory.removeWhere((key, _) => key.startsWith('$scope|'));
  }

  void _checkHistorySource(ScopedSpot selected, int lifetime) {
    if (isClosed()) throw const SpotReadFailure(SpotFailureKind.cancelled);
    if (!isCurrent(selected.project) ||
        (_historyLifetimes[spotScope(selected.project)] ?? 0) != lifetime) {
      throw const SpotReadFailure(SpotFailureKind.identity);
    }
  }

  Future<SpotCache> _historyCache(ScopedSpot selected, int lifetime) async {
    if (isClosed()) throw const SpotReadFailure(SpotFailureKind.cancelled);
    final cache = await openCache();
    _checkHistorySource(selected, lifetime);
    return cache;
  }

  Future<List<PublishedObservation>> cachedHistory(ScopedSpot selected) async {
    final lifetime = _historyLifetimes[spotScope(selected.project)] ?? 0;
    try {
      final cache = await _historyCache(selected, lifetime);
      final rows = await cache.history(selected);
      _checkHistorySource(selected, lifetime);
      _knownHistory[selected.key] = rows;
      return rows;
    } on SpotReadFailure {
      rethrow;
    } catch (_) {
      throw const SpotReadFailure(SpotFailureKind.storage);
    }
  }

  Future<List<PublishedObservation>> refreshHistory(ScopedSpot selected) {
    final active = _historyFlights[selected.key];
    if (active != null) return active;
    final lifetime = _historyLifetimes[spotScope(selected.project)] ?? 0;
    late final Future<List<PublishedObservation>> flight;
    flight =
        (() async {
          try {
            final cache = await _historyCache(selected, lifetime);
            final observations = await api.history(
              selected.project,
              selected.spot,
            );
            _checkHistorySource(selected, lifetime);
            await cache.mergeHistory(
              selected,
              observations,
              removeMissing: true,
            );
            _checkHistorySource(selected, lifetime);
            final rows = await cache.history(selected);
            _checkHistorySource(selected, lifetime);
            _knownHistory[selected.key] = rows;
            return rows;
          } on SpotReadFailure {
            rethrow;
          } catch (_) {
            throw const SpotReadFailure(SpotFailureKind.storage);
          }
        })().whenComplete(() {
          _pendingFlights.remove(flight);
          if (identical(_historyFlights[selected.key], flight)) {
            _historyFlights.remove(selected.key);
          }
        });
    _historyFlights[selected.key] = flight;
    _pendingFlights.add(flight);
    return flight;
  }

  Future<T> _trackImageCache<T>(Future<T> operation) {
    _pendingImageCacheOperations.add(operation);
    operation.then<void>(
      (_) {
        _pendingImageCacheOperations.remove(operation);
      },
      onError: (Object _) {
        _pendingImageCacheOperations.remove(operation);
      },
    );
    return operation;
  }

  Future<File> observationImage(
    ScopedSpot selected,
    PublishedObservation observation,
  ) async {
    final lifetime = _historyLifetimes[spotScope(selected.project)] ?? 0;
    try {
      final cache = await _historyCache(selected, lifetime);
      final known =
          _knownHistory[selected.key] ??
          await _trackImageCache<List<PublishedObservation>>(
            cache.history(selected),
          );
      _checkHistorySource(selected, lifetime);
      if (!known.any(
        (row) => jsonEncode(row.toJson()) == jsonEncode(observation.toJson()),
      )) {
        throw const SpotReadFailure(SpotFailureKind.malformed);
      }
      final cached = await _trackImageCache(
        cache.cachedDisplay(selected.project, observation),
      );
      _checkHistorySource(selected, lifetime);
      if (cached != null) return cached;
      try {
        final display = await api.displayImage(selected.project, observation);
        _checkHistorySource(selected, lifetime);
        final file = await _trackImageCache(
          cache.saveDisplay(
            selected.project,
            observation,
            display.bytes,
            display.checksum,
          ),
        );
        _checkHistorySource(selected, lifetime);
        return file;
      } on SpotReadFailure catch (error) {
        if (error.kind == SpotFailureKind.identity ||
            error.kind == SpotFailureKind.cancelled) {
          rethrow;
        }
      }
      final originalCached = await _trackImageCache(
        cache.cachedImage(selected.project, observation),
      );
      _checkHistorySource(selected, lifetime);
      if (originalCached != null) return originalCached;
      final bytes = await api.image(selected.project, observation);
      _checkHistorySource(selected, lifetime);
      final file = await _trackImageCache(
        cache.saveImage(selected.project, observation, bytes),
      );
      _checkHistorySource(selected, lifetime);
      return file;
    } on SpotReadFailure {
      rethrow;
    } catch (_) {
      throw const SpotReadFailure(SpotFailureKind.storage);
    }
  }

  Future<void> close() async {
    await Future.wait([
      ..._pendingFlights.toList().map(
        (flight) => flight.then<void>((_) {}, onError: (Object _) {}),
      ),
      ..._pendingImageCacheOperations.toList().map(
        (operation) => operation.then<void>((_) {}, onError: (Object _) {}),
      ),
    ]);
  }
}
