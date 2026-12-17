import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../access/administrator_secret_format.dart';
import '../access/administrator_secrets.dart';
import '../projects/project.dart';
import '../api_contract_limits.dart';
import '../captures/capture_record.dart';
import 'community.dart';

Future<Uint8List> _request(
  Project project,
  String method,
  String path, {
  String? reason,
  AdministratorSecrets? secrets,
}) async {
  final request = http.Request(
    method,
    Uri.parse('${project.baseUrl}/api/v1/$path'),
  )..followRedirects = false;
  request.headers['X-Rewilding-Installation'] = project.installationId;
  if (secrets != null) {
    final secret = await secrets.read(project);
    if (secret == null) throw StateError('Unlock administrator access');
    request.headers['Authorization'] = administratorAuthorization(secret);
  }
  if (reason != null) {
    request.headers['Content-Type'] = 'application/json';
    request.body = jsonEncode({'reason': reason});
  }
  final client = http.Client();
  try {
    final response = await client.send(request).timeout(apiRequestTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('Request failed');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(apiRequestTimeout)) {
      if (bytes.length + chunk.length > maxImageBytes) {
        throw const FormatException();
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  } finally {
    client.close();
  }
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String message,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

class PhotoMenu extends StatelessWidget {
  const PhotoMenu(
    this.project,
    this.id,
    this.author,
    this.refresh, {
    super.key,
  });
  final Project project;
  final String id;
  final String? author;
  final VoidCallback refresh;

  Future<void> _act(BuildContext context, String action) async {
    final messenger = ScaffoldMessenger.of(context);
    String result;
    try {
      if (action == 'Report photo') {
        final reason = await showDialog<String>(
          context: context,
          builder: (c) => SimpleDialog(
            title: const Text('Report photo'),
            children: [
              for (final reason in [
                'Inappropriate content',
                'Privacy concern',
                'Spam or unrelated photo',
                'Other',
              ])
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(c, reason),
                  child: Text(reason),
                ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(c),
                child: const Text('Cancel'),
              ),
            ],
          ),
        );
        if (reason == null) return;
        await _request(
          project,
          'POST',
          'observations/$id/reports',
          reason: reason,
        );
        result = 'Photo reported to the project administrator.';
      } else if (action == 'Report contributor') {
        if (!await _confirm(
          context,
          'Report contributor?',
          'Send this photo to the project administrator as evidence of abuse.',
          'Report',
        )) {
          return;
        }
        await _request(
          project,
          'POST',
          'observations/$id/reports',
          reason: 'Contributor abuse',
        );
        result = 'Contributor reported.';
      } else {
        final block = action == 'Block contributor';
        if (block &&
            !await _confirm(
              context,
              'Block contributor?',
              'Hide photos from this contributor on this device in this project.',
              'Block',
            )) {
          return;
        }
        await Community.current!.hide(project, id, block ? author : null);
        if (context.mounted) refresh();
        result = block ? 'Contributor blocked.' : 'Photo hidden.';
      }
    } catch (_) {
      result = 'Could not complete this action. Check your connection and that the project supports reporting.';
    }
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(result)));
    }
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: 'Photo options',
    onSelected: (value) => _act(context, value),
    itemBuilder: (_) => [
      for (final action in [
        'Report photo',
        'Hide photo',
        if (author != null) ...['Report contributor', 'Block contributor'],
      ])
        PopupMenuItem(value: action, child: Text(action)),
    ],
  );
}

class ReportQueue extends StatefulWidget {
  const ReportQueue(this.project, this.secrets, {super.key});
  final Project project;
  final AdministratorSecrets secrets;
  @override
  State<ReportQueue> createState() => _ReportQueueState();
}

class _ReportQueueState extends State<ReportQueue> {
  late Future<List<dynamic>> reports = _load();
  bool busy = false;
  Future<Uint8List> _admin(String method, String path) =>
      _request(widget.project, method, path, secrets: widget.secrets);
  Future<List<dynamic>> _load() async {
    final data =
        jsonDecode(utf8.decode(await _admin('GET', 'admin/reports'))) as List;
    for (final row in data) {
      if (row is! Map<String, dynamic> ||
          row['id'] is! String ||
          !isCaptureId(row['id'] as String) ||
          row['spot'] is! String ||
          !isCaptureId(row['spot'] as String) ||
          row['reasons'] is! List) {
        throw const FormatException();
      }
    }
    return data;
  }

  void _reload() => setState(() => reports = _load());
  Future<void> _resolve(Map<String, dynamic> row, String action) async {
    if (busy) return;
    final id = row['id'], spot = row['spot'];
    final baseline = row['kind'] == 'baseline';
    if (action != 'Dismiss' &&
        !await _confirm(
          context,
          '$action?',
          action == 'Block uploads'
              ? 'Prevent future uploads from this installation in this project. The photo stays in the queue.'
              : baseline
              ? 'This first photo anchors the spot. Removing the spot hides its entire timeline and schedules deletion.'
              : 'This permanently deletes the reported photo.',
          action,
        )) {
      return;
    }
    if (!mounted) return;
    setState(() => busy = true);
    try {
      switch (action) {
        case 'Dismiss':
          await _admin('DELETE', 'admin/reports/$id');
        case 'Block uploads':
          await _admin('POST', 'admin/reports/$id/block');
        case 'Remove spot':
          await _admin('POST', 'admin/spots/$spot/remove');
        case 'Delete photo':
          await _admin('DELETE', 'admin/spots/$spot/observations/$id');
      }
      if (mounted) _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Action failed. Refresh and check your access.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Reported photos'),
      actions: [
        IconButton(
          onPressed: busy ? null : _reload,
          tooltip: 'Refresh',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: FutureBuilder<List<dynamic>>(
      future: reports,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(
            child: Text(
              'Could not load reports. Check your access and refresh.',
            ),
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final rows = snapshot.requireData;
        if (rows.isEmpty) {
          return const Center(child: Text('No reported photos'));
        }
        return ListView.builder(
          itemCount: rows.length,
          itemBuilder: (context, index) {
            final row = rows[index] as Map<String, dynamic>;
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    Text((row['reasons'] as List).join(', ')),
                    FutureBuilder<Uint8List>(
                      key: ValueKey(row['id']),
                      future: _admin('GET', 'observations/${row['id']}/image'),
                      builder: (context, image) => SizedBox(
                        height: 220,
                        child: image.hasData
                            ? Image.memory(
                                image.requireData,
                                cacheWidth: 720,
                                errorBuilder: (_, _, _) =>
                                    const Text('Photo unavailable'),
                              )
                            : Center(
                                child: image.hasError
                                    ? const Text('Photo unavailable')
                                    : const CircularProgressIndicator(),
                              ),
                      ),
                    ),
                    Wrap(
                      children: [
                        for (final action in [
                          'Dismiss',
                          if (row['blockable'] == true) 'Block uploads',
                          row['kind'] == 'baseline'
                              ? 'Remove spot'
                              : 'Delete photo',
                        ])
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => _resolve(row, action),
                            child: Text(action),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    ),
  );
}
