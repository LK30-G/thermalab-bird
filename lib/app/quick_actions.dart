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
  dualCamera;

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
