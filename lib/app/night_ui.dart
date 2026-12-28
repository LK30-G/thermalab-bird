// Same SDK Material library as the viewer.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'ui_tokens.dart';

const _red = Color(0xFFB71C1C);
const _brightRed = Color(0xFFD32F2F);
const _mutedRed = Color(0xFF7F1D1D);

ThemeData birdTheme({
  required bool nightUi,
  AppThemeColor themeColor = AppThemeColor.iceBlue,
}) {
  const darkInk = Color(0xFF0C0D10);
  final normal = ColorScheme.dark(
    primary: themeColor.accent,
    onPrimary: darkInk,
    secondary: themeColor.accent,
    onSecondary: Colors.black,
    tertiary: themeColor.accent,
    surface: Colors.black,
    surfaceContainerLowest: Colors.black,
    surfaceContainerHighest: Color(0xFF29292C),
    onSurfaceVariant: Color(0xFFBBBBBF),
    outline: Color(0xFF757578),
    outlineVariant: Color(0xFF38383B),
    surfaceTint: Colors.transparent,
  );
  const scheme = ColorScheme.dark(
    primary: _brightRed,
    onPrimary: Colors.black,
    secondary: _mutedRed,
    onSecondary: Colors.black,
    tertiary: _mutedRed,
    onTertiary: Colors.black,
    surface: Colors.black,
    onSurface: _red,
    onSurfaceVariant: _mutedRed,
    surfaceContainerHighest: Color(0xFF260B0B),
    outline: _mutedRed,
    outlineVariant: Color(0xFF390E0E),
    inverseSurface: _mutedRed,
    onInverseSurface: Colors.black,
    inversePrimary: _brightRed,
    error: _brightRed,
    onError: Colors.black,
  );
  final ui = BirdUiTokens(night: nightUi, themeColor: themeColor);
  final colors = (nightUi ? scheme : normal).copyWith(
    surfaceContainerLow: ui.low,
    surfaceContainer: ui.well,
    surfaceContainerHigh: ui.raised,
    primaryContainer: ui.tonal,
    onPrimaryContainer: ui.accent,
    secondaryContainer: ui.chip,
    onSecondaryContainer: ui.accent,
  );
  final base = ThemeData(useMaterial3: true, colorScheme: colors);
  TextStyle? numeric(TextStyle? style) => style?.copyWith(fontFeatures: digits);
  final text = base.textTheme;
  return base.copyWith(
    extensions: [ui],
    textTheme: text.copyWith(
      displaySmall: numeric(text.displaySmall),
      displayMedium: numeric(text.displayMedium),
      displayLarge: numeric(text.displayLarge),
      headlineSmall: numeric(text.headlineSmall),
      headlineMedium: numeric(text.headlineMedium),
      headlineLarge: numeric(text.headlineLarge),
      titleSmall: numeric(text.titleSmall),
      titleMedium: numeric(text.titleMedium),
      titleLarge: numeric(text.titleLarge),
      bodySmall: numeric(text.bodySmall),
      bodyMedium: numeric(text.bodyMedium),
      bodyLarge: numeric(text.bodyLarge),
      labelSmall: numeric(text.labelSmall),
      labelMedium: numeric(text.labelMedium),
      labelLarge: numeric(text.labelLarge),
    ),
    cardTheme: CardThemeData(
      color: ui.well,
      elevation: 0,
      shape: const RoundedRectangleBorder(borderRadius: cardRadius),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: ui.chip,
        foregroundColor: ui.accent,
      ),
    ),

    switchTheme: SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? ui.accent : null,
      ),
      thumbColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? colors.onPrimary : null,
      ),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 4,
      thumbColor: ui.accent,
      activeTrackColor: ui.accent,
      inactiveTrackColor: nightUi
          ? scheme.outlineVariant
          : normal.outlineVariant,
      overlayColor: ui.accent.withValues(alpha: .12),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: colors.surfaceContainer,
      shape: const RoundedRectangleBorder(borderRadius: sheetRadius),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: colors.surfaceContainerHigh,
      contentTextStyle: TextStyle(color: colors.onSurface),
      actionTextColor: colors.primary,
    ),
    scaffoldBackgroundColor: Colors.black,
    iconTheme: IconThemeData(
      weight: 400,
      opticalSize: 24,
      fill: 0,
      color: nightUi ? _red : Colors.white70,
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: nightUi ? _red : Colors.white70,
      ),
    ),
  );
}

Color nightColor(BuildContext context, Color normal, Color dim) =>
    BirdUiTokens.of(context).night ? dim : normal;
