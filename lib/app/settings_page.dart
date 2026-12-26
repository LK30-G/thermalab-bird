// Settings use the same SDK Material widgets as the viewer.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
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
import 'overlay_calibration_page.dart';
import 'quick_actions.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.controller,
    required this.capture,
    required this.overlay,
  });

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
            _openSettings(context, _DeviceCalibrationPage(c, overlay));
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
              title: l.text('Viewing & controls'),
              icon: Icons.tune,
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
                  title: Text(l.text('Night vision UI')),
                  value: c.nightUi,
                  onChanged: (v) => c.applySetting('nightUi', v),
                ),
                SwitchListTile(
                  title: Text(l.text('Focus assist')),
                  subtitle: Text(
                    l.text('Focus bar with peak reset in the margin'),
                  ),
                  value: c.focusAssistEnabled,
                  onChanged: c.setFocusAssistEnabled,
                ),
                SwitchListTile(
                  title: Text(l.text('Visible alignment ring')),
                  subtitle: Text(
                    l.text(
                      'Visible preview only. Drag in the viewer editor to calibrate. Never saved to photos or video.',
                    ),
                  ),
                  value: c.dualCenterGuide,
                  onChanged: c.setDualCenterGuide,
                ),
                if (c.dualCenterGuide)
                  ListTile(
                    dense: true,
                    title: Text(l.text('Alignment ring position')),
                    subtitle: Text(l.text(c.dualGuideIsCentered
                        ? 'Centered · Open dual camera and tap Edit to calibrate'
                        : 'Calibrated · Open dual camera and tap Edit to adjust')),
                    trailing: c.dualGuideIsCentered ? null : TextButton(
                      onPressed: c.resetDualGuidePos,
                      child: Text(l.text('Reset')),
                    ),
                  ),
                SwitchListTile(
                  title: Text(l.text('Volume key shortcuts')),
                  subtitle: Text(
                    l.text('Volume up: zoom / Volume down: shutter correction'),
                  ),
                  value: c.volumeKeysEnabled,
                  onChanged: (v) => c.applySetting('volumeKeysEnabled', v),
                ),
                _ChoiceRow<QuickAction>(
                  title: l.text('Toolbar shortcut button'),
                  value: c.primaryToolbarAction,
                  options: QuickAction.values,
                  label: l.quickActionName,
                  onChanged: c.setPrimaryToolbarAction,
                ),
                ListTile(
                  title: Text(l.text('Viewer shortcuts')),
                  subtitle: Text(
                    l.text('{0} selected', [c.quickActions.length]),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openSettings(context, _ViewerShortcutsPage(c)),
                ),
              ],
            ),
            _SettingsGroup(
              title: l.text('Image & temperature'),
              icon: Icons.thermostat,
              children: [
                SwitchListTile(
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
                  leading: const Icon(Icons.edit_note),
                  title: Text(l.text('Appearance & enhancement')),
                  subtitle: Text(
                    l.text(
                      'Adjust palette, highlight band, super-resolution, sharpening, DDE, anti-sky, label outline and layout via the top-right edit button on the main screen.',
                    ),
                  ),
                ),
              ],
            ),
            _SettingsGroup(
              title: l.text('Hardware & sharing'),
              icon: Icons.devices_other,
              children: [
                ListTile(
                  title: Text(l.text('Device & calibration')),
                  subtitle: Text(
                    l.text('Auto shutter {0} · Shading {1}', [
                      l.text(c.autoShutter ? 'on' : 'off'),
                      l.text(c.flatField != null ? 'calibrated' : 'not set'),
                    ]),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: openDevice,
                ),
                ListTile(
                  title: Text(l.text('Recording & sharing')),
                  subtitle: capture.streaming
                      ? _ViewerCount(
                          capture: capture,
                          builder: (count) => Text(
                            recordingSummary(l.text('on ({0})', [count])),
                          ),
                        )
                      : Text(recordingSummary(l.text('off'))),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      _openSettings(context, _RecordingSharingPage(capture)),
                ),
              ],
            ),
            _SettingsGroup(
              title: l.text('General'),
              icon: Icons.settings_outlined,
              children: [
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
                  applicationVersion: '1.12.0',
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
        id == null ? 'getIcon' : 'setIcon', id,
      );
      if (mounted && value != null && names.containsKey(value)) {
        setState(() => current = value);
      }
    } on MissingPluginException {
      // No Android launcher on other platforms.
    } on PlatformException {
      if (mounted && id != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AppStrings.of(context).text('Could not change app icon')),
        ));
      }
    } finally {
      if (mounted && changing) setState(() => changing = false);
    }
  }

  Widget preview(String id, double size) => ClipRRect(
    borderRadius: BorderRadius.circular(size * .24),
    child: Image.asset('assets/icon/$id.png', width: size, height: size,
      cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil()),
  );

  Future<void> choose() async {
    final l = AppStrings.of(context);
    final id = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.text('App icon')),
        content: SizedBox(
          width: 280,
          child: GridView.count(
            shrinkWrap: true,
            crossAxisCount: 2,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            children: [
              for (final entry in names.entries)
                Material(
                  color: current == entry.key
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(16),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => Navigator.pop(context, entry.key),
                    child: Semantics(
                      selected: current == entry.key,
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Column(children: [
                          Expanded(child: FittedBox(child: preview(entry.key, 88))),
                          const SizedBox(height: 6),
                          FittedBox(child: Text(l.text(entry.value))),
                        ]),
                      ),
                    ),
                  ),
                ),
            ],
          ),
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
      leading: preview(current, 40),
      title: Text(l.text('App icon')),
      subtitle: Text(l.text(names[current]!)),
      trailing: const Icon(Icons.chevron_right),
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
      return _SettingsScaffold(
        title: l.text('Viewer shortcuts'),
        actions: [
          TextButton(
            onPressed: () => c.setQuickActions(QuickAction.defaults),
            child: Text(l.text('Reset defaults')),
          ),
        ],
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 14),
            child: Text(
              l.text(
                'Shown in the margin bar next to the shutter; scrolls when full.',
              ),
            ),
          ),
          _SettingsGroup(
            children: [
              for (final action in QuickAction.values)
                CheckboxListTile(
                  secondary: Icon(switch (action) {
                    QuickAction.palette => Icons.palette_outlined,
                    QuickAction.enhanceMode => Icons.auto_awesome,
                    QuickAction.plateauHe => Icons.cloud_outlined,
                    QuickAction.crosshair => Icons.my_location,
                    QuickAction.orientation => Icons.screen_rotation,
                    QuickAction.fixedScale => Icons.lock_outline,
                    QuickAction.zoom => Icons.zoom_in,
                    QuickAction.focusAssist => Icons.center_focus_strong,
                    QuickAction.nightUi => Icons.dark_mode_outlined,
                    QuickAction.highlight => Icons.thermostat,
                    QuickAction.shutter => Icons.camera_alt_outlined,
                    QuickAction.dualCamera => Icons.switch_video_outlined,
                  }),
                  title: Text(l.quickActionName(action)),
                  value: c.quickActions.contains(action),
                  onChanged: (checked) => c.setQuickActions([
                    ...c.quickActions.where((value) => value != action),
                    if (checked == true) action,
                  ]),
                ),
            ],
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
    final color = c.streaming ? scheme.primary : scheme.onSurfaceVariant;
    return ListTile(
      leading: CircleAvatar(
        radius: 20,
        backgroundColor: color.withValues(alpha: .12),
        foregroundColor: color,
        child: Icon(
          c.streaming ? Icons.videocam_outlined : Icons.videocam_off_outlined,
        ),
      ),
      title: Text(
        c.streaming ? l.text(c.cameraName) : l.text('No camera connected'),
      ),
      subtitle: Text(
        c.streaming
            ? c.family == CameraFamily.tiny1c
                  ? l.text('Tiny1-C protocol: the camera calibrates itself')
                  : l.text('Xtherm protocol, hardware revision {0}', [
                      c.settings.revision.name.toUpperCase(),
                    ])
            : onTap == null
            ? l.text('Plug in the camera to calibrate or run diagnostics')
            : l.text(
                'Plug in the camera or open Device & calibration for diagnostics',
              ),
      ),
      trailing: onTap == null ? null : const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}

class _DeviceCalibrationPage extends StatelessWidget {
  const _DeviceCalibrationPage(this.c, this.overlay);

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
            title: l.text('Camera status'),
            icon: Icons.videocam_outlined,
            children: [_CameraStatus(c)],
          ),
          _SettingsGroup(
            title: l.text('Shutter & lens shading'),
            icon: Icons.camera_outlined,
            children: [
              SwitchListTile(
                title: Text(l.text('Automatic shutter')),
                subtitle: Text(
                  l.text('Re-calibrates on its own as the camera warms up.'),
                ),
                value: c.autoShutter,
                onChanged: c.setAutoShutter,
              ),
              SwitchListTile(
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
                trailing: const Icon(Icons.blur_circular),
                onTap: canMeasure ? () => measureLensShading(context, c) : null,
              ),
              if (c.flatField != null)
                ListTile(
                  title: Text(l.text('Remove lens shading correction')),
                  leading: const Icon(Icons.restart_alt),
                  onTap: c.resetFlatField,
                ),
            ],
          ),
          if (kCameraOverlayEnabled)
            _SettingsGroup(
              title: l.text('Camera overlay'),
              icon: Icons.layers_outlined,
              children: [
                ListTile(
                  title: Text(l.text('Calibrate overlay')),
                  subtitle: Text(
                    camera.calibrated == null
                        ? l.text('Not calibrated yet')
                        : l.text('Calibrated (match {0} %)', [
                            (camera.calibrated!.score * 100).round(),
                          ]),
                  ),
                  trailing: const Icon(Icons.chevron_right),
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
                    leading: const Icon(Icons.restart_alt),
                    onTap: camera.resetCalibration,
                  ),
              ],
            ),
          _SettingsGroup(
            title: l.text('Advanced diagnostics'),
            icon: Icons.monitor_heart_outlined,
            children: [
              ListTile(
                title: Text(l.text('Diagnostics')),
                subtitle: Text(
                  l.text(
                    'Raw data, model options, manual calibration, log export',
                  ),
                ),
                trailing: const Icon(Icons.chevron_right),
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
    listenable: Listenable.merge([capture, capture.csv]),
    builder: (context, _) {
      final l = AppStrings.of(context);
      final csv = capture.csv;
      final url = capture.streamUrl;
      final pin = capture.streamPin;
      return _SettingsScaffold(
        title: l.text('Recording & sharing'),
        children: [
          _SettingsGroup(
            title: l.text('Temperature log (CSV)'),
            icon: Icons.description_outlined,
            children: [
              SwitchListTile(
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
            icon: Icons.live_tv_outlined,
            children: [
              SwitchListTile(
                title: Text(l.text('Stream to browsers')),
                subtitle: Text(
                  l.text(
                    capture.requirePin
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
              SwitchListTile(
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
                    style: const TextStyle(fontFamily: 'monospace'),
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
                              icon: const Icon(Icons.copy),
                              onPressed: () =>
                                  Clipboard.setData(ClipboardData(text: url)),
                            ),
                            IconButton(
                              tooltip: l.text('Share'),
                              icon: const Icon(Icons.share),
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
                        fontFamily: 'monospace',
                        fontSize: 18,
                        letterSpacing: 4,
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: l.text('Copy PIN'),
                          icon: const Icon(Icons.copy),
                          onPressed: () =>
                              Clipboard.setData(ClipboardData(text: pin)),
                        ),
                        IconButton(
                          tooltip: l.text('New PIN'),
                          icon: const Icon(Icons.refresh),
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
            children: children,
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
              padding: const EdgeInsets.fromLTRB(6, 16, 6, 8),
              child: Row(
                children: [
                  Icon(icon, size: 18, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title!,
                      style: TextStyle(
                        color: scheme.primary,
                        fontSize: 14,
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
              borderRadius: BorderRadius.circular(16),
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
                          indent: 16,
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

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(title),
    subtitle: Text(label(value)),
    trailing: const Icon(Icons.chevron_right),
    onTap: () async {
      final choice = await showModalBottomSheet<T>(
        context: context,
        constraints: const BoxConstraints(maxWidth: _settingsWidth),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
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
                  title: Text(label(option)),
                  selected: option == value,
                  trailing: option == value ? const Icon(Icons.check) : null,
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
