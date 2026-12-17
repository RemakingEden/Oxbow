import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

Future<bool> authenticateAdministrator(String reason) =>
    LocalAuthentication().authenticate(localizedReason: reason);

Future<bool> copyAdministratorPassword(
  String password, {
  Duration lifetime = const Duration(minutes: 5),
}) async =>
    await const MethodChannel('com.oxbowapp.oxbow/administrator')
        .invokeMethod<bool>('copyPassword', {
          'password': password,
          'expirySeconds': lifetime.inSeconds,
        }) ==
    true;

class AdministratorPassword extends StatelessWidget {
  const AdministratorPassword({
    super.key,
    required this.password,
    required this.onToggle,
    required this.onCopy,
  });

  final String? password;
  final VoidCallback? onToggle;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final visible = password != null;
    final theme = Theme.of(context);
    return InputDecorator(
      decoration: const InputDecoration(
        labelText: 'Administrator password',
        floatingLabelBehavior: FloatingLabelBehavior.always,
        contentPadding: EdgeInsets.fromLTRB(12, 8, 4, 4),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              password ?? '••••••••',
              semanticsLabel: visible ? null : 'Password hidden',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFamily: 'monospace',
              ),
            ),
          ),
          IconButton(
            tooltip: visible
                ? 'Hide administrator password'
                : 'Show administrator password',
            onPressed: onToggle,
            icon: Icon(
              visible
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
            ),
          ),
          IconButton(
            tooltip: 'Copy administrator password',
            onPressed: onCopy,
            icon: const Icon(Icons.copy_outlined),
          ),
        ],
      ),
    );
  }
}
