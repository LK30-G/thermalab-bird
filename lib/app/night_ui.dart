// Same SDK Material library as the viewer.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

const _red = Color(0xFFB71C1C);
const _brightRed = Color(0xFFD32F2F);
const _mutedRed = Color(0xFF7F1D1D);

ThemeData birdTheme({required bool nightUi}) {
  if (!nightUi) {
    return ThemeData(
      colorSchemeSeed: Colors.deepOrange,
      brightness: Brightness.dark,
    );
  }
  const scheme = ColorScheme.dark(
    primary: _brightRed,
    onPrimary: Colors.black,
    primaryContainer: _mutedRed,
    onPrimaryContainer: _brightRed,
    secondary: _mutedRed,
    onSecondary: Colors.black,
    secondaryContainer: Color(0xFF260B0B),
    onSecondaryContainer: _brightRed,
    tertiary: _mutedRed,
    onTertiary: Colors.black,
    surface: Colors.black,
    onSurface: _red,
    onSurfaceVariant: _mutedRed,
    surfaceContainer: Color(0xFF140505),
    surfaceContainerHigh: Color(0xFF1D0808),
    outline: _mutedRed,
    outlineVariant: Color(0xFF390E0E),
    inverseSurface: _mutedRed,
    onInverseSurface: Colors.black,
    inversePrimary: _brightRed,
    error: _brightRed,
    onError: Colors.black,
  );
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: Colors.black,
    iconTheme: const IconThemeData(color: _red),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: _red),
    ),
  );
}

Color nightColor(BuildContext context, Color normal, Color dim) =>
    Theme.of(context).colorScheme.primary == _brightRed ? dim : normal;
