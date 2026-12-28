// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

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
      icon: Symbols.palette_rounded,
      name: 'Palette',
      short: 'Palette',
    ),
    QuickAction.enhanceMode => (
      icon: Symbols.auto_awesome_rounded,
      name: 'Super-res',
      short: 'SR',
    ),
    QuickAction.plateauHe => (
      icon: Symbols.filter_hdr_rounded,
      name: 'Anti-sky',
      short: 'Sky',
    ),
    QuickAction.crosshair => (
      icon: Symbols.gps_fixed_rounded,
      name: 'Crosshair',
      short: 'Aim',
    ),
    QuickAction.orientation => (
      icon: Symbols.screen_rotation_rounded,
      name: 'Screen orientation',
      short: 'Turn',
    ),
    QuickAction.fixedScale => (
      icon: Symbols.thermostat_rounded,
      name: 'AE lock',
      short: 'AE lock',
    ),
    QuickAction.zoom => (
      icon: Symbols.zoom_in_rounded,
      name: 'Zoom',
      short: 'Zoom',
    ),
    QuickAction.focusAssist => (
      icon: Symbols.center_focus_strong_rounded,
      name: 'Focus assist',
      short: 'Focus',
    ),
    QuickAction.nightUi => (
      icon: Symbols.dark_mode_rounded,
      name: 'Night vision UI',
      short: 'Night',
    ),
    QuickAction.highlight => (
      icon: Symbols.local_fire_department_rounded,
      name: 'Highlight',
      short: 'Heat',
    ),
    QuickAction.shutter => (
      icon: Symbols.shutter_speed_rounded,
      name: 'Shutter',
      short: 'Shutter',
    ),
    QuickAction.rawCapture => (
      icon: Symbols.raw_on_rounded,
      name: 'RAW capture',
      short: 'RAW',
    ),
    QuickAction.dualCamera => (
      icon: Symbols.cameraswitch_rounded,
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
    highlight,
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
