// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'app_strings.dart';

import 'theme_color.dart';
export 'theme_color.dart';

const chipRadius = BorderRadius.all(Radius.circular(10));
const cardRadius = BorderRadius.all(Radius.circular(20));
const panelRadius = BorderRadius.all(Radius.circular(20));
const sheetRadius = BorderRadius.vertical(top: Radius.circular(24));

const pillRadius = BorderRadius.all(Radius.circular(999));
const tileRadius = BorderRadius.all(Radius.circular(14));
const digits = [FontFeature.tabularFigures()];

@immutable
class BirdUiTokens extends ThemeExtension<BirdUiTokens> {
  const BirdUiTokens({
    required this.night,
    this.themeColor = AppThemeColor.iceBlue,
  });
  final AppThemeColor themeColor;
  final bool night;
  static BirdUiTokens of(BuildContext context) =>
      Theme.of(context).extension<BirdUiTokens>() ??
      const BirdUiTokens(night: false);

  static const motion = Duration(milliseconds: 180);
  static const curve = Curves.easeOutCubic;
  static const gap = 6.0;
  static const hudRadius = BorderRadius.all(Radius.circular(16));
  Color paletteInk(Color color) => night
      ? Color.from(
          alpha: 1,
          red: (color.r * .21 + color.g * .72 + color.b * .07) * .72,
          green: 0,
          blue: 0,
        )
      : color;
  Color get low => Color(night ? 0xff100404 : 0xff121216);
  Color get well => Color(night ? 0xff140505 : 0xff17171c);
  Color get raised => Color(night ? 0xff1d0808 : 0xff222228);
  Color get tonal => night ? const Color(0xff260909) : themeColor.tonal;
  Color get chip => night ? const Color(0xff290a0a) : tonal;
  Color get accent => night ? const Color(0xffd32f2f) : themeColor.accent;
  Color get line => Color(night ? 0xff390e0e : 0x1cffffff);
  Color get online => Color(night ? 0xffb71c1c : 0xff71cf92);
  Color get menu => Color(night ? 0xf0120404 : 0xf0141418);
  BorderSide get activeBorder => BorderSide(
    color: night ? accent.withValues(alpha: .58) : themeColor.border,
  );
  @override
  BirdUiTokens copyWith({bool? night, AppThemeColor? themeColor}) =>
      BirdUiTokens(
        night: night ?? this.night,
        themeColor: themeColor ?? this.themeColor,
      );
  @override
  BirdUiTokens lerp(BirdUiTokens? other, double t) =>
      other == null || t < .5 ? this : other;
}

class ValuePill extends StatelessWidget {
  const ValuePill(this.value, {super.key, this.active = false});
  final String value;
  final bool active;
  @override
  Widget build(BuildContext context) {
    final ui = BirdUiTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: active ? ui.tonal : ui.raised,
        borderRadius: pillRadius,
      ),
      child: Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFeatures: digits,
          fontWeight: FontWeight.w500,
          fontSize: 12,
          color: active
              ? ui.accent
              : Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

void offerUndo(BuildContext context, String label, VoidCallback undo) {
  final strings = AppStrings.of(context);
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(
          12,
          0,
          12,
          label == 'Reset defaults' ? 12 : 212,
        ),
        content: Text(strings.text(label)),
        action: SnackBarAction(label: strings.text('Undo'), onPressed: undo),
      ),
    );
}
