// ignore: deprecated_member_use
import 'package:flutter/material.dart';

enum QuickAction {
  palette,
  enhanceMode,
  plateauHe,
  crosshair,
  orientation,
  fixedScale,
  zoom,
  focusAssist,
  nightUi,
  highlight,
  shutter,
  dualCamera,
  rawCapture;

  IconData get icon => metadata.icon;

  ({IconData icon, String name, String short}) get metadata => switch (this) {
    QuickAction.palette => (
      icon: Icons.palette_outlined,
      name: 'Palette',
      short: 'Palette',
    ),
    QuickAction.enhanceMode => (
      icon: Icons.auto_fix_high,
      name: 'Super-res',
      short: 'SR',
    ),
    QuickAction.plateauHe => (
      icon: Icons.filter_hdr,
      name: 'Anti-sky',
      short: 'Sky',
    ),
    QuickAction.crosshair => (
      icon: Icons.gps_fixed,
      name: 'Crosshair',
      short: 'Aim',
    ),
    QuickAction.orientation => (
      icon: Icons.screen_rotation,
      name: 'Screen orientation',
      short: 'Turn',
    ),
    QuickAction.fixedScale => (
      icon: Icons.thermostat,
      name: 'AE lock',
      short: 'AE lock',
    ),
    QuickAction.zoom => (icon: Icons.zoom_in, name: 'Zoom', short: 'Zoom'),
    QuickAction.focusAssist => (
      icon: Icons.center_focus_strong,
      name: 'Focus assist',
      short: 'Focus',
    ),
    QuickAction.nightUi => (
      icon: Icons.dark_mode,
      name: 'Night vision UI',
      short: 'Night',
    ),
    QuickAction.highlight => (
      icon: Icons.whatshot,
      name: 'Highlight',
      short: 'Heat',
    ),
    QuickAction.shutter => (
      icon: Icons.shutter_speed,
      name: 'Shutter',
      short: 'Shutter',
    ),
    QuickAction.rawCapture => (
      icon: Icons.raw_on,
      name: 'RAW capture',
      short: 'RAW',
    ),
    QuickAction.dualCamera => (
      icon: Icons.switch_video_outlined,
      name: 'Dual camera',
      short: 'Dual',
    ),
  };

  static const defaultPrimaryAction = QuickAction.palette;

  static QuickAction parsePrimary(Object? value) => values.firstWhere(
    (action) => action.name == value,
    orElse: () => defaultPrimaryAction,
  );

  static const defaults = <QuickAction>[
    palette,
    enhanceMode,
    plateauHe,
    crosshair,
  ];

  static List<QuickAction> decode(List<String>? keys) {
    if (keys == null) return defaults;
    final byName = {for (final action in values) action.name: action};
    return List.unmodifiable(
      keys.map((key) => byName[key]).whereType<QuickAction>().toSet(),
    );
  }

  static List<String> encode(Iterable<QuickAction> actions) =>
      actions.map((action) => action.name).toList();
}
