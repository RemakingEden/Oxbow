import 'package:flutter/material.dart';

import '../spots/spot_api.dart';
import 'moderation_page.dart';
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

  Future<void> _unblock(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Unblock user?'),
        content: Text(
          '${userLabel(id)} will be able to upload photos again in this project.',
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
  Widget build(BuildContext context) => FutureBuilder<BlockedContributorPage>(
    future: _page,
    builder: (context, snapshot) {
      final page = snapshot.data;
      return ModerationPage(
        key: ValueKey(_cursors.last),
        title: 'Blocked users',
        description: 'Blocked users can’t upload photos to this project. Their existing photos stay visible.',
        actions: [
          IconButton(
            onPressed: _busy ? null : _load,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
          ),
        ],
        children: [
          if (snapshot.connectionState != ConnectionState.done)
            const LinearProgressIndicator()
          else if (page == null)
            const ModerationNotice(
              'Could not load blocked users. Check your connection and administrator access, then refresh.',
            )
          else ...[
            if (page.contributors.isEmpty)
              ModerationNotice(
                _cursors.length == 1
                    ? 'No blocked users'
                    : 'No more blocked users',
              ),
            for (final id in page.contributors)
              ModerationUserCard(
                id: id,
                action: 'Unblock',
                onPressed: _busy ? null : () => _unblock(id),
              ),
            if (_cursors.length > 1 || page.nextCursor != null)
              Row(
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
                  const Spacer(),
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
        ],
      );
    },
  );
}
