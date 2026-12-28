import 'dart:async';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../probe/probe_controller.dart';
import '../render/palette.dart';
import 'night_ui.dart';
import 'ui_tokens.dart';
import '../render/geometry.dart';
import '../render/scene_layout.dart';
import '../render/thermal_enhance.dart';
import 'app_strings.dart';

const Color _gold = amber;
const BorderRadius _radius = chipRadius;

enum EditPanelDock { bottom, left, right }

/// Edit mode controls: every display setting with a live preview in the
/// image below. Clock and colour bar are moved by dragging them there.
class EditPanel extends StatefulWidget {
  const EditPanel({
    super.key,
    required this.controller,
    required this.onDone,
    this.dualRunning = false,
    this.calibrating = false,
    this.onCalibrate,
    required this.maxHeight,
    this.maxWidth,
    this.dock = EditPanelDock.bottom,
  });

  final double maxHeight;
  final double? maxWidth;
  final EditPanelDock dock;

  final ProbeController controller;
  final VoidCallback onDone;
  final bool dualRunning;
  final bool calibrating;
  final VoidCallback? onCalibrate;

  @override
  State<EditPanel> createState() => _EditPanelState();
}

class _EditPanelState extends State<EditPanel> {
  int _category = 0;
  bool _collapsed = false;
  int _step = 1;
  Timer? _repeat;

  @override
  void dispose() {
    _repeat?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ProbeController c = widget.controller;
    final SceneLayout l = c.layout;
    void layout(SceneLayout v) => c.setLayout(v, persist: false);

    final bool left = widget.dock == EditPanelDock.left;
    final bool side = widget.dock != EditPanelDock.bottom;
    final Widget collapseBtn = IconButton(
      tooltip: AppStrings.of(
        context,
      ).text(_collapsed ? 'Expand editing' : 'Collapse editing'),
      onPressed: () => setState(() => _collapsed = !_collapsed),
      icon: Icon(switch (widget.dock) {
        EditPanelDock.bottom =>
          _collapsed
              ? Symbols.expand_less_rounded
              : Symbols.expand_more_rounded,
        EditPanelDock.left =>
          _collapsed
              ? Symbols.chevron_right_rounded
              : Symbols.chevron_left_rounded,
        EditPanelDock.right =>
          _collapsed
              ? Symbols.chevron_left_rounded
              : Symbols.chevron_right_rounded,
      }),
    );
    final Widget doneBtn = FilledButton.tonal(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        minimumSize: const Size(44, 36),
        shape: const StadiumBorder(),
        visualDensity: VisualDensity.compact,
      ),
      onPressed: widget.onDone,
      child: Text(AppStrings.of(context).text('Done')),
    );
    final ui = BirdUiTokens.of(context);
    final categories = AppStrings.of(context).isZh
        ? const ['显示', '画面', '增强', '准星']
        : const ['Display', 'Image', 'Enhance', 'Aim'];
    final tabs = Row(
      children: [
        for (final (index, label) in categories.indexed)
          Expanded(
            child: Semantics(
              selected: index == _category,
              button: true,
              child: GestureDetector(
                key: ValueKey('edit-tab-$index'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  _repeat?.cancel();
                  setState(() => _category = index);
                },
                child: AnimatedContainer(
                  duration: BirdUiTokens.motion,
                  curve: BirdUiTokens.curve,
                  height: 36,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    borderRadius: pillRadius,
                    color: _category == index ? ui.tonal : null,
                    border: Border.fromBorderSide(
                      _category == index ? ui.activeBorder : BorderSide.none,
                    ),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 13,
                        color: index == _category
                            ? ui.accent
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    final Widget resetBtn = TextButton(
      onPressed: () {
        layout(
          const SceneLayout().copyWith(
            crosshairStyle: l.crosshairStyle,
            crosshairColor: l.crosshairColor,
            showCrosshair: l.showCrosshair,
            crosshairPos: l.crosshairPos,
          ),
        );
        offerUndo(context, 'Reset layout', () => c.setLayout(l));
      },
      child: Text(AppStrings.of(context).text('Reset layout')),
    );

    return Align(
      alignment: left ? Alignment.topLeft : Alignment.topRight,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: widget.maxWidth ?? double.infinity,
          maxHeight: widget.maxHeight,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: ui.menu,
          borderRadius: panelRadius,
          border: Border.all(color: ui.line),
        ),
        child: Column(
          crossAxisAlignment: side && _collapsed
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (side)
              Align(
                alignment: left ? Alignment.centerLeft : Alignment.centerRight,
                widthFactor: _collapsed ? 1 : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [collapseBtn, doneBtn],
                ),
              )
            else
              Row(
                mainAxisSize: _collapsed ? MainAxisSize.min : MainAxisSize.max,
                children: [
                  collapseBtn,
                  if (!_collapsed)
                    Expanded(child: tabs)
                  else if (!side)
                    const Spacer(),
                  doneBtn,
                ],
              ),
            if (side && !_collapsed) tabs,
            if (!_collapsed) const SizedBox(height: 4),
            if (!_collapsed)
              Flexible(
                fit: side ? FlexFit.tight : FlexFit.loose,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: SingleChildScrollView(
                    key: ValueKey(_category),
                    clipBehavior: Clip.hardEdge,
                    padding: const EdgeInsets.all(4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_category == 0) ...[
                          Text(
                            AppStrings.of(context).text(
                              side
                                  ? 'Drag the clock or crosshair to move it. Colour bar sits in the margin in landscape.'
                                  : c.marginScale
                                  ? 'Drag the clock or crosshair to move it.'
                                  : 'Drag the clock, colour bar or crosshair to move it.',
                            ),
                            style: TextStyle(
                              fontSize: 12,
                              color: nightColor(
                                context,
                                Colors.white54,
                                Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          _Section(
                            title: AppStrings.of(context).text('Show'),
                            children: <Widget>[
                              if (widget.dualRunning) ...[
                                _Toggle(
                                  icon: Symbols.circle_rounded,
                                  label: AppStrings.of(
                                    context,
                                  ).text('Alignment ring'),
                                  on: c.dualCenterGuide,
                                  onTap: () =>
                                      c.setDualCenterGuide(!c.dualCenterGuide),
                                ),
                                if (c.dualCenterGuide) ...[
                                  _Toggle(
                                    icon: Symbols.open_with_rounded,
                                    label: AppStrings.of(
                                      context,
                                    ).text('Calibrate ring'),
                                    on: widget.calibrating,
                                    onTap: widget.onCalibrate,
                                  ),
                                  _Toggle(
                                    icon: Symbols.center_focus_strong_rounded,
                                    label: AppStrings.of(
                                      context,
                                    ).text('Centre ring'),
                                    on: false,
                                    onTap: c.dualGuideIsCentered
                                        ? null
                                        : c.resetDualGuidePos,
                                  ),
                                  if (widget.calibrating)
                                    Text(
                                      AppStrings.of(context).text(
                                        'Drag the ring to align with the thermal crosshair. Turn calibration off or tap Done to lock.',
                                      ),
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                ],
                              ],
                              _Toggle(
                                icon: Symbols.schedule_rounded,
                                label: AppStrings.of(context).text('Clock'),
                                on: l.showClock,
                                onTap: () =>
                                    layout(l.copyWith(showClock: !l.showClock)),
                              ),
                              _Toggle(
                                icon: Symbols.linear_scale_rounded,
                                label: AppStrings.of(
                                  context,
                                ).text('Colour bar'),
                                on: l.showScale,
                                onTap: () =>
                                    layout(l.copyWith(showScale: !l.showScale)),
                              ),
                              if (!side && l.showScale)
                                _Toggle(
                                  label: AppStrings.of(
                                    context,
                                  ).text('Portrait scale in margin'),
                                  on: c.marginScale,
                                  onTap: () => c.setMarginScale(!c.marginScale),
                                ),
                              _Toggle(
                                icon: Symbols.change_history_rounded,
                                label: AppStrings.of(context).text('Max'),
                                on: l.showHottest,
                                onTap: () => layout(
                                  l.copyWith(showHottest: !l.showHottest),
                                ),
                              ),
                              _Toggle(
                                icon: Symbols.change_history_rounded,
                                flipIcon: true,
                                label: AppStrings.of(context).text('Min'),
                                on: l.showColdest,
                                onTap: () => layout(
                                  l.copyWith(showColdest: !l.showColdest),
                                ),
                              ),
                              _Toggle(
                                icon: Symbols.center_focus_strong_rounded,
                                label: AppStrings.of(
                                  context,
                                ).text('Focus assist'),
                                on: c.focusAssistEnabled,
                                onTap: () => c.setFocusAssistEnabled(
                                  !c.focusAssistEnabled,
                                ),
                              ),
                              _Toggle(
                                icon: Symbols.gps_fixed_rounded,
                                label: AppStrings.of(context).text('Crosshair'),
                                on: l.showCrosshair,
                                onTap: () => layout(
                                  l.copyWith(showCrosshair: !l.showCrosshair),
                                ),
                              ),
                            ],
                          ),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: resetBtn,
                          ),
                        ],
                        if (_category == 3) ...[
                          if (!l.showCrosshair)
                            _Toggle(
                              label: AppStrings.of(context).text('Crosshair'),
                              on: false,
                              onTap: () =>
                                  layout(l.copyWith(showCrosshair: true)),
                            )
                          else
                            _crosshairControls(c),
                        ],
                        if (_category == 1) ...[
                          _Section(
                            title: AppStrings.of(context).text('Image'),
                            children: <Widget>[
                              _Toggle(
                                icon: Symbols.rotate_90_degrees_cw_rounded,
                                label: '${c.quarterTurns * 90}°',
                                on: false,
                                onTap: () => c.applySetting(
                                  'quarterTurns',
                                  c.quarterTurns + 1,
                                ),
                              ),
                              _Toggle(
                                icon: Symbols.flip_rounded,
                                label: AppStrings.of(context).text('Mirror'),
                                on: c.mirror,
                                onTap: () =>
                                    c.applySetting('mirror', !c.mirror),
                              ),
                              for (final Palette p in Palette.all)
                                _Toggle(
                                  swatch: p,
                                  label: AppStrings.of(
                                    context,
                                  ).paletteName(p.name),
                                  on: c.palette == p,
                                  onTap: () => c.setPalette(p),
                                ),
                              _Toggle(
                                icon: Symbols.shutter_speed_rounded,
                                label: AppStrings.of(context).text('Shutter'),
                                on: false,
                                onTap:
                                    c.streaming &&
                                        c.image != null &&
                                        !c.calibrationPending &&
                                        !c.busy &&
                                        c.canTriggerShutter
                                    ? c.runShutterCorrection
                                    : null,
                              ),
                              _Toggle(
                                icon: Symbols.whatshot_rounded,
                                label: AppStrings.of(context).text('Highlight'),
                                on: c.highlightSpan > 0,
                                onTap: c.toggleHighlight,
                              ),
                            ],
                          ),
                          if (c.highlightSpan > 0)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Row(
                                children: <Widget>[
                                  SizedBox(
                                    width: 108,
                                    child: Text(
                                      AppStrings.of(context).text(
                                        'Highlight {0}%',
                                        [(c.highlightSpan * 100).round()],
                                      ),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: nightColor(
                                          context,
                                          Colors.white70,
                                          Theme.of(
                                            context,
                                          ).colorScheme.onSurface,
                                        ),
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    child: Slider(
                                      value: c.highlightSpan.clamp(0.05, 0.40),
                                      min: 0.05,
                                      max: 0.40,
                                      divisions: 7,
                                      onChanged: (double v) =>
                                          c.setHighlightSpan(v, persist: false),
                                      onChangeEnd: (double v) =>
                                          c.setHighlightSpan(v),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        if (_category == 2) ...[
                          _Section(
                            title: AppStrings.of(context).text('Super-res'),
                            children: <Widget>[
                              for (final mode in EnhanceMode.values)
                                _Toggle(
                                  label: AppStrings.of(
                                    context,
                                  ).enhanceLabel(mode),
                                  on: c.enhanceMode == mode,
                                  onTap: () => c.setEnhanceMode(mode),
                                ),
                              _Toggle(
                                icon: Symbols.filter_hdr_rounded,
                                label: AppStrings.of(context).text('Anti-sky'),
                                on: c.plateauHe,
                                onTap: () => c.setPlateauHe(!c.plateauHe),
                              ),
                            ],
                          ),
                          if (c.enhanceEnabled)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Row(
                                children: <Widget>[
                                  SizedBox(
                                    width: 108,
                                    child: Text(
                                      AppStrings.of(context).text(
                                        'Sharpness {0}%',
                                        [(c.enhanceStrength * 100).round()],
                                      ),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: nightColor(
                                          context,
                                          Colors.white70,
                                          Theme.of(
                                            context,
                                          ).colorScheme.onSurface,
                                        ),
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    child: SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        trackHeight: 3,
                                        thumbShape: const RoundSliderThumbShape(
                                          enabledThumbRadius: 7,
                                        ),
                                        overlayShape:
                                            const RoundSliderOverlayShape(
                                              overlayRadius: 14,
                                            ),
                                      ),
                                      child: Slider(
                                        value: c.enhanceStrength.clamp(
                                          0.0,
                                          1.0,
                                        ),
                                        min: 0.0,
                                        max: 1.0,
                                        divisions: 20,
                                        activeColor: nightColor(
                                          context,
                                          _gold,
                                          Theme.of(context).colorScheme.primary,
                                        ),
                                        onChanged: (double v) =>
                                            c.setEnhanceStrength(
                                              v,
                                              persist: false,
                                            ),
                                        onChangeEnd: (double v) =>
                                            c.setEnhanceStrength(v),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          if (c.enhanceMode == EnhanceMode.bird)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Row(
                                children: <Widget>[
                                  SizedBox(
                                    width: 108,
                                    child: Text(
                                      AppStrings.of(context).text(
                                        'Target boost {0}%',
                                        [(c.ddeStrength * 100).round()],
                                      ),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: nightColor(
                                          context,
                                          Colors.white70,
                                          Theme.of(
                                            context,
                                          ).colorScheme.onSurface,
                                        ),
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    child: SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        trackHeight: 3,
                                        thumbShape: const RoundSliderThumbShape(
                                          enabledThumbRadius: 7,
                                        ),
                                        overlayShape:
                                            const RoundSliderOverlayShape(
                                              overlayRadius: 14,
                                            ),
                                      ),
                                      child: Slider(
                                        value: c.ddeStrength.clamp(0.0, 1.0),
                                        min: 0.0,
                                        max: 1.0,
                                        divisions: 20,
                                        activeColor: nightColor(
                                          context,
                                          _gold,
                                          Theme.of(context).colorScheme.primary,
                                        ),
                                        onChanged: (double v) =>
                                            c.setDdeStrength(v, persist: false),
                                        onChangeEnd: (double v) =>
                                            c.setDdeStrength(v),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        if (_category == 1) ...[
                          _Section(
                            title: AppStrings.of(context).text('Label outline'),
                            children: <Widget>[
                              for (final (int v, String name)
                                  in const <(int, String)>[
                                    (0, 'Shadow'),
                                    (1, 'Normal'),
                                    (2, 'Thick'),
                                  ])
                                _Toggle(
                                  label: AppStrings.of(context).text(name),
                                  on: c.labelOutline == v,
                                  onTap: () =>
                                      c.applySetting('labelOutline', v),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _crosshairControls(ProbeController c) {
    final AppStrings strings = AppStrings.of(context);
    final frame = c.frame;
    final int width = frame?.width ?? 0;
    final int height = frame?.height ?? 0;
    final Offset pos = c.layout.crosshairPos;
    String signed(double value) {
      final int pixels = value.round();
      return pixels > 0 ? '+$pixels' : '$pixels';
    }

    void nudge(int x, int y) {
      final Offset pos = c.layout.crosshairPos;
      final int turns = (c.quarterTurns + c.effectiveUiTurns) % 4;
      // Use the same viewer-to-text transform as the scene painter.
      final (double a, double b) = sensorToDisplay(
        pos.dx,
        pos.dy,
        c.quarterTurns,
        mirror: c.mirror,
      );
      final (double displayX, double displayY) = displayToSensor(
        a,
        b,
        c.effectiveUiTurns,
      );
      final (double baseX, double baseY) = sensorToDisplay(
        displayX + x / (turns.isOdd ? height : width),
        displayY + y / (turns.isOdd ? width : height),
        c.effectiveUiTurns,
      );
      final (double u, double v) = displayToSensor(
        baseX,
        baseY,
        c.quarterTurns,
        mirror: c.mirror,
      );
      c.setLayout(c.layout.copyWith(crosshairPos: Offset(u, v)));
    }

    return _Section(
      title: strings.text('Crosshair adjustment'),
      children: [
        _Toggle(
          label: strings.text('Crosshair temp'),
          on: c.layout.showCrosshairTemp,
          onTap: () => c.setLayout(
            c.layout.copyWith(showCrosshairTemp: !c.layout.showCrosshairTemp),
          ),
        ),
        for (final style in CrosshairStyle.values)
          _Toggle(
            label: strings.text(style.label),
            on: c.layout.crosshairStyle == style,
            onTap: () => c.setLayout(c.layout.copyWith(crosshairStyle: style)),
          ),
        for (final color in CrosshairColor.values)
          _Toggle(
            label: strings.text(color.label),
            on: c.layout.crosshairColor == color,
            onTap: () => c.setLayout(c.layout.copyWith(crosshairColor: color)),
          ),
        Container(
          width: 144,
          height: 144,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: BirdUiTokens.of(context).raised,
          ),
          child: Stack(
            children: [
              for (final (arrow, direction, x, y) in const [
                ('↑', 'Up', 0, -1),
                ('↓', 'Down', 0, 1),
                ('←', 'Left', -1, 0),
                ('→', 'Right', 1, 0),
              ])
                Align(
                  alignment: Alignment(x.toDouble(), y.toDouble()),
                  child: GestureDetector(
                    onLongPressStart: width == 0 || height == 0
                        ? null
                        : (_) {
                            _repeat?.cancel();
                            _repeat = Timer.periodic(
                              const Duration(milliseconds: 95),
                              (_) => nudge(x * _step, y * _step),
                            );
                          },
                    onLongPressEnd: (_) => _repeat?.cancel(),
                    onLongPressCancel: () => _repeat?.cancel(),
                    child: SizedBox.square(
                      dimension: 48,
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: width == 0 || height == 0
                            ? null
                            : () => nudge(x * _step, y * _step),
                        child: Text(
                          arrow,
                          semanticsLabel: strings.text(direction),
                        ),
                      ),
                    ),
                  ),
                ),
              Center(
                child: SizedBox.square(
                  dimension: 48,
                  child: TextButton(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: () => setState(() => _step = _step == 1 ? 5 : 1),
                    child: Text('$_step px'),
                  ),
                ),
              ),
            ],
          ),
        ),
        ValuePill(
          'ΔX ${signed((pos.dx - .5) * width)}, ΔY ${signed((pos.dy - .5) * height)} px',
        ),
        TextButton(
          onPressed: () {
            c.setLayout(c.layout.copyWith(crosshairPos: const Offset(.5, .5)));
            offerUndo(
              context,
              'Centre crosshair',
              () => c.setLayout(c.layout.copyWith(crosshairPos: pos)),
            );
          },
          child: Text(strings.text('Centre crosshair')),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              letterSpacing: 0.9,
              fontWeight: FontWeight.w600,
              color: nightColor(
                context,
                Colors.white54,
                Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: children,
          ),
        ],
      ),
    );
  }
}

/// A low-luminance toggle for simultaneous live adjustments.
class _Toggle extends StatelessWidget {
  const _Toggle({
    required this.label,
    required this.on,
    required this.onTap,
    this.icon,
    this.flipIcon = false,
    this.swatch,
  });

  final String label;
  final bool on;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool flipIcon;
  final Palette? swatch;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ui = BirdUiTokens.of(context);
    final fg = on ? ui.accent : colors.onSurface;
    return FilterChip(
      selected: on,
      showCheckmark: false,
      selectedColor: ui.chip,
      backgroundColor: ui.raised,
      side: on ? ui.activeBorder : BorderSide(color: ui.line),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: const RoundedRectangleBorder(borderRadius: _radius),
      onSelected: onTap == null ? null : (_) => onTap!(),
      avatar: icon != null
          ? Transform.flip(
              flipY: flipIcon,
              child: Icon(icon, size: 16, fill: on ? 1 : 0, color: fg),
            )
          : swatch != null
          ? PaletteSwatch(swatch!)
          : null,
      label: Text(
        label,
        style: TextStyle(fontSize: 13, color: fg, fontFeatures: digits),
      ),
    );
  }
}

class PaletteSwatch extends StatelessWidget {
  const PaletteSwatch(
    this.palette, {
    super.key,
    this.width = 22,
    this.height = 10,
    this.borderColor,
  });

  final Palette palette;
  final double width;
  final double height;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    Color at(int i) {
      final int v = palette.rgba[i];
      return BirdUiTokens.of(context).paletteInk(
        Color((v & 0xFF00FF00) | ((v & 0xFF) << 16) | ((v >> 16) & 0xFF)),
      );
    }

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: pillRadius,
        border: Border.all(
          color: BirdUiTokens.of(context).night
              ? BirdUiTokens.of(context).line
              : borderColor ?? const Color(0x33ffffff),
        ),
        gradient: LinearGradient(
          colors: <Color>[for (int i = 0; i < 256; i += 51) at(i), at(255)],
        ),
      ),
    );
  }
}
