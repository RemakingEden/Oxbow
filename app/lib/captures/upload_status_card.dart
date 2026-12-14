import 'package:flutter/material.dart';

class UploadStatusCard extends StatelessWidget {
  const UploadStatusCard({
    super.key,
    required this.isFailed,
    required this.title,
    required this.message,
    this.showRetry = false,
    this.showCancel = false,
    this.onRetry,
    this.onCancel,
  });

  final bool isFailed;
  final String title;
  final String message;
  final bool showRetry;
  final bool showCancel;
  final VoidCallback? onRetry;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return Card(
      color: isFailed ? colours.errorContainer : colours.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(message),
            if (showRetry || showCancel) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  if (showRetry)
                    FilledButton(
                      onPressed: onRetry,
                      child: const Text('Retry'),
                    ),
                  if (showRetry && showCancel) const SizedBox(width: 12),
                  if (showCancel)
                    TextButton(
                      onPressed: onCancel,
                      child: const Text('Cancel'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
