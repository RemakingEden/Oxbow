import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:app_links/app_links.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'app_theme.dart';
import 'community/community.dart';
import 'community/community_scope.dart';
import 'projects/project.dart';
import 'projects/project_api.dart';
import 'captures/capture_library.dart';
import 'captures/capture_upload_api.dart';
import 'captures/capture_review_api.dart';
import 'captures/capture_upload.dart';
import 'captures/capture_record.dart';
import 'spots/shared_spots.dart';
import 'access/administrator_secrets.dart';
import 'access/project_access_api.dart';
import 'projects/project_controller.dart';
import 'projects/project_screen.dart';
import 'projects/project_store.dart';
import 'projects/incoming_project_link.dart';
import 'projects/incoming_project_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const OxbowApp());
}

class OxbowApp extends StatefulWidget {
  const OxbowApp({super.key});

  @override
  State<OxbowApp> createState() => _OxbowAppState();
}

class _OxbowAppState extends State<OxbowApp> with WidgetsBindingObserver {
  final _navigatorKey = GlobalKey<NavigatorState>();
  StreamSubscription<Uri>? _incomingLinks;
  IncomingProjectLink? _pendingLink;
  bool _linkScreenOpen = false;
  ProjectController? _controller;
  ProjectStore? _store;
  Community? _community;
  ProjectAccessApi? _accessApi;
  final _administratorSecrets = SecureAdministratorSecrets.device();
  http.Client? _client;
  bool _failed = false;
  late final CaptureLibrary _captures;
  late final SharedSpots _sharedSpots;
  Set<String> _published = {};
  Set<String> _connectedProjectScopes = {};
  Set<String> _knownRemovedSpotKeys = {};
  final _cancellingRemovedCaptures = <String>{};
  bool get _allowLocalHttp =>
      kDebugMode && const bool.fromEnvironment('ALLOW_LOCAL_HTTP');

  bool _canSyncCapture(CaptureRecord record) {
    final intent = record.intent;
    return _community?.guidelinesAccepted == true &&
        intent != null &&
        !_sharedSpots.removedSpots.any(
          (removed) =>
              removed.spot.spotId == intent.spotId &&
              removed.project.installationId == intent.projectId &&
              removed.project.baseUrl == intent.baseUrl,
        ) &&
        _connectedProjectScopes.contains(
          Project.connectionScopeFor(intent.projectId, intent.baseUrl),
        );
  }

  void _connectedProjectsChanged() {
    final next =
        _controller?.projects
            .map((project) => project.connectionScope)
            .toSet() ??
        <String>{};
    if (setEquals(next, _connectedProjectScopes)) return;
    _connectedProjectScopes = next;
    _captures.uploads?.sync(rescan: true);
  }

  void _removedSpotsChanged() {
    final removed = _sharedSpots.removedSpots;
    final keys = removed.map((spot) => spot.key).toSet();
    final changed = !setEquals(keys, _knownRemovedSpotKeys);
    _knownRemovedSpotKeys = keys;
    final uploads = _captures.uploads;
    final records = _captures.repository?.records;
    if (uploads == null || records == null) return;
    for (final record in records) {
      if (record.upload == null ||
          record.upload!.state == UploadState.uploaded ||
          record.upload!.cancelled ||
          _cancellingRemovedCaptures.contains(record.id)) {
        continue;
      }
      final intent = record.intent;
      if (intent == null ||
          !removed.any(
            (removed) =>
                removed.spot.spotId == intent.spotId &&
                removed.project.installationId == intent.projectId &&
                removed.project.baseUrl == intent.baseUrl,
          )) {
        continue;
      }
      _cancellingRemovedCaptures.add(record.id);
      unawaited(
        uploads
            .cancel(record.id, spotRemoved: true)
            .catchError((Object _) {})
            .whenComplete(() => _cancellingRemovedCaptures.remove(record.id)),
      );
    }
    if (changed) uploads.sync(rescan: true);
  }

  @override
  void initState() {
    super.initState();
    _incomingLinks = AppLinks().uriLinkStream.listen(
      _receiveLink,
      onError: (Object error, StackTrace stack) {
        debugPrint('Could not read an incoming project link: $error');
      },
    );
    WidgetsBinding.instance.addObserver(this);
    _sharedSpots = SharedSpots.device(
      allowLocalHttp: _allowLocalHttp,
      contributorToken: (project) => _community?.token(project),
    );
    _sharedSpots.addListener(_removedSpotsChanged);
    _captures = CaptureLibrary.device(
      canSyncCapture: _canSyncCapture,
      reviewApi: CaptureReviewApi(
        contributorToken: (project) => _community?.token(project),
        createClient: http.Client.new,
        allowLocalHttp: _allowLocalHttp,
        secrets: _administratorSecrets,
      ),
      uploadApi: CaptureUploadApi(
        contributorToken: (project) => _community?.token(project),
        createClient: http.Client.new,
        secrets: _administratorSecrets,
        allowLocalHttp: _allowLocalHttp,
      ),
    );
    _captures.addListener(_uploadsChanged);
    _captures.open();
    _open();
  }

  void _receiveLink(Uri uri) {
    final link = IncomingProjectLink.fromUri(uri);
    if (link == null) return;
    _pendingLink = link;
    _showPendingLink();
  }

  void _showPendingLink() {
    if (_pendingLink == null || _controller == null || _linkScreenOpen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _pendingLink == null ||
          _controller == null ||
          _linkScreenOpen) {
        return;
      }
      final navigator = _navigatorKey.currentState;
      if (navigator == null) return;
      final link = _pendingLink!;
      _pendingLink = null;
      final savedProject = _controller!.projects
          .where((project) => project.baseUrl == link.projectUrl)
          .firstOrNull;
      if (link.spotId == null &&
          savedProject != null &&
          _controller!.isEnabled(savedProject)) {
        navigator.popUntil((route) => route.isFirst);
        return;
      }
      _linkScreenOpen = true;
      navigator
          .push<void>(
            MaterialPageRoute(
              builder: (_) => IncomingProjectScreen(
                link: link,
                autoOpen: savedProject != null,
                controller: _controller!,
                sharedSpots: _sharedSpots,
                accessApi: _accessApi!,
                administratorSecrets: _administratorSecrets,
                captureLibrary: _captures,
              ),
            ),
          )
          .whenComplete(() {
            if (!mounted) return;
            _linkScreenOpen = false;
            _showPendingLink();
          });
    });
  }

  void _uploadsChanged() {
    _removedSpotsChanged();
    final published =
        _captures.repository?.records
            .where((record) => record.upload?.state == UploadState.uploaded)
            .map((record) => record.id)
            .toSet() ??
        <String>{};
    if (!setEquals(published, _published)) {
      _published = published;
      _sharedSpots.refreshAll();
    }
  }

  Future<void> _open() async {
    setState(() => _failed = false);
    ProjectStore? store;
    try {
      store = await ProjectStore.open(
        databaseFactory,
        path.join(await getDatabasesPath(), 'projects.sqlite'),
      );
      if (!mounted) {
        await store.database.close();
        return;
      }
      _community = await Community.open(
        store.database,
        captures: () => _captures.repository?.records ?? const [],
        onGuidelinesAccepted: () => _captures.uploads?.sync(rescan: true),
      );
      if (!mounted) {
        await store.database.close();
        return;
      }
      _sharedSpots.configureOnlyStabilisedPhotos(
        await store.onlyStabilisedPhotos(),
        save: store.setOnlyStabilisedPhotos,
      );
      final client = http.Client();
      final discovery = ProjectApi(client, allowLocalHttp: _allowLocalHttp);
      final controller = ProjectController(discovery, store);
      _accessApi = ProjectAccessApi(discovery, client);
      _store = store;
      _client = client;
      _controller = controller;
      controller.addListener(_connectedProjectsChanged);
      await controller.load();
      controller.refreshAll();
      if (mounted) setState(() {});
      _showPendingLink();
    } catch (_) {
      await store?.database.close();
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _captures.uploads?.sync();
      _captures.cleanupReviews();
    }
  }

  @override
  void dispose() {
    _incomingLinks?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _captures.removeListener(_uploadsChanged);
    _sharedSpots.removeListener(_removedSpotsChanged);
    _captures.close();
    _sharedSpots.close();
    _administratorSecrets.dispose();
    _controller?.removeListener(_connectedProjectsChanged);
    _controller?.dispose();
    _client?.close();
    _store?.database.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: _navigatorKey,
    builder: (context, navigator) {
      final community = _community;
      if (community == null) return navigator!;
      return CommunityScope(
        community: community,
        spots: _sharedSpots,
        child: navigator!,
      );
    },
    title: 'Oxbow',
    theme: buildAppTheme(),
    home: _controller != null
        ? ProjectScreen(
            controller: _controller!,
            accessApi: _accessApi!,
            administratorSecrets: _administratorSecrets,
            captureLibrary: _captures,
            sharedSpots: _sharedSpots,
          )
        : Scaffold(
            body: Center(
              child: _failed
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Could not open saved projects. Check available phone storage and retry.',
                          ),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: _open,
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    )
                  : const CircularProgressIndicator(),
            ),
          ),
  );
}
