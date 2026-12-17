import 'package:flutter/material.dart';

import '../spots/spot_api.dart';
import 'report_service.dart';

class BlockedUsers extends StatefulWidget {
  const BlockedUsers(this.service, {super.key});
  final ReportService service;

  @override
  State<BlockedUsers> createState() => _BlockedUsersState();
}

class _BlockedUsersState extends State<BlockedUsers> {
  late Future<BlockedContributorPage> _page = widget.service.blockedUsers();
  bool _busy = false;
  final _cursors = <String?>[null];

  void _load() => setState(() {
    _page = widget.service.blockedUsers(after: _cursors.last);
  });

  Future<void> _unblock(String id, String label) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Unblock user?'),
        content: Text(
          '$label can upload to this project again. Photos hidden on this device will stay hidden.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Unblock'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.service.unblockUploads(id);
      if (!mounted) return;
      _cursors.length = 1;
      _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not unblock user. Check your connection and administrator access.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Blocked users'),
      actions: [
        IconButton(
          onPressed: _busy ? null : _load,
          tooltip: 'Refresh',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: FutureBuilder<BlockedContributorPage>(
      future: _page,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final page = snapshot.data;
        if (page == null) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Could not load blocked users. Check your connection and administrator access, then refresh.',
              ),
            ),
          );
        }
        return ListView(
          key: ValueKey(_cursors.last),
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'These users cannot upload to this project. Manage photos hidden on this device in Hidden photos.',
            ),
            const SizedBox(height: 12),
            if (page.contributors.isEmpty)
              Text(
                _cursors.length == 1
                    ? 'No blocked users'
                    : 'No more blocked users',
              ),
            for (final id in page.contributors) _row(id),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (_cursors.length > 1)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () {
                            _cursors.removeLast();
                            _load();
                          },
                    child: const Text('Previous'),
                  ),
                if (page.nextCursor case final cursor?)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () {
                            _cursors.add(cursor);
                            _load();
                          },
                    child: const Text('Next'),
                  ),
              ],
            ),
          ],
        );
      },
    ),
  );

  Widget _row(String id) {
    final label = 'User ${id.substring(0, 8)}…';
    return Card(
      child: ListTile(
        title: Text(label),
        trailing: TextButton(
          onPressed: _busy ? null : () => _unblock(id, label),
          child: const Text('Unblock'),
        ),
      ),
    );
  }
}
