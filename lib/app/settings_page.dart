import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../capture/capture_service.dart';
import '../probe/probe_controller.dart';
import '../probe/probe_page.dart';
import '../overlay/overlay_engine.dart';
import '../overlay/overlay_feature.dart';
import '../overlay/visible_camera.dart';
import '../render/thermal_enhance.dart';
import '../t2s/t2s_frame.dart' show CameraFamily;
import 'overlay_calibration_page.dart';
import 'quick_actions.dart';
import 'app_strings.dart';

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
    final ProbeController c = controller;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        c,
        capture,
        capture.csv,
        overlay.camera,
      ]),
      builder: (BuildContext context, _) => Scaffold(
        appBar: AppBar(title: Text(AppStrings.of(context).text('Settings'))),
        body: ListView(
          children: <Widget>[
            if (c.streaming)
              ListTile(
                leading: const Icon(Icons.videocam_outlined),
                title: Text(c.cameraName),
                subtitle: Text(
                  c.family == CameraFamily.tiny1c
                      ? AppStrings.of(
                          context,
                        ).text('Tiny1-C protocol: the camera calibrates itself')
                      : AppStrings.of(context).text(
                          'Xtherm protocol, hardware revision {0}',
                          [c.settings.revision.name.toUpperCase()],
                        ),
                ),
              ),
            _Section(AppStrings.of(context).text('Display')),
            SwitchListTile(
              title: Text(AppStrings.of(context).text('Volume key shortcuts')),
              subtitle: Text(
                AppStrings.of(
                  context,
                ).text('Volume up: zoom / Volume down: shutter correction'),
              ),
              value: c.volumeKeysEnabled,
              onChanged: (value) => c.applySetting('volumeKeysEnabled', value),
            ),
            SwitchListTile(
              title: Text(AppStrings.of(context).text('Night vision UI')),
              value: c.nightUi,
              onChanged: (value) => c.applySetting('nightUi', value),
            ),
            ListTile(
              title: Text(AppStrings.of(context).text('Language')),
              trailing: DropdownButton<AppLanguage>(
                value: c.appLanguage,
                items: [
                  for (final value in AppLanguage.values)
                    DropdownMenuItem(
                      value: value,
                      child: Text(AppStrings.of(context).languageName(value)),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) c.setAppLanguage(value);
                },
              ),
            ),
            ListTile(
              title: Text(AppStrings.of(context).text('Screen orientation')),
              trailing: DropdownButton<ScreenOrientationMode>(
                value: c.orientationMode,
                items: [
                  for (final value in ScreenOrientationMode.values)
                    DropdownMenuItem(
                      value: value,
                      child: Text(
                        AppStrings.of(context).orientationName(value.name),
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) {
                    c.setOrientationMode(value, secondaryPage: true);
                  }
                },
              ),
            ),
            ListTile(
              title: Text(
                AppStrings.of(context).text('Toolbar shortcut button'),
              ),
              trailing: DropdownButton<QuickAction>(
                value: c.primaryToolbarAction,
                items: [
                  for (final action in QuickAction.values)
                    DropdownMenuItem(
                      value: action,
                      child: Text(
                        AppStrings.of(context).quickActionName(action),
                      ),
                    ),
                ],
                onChanged: (action) {
                  if (action != null) c.setPrimaryToolbarAction(action);
                },
              ),
            ),
            ExpansionTile(
              title: Text(AppStrings.of(context).text('Viewer shortcuts')),
              children: [
                for (final QuickAction action in QuickAction.values)
                  CheckboxListTile(
                    title: Text(AppStrings.of(context).quickActionName(action)),
                    value: c.quickActions.contains(action),
                    onChanged: (checked) => c.setQuickActions([
                      ...c.quickActions.where((value) => value != action),
                      if (checked == true) action,
                    ]),
                  ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    AppStrings.of(context).text(
                      'Shown in the margin bar next to the shutter; scrolls when full.',
                    ),
                  ),
                ),
              ],
            ),
            ListTile(
              leading: Icon(Icons.edit_note),
              title: Text(
                AppStrings.of(
                  context,
                ).text('Palette, rotation, mirroring, labels, layout'),
              ),
              subtitle: Text(
                AppStrings.of(context).text(
                  'Tap the edit button at the top right of the main screen: all changes show live in the image.',
                ),
              ),
            ),
            SwitchListTile(
              title: Text(
                AppStrings.of(context).text('Fixed temperature scale'),
              ),
              subtitle: Text(
                c.fixedScale
                    ? '${c.fixedMin.toStringAsFixed(0)} … '
                          '${c.fixedMax.toStringAsFixed(0)} °C'
                    : AppStrings.of(
                        context,
                      ).text('Off: the scale follows the scene'),
              ),
              value: c.fixedScale,
              onChanged: (bool v) => c.applySetting('fixedScale', v),
            ),
            if (c.fixedScale)
              RangeSlider(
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
                onChanged: (RangeValues v) {
                  if (v.end - v.start < 1) return;
                  c.applySetting('fixedMin', v.start.roundToDouble());
                  c.applySetting('fixedMax', v.end.roundToDouble());
                },
              ),
            ListTile(
              enabled: !c.fixedScale,
              title: Text(AppStrings.of(context).text('Minimum colour span')),
              subtitle: Text(
                AppStrings.of(context).text(
                  'The scale never gets narrower than {0} °C, so evenly warm scenes stay calm instead of showing sensor noise.',
                  [c.minSpan.toStringAsFixed(0)],
                ),
              ),
            ),
            Slider(
              value: c.minSpan.clamp(0, 20).toDouble(),
              min: 0,
              max: 20,
              divisions: 20,
              label: '${c.minSpan.toStringAsFixed(0)} °C',
              onChanged: c.fixedScale ? null : c.setMinSpan,
            ),
            ListTile(
              title: Text(
                AppStrings.of(context).text('Super-resolution & detail mode'),
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(switch (c.enhanceMode) {
                    EnhanceMode.off => AppStrings.of(
                      context,
                    ).text('Off: native bilinear scaling'),
                    EnhanceMode.v1 => AppStrings.of(
                      context,
                    ).text('V1: scalar Clamped Catmull-Rom + RCAS sharpening'),
                    EnhanceMode.v2 => AppStrings.of(context).text(
                      'V2 (recommended): SGSR edge-directed upscale + guided DDE + RCAS',
                    ),
                  }),
                  const SizedBox(height: 8),
                  SegmentedButton<EnhanceMode>(
                    showSelectedIcon: false,
                    segments: <ButtonSegment<EnhanceMode>>[
                      ButtonSegment<EnhanceMode>(
                        value: EnhanceMode.off,
                        label: Text(AppStrings.of(context).text('Off')),
                      ),
                      ButtonSegment<EnhanceMode>(
                        value: EnhanceMode.v1,
                        label: Text('V1'),
                      ),
                      ButtonSegment<EnhanceMode>(
                        value: EnhanceMode.v2,
                        label: Text('V2'),
                      ),
                    ],
                    selected: <EnhanceMode>{c.enhanceMode},
                    onSelectionChanged: (Set<EnhanceMode> v) =>
                        c.setEnhanceMode(v.first),
                  ),
                ],
              ),
            ),
            if (c.enhanceEnabled) ...<Widget>[
              ListTile(
                title: Text(AppStrings.of(context).text('Sharpening strength')),
                subtitle: Text(
                  AppStrings.of(context).text(
                    'RCAS edge contrast boost: {0} %',
                    [(c.enhanceStrength * 100).round()],
                  ),
                ),
              ),
              Slider(
                value: c.enhanceStrength.clamp(0.0, 1.0),
                min: 0.0,
                max: 1.0,
                divisions: 20,
                label: '${(c.enhanceStrength * 100).round()} %',
                onChanged: (double v) =>
                    c.setEnhanceStrength(v, persist: false),
                onChangeEnd: (double v) => c.setEnhanceStrength(v),
              ),
            ],
            if (c.enhanceMode == EnhanceMode.v2) ...<Widget>[
              ListTile(
                title: Text(
                  AppStrings.of(context).text('Detail enhancement (DDE)'),
                ),
                subtitle: Text(
                  AppStrings.of(context).text(
                    'Noise-gated temperature-domain detail boost: {0} %',
                    [(c.ddeStrength * 100).round()],
                  ),
                ),
              ),
              Slider(
                value: c.ddeStrength.clamp(0.0, 1.0),
                min: 0.0,
                max: 1.0,
                divisions: 20,
                label: '${(c.ddeStrength * 100).round()} %',
                onChanged: (double v) => c.setDdeStrength(v, persist: false),
                onChangeEnd: (double v) => c.setDdeStrength(v),
              ),
            ],
            SwitchListTile(
              title: Text(
                AppStrings.of(
                  context,
                ).text('Anti-cold-sky contrast (Plateau HE)'),
              ),
              subtitle: Text(
                c.fixedScale
                    ? AppStrings.of(
                        context,
                      ).text('Paused while fixed temperature scale is active')
                    : (c.plateauHe
                          ? AppStrings.of(context).text(
                              'Compresses cold sky to highlight canopy and wildlife',
                            )
                          : AppStrings.of(
                              context,
                            ).text('Off: standard linear percentile scale')),
              ),
              value: c.plateauHe,
              onChanged: c.setPlateauHe,
            ),
            _Section(AppStrings.of(context).text('Shutter')),
            SwitchListTile(
              title: Text(AppStrings.of(context).text('Automatic shutter')),
              subtitle: Text(
                AppStrings.of(
                  context,
                ).text('Re-calibrates on its own as the camera warms up.'),
              ),
              value: c.autoShutter,
              onChanged: c.setAutoShutter,
            ),
            SwitchListTile(
              title: Text(
                AppStrings.of(context).text('Lens shading correction'),
              ),
              subtitle: Text(
                c.flatField == null
                    ? AppStrings.of(context).text('Not measured yet')
                    : AppStrings.of(
                        context,
                      ).text('Evens out warmer edges and a cooler centre'),
              ),
              value: c.flatFieldEnabled && c.flatField != null,
              onChanged: c.flatField == null
                  ? null
                  : (bool v) => c.applySetting('flatField', v),
            ),
            ListTile(
              title: Text(AppStrings.of(context).text('Measure lens shading')),
              subtitle: Text(
                AppStrings.of(
                  context,
                ).text('Point the camera at an evenly warm surface first'),
              ),
              trailing: const Icon(Icons.blur_circular),
              onTap: c.streaming && !c.busy
                  ? () => measureLensShading(context, c)
                  : null,
            ),
            if (c.flatField != null)
              ListTile(
                title: Text(
                  AppStrings.of(context).text('Remove lens shading correction'),
                ),
                leading: const Icon(Icons.restart_alt),
                onTap: c.resetFlatField,
              ),
            if (kCameraOverlayEnabled) ...<Widget>[
              _Section(AppStrings.of(context).text('Camera overlay')),
              ListTile(
                title: Text(AppStrings.of(context).text('Calibrate overlay')),
                subtitle: Text(
                  overlay.camera.calibrated == null
                      ? AppStrings.of(context).text('Not calibrated yet')
                      : AppStrings.of(context).text(
                          'Calibrated (match {0} %)',
                          [(overlay.camera.calibrated!.score * 100).round()],
                        ),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        OverlayCalibrationPage(controller: c, overlay: overlay),
                  ),
                ),
              ),
              ListTile(
                title: Text(AppStrings.of(context).text('Overlay style')),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SegmentedButton<OverlayMode>(
                    showSelectedIcon: false,
                    segments: <ButtonSegment<OverlayMode>>[
                      ButtonSegment<OverlayMode>(
                        value: OverlayMode.edges,
                        label: Text(AppStrings.of(context).text('Edges')),
                      ),
                      ButtonSegment<OverlayMode>(
                        value: OverlayMode.blend,
                        label: Text(AppStrings.of(context).text('Blend')),
                      ),
                    ],
                    selected: <OverlayMode>{overlay.camera.mode},
                    onSelectionChanged: (Set<OverlayMode> v) =>
                        overlay.camera.setMode(v.first),
                  ),
                ),
              ),
              ListTile(
                title: Text(
                  overlay.camera.mode == OverlayMode.edges
                      ? AppStrings.of(context).text('Edge strength')
                      : AppStrings.of(context).text('Camera share'),
                ),
                subtitle: Slider(
                  value: overlay.camera.strength,
                  onChanged: overlay.camera.setStrength,
                ),
              ),
              SwitchListTile(
                title: Text(
                  AppStrings.of(context).text('Follow distance (parallax)'),
                ),
                subtitle: Text(
                  AppStrings.of(context).text(
                    'Keeps re-aligning while you move, since the two cameras are about 10 cm apart.',
                  ),
                ),
                value: overlay.camera.liveAlign,
                onChanged: overlay.camera.setLiveAlign,
              ),
              if (overlay.camera.calibrated != null)
                ListTile(
                  title: Text(
                    AppStrings.of(context).text('Reset overlay calibration'),
                  ),
                  leading: const Icon(Icons.restart_alt),
                  onTap: overlay.camera.resetCalibration,
                ),
            ],
            _Section(AppStrings.of(context).text('Temperature log')),
            SwitchListTile(
              title: Text(AppStrings.of(context).text('CSV logging')),
              subtitle: Text(
                AppStrings.of(context).text(
                  'Adds a CSV record/pause button. Logs hottest, coldest, centre and measurement points over time.',
                ),
              ),
              value: capture.csv.enabled,
              onChanged: capture.csv.setEnabled,
            ),
            if (capture.csv.enabled)
              ListTile(
                title: Text(AppStrings.of(context).text('Log interval')),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SegmentedButton<double>(
                    showSelectedIcon: false,
                    segments: <ButtonSegment<double>>[
                      ButtonSegment<double>(value: 0.5, label: Text('0.5 s')),
                      ButtonSegment<double>(value: 1, label: Text('1 s')),
                      ButtonSegment<double>(value: 5, label: Text('5 s')),
                      ButtonSegment<double>(value: 10, label: Text('10 s')),
                    ],
                    selected: <double>{capture.csv.interval},
                    onSelectionChanged: (Set<double> v) =>
                        capture.csv.setInterval(v.first),
                  ),
                ),
              ),
            _Section(AppStrings.of(context).text('Live stream')),
            SwitchListTile(
              title: Text(AppStrings.of(context).text('Stream to browsers')),
              subtitle: Text(
                AppStrings.of(context).text(
                  'Anyone in the same Wi-Fi can open the address. No password.',
                ),
              ),
              value: capture.streaming,
              onChanged: (bool on) async {
                final String? error = await capture.setStreaming(on);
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
            if (capture.streaming) ...<Widget>[
              SwitchListTile(
                title: Text(
                  AppStrings.of(context).text('Allow remote control'),
                ),
                subtitle: Text(
                  AppStrings.of(context).text(
                    'Viewers can set measurement points, trigger the shutter, take photos, record videos and change display settings. Files are saved on this phone.',
                  ),
                ),
                value: capture.remoteControl,
                onChanged: capture.setRemoteControl,
              ),
              ListTile(
                title: Text(AppStrings.of(context).text('Stream frame rate')),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: <ButtonSegment<int>>[
                      ButtonSegment<int>(value: 5, label: Text('5')),
                      ButtonSegment<int>(value: 10, label: Text('10')),
                      ButtonSegment<int>(value: 15, label: Text('15')),
                      ButtonSegment<int>(value: 25, label: Text('25 fps')),
                    ],
                    selected: <int>{capture.streamFps},
                    onSelectionChanged: (Set<int> v) =>
                        capture.setStreamFps(v.first),
                  ),
                ),
              ),
              ListTile(
                title: SelectableText(
                  capture.streamUrl ??
                      AppStrings.of(context).text('No Wi-Fi address found'),
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
                subtitle: Text(
                  AppStrings.of(context).text('{0} viewer(s) connected', [
                    capture.liveServer.viewerCount,
                  ]),
                ),
                trailing: capture.streamUrl == null
                    ? null
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          IconButton(
                            tooltip: AppStrings.of(context).text('Copy'),
                            icon: const Icon(Icons.copy),
                            onPressed: () => Clipboard.setData(
                              ClipboardData(text: capture.streamUrl!),
                            ),
                          ),
                          IconButton(
                            tooltip: AppStrings.of(context).text('Share'),
                            icon: const Icon(Icons.share),
                            onPressed: () => SharePlus.instance.share(
                              ShareParams(
                                uri: Uri.parse(capture.streamUrl!),
                                subject: AppStrings.of(
                                  context,
                                ).text('Thermal camera live view'),
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ],
            _Section(AppStrings.of(context).text('Advanced')),
            ListTile(
              title: Text(AppStrings.of(context).text('Diagnostics')),
              subtitle: Text(
                AppStrings.of(context).text(
                  'Raw data, model options, manual calibration, log export',
                ),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await c.applySecondaryPageOrientation();
                if (!context.mounted) return;
                await Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ProbePage(controller: c),
                  ),
                );
              },
            ),
            AboutListTile(
              applicationName: 'thermaLab Bird',
              applicationLegalese: 'GNU General Public License v3.0',
              child: Text(AppStrings.of(context).text('About')),
            ),
          ],
        ),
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

class _Section extends StatelessWidget {
  const _Section(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          color: Theme.of(context).colorScheme.primary,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}
