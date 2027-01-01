// Settings use the same SDK Material widgets as the viewer.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../capture/capture_service.dart';
import '../overlay/overlay_engine.dart';
import '../overlay/overlay_feature.dart';
import '../overlay/visible_camera.dart';
import '../probe/probe_controller.dart';
import '../probe/probe_page.dart';
import '../t2s/t2s_frame.dart' show CameraFamily;
import 'app_strings.dart';
import 'night_ui.dart';
import 'rear_probe.dart';
import 'ui_tokens.dart';
import 'overlay_calibration_page.dart';
import 'quick_actions.dart';

const birdVersion = '1.15.0+24';

class _RowIcon extends StatelessWidget {
  const _RowIcon(this.icon);
  final IconData icon;
  @override
  Widget build(BuildContext context) => Container(
    width: 32,
    height: 32,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      borderRadius: chipRadius,
      color: BirdUiTokens.of(context).raised,
    ),
    child: Icon(
      icon,
      size: 18,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.controller,
    required this.capture,
    required this.overlay,
    this.rear,
  });

  final RearProbeController? rear;
  final ProbeController controller;
  final CaptureService capture;
  final OverlayEngine overlay;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return ListenableBuilder(
      listenable: Listenable.merge([c, capture, capture.csv]),
      builder: (context, _) {
        final l = AppStrings.of(context);
        void openDevice() =>
            _openSettings(context, _DeviceCalibrationPage(c, overlay, rear));
        final range =
            '${c.fixedMin.toStringAsFixed(0)} … '
            '${c.fixedMax.toStringAsFixed(0)} °C';
        final csvStatus = l.text(switch ((
          capture.csv.enabled,
          capture.csv.recording,
        )) {
          (false, _) => 'off',
          (true, true) => 'recording',
          (true, false) => 'paused',
        });
        String recordingSummary(String live) =>
            l.text('CSV {0} · Live {1}', [csvStatus, live]);
        final minSpan = c.minSpan.toStringAsFixed(0);
        return _SettingsScaffold(
          title: l.text('Settings'),
          children: [
            _SettingsGroup(children: [_CameraStatus(c, onTap: openDevice)]),
            _SettingsGroup(
              title: l.text('View & display'),
              icon: Symbols.tune_rounded,
              children: [
                _ChoiceRow<ScreenOrientationMode>(
                  title: l.text('Screen orientation'),
                  value: c.orientationMode,
                  options: ScreenOrientationMode.values,
                  label: (value) => l.orientationName(value.name),
                  onChanged: (value) =>
                      c.setOrientationMode(value, secondaryPage: true),
                ),
                SwitchListTile(
                  secondary: const _RowIcon(Symbols.dark_mode_rounded),
                  title: Text(l.text('Night vision UI')),
                  value: c.nightUi,
                  onChanged: (v) => c.applySetting('nightUi', v),
                ),
                SwitchListTile(
                  secondary: const _RowIcon(
                    Symbols.center_focus_strong_rounded,
                  ),
                  title: Text(l.text('Focus assist')),
                  subtitle: Text(
                    l.text('Focus bar with peak reset in the margin'),
                  ),
                  value: c.focusAssistEnabled,
                  onChanged: c.setFocusAssistEnabled,
                ),
                SwitchListTile(
                  secondary: const _RowIcon(Symbols.gps_fixed_rounded),
                  title: Text(l.text('Visible alignment ring')),
                  subtitle: !c.dualCenterGuide
                      ? null
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l.text(
                                c.dualGuideIsCentered
                                    ? 'Centered · Open dual camera and tap Edit to calibrate'
                                    : 'Calibrated · Open dual camera and tap Edit to adjust',
                              ),
                            ),
                            if (!c.dualGuideIsCentered)
                              TextButton(
                                onPressed: c.resetDualGuidePos,
                                child: Text(l.text('Reset')),
                              ),
                          ],
                        ),
                  value: c.dualCenterGuide,
                  onChanged: c.setDualCenterGuide,
                ),
                SwitchListTile(
                  secondary: const _RowIcon(Symbols.straighten_rounded),
                  title: Text(l.text('Portrait scale in margin')),
                  value: c.marginScale,
                  onChanged: c.setMarginScale,
                ),
                SwitchListTile(
                  secondary: const _RowIcon(Symbols.fullscreen_rounded),
                  title: Text(l.text('Immersive pure view')),
                  value: c.immersivePure,
                  onChanged: c.setImmersivePure,
                ),
              ],
            ),
            _SettingsGroup(
              title: l.text('Keys & shortcuts'),
              icon: Symbols.touch_app_rounded,
              children: [
                SwitchListTile(
                  secondary: const _RowIcon(Symbols.volume_up_rounded),
                  title: Text(l.text('Volume key shortcuts')),
                  subtitle: Text(
                    l.text('Volume up: zoom / Volume down: shutter correction'),
                  ),
                  value: c.volumeKeysEnabled,
                  onChanged: (v) => c.applySetting('volumeKeysEnabled', v),
                ),
                ListTile(
                  leading: const _RowIcon(Symbols.grid_view_rounded),
                  title: Text(l.text('Viewer shortcuts')),
                  subtitle: c.quickActions.isEmpty
                      ? null
                      : Text(
                          c.quickActions
                              .map(l.quickActionShortName)
                              .join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ValuePill(
                        l.text('{0} selected', [c.quickActions.length]),
                        active: true,
                      ),
                      const Icon(Symbols.chevron_right_rounded),
                    ],
                  ),
                  onTap: () => _openSettings(context, _ViewerShortcutsPage(c)),
                ),
              ],
            ),
            _SettingsGroup(
              title: l.text('Temperature & data'),
              icon: Symbols.thermostat_rounded,
              children: [
                SwitchListTile(
                  secondary: const _RowIcon(Symbols.thermostat_rounded),
                  title: Text(l.text('Fixed temperature scale')),
                  subtitle: Text(
                    c.fixedScale
                        ? range
                        : l.text('Off: the scale follows the scene'),
                  ),
                  value: c.fixedScale,
                  onChanged: (v) => c.applySetting('fixedScale', v),
                ),
                if (c.fixedScale)
                  _SliderBlock(
                    title: l.text('Temperature range'),
                    value: range,
                    slider: RangeSlider(
                      values: RangeValues(
                        c.fixedMin.clamp(-20, 200).toDouble(),
                        c.fixedMax.clamp(-20, 200).toDouble(),
                      ),
                      min: -20,
                      max: 200,
                      divisions: 220,
                      labels: RangeLabels(
                        '${c.fixedMin.toStringAsFixed(0)} °C',
                        '${c.fixedMax.toStringAsFixed(0)} °C',
                      ),
                      onChanged: (v) {
                        if (v.end - v.start < 1) return;
                        c.applySetting('fixedMin', v.start.roundToDouble());
                        c.applySetting('fixedMax', v.end.roundToDouble());
                      },
                    ),
                  ),
                _SliderBlock(
                  title: l.text('Minimum colour span'),
                  value: '$minSpan °C',
                  enabled: !c.fixedScale,
                  subtitle: c.fixedScale
                      ? l.text('Paused while fixed temperature scale is active')
                      : l.text(
                          'The scale never gets narrower than {0} °C, so evenly warm scenes stay calm instead of showing sensor noise.',
                          [minSpan],
                        ),
                  slider: Slider(
                    value: c.minSpan.clamp(0, 20).toDouble(),
                    max: 20,
                    divisions: 20,
                    label: '$minSpan °C',
                    onChanged: c.fixedScale ? null : c.setMinSpan,
                  ),
                ),
                ListTile(
                  leading: const _RowIcon(Symbols.ios_share_rounded),
                  title: Text(l.text('Recording & sharing')),
                  subtitle: capture.streaming
                      ? _ViewerCount(
                          capture: capture,
                          builder: (count) => Text(
                            recordingSummary(l.text('on ({0})', [count])),
                          ),
                        )
                      : Text(recordingSummary(l.text('off'))),
                  trailing: const Icon(Symbols.chevron_right_rounded),
                  onTap: () =>
                      _openSettings(context, _RecordingSharingPage(capture)),
                ),
              ],
            ),
            _SettingsGroup(
              title: l.text('Appearance & general'),
              icon: Symbols.settings_rounded,
              children: [
                _ChoiceRow<AppThemeColor>(
                  title: l.text('Theme color'),
                  value: c.themeColor,
                  options: AppThemeColor.values,
                  label: (color) => l.text(color.label),
                  onChanged: c.setThemeColor,
                ),
                _ChoiceRow<AppLanguage>(
                  title: l.text('Language'),
                  value: c.appLanguage,
                  options: AppLanguage.values,
                  label: l.languageName,
                  onChanged: c.setAppLanguage,
                ),
                const _AppIconTile(),
                AboutListTile(
                  applicationName: 'thermaLab Bird',
                  icon: const _RowIcon(Symbols.info_rounded),
                  applicationVersion: birdVersion,
                  applicationLegalese: 'GNU General Public License v3.0',
                  child: Text(l.text('About')),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _AppIconTile extends StatefulWidget {
  const _AppIconTile();

  @override
  State<_AppIconTile> createState() => _AppIconTileState();
}

class _AppIconTileState extends State<_AppIconTile> {
  static const channel = MethodChannel('t2s_thermal/icon');
  static const names = {
    'ironbow': 'Ironbow',
    'lens': 'Dual lens',
    'scops_ironbow': 'Ironbow owl',
    'scops_forest': 'Forest owl',
  };
  String current = 'ironbow';
  bool changing = false;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  Future<void> _sync([String? id]) async {
    try {
      final value = await channel.invokeMethod<String>(
        id == null ? 'getIcon' : 'setIcon',
        id,
      );
      if (mounted && value != null && names.containsKey(value)) {
        setState(() => current = value);
      }
    } on MissingPluginException {
      // No Android launcher on other platforms.
    } on PlatformException {
      if (mounted && id != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppStrings.of(context).text('Could not change app icon'),
            ),
          ),
        );
      }
    } finally {
      if (mounted && changing) setState(() => changing = false);
    }
  }

  Widget preview(String id, double size) => ClipRRect(
    borderRadius: BorderRadius.circular(size * .24),
    child: Image.asset(
      'assets/icon/$id.png',
      width: size,
      height: size,
      cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
    ),
  );

  Future<void> choose() async {
    final l = AppStrings.of(context);
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 420),
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            Text(
              l.text('App icon'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(l.text('Launcher refresh may take a few seconds.')),
            const SizedBox(height: 16),
            GridView.count(
              shrinkWrap: true,
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              children: [
                for (final entry in names.entries)
                  Material(
                    borderRadius: cardRadius,
                    color: current == entry.key
                        ? Theme.of(context).colorScheme.secondaryContainer
                        : Theme.of(context).colorScheme.surfaceContainerHigh,
                    child: InkWell(
                      borderRadius: cardRadius,
                      onTap: () => Navigator.pop(context, entry.key),
                      child: Semantics(
                        selected: current == entry.key,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                children: [
                                  Expanded(
                                    child: FittedBox(
                                      child: preview(entry.key, 88),
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  FittedBox(child: Text(l.text(entry.value))),
                                ],
                              ),
                            ),
                            if (current == entry.key)
                              Positioned(
                                right: 8,
                                top: 8,
                                child: Icon(
                                  Symbols.check_circle_rounded,
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (!mounted || id == null || id == current) return;
    setState(() => changing = true);
    await _sync(id);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppStrings.of(context);
    return ListTile(
      leading: preview(current, 32),
      title: Text(l.text('App icon')),
      subtitle: Text(l.text(names[current]!)),
      trailing: const Icon(Symbols.chevron_right_rounded),
      onTap: changing ? null : choose,
    );
  }
}

void _openSettings(BuildContext context, Widget page) {
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
}

class _ViewerShortcutsPage extends StatelessWidget {
  const _ViewerShortcutsPage(this.c);

  final ProbeController c;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final l = AppStrings.of(context);
      final actions = c.quickActions;
      final disabled = QuickAction.values.where((a) => !actions.contains(a));
      Widget row(QuickAction action, [int? index]) => CheckboxListTile(
        key: ValueKey(action),
        secondary: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: 40,
              child: index == null
                  ? null
                  : ReorderableDragStartListener(
                      index: index,
                      child: const Icon(Symbols.drag_handle_rounded),
                    ),
            ),
            Icon(action.icon, fill: index == null ? 0 : 1),
          ],
        ),
        title: Text(l.quickActionName(action)),
        subtitle: action == c.primaryToolbarAction
            ? Text(l.text('Primary button'))
            : null,
        value: index != null,
        onChanged: (checked) => c.setQuickActions([
          ...actions.where((v) => v != action),
          if (checked == true) action,
        ]),
      );
      return _SettingsScaffold(
        title: l.text('Viewer shortcuts'),
        actions: [
          TextButton(
            onPressed: () {
              final previous = c.quickActions;
              final primary = c.primaryToolbarAction;
              c.setQuickActions(QuickAction.defaults);
              c.setPrimaryToolbarAction(QuickAction.defaultPrimaryAction);
              offerUndo(context, 'Reset defaults', () {
                c.setQuickActions(previous);
                c.setPrimaryToolbarAction(primary);
              });
            },
            child: Text(l.text('Reset defaults')),
          ),
        ],
        children: [
          _SettingsGroup(
            children: [
              _ChoiceRow<QuickAction>(
                title: l.text('Toolbar shortcut button'),
                value: c.primaryToolbarAction,
                options: QuickAction.values,
                label: l.quickActionName,
                onChanged: c.setPrimaryToolbarAction,
              ),
            ],
          ),
          _SettingsGroup(
            title: l.text('Enabled · Drag to reorder'),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Text(
                  l.text('Tap to cycle. Long press for direct selection.'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              ReorderableListView.builder(
                shrinkWrap: true,
                primary: false,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: actions.length,
                onReorderItem: (from, to) {
                  final order = [...actions];
                  order.insert(to, order.removeAt(from));
                  c.setQuickActions(order);
                },
                itemBuilder: (_, index) => row(actions[index], index),
              ),
            ],
          ),
          _SettingsGroup(
            title: l.text('Disabled · Tap to add'),
            children: [for (final action in disabled) row(action)],
          ),
        ],
      );
    },
  );
}

class _CameraStatus extends StatelessWidget {
  const _CameraStatus(this.c, {this.onTap});

  final ProbeController c;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppStrings.of(context);
    final scheme = Theme.of(context).colorScheme;
    final ui = BirdUiTokens.of(context);
    return Ink(
      key: const ValueKey('camera-hero'),
      decoration: BoxDecoration(
        borderRadius: cardRadius,
        border: Border.fromBorderSide(
          BorderSide(color: ui.accent.withValues(alpha: .22)),
        ),
        gradient: LinearGradient(colors: [ui.tonal, ui.low, ui.well]),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        leading: Stack(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: ui.chip,
                borderRadius: tileRadius,
              ),
              child: Icon(
                c.streaming
                    ? Symbols.videocam_rounded
                    : Symbols.videocam_off_rounded,
                color: scheme.primary,
              ),
            ),
            Positioned(
              bottom: 0,
              right: 0,
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.streaming && !c.streamStalled
                      ? ui.online
                      : scheme.onSurfaceVariant,
                  border: Border.all(color: ui.low, width: 2),
                ),
              ),
            ),
          ],
        ),
        title: Text(
          c.streaming ? l.text(c.cameraName) : l.text('No camera connected'),
        ),
        subtitle: c.streaming
            ? Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    ValuePill(
                      c.family == CameraFamily.tiny1c
                          ? 'Tiny1-C'
                          : 'Xtherm ${c.settings.revision.name.toUpperCase()}',
                      active: true,
                    ),
                    ListenableBuilder(
                      listenable: c.frameTick,
                      builder: (_, _) =>
                          ValuePill('${c.fps.toStringAsFixed(1)} fps'),
                    ),
                    if (onTap != null)
                      ValuePill(l.text('Calibration & diagnostics')),
                  ],
                ),
              )
            : Text(
                onTap == null
                    ? l.text(
                        'Plug in the camera to calibrate or run diagnostics',
                      )
                    : l.text(
                        'Plug in the camera or open Device & calibration for diagnostics',
                      ),
              ),
        trailing: onTap == null
            ? null
            : const Icon(Symbols.chevron_right_rounded),
        onTap: onTap,
      ),
    );
  }
}

class _DeviceCalibrationPage extends StatelessWidget {
  const _DeviceCalibrationPage(this.c, this.overlay, this.rear);
  final RearProbeController? rear;

  final ProbeController c;
  final OverlayEngine overlay;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([c, overlay.camera]),
    builder: (context, _) {
      final l = AppStrings.of(context);
      final camera = overlay.camera;
      final canMeasure = c.streaming && !c.busy;
      return _SettingsScaffold(
        title: l.text('Device & calibration'),
        children: [
          _SettingsGroup(
            title: l.text('Shutter & lens shading'),
            icon: Symbols.camera_rounded,
            children: [
              SwitchListTile(
                secondary: const _RowIcon(Symbols.shutter_speed_rounded),
                title: Text(l.text('Automatic shutter')),
                subtitle: Text(
                  l.text('Re-calibrates on its own as the camera warms up.'),
                ),
                value: c.autoShutter,
                onChanged: c.setAutoShutter,
              ),
              SwitchListTile(
                secondary: const _RowIcon(Symbols.blur_circular_rounded),
                title: Text(l.text('Lens shading correction')),
                subtitle: Text(
                  l.text(
                    c.flatField == null
                        ? 'Measure lens shading first to enable'
                        : 'Evens out warmer edges and a cooler centre',
                  ),
                ),
                value: c.flatFieldEnabled && c.flatField != null,
                onChanged: c.flatField == null
                    ? null
                    : (v) => c.applySetting('flatField', v),
              ),
              ListTile(
                enabled: canMeasure,
                leading: const _RowIcon(Symbols.camera_rounded),
                title: Text(l.text('Measure lens shading')),
                subtitle: Text(
                  l.text(
                    !c.streaming
                        ? 'Available after connecting the camera'
                        : c.busy
                        ? 'Wait for the current camera operation to finish'
                        : 'Point the camera at an evenly warm surface first',
                  ),
                ),
                trailing: const Icon(Symbols.blur_circular_rounded),
                onTap: canMeasure ? () => measureLensShading(context, c) : null,
              ),
              if (c.flatField != null)
                ListTile(
                  title: Text(l.text('Remove lens shading correction')),
                  leading: const Icon(Symbols.restart_alt_rounded),
                  onTap: c.resetFlatField,
                ),
            ],
          ),
          if (kCameraOverlayEnabled)
            _SettingsGroup(
              title: l.text('Camera overlay'),
              icon: Symbols.layers_rounded,
              children: [
                ListTile(
                  leading: const _RowIcon(Symbols.layers_rounded),
                  title: Text(l.text('Calibrate overlay')),
                  subtitle: Text(
                    camera.calibrated == null
                        ? l.text('Not calibrated yet')
                        : l.text('Calibrated (match {0} %)', [
                            (camera.calibrated!.score * 100).round(),
                          ]),
                  ),
                  trailing: const Icon(Symbols.chevron_right_rounded),
                  onTap: () => _openSettings(
                    context,
                    OverlayCalibrationPage(controller: c, overlay: overlay),
                  ),
                ),
                _SegmentedBlock<OverlayMode>(
                  title: l.text('Overlay style'),
                  options: {
                    OverlayMode.edges: l.text('Edges'),
                    OverlayMode.blend: l.text('Blend'),
                  },
                  value: camera.mode,
                  onChanged: camera.setMode,
                ),
                _SliderBlock(
                  title: l.text(
                    camera.mode == OverlayMode.edges
                        ? 'Edge strength'
                        : 'Camera share',
                  ),
                  value: '${(camera.strength * 100).round()}%',
                  slider: Slider(
                    value: camera.strength,
                    onChanged: camera.setStrength,
                  ),
                ),
                SwitchListTile(
                  secondary: const _RowIcon(Symbols.layers_rounded),
                  title: Text(l.text('Follow distance (parallax)')),
                  subtitle: Text(
                    l.text(
                      'Keeps re-aligning while you move, since the two cameras are about 10 cm apart.',
                    ),
                  ),
                  value: camera.liveAlign,
                  onChanged: camera.setLiveAlign,
                ),
                if (camera.calibrated != null)
                  ListTile(
                    title: Text(l.text('Reset overlay calibration')),
                    leading: const Icon(Symbols.restart_alt_rounded),
                    onTap: camera.resetCalibration,
                  ),
              ],
            ),
          _SettingsGroup(
            title: l.text('Advanced diagnostics'),
            icon: Symbols.monitor_heart_rounded,
            children: [
              if (rear != null)
                ListTile(
                  leading: const _RowIcon(Symbols.cameraswitch_rounded),
                  title: Text(l.text('Dual camera diagnostics')),
                  subtitle: Text(
                    l.text('Camera capabilities and connection log'),
                  ),
                  trailing: const Icon(Symbols.chevron_right_rounded),
                  onTap: () => showRearProbeDetailsDialog(
                    context,
                    rear!,
                    uiTurns: c.effectiveUiTurns,
                  ),
                ),
              ListTile(
                leading: const _RowIcon(Symbols.monitor_heart_rounded),
                title: Text(l.text('Diagnostics')),
                subtitle: Text(
                  l.text(
                    'Raw data, model options, manual calibration, log export',
                  ),
                ),
                trailing: const Icon(Symbols.chevron_right_rounded),
                onTap: () async {
                  await c.applySecondaryPageOrientation();
                  if (!context.mounted) return;
                  _openSettings(context, ProbePage(controller: c));
                },
              ),
            ],
          ),
        ],
      );
    },
  );
}

class _RecordingSharingPage extends StatelessWidget {
  const _RecordingSharingPage(this.capture);

  final CaptureService capture;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      capture,
      capture.csv,
      capture.controller,
      capture.controller.rawCapture,
    ]),
    builder: (context, _) {
      final l = AppStrings.of(context);
      final c = capture.controller;
      final raw = c.rawCapture;
      final last = raw.last;
      final csv = capture.csv;
      final url = capture.streamUrl;
      final pin = capture.streamPin;
      return _SettingsScaffold(
        title: l.text('Recording & sharing'),
        children: [
          _SettingsGroup(
            title: l.text('RAW capture'),
            icon: Symbols.raw_on_rounded,
            children: [
              ListTile(
                leading: const _RowIcon(Symbols.photo_camera_rounded),
                title: Text(l.text('Capture RAW frame')),
                subtitle: Text(
                  l.text(
                    c.canCaptureRaw
                        ? 'Hold the RAW shortcut to record. Tap to stop.'
                        : 'Connect a camera and wait for live frames',
                  ),
                ),
                enabled: c.canCaptureRaw && !raw.busy,
                onTap: () => c.startRaw(sequence: false),
              ),
              ListTile(
                leading: _RowIcon(
                  raw.recording
                      ? Symbols.stop_rounded
                      : Symbols.fiber_manual_record_rounded,
                ),
                title: Text(
                  l.text(
                    raw.recording
                        ? 'Stop RAW recording'
                        : 'Record 5-second RAW sequence',
                  ),
                ),
                enabled: raw.recording || (c.canCaptureRaw && !raw.busy),
                onTap: () {
                  if (raw.recording) {
                    raw.stop();
                  } else {
                    c.startRaw(sequence: true);
                  }
                },
                subtitle: raw.error != null
                    ? Text(l.text('RAW save failed'))
                    : raw.busy && !raw.recording
                    ? Text(l.text('Saving RAW…'))
                    : null,
              ),
              if (last != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(child: ValuePill(last.path.split('/').last)),
                      Text(l.text('{0} frames', [last.count])),
                      IconButton(
                        tooltip: l.text('Copy path'),
                        icon: const Icon(Symbols.content_copy_rounded),
                        onPressed: () =>
                            Clipboard.setData(ClipboardData(text: last.path)),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          _SettingsGroup(
            title: l.text('Temperature log (CSV)'),
            icon: Symbols.description_rounded,
            children: [
              SwitchListTile(
                secondary: const _RowIcon(Symbols.description_rounded),
                title: Text(l.text('CSV logging')),
                subtitle: Text(
                  l.text(
                    'Adds a CSV record/pause button. Logs hottest, coldest, centre and measurement points over time.',
                  ),
                ),
                value: csv.enabled,
                onChanged: csv.setEnabled,
              ),
              if (csv.enabled)
                _SegmentedBlock<double>(
                  title: l.text('Log interval'),
                  options: {0.5: '0.5 s', 1: '1 s', 5: '5 s', 10: '10 s'},
                  value: csv.interval,
                  customValue: '${csv.interval} s',
                  onChanged: csv.setInterval,
                ),
            ],
          ),
          _SettingsGroup(
            title: l.text('Local browser live stream'),
            icon: Symbols.live_tv_rounded,
            children: [
              SwitchListTile(
                secondary: const _RowIcon(Symbols.live_tv_rounded),
                title: Text(l.text('Stream to browsers')),
                subtitle: Text(
                  l.text(
                    !capture.streaming
                        ? 'Enable to share on the same Wi-Fi'
                        : capture.requirePin
                        ? 'Requires the 6-digit PIN below to view the stream or download CSV.'
                        : 'Anyone on the same Wi-Fi can view the stream and download CSV without a password.',
                  ),
                ),
                value: capture.streaming,
                onChanged: (on) async {
                  final error = await capture.setStreaming(on);
                  if (error != null && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          AppStrings.of(context).localizeResult(error),
                        ),
                      ),
                    );
                  }
                },
              ),
              if (capture.streaming)
                SwitchListTile(
                  secondary: const _RowIcon(Symbols.lock_rounded),
                  title: Text(l.text('Require access PIN')),
                  subtitle: Text(
                    l.text(
                      'Generate a 6-digit PIN required for viewing, CSV downloads and remote control.',
                    ),
                  ),
                  value: capture.requirePin,
                  onChanged: capture.setRequirePin,
                ),
              if (capture.streaming) ...[
                SwitchListTile(
                  secondary: const _RowIcon(Symbols.settings_remote_rounded),
                  title: Text(l.text('Allow remote control')),
                  subtitle: Text(
                    l.text(
                      'Viewers can set measurement points, trigger the shutter, take photos, record videos and change display settings. Files are saved on this phone.',
                    ),
                  ),
                  value: capture.remoteControl,
                  onChanged: capture.setRemoteControl,
                ),
                _SegmentedBlock<int>(
                  title: l.text('Stream frame rate'),
                  options: const {5: '5', 10: '10', 15: '15', 25: '25 fps'},
                  value: capture.streamFps,
                  customValue: '${capture.streamFps} fps',
                  onChanged: capture.setStreamFps,
                ),
                ListTile(
                  title: SelectableText(
                    url ?? l.text('No Wi-Fi address found'),
                    key: const ValueKey('stream-url'),
                    style: const TextStyle(fontFeatures: digits),
                  ),
                  subtitle: _ViewerCount(
                    capture: capture,
                    builder: (count) =>
                        Text(l.text('{0} viewer(s) connected', [count])),
                  ),
                  trailing: url == null
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: l.text('Copy'),
                              icon: const Icon(Symbols.content_copy_rounded),
                              onPressed: () =>
                                  Clipboard.setData(ClipboardData(text: url)),
                            ),
                            IconButton(
                              tooltip: l.text('Share'),
                              icon: const Icon(Symbols.share_rounded),
                              onPressed: () => SharePlus.instance.share(
                                ShareParams(
                                  uri: Uri.parse(url),
                                  subject: l.text('Thermal camera live view'),
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
                if (capture.requirePin && pin != null)
                  ListTile(
                    title: Text(l.text('Access PIN')),
                    subtitle: SelectableText(
                      pin,
                      key: const ValueKey('stream-pin'),
                      style: const TextStyle(
                        fontFeatures: digits,
                        fontSize: 18,
                        letterSpacing: 4,
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: l.text('Copy PIN'),
                          icon: const Icon(Symbols.content_copy_rounded),
                          onPressed: () =>
                              Clipboard.setData(ClipboardData(text: pin)),
                        ),
                        IconButton(
                          tooltip: l.text('New PIN'),
                          icon: const Icon(Symbols.refresh_rounded),
                          onPressed: capture.regenerateStreamPin,
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ],
      );
    },
  );
}

class _ViewerCount extends StatefulWidget {
  const _ViewerCount({required this.capture, required this.builder});

  final CaptureService capture;
  final Widget Function(int count) builder;

  @override
  State<_ViewerCount> createState() => _ViewerCountState();
}

class _ViewerCountState extends State<_ViewerCount> {
  // The live server exposes a count but does not notify on viewer changes.
  final _ticks = Stream<void>.periodic(const Duration(seconds: 1), (_) {});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<void>(
      stream: _ticks,
      builder: (context, _) =>
          widget.builder(widget.capture.liveServer.viewerCount),
    );
  }
}

const _settingsWidth = 560.0;

class _SettingsScaffold extends StatelessWidget {
  const _SettingsScaffold({
    required this.title,
    required this.children,
    this.actions,
  });

  final String title;
  final List<Widget> children;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(title),
      actions: actions,
      scrolledUnderElevation: 0,
    ),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _settingsWidth),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({this.title, this.icon, required this.children});

  final String? title;
  final IconData? icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
              child: Row(
                children: [
                  if (icon != null)
                    Icon(icon, size: 15, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title!,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Material(
            color: nightColor(
              context,
              scheme.surfaceContainerLow,
              scheme.surfaceContainer,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: cardRadius,
              side: BorderSide(
                color: nightColor(
                  context,
                  scheme.outlineVariant.withValues(alpha: .30),
                  scheme.outlineVariant,
                ),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children.indexed
                  .expand(
                    (entry) => [
                      if (entry.$1 > 0)
                        Divider(
                          height: 1,
                          thickness: .6,
                          indent: 60,
                          endIndent: 16,
                          color: scheme.outlineVariant.withValues(alpha: .55),
                        ),
                      entry.$2,
                    ],
                  )
                  .toList(),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChoiceRow<T> extends StatelessWidget {
  const _ChoiceRow({
    required this.title,
    required this.value,
    required this.options,
    required this.label,
    required this.onChanged,
  });

  final String title;
  final T value;
  final List<T> options;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  Widget _dot(BuildContext context, AppThemeColor color) {
    final ui = BirdUiTokens.of(context);
    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: ui.night ? ui.accent : color.accent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(title),
    leading: _RowIcon(
      T == AppThemeColor
          ? Symbols.palette_rounded
          : T == AppLanguage
          ? Symbols.language_rounded
          : T == QuickAction
          ? Symbols.touch_app_rounded
          : Symbols.smartphone_rounded,
    ),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (value case final AppThemeColor color) ...[
          _dot(context, color),
          const SizedBox(width: 6),
        ],
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth:
                MediaQuery.sizeOf(context).width *
                (T == AppThemeColor ? .34 : .26),
          ),
          child: ValuePill(label(value), active: T == AppThemeColor),
        ),
        const Icon(Symbols.chevron_right_rounded),
      ],
    ),
    onTap: () async {
      final choice = await showModalBottomSheet<T>(
        context: context,
        constraints: const BoxConstraints(maxWidth: _settingsWidth),
        shape: const RoundedRectangleBorder(borderRadius: sheetRadius),
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (context) => SafeArea(
          top: false,
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              for (final option in options)
                ListTile(
                  leading: option is AppThemeColor
                      ? _dot(context, option)
                      : null,
                  title: Text(label(option)),
                  subtitle: option is AppThemeColor
                      ? Text(AppStrings.of(context).text(option.description))
                      : null,
                  selected: option == value,
                  trailing: option == value
                      ? Icon(
                          Symbols.check_rounded,
                          color: BirdUiTokens.of(context).accent,
                        )
                      : null,
                  onTap: () => Navigator.pop(context, option),
                ),
            ],
          ),
        ),
      );
      if (choice != null && context.mounted) onChanged(choice);
    },
  );
}

class _SliderBlock extends StatelessWidget {
  const _SliderBlock({
    required this.title,
    required this.value,
    required this.slider,
    this.subtitle,
    this.enabled = true,
  });

  final String title;
  final String value;
  final Widget slider;
  final String? subtitle;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final titleStyle = theme.textTheme.bodyLarge?.copyWith(
      color: enabled ? scheme.onSurface : theme.disabledColor,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: titleStyle)),
              const SizedBox(width: 8),
              Text(
                value,
                style: titleStyle?.copyWith(
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          if (subtitle != null)
            Text(
              subtitle!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: enabled ? scheme.onSurfaceVariant : theme.disabledColor,
              ),
            ),
          slider,
        ],
      ),
    );
  }
}

class _SegmentedBlock<T> extends StatelessWidget {
  const _SegmentedBlock({
    required this.title,
    required this.options,
    required this.value,
    required this.onChanged,
    this.customValue,
  });

  final String title;
  final Map<T, String> options;
  final T value;
  final ValueChanged<T> onChanged;
  final String? customValue;

  @override
  Widget build(BuildContext context) {
    final preset = options.containsKey(value);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            preset || customValue == null ? title : '$title · $customValue',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 4),
          SegmentedButton<T>(
            style: const ButtonStyle(
              padding: WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 4),
              ),
            ),
            showSelectedIcon: false,
            segments: [
              for (final option in options.entries)
                ButtonSegment<T>(
                  value: option.key,
                  label: Text(option.value, textAlign: TextAlign.center),
                ),
            ],
            selected: {if (preset) value},
            emptySelectionAllowed: !preset,
            onSelectionChanged: (values) {
              if (values.isNotEmpty) onChanged(values.single);
            },
          ),
        ],
      ),
    );
  }
}

Future<void> measureLensShading(BuildContext context, ProbeController c) async {
  final bool? go = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      scrollable: true,
      title: Text(AppStrings.of(context).text('Measure lens shading')),
      content: Text(
        AppStrings.of(context).text(
          'Point the camera at a surface that has the same temperature everywhere: a plain wall, a closed door, or a sheet of paper held a few centimetres in front of the lens (blurry is fine). Keep it filling the whole picture and hold still for about three seconds.',
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(AppStrings.of(context).text('Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(AppStrings.of(context).text('Start')),
        ),
      ],
    ),
  );
  if (go != true) return;
  final String message = await c.calibrateFlatField();
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppStrings.of(context).localizeResult(message))),
    );
  }
}
