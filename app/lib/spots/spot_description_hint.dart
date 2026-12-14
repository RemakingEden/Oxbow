import 'package:flutter/material.dart';

class SpotDescriptionHint extends StatelessWidget {
  const SpotDescriptionHint({super.key});

  @override
  Widget build(BuildContext context) => Text(
    'Markdown supported · headings, lists, emphasis and links',
    style: Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
  );
}
