import '../community/community.dart';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../api_contract_limits.dart';
import 'shared_spot.dart';
import 'shared_spots.dart';
import 'spot_description.dart';
import 'spot_description_hint.dart';

class SpotDescriptionEditor extends StatefulWidget {
  const SpotDescriptionEditor({
    super.key,
    required this.library,
    required this.selected,
    required this.current,
    required this.secret,
  });
  final SharedSpots library;
  final ScopedSpot selected;
  final SpotDescription current;
  final String secret;

  @override
  State<SpotDescriptionEditor> createState() => _SpotDescriptionEditorState();
}

class _SpotDescriptionEditorState extends State<SpotDescriptionEditor> {
  late final TextEditingController _controller;
  bool _preview = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.current.markdown);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final community = Community.current;
    if (community != null && !await community.accept(context)) return;
    if (!mounted) return;
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await widget.library.updateDescription(
        widget.selected,
        widget.current,
        _controller.text,
        widget.secret,
      );
      if (mounted) Navigator.of(context).pop(saved);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is SpotReadFailure
              ? error.message
              : 'Could not save the description. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Edit description')),
    bottomNavigationBar: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _saving ? null : () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: const Text('Save description'),
              ),
            ),
          ],
        ),
      ),
    ),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.selected.spot.name,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 4),
            Text(
              '${widget.selected.project.name} · administrator',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('Write')),
                ButtonSegment(value: true, label: Text('Preview')),
              ],
              selected: {_preview},
              onSelectionChanged: (selection) =>
                  setState(() => _preview = selection.single),
            ),
            const SizedBox(height: 8),
            const SpotDescriptionHint(),
            const SizedBox(height: 12),
            Expanded(
              child: _preview
                  ? SingleChildScrollView(
                      child: ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _controller,
                        builder: (context, value, _) => MarkdownBody(
                          data: value.text.isEmpty
                              ? '*Nothing to preview yet.*'
                              : value.text,
                          imageBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                    )
                  : TextField(
                      key: const ValueKey('spot-description-editor'),
                      controller: _controller,
                      maxLength: maxSpotDescriptionLength,
                      maxLines: null,
                      expands: true,
                      textAlignVertical: TextAlignVertical.top,
                      decoration: const InputDecoration(
                        hintText: 'Describe what visitors should notice at this spot…',
                        border: OutlineInputBorder(),
                      ),
                    ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_saving) const LinearProgressIndicator(),
          ],
        ),
      ),
    ),
  );
}
