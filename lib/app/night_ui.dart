// Same SDK Material library as the viewer.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'ui_tokens.dart';

const _red = Color(0xFFB71C1C);
const _brightRed = Color(0xFFD32F2F);
const _mutedRed = Color(0xFF7F1D1D);

ThemeData birdTheme({required bool nightUi}) {
  const normal = ColorScheme.dark(
    primary: amber,
    onPrimary: Colors.black,
    secondary: amber,
    onSecondary: Colors.black,
    tertiary: amber,
    surface: Colors.black,
    surfaceContainerLowest: Colors.black,
    surfaceContainerLow: Color(0xFF101012),
    surfaceContainer: Color(0xFF171719),
    surfaceContainerHigh: Color(0xFF202023),
    surfaceContainerHighest: Color(0xFF29292C),
    primaryContainer: Color(0xFF332B19),
    secondaryContainer: Color(0xFF332B19),
    onSecondaryContainer: amber,
    onPrimaryContainer: amber,
    onSurfaceVariant: Color(0xFFBBBBBF),
    outline: Color(0xFF757578),
    outlineVariant: Color(0xFF38383B),
    surfaceTint: Colors.transparent,
  );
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
    surfaceContainerLow: Color(0xFF100404),
    surfaceContainerHighest: Color(0xFF260B0B),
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
    useMaterial3: true,
    colorScheme: nightUi ? scheme : normal,
    sliderTheme: SliderThemeData(
      trackHeight: 4,
      thumbColor: nightUi ? _brightRed : amber,
      activeTrackColor: nightUi ? _brightRed : amber,
      inactiveTrackColor: nightUi
          ? scheme.outlineVariant
          : normal.outlineVariant,
      overlayColor: (nightUi ? _brightRed : amber).withValues(alpha: .12),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: (nightUi ? scheme : normal).surfaceContainer,
      shape: const RoundedRectangleBorder(borderRadius: sheetRadius),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: (nightUi ? scheme : normal).surfaceContainerHigh,
      contentTextStyle: TextStyle(color: (nightUi ? scheme : normal).onSurface),
      actionTextColor: (nightUi ? scheme : normal).primary,
    ),
    scaffoldBackgroundColor: Colors.black,
    iconTheme: IconThemeData(color: nightUi ? _red : Colors.white70),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: nightUi ? _red : Colors.white70,
      ),
    ),
  );
}

Color nightColor(BuildContext context, Color normal, Color dim) =>
    Theme.of(context).colorScheme.primary == _brightRed ? dim : normal;
