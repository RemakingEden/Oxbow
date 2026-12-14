import 'package:flutter/material.dart';

/// The paper, ink and botanical accents used throughout the app.
abstract final class AppPalette {
  static const paper = Color(0xFFF6F2E8);
  static const card = Color(0xFFFFFCF5);
  static const ink = Color(0xFF27362C);
  static const mutedInk = Color(0xFF57675B);
  static const forest = Color(0xFF315F40);
  static const border = Color(0xFFD5D6C7);
}

ThemeData buildAppTheme() {
  final colours = ColorScheme.fromSeed(seedColor: AppPalette.forest).copyWith(
    primary: AppPalette.forest,
    onPrimary: AppPalette.card,
    surface: AppPalette.paper,
    onSurface: AppPalette.ink,
    onSurfaceVariant: AppPalette.mutedInk,
    outline: AppPalette.border,
    outlineVariant: AppPalette.border,
    surfaceContainerLow: AppPalette.card,
    surfaceContainer: AppPalette.card,
    surfaceContainerHigh: AppPalette.card,
  );
  return ThemeData(
    colorScheme: colours,
    useMaterial3: true,
    scaffoldBackgroundColor: AppPalette.paper,
    appBarTheme: const AppBarTheme(
      backgroundColor: AppPalette.paper,
      foregroundColor: AppPalette.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
    ),
    cardTheme: CardThemeData(
      color: AppPalette.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppPalette.border),
      ),
    ),
    dividerTheme: const DividerThemeData(color: AppPalette.border),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled) ||
            states.contains(WidgetState.selected)) {
          return null;
        }
        return AppPalette.forest;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled) ||
            states.contains(WidgetState.selected)) {
          return null;
        }
        return AppPalette.card;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled) ||
            states.contains(WidgetState.selected)) {
          return null;
        }
        return AppPalette.forest;
      }),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppPalette.card,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
    ),
  );
}
