import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';

import '../render/geometry.dart';
import '../render/scene_layout.dart';
import '../app/ui_tokens.dart';
import '../render/palette.dart';
import '../render/thermal_enhance.dart';
import '../t2s/t2s_frame.dart';
import '../t2s/temperature_model.dart';
import 'probe_controller.dart';
import 'probe_diagnostics.dart';
import '../app/app_strings.dart';

/// Diagnostic screen: finds the camera, shows what it sends and lets every
/// control command and calibration step be tried by hand.
class ProbePage extends StatefulWidget {
  const ProbePage({super.key, required this.controller});

  final ProbeController controller;

  @override
  State<ProbePage> createState() => _ProbePageState();
}

class _ProbePageState extends State<ProbePage> {
  ProbeController get c => widget.controller;

  bool _exporting = false;

  Future<void> _export(Future<String?> Function() action) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final result = await action();
      if (!mounted || result == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.of(context).localizeResult(result))),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (BuildContext context, _) => Scaffold(
        appBar: AppBar(
          title: Text(AppStrings.of(context).text('Diagnostics')),
          actions: <Widget>[
            IconButton(
              tooltip: AppStrings.of(context).text('Search devices'),
              icon: const Icon(Symbols.usb_rounded),
              onPressed: c.busy ? null : c.refreshDevices,
            ),
            IconButton(
              tooltip: AppStrings.of(context).text('Save locally'),
              icon: const Icon(Symbols.save_alt_rounded),
              onPressed: _exporting
                  ? null
                  : () => _export(c.saveSnapshotLocally),
            ),
            IconButton(
              tooltip: AppStrings.of(context).text('Export snapshot'),
              icon: const Icon(Symbols.ios_share_rounded),
              onPressed: _exporting ? null : () => _export(c.exportSnapshot),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(12),
          children: <Widget>[
            ListenableBuilder(
              listenable: c.frameTick,
              builder: (context, _) => _statusCard(),
            ),
            if (!c.streaming) _deviceList(),
            if (c.streaming) ...<Widget>[
              ListenableBuilder(
                listenable: c.frameTick,
                builder: (context, _) => Column(
                  children: [
                    _imageView(),
                    const SizedBox(height: 8),
                    _scaleBar(),
                    const SizedBox(height: 8),
                    _readouts(),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _group(_modelControls()),
              const SizedBox(height: 12),
              _group(_cameraControls()),
            ],
            const SizedBox(height: 12),
            ListenableBuilder(
              listenable: c.frameTick,
              builder: (context, _) => _metadata(),
            ),
            _log(),
          ],
        ),
      ),
    );
  }

  Widget _group(Widget child) => Card(
    child: Padding(padding: const EdgeInsets.all(14), child: child),
  );

  Widget _statusCard() {
    final l = AppStrings.of(context);
    final UvcUsbDevice? d = c.device;
    final ResolvedSerial serial = c.resolvedSerial;
    final HardwareRevision? revision = c.knownModel?.revision;
    final String knownId = revision == null
        ? ''
        : AppStrings.of(
            context,
          ).text('  (known {0} ID)', [revision.name.toUpperCase()]);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: DefaultTextStyle.merge(
          style: const TextStyle(fontSize: 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                AppStrings.of(context).localizeStatus(c.status),
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ValuePill(
                    c.settings.revision.name.toUpperCase(),
                    active: true,
                  ),
                  if (c.streaming) ...[
                    ValuePill('${c.fps.toStringAsFixed(1)} fps'),
                    ValuePill(l.text('{0} dropped', [c.sequenceGaps])),
                  ],
                  ValuePill(
                    'Shader ${l.text(c.enhanceProgram != null ? 'ready' : 'fallback')}',
                  ),
                ],
              ),
              if (c.coldPreview)
                Text(l.text('Cold preview · temperatures paused')),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                expandedAlignment: Alignment.centerLeft,
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                title: Text(l.text('Technical details')),
                children: [
                  if (d != null)
                    Text(
                      '${d.displayName}  •  USB ${usbId(d.vendorId, d.productId)}$knownId',
                    ),
                  if (!serial.isEmpty)
                    Text(
                      AppStrings.of(context).text('Serial {0}{1}', [
                        serial.serial,
                        serial.fromMetadata
                            ? AppStrings.of(
                                context,
                              ).text(' (from frame metadata)')
                            : '',
                      ]),
                    ),
                  Text(
                    AppStrings.of(context).text(
                      'Enhance {0}  •  sharp {1}%{2}  •  anti-sky {3}  •  shader {4}',
                      [
                        c.enhanceMode.name.toUpperCase(),
                        (c.enhanceStrength * 100).round(),
                        c.enhanceMode == EnhanceMode.bird
                            ? '  •  DDE ${(c.ddeStrength * 100).round()}%'
                            : '',
                        c.plateauHe
                            ? AppStrings.of(context).text('on')
                            : AppStrings.of(context).text('off'),
                        c.enhanceProgram != null
                            ? AppStrings.of(context).text('ready')
                            : AppStrings.of(context).text('fallback'),
                      ],
                    ),
                  ),
                  if (c.mode != null)
                    Text(
                      AppStrings.of(context).text('Mode {0}', [c.mode!.label]),
                    ),
                  if (c.streaming)
                    Text(
                      AppStrings.of(
                        context,
                      ).text('{0} fps  •  {1} frames  •  {2} undecodable', [
                        c.fps.toStringAsFixed(1),
                        c.framesReceived,
                        c.undecodableFrames,
                      ]),
                    ),

                  if (c.lastFrameInfo.isNotEmpty) Text(c.lastFrameInfo),
                ],
              ),
              if (c.busy) const LinearProgressIndicator(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _deviceList() {
    if (c.devices.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Text(
          AppStrings.of(
            context,
          ).text('No camera found. Plug in the T2S+ and tap the USB icon.'),
          textAlign: TextAlign.center,
        ),
      );
    }
    return Column(
      children: <Widget>[
        for (final UvcUsbDevice d in c.devices)
          ListTile(
            leading: const Icon(Symbols.videocam_rounded),
            title: Text(d.displayName),
            subtitle: Text(
              'USB ${usbId(d.vendorId, d.productId)}'
              '${d.manufacturerName.isEmpty ? '' : ' • ${d.manufacturerName}'}',
            ),
            trailing: FilledButton(
              onPressed: c.busy ? null : () => c.connect(d),
              child: Text(AppStrings.of(context).text('Connect')),
            ),
          ),
      ],
    );
  }

  Widget _imageView() {
    final T2sFrame? f = c.frame;
    if (f == null || c.image == null) {
      return AspectRatio(
        aspectRatio: 4 / 3,
        child: Center(
          child: Text(AppStrings.of(context).text('Waiting for frames…')),
        ),
      );
    }
    final int turns = c.quarterTurns;
    return AspectRatio(
      aspectRatio: turns.isOdd ? f.height / f.width : f.width / f.height,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) {
          return GestureDetector(
            onTapDown: (TapDownDetails details) {
              final (double u, double v) = displayToSensor(
                details.localPosition.dx / box.maxWidth,
                details.localPosition.dy / box.maxHeight,
                turns,
              );
              c.setPoint((
                (u * f.width).floor().clamp(0, f.width - 1),
                (v * f.height).floor().clamp(0, f.height - 1),
              ));
            },
            onLongPress: () => c.setPoint(null),
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                RotatedBox(
                  quarterTurns: turns,
                  child: RawImage(
                    image: c.image,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
                CustomPaint(
                  painter: _OverlayPainter(
                    night: c.nightUi,
                    width: f.width,
                    height: f.height,
                    stats: c.stats,
                    point: c.point,
                    quarterTurns: turns,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _scaleBar() {
    final FrameStats? s = c.stats;
    if (s == null) return const SizedBox.shrink();
    final bool temp =
        c.displaySource == DisplaySource.temperature && !s.centerTemp.isNaN;
    String fmt(double v) =>
        temp ? '${v.toStringAsFixed(1)} °C' : v.toStringAsFixed(0);
    return Row(
      children: <Widget>[
        SizedBox(width: 72, child: Text(fmt(s.scaleLow))),
        Expanded(
          child: Container(
            height: 6.5,
            decoration: BoxDecoration(
              borderRadius: pillRadius,
              gradient: LinearGradient(
                colors: <Color>[
                  for (int i = 0; i < 256; i += 32)
                    BirdUiTokens.of(
                      context,
                    ).paletteInk(Color(_abgrToArgb(c.activePalette.rgba[i]))),
                  BirdUiTokens.of(
                    context,
                  ).paletteInk(Color(_abgrToArgb(c.activePalette.rgba[255]))),
                ],
              ),
            ),
          ),
        ),
        SizedBox(
          width: 72,
          child: Text(fmt(s.scaleHigh), textAlign: TextAlign.right),
        ),
      ],
    );
  }

  static int _abgrToArgb(int v) =>
      (v & 0xFF00FF00) | ((v & 0xFF) << 16) | ((v >> 16) & 0xFF);

  Widget _readouts() {
    final FrameStats? s = c.stats;
    if (s == null) return const SizedBox.shrink();
    String t(double? v) => v == null || c.coldPreview
        ? '–'
        : (v.isNaN ? 'NaN' : '${v.toStringAsFixed(1)} °C');
    Widget cell(String label, String value, String sub) => Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        decoration: BoxDecoration(
          color: BirdUiTokens.of(context).well,
          borderRadius: tileRadius,
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            children: <Widget>[
              Text(label, style: const TextStyle(fontSize: 12)),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 18,
                  fontFeatures: digits,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                sub,
                style: const TextStyle(fontSize: 11, fontFeatures: digits),
              ),
            ],
          ),
        ),
      ),
    );
    return Column(
      children: <Widget>[
        Row(
          spacing: 4,
          children: <Widget>[
            cell(
              AppStrings.of(context).text('Centre'),
              t(s.centerTemp),
              AppStrings.of(context).text('count {0}', [s.centerCount]),
            ),
            cell(
              AppStrings.of(context).text('Point'),
              t(s.pointTemp),
              s.pointCount == null
                  ? AppStrings.of(context).text('tap image')
                  : AppStrings.of(context).text('count {0}', [s.pointCount]),
            ),
            cell(
              AppStrings.of(context).text('Min'),
              t(s.minTemp),
              AppStrings.of(context).text('count {0}', [s.minCount]),
            ),
            cell(
              AppStrings.of(context).text('Max'),
              t(s.maxTemp),
              AppStrings.of(context).text('count {0}', [s.maxCount]),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          AppStrings.of(context).text(
            'mean count {0}  •  std {1}  •  NaN entries in table {2}/{3}',
            [
              s.meanCount.toStringAsFixed(0),
              s.stdDev.toStringAsFixed(1),
              s.nanCount,
              kTableSize,
            ],
          ),
          style: TextStyle(
            fontSize: 12,
            color: s.nanCount > 0 ? BirdUiTokens.of(context).accent : null,
          ),
        ),
      ],
    );
  }

  Widget _modelControls() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(AppStrings.of(context).text('Model')),
        const SizedBox(height: 4),
        SegmentedButton<HardwareRevision>(
          segments: <ButtonSegment<HardwareRevision>>[
            ButtonSegment<HardwareRevision>(
              value: HardwareRevision.v1,
              label: Text(AppStrings.of(context).text('V1 (camera corrects)')),
            ),
            ButtonSegment<HardwareRevision>(
              value: HardwareRevision.v2,
              label: Text(AppStrings.of(context).text('V2 (app corrects)')),
            ),
          ],
          selected: <HardwareRevision>{c.settings.revision},
          onSelectionChanged: (Set<HardwareRevision> v) =>
              c.setRevision(v.first),
        ),
        const SizedBox(height: 8),
        SegmentedButton<ShutterSource>(
          segments: <ButtonSegment<ShutterSource>>[
            ButtonSegment<ShutterSource>(
              value: ShutterSource.register,
              label: Text(AppStrings.of(context).text('Shutter register')),
            ),
            ButtonSegment<ShutterSource>(
              value: ShutterSource.fpa,
              label: Text(AppStrings.of(context).text('Shutter = sensor temp')),
            ),
          ],
          selected: <ShutterSource>{c.settings.shutterSource},
          onSelectionChanged: (Set<ShutterSource> v) =>
              c.setShutterSource(v.first),
        ),
        const SizedBox(height: 8),
        SegmentedButton<DisplaySource>(
          segments: <ButtonSegment<DisplaySource>>[
            ButtonSegment<DisplaySource>(
              value: DisplaySource.temperature,
              label: Text('°C'),
            ),
            ButtonSegment<DisplaySource>(
              value: DisplaySource.correctedCounts,
              label: Text(AppStrings.of(context).text('Corrected')),
            ),
            ButtonSegment<DisplaySource>(
              value: DisplaySource.rawCounts,
              label: Text(AppStrings.of(context).text('Raw counts')),
            ),
          ],
          selected: <DisplaySource>{c.displaySource},
          onSelectionChanged: (Set<DisplaySource> v) =>
              c.setDisplaySource(v.first),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Text("${AppStrings.of(context).text('Palette')}  "),
            DropdownButton<Palette>(
              value: c.palette,
              items: <DropdownMenuItem<Palette>>[
                for (final Palette p in Palette.all)
                  DropdownMenuItem<Palette>(
                    value: p,
                    child: Text(AppStrings.of(context).paletteName(p.name)),
                  ),
              ],
              onChanged: (Palette? p) {
                if (p != null) c.setPalette(p);
              },
            ),
            Text(
              AppStrings.of(
                context,
              ).text('shutter offset {0}\nuser offset {1}', [
                c.settings.shutterOffset.toStringAsFixed(2),
                c.settings.userOffset.toStringAsFixed(2),
              ]),
              style: const TextStyle(fontSize: 12),
              textAlign: TextAlign.right,
            ),
          ],
        ),
      ],
    );
  }

  Widget _cameraControls() {
    final bool idle = !c.busy;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        FilledButton.tonal(
          onPressed: idle ? c.runShutterCorrection : null,
          child: Text(AppStrings.of(context).text('Shutter correction (V2)')),
        ),
        OutlinedButton(
          onPressed: idle ? c.triggerShutter : null,
          child: Text(AppStrings.of(context).text('Shutter click')),
        ),
        OutlinedButton(
          onPressed: idle ? () => c.sendCommand(0x8004, 'raw mode') : null,
          child: Text(AppStrings.of(context).text('Raw mode')),
        ),
        OutlinedButton(
          onPressed: idle ? c.writeDefaultParameters : null,
          child: Text(AppStrings.of(context).text('Write ε=0.95 params')),
        ),
        OutlinedButton(
          onPressed: idle ? () => c.setRange(MeasurementRange.normal) : null,
          child: Text(AppStrings.of(context).text('Range −20…120')),
        ),
        OutlinedButton(
          onPressed: idle ? () => c.setRange(MeasurementRange.high) : null,
          child: Text(AppStrings.of(context).text('Range 120…450')),
        ),
        FilterChip(
          label: Text(AppStrings.of(context).text('Anchor at model level')),
          selected: c.anchorToModel,
          onSelected: c.setAnchorToModel,
        ),
        FilterChip(
          label: Text(AppStrings.of(context).text('Auto shutter')),
          selected: c.autoShutter,
          onSelected: c.setAutoShutter,
        ),
        FilledButton.tonal(
          onPressed: idle && !c.coldPreview ? _askCalibration : null,
          child: Text(
            c.point == null
                ? AppStrings.of(context).text('Calibrate centre…')
                : AppStrings.of(context).text('Calibrate point…'),
          ),
        ),
        OutlinedButton(
          onPressed: idle ? c.resetCalibration : null,
          child: Text(AppStrings.of(context).text('Reset calibration')),
        ),
        OutlinedButton(
          onPressed: idle ? c.clearShutterCorrection : null,
          child: Text(AppStrings.of(context).text('Clear correction')),
        ),
        OutlinedButton.icon(
          onPressed: c.rotate,
          icon: const Icon(Symbols.rotate_90_degrees_cw_rounded),
          label: Text(
            AppStrings.of(context).text('Rotate ({0}°)', [c.quarterTurns * 90]),
          ),
        ),
        OutlinedButton(
          onPressed: idle ? () => c.disconnect(keepLog: true) : null,
          child: Text(AppStrings.of(context).text('Disconnect')),
        ),
      ],
    );
  }

  Future<void> _askCalibration() async {
    final TextEditingController input = TextEditingController();
    final double? value = await showDialog<double>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        scrollable: true,
        title: Text(AppStrings.of(context).text('Known temperature')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              AppStrings.of(context).text(
                'Measure the same spot with the Xtherm app or a thermometer and enter that value. Use a large, matte surface (a wall, a book, a mug of water) and let the camera warm up for a few minutes first. Tap the image first to calibrate a point instead of the centre.',
              ),
            ),
            TextField(
              controller: input,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                signed: true,
                decimal: true,
              ),
              decoration: const InputDecoration(suffixText: '°C'),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(AppStrings.of(context).text('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              context,
              double.tryParse(input.text.replaceAll(',', '.')),
            ),
            child: Text(AppStrings.of(context).text('Calibrate')),
          ),
        ],
      ),
    );
    if (value != null) await c.calibrateTo(value);
  }

  Widget _metadata() {
    final T2sFrame? f = c.frame;
    if (f == null) return const SizedBox.shrink();
    final Map<String, Object?> rows = <String, Object?>{
      'camera': c.cameraName,
      'protocol': c.family.name,
      if (f.meta != null) ...<String, Object?>{
        'fpaTemp (°C)': f.meta!.fpaTemp(f.profile!),
        'model shutter temp (°C)': c.table?.shutterTemp,
        ...f.meta!.toJson(),
      },
    };
    return ExpansionTile(
      title: Text(AppStrings.of(context).text('Frame metadata')),
      children: <Widget>[
        for (final MapEntry<String, Object?> e in rows.entries)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 1),
            child: Row(
              children: <Widget>[
                Expanded(child: Text(e.key)),
                Text(
                  e.value is double
                      ? (e.value as double).toStringAsFixed(4)
                      : '${e.value}',
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _log() {
    return ExpansionTile(
      title: Text(
        AppStrings.of(context).text('Log ({0})', [c.logLines.length]),
      ),
      initiallyExpanded: true,
      children: <Widget>[
        for (final String line in c.logLines.reversed.take(80))
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 1),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                line,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ),
          ),
      ],
    );
  }
}

class _OverlayPainter extends CustomPainter {
  _OverlayPainter({
    required this.night,
    required this.width,
    required this.height,
    required this.stats,
    required this.point,
    required this.quarterTurns,
  });

  final bool night;
  final int width;
  final int height;
  final FrameStats? stats;
  final (int, int)? point;
  final int quarterTurns;

  @override
  void paint(Canvas canvas, Size size) {
    final FrameStats? s = stats;
    if (s == null) return;
    Offset at((int, int) p) {
      final (double a, double b) = sensorToDisplay(
        (p.$1 + 0.5) / width,
        (p.$2 + 0.5) / height,
        quarterTurns,
      );
      return Offset(a * size.width, b * size.height);
    }

    final Paint stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;

    void cross(Offset o, Color normal, String label) {
      final color = night ? const Color(0xffd32f2f) : normal;
      stroke.color = Colors.black54;
      stroke.strokeWidth = 3;
      canvas.drawLine(o - const Offset(8, 0), o + const Offset(8, 0), stroke);
      canvas.drawLine(o - const Offset(0, 8), o + const Offset(0, 8), stroke);
      stroke.color = color;
      stroke.strokeWidth = 1.5;
      canvas.drawLine(o - const Offset(8, 0), o + const Offset(8, 0), stroke);
      canvas.drawLine(o - const Offset(0, 8), o + const Offset(0, 8), stroke);
      final TextPainter tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: color,
            fontSize: 12,
            fontWeight: FontWeight.w600,
            fontFeatures: digits,
            shadows: const <Shadow>[Shadow(blurRadius: 3)],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        temperatureLabelOrigin(size, o, tp.size, reach: 8, inset: 5),
      );
    }

    String t(double v) => v.isNaN ? '' : '${v.toStringAsFixed(1)}°';
    cross(at((width ~/ 2, height ~/ 2)), Colors.white, t(s.centerTemp));
    cross(at(s.hottest), Colors.redAccent, t(s.maxTemp));
    cross(at(s.coldest), Colors.lightBlueAccent, t(s.minTemp));
    if (point != null && s.pointTemp != null) {
      cross(at(point!), Colors.yellowAccent, t(s.pointTemp!));
    }
  }

  @override
  bool shouldRepaint(_OverlayPainter old) => true;
}
