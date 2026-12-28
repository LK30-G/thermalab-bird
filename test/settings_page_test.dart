// The app uses the SDK Material widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';
// ignore: deprecated_member_use
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:t2s_thermal/app/app_strings.dart';
import 'package:t2s_thermal/app/night_ui.dart';
import 'package:t2s_thermal/app/ui_tokens.dart';
import 'package:t2s_thermal/render/scene_layout.dart';
import 'dart:io';
import 'package:t2s_thermal/app/quick_actions.dart';
import 'package:t2s_thermal/app/settings_page.dart';
import 'package:t2s_thermal/capture/capture_service.dart';
import 'package:t2s_thermal/capture/csv_logger.dart';
import 'package:t2s_thermal/capture/live_server.dart';
import 'package:t2s_thermal/overlay/overlay_engine.dart';
import 'package:t2s_thermal/overlay/visible_camera.dart';
import 'package:t2s_thermal/probe/probe_controller.dart';
import 'package:t2s_thermal/probe/probe_page.dart';

class _UvcCamera implements UvcCamera {
  @override
  Stream<UvcDeviceEvent> get deviceEvents => const Stream.empty();

  @override
  Stream<UvcStreamError> get streamErrors => const Stream.empty();

  @override
  bool get isPreviewing => false;

  @override
  int? get openedDeviceId => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _VisibleCamera extends VisibleCamera {
  @override
  Future<void> stop() async {}
}

class _Controller extends ProbeController {
  _Controller() : super(camera: _UvcCamera());

  @override
  bool streaming = false;

  void simulateConnection({required bool busy}) {
    streaming = true;
    cameraName = 'Test thermal camera';
    this.busy = busy;
    notifyListeners();
  }
}

class _LiveServer extends LiveServer {
  _LiveServer() : super(page: () async => '');

  @override
  bool running = false;

  @override
  int viewerCount = 0;

  bool failStart = false;

  @override
  Future<void> start() async {
    if (failStart) throw StateError('port unavailable');
    running = true;
  }

  @override
  Future<String> url() async => 'http://192.0.2.1:8080/';

  @override
  Future<void> stop() async {
    running = false;
    viewerCount = 0;
  }
}

class _Capture extends CaptureService {
  _Capture(super.controller, super.csv, super.camera);

  final _LiveServer _server = _LiveServer();

  @override
  _LiveServer get liveServer => _server;
}

typedef _Fixture = ({_Controller c, _Capture capture, SharedPreferences prefs});

Future<_Fixture> _mount(
  WidgetTester tester, {
  Map<String, Object> preferences = const {},
}) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (_) async => null,
  );
  addTearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  SharedPreferences.setMockInitialValues(preferences);
  final prefs = await SharedPreferences.getInstance();
  final c = _Controller();
  await c.loadPreferences();
  final csv = CsvLogger(c);
  final camera = _VisibleCamera();
  final capture = _Capture(c, csv, camera);
  final overlay = OverlayEngine(c, camera);
  addTearDown(() {
    overlay.dispose();
    capture.dispose();
    csv.dispose();
    camera.dispose();
    c.dispose();
  });

  await tester.pumpWidget(
    ListenableBuilder(
      listenable: c,
      child: SettingsPage(controller: c, capture: capture, overlay: overlay),
      builder: (context, child) => MaterialApp(
        supportedLocales: const [Locale('en'), Locale('zh')],
        // Match the app's Material localization delegate.
        // ignore: deprecated_member_use
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        locale: c.appLanguage.locale,
        theme: birdTheme(nightUi: c.nightUi, themeColor: c.themeColor),
        home: child,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (c: c, capture: capture, prefs: prefs);
}

Future<void> _show(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(target, 180, scrollable: scrollable);
  } else {
    await tester.ensureVisible(target);
  }
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String text) async {
  final target = find.text(text);
  await _show(tester, target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _choose(
  WidgetTester tester,
  String row,
  String label, {
  required String selected,
}) async {
  await _tap(tester, row);
  final sheet = find.byType(BottomSheet);
  expect(sheet, findsOneWidget);
  Finder option(String value) => find.descendant(
    of: sheet,
    matching: find.widgetWithText(ListTile, value),
  );
  expect(tester.widget<ListTile>(option(selected)).selected, isTrue);
  await tester.scrollUntilVisible(
    option(label),
    160,
    scrollable: find.descendant(of: sheet, matching: find.byType(Scrollable)),
  );
  await tester.pumpAndSettle();
  await tester.tap(option(label));
  await tester.pumpAndSettle();
  expect(sheet, findsNothing);
}

void main() {
  testWidgets(
    'Theme picker updates controls, persists and isolates night vision',
    (tester) async {
      final f = await _mount(tester);
      expect(f.c.themeColor, AppThemeColor.iceBlue);
      ThemeData theme() => Theme.of(tester.element(find.byType(SettingsPage)));
      const selected = {WidgetState.selected};
      for (final color in AppThemeColor.values) {
        await _tap(tester, 'Theme color');
        final choice = find.text(color.description);
        await tester.ensureVisible(choice);
        await tester.pumpAndSettle();
        await tester.tap(choice);
        await tester.pumpAndSettle();
        expect(f.prefs.getString('themeColor'), color.name);
        final t = theme();
        final ui = t.extension<BirdUiTokens>()!;
        expect(ui.tonal, color.tonal);
        expect(ui.activeBorder.color, color.border);
        expect(t.colorScheme.primary, color.accent);
        expect(t.sliderTheme.thumbColor, color.accent);
        expect(t.switchTheme.trackColor!.resolve(selected), color.accent);
        if (color == AppThemeColor.leicaSilver) {
          expect(t.colorScheme.onPrimary, const Color(0xff0c0d10));
          expect(
            t.switchTheme.thumbColor!.resolve(selected),
            const Color(0xff0c0d10),
          );
        }
      }
      final restored = _Controller();
      addTearDown(restored.dispose);
      await restored.loadPreferences();
      expect(restored.themeColor, AppThemeColor.softIris);
      await f.c.applySetting('nightUi', true);
      for (final color in AppThemeColor.values) {
        await f.c.setThemeColor(color);
        await tester.pumpAndSettle();
        final t = theme();
        expect(t.colorScheme.primary, const Color(0xffd32f2f));
        expect(t.extension<BirdUiTokens>()!.tonal, const Color(0xff260909));
        expect(
          t.switchTheme.trackColor!.resolve(selected),
          t.colorScheme.primary,
        );
        expect(t.sliderTheme.activeTrackColor, t.colorScheme.primary);
      }
    },
  );

  test(
    'AMOLED themes use tonal controls, tabular digits and current release',
    () {
      expect(
        File('pubspec.yaml').readAsLinesSync(),
        contains('version: $birdVersion'),
      );
      for (final night in [true, false]) {
        final theme = birdTheme(nightUi: night);
        final ui = theme.extension<BirdUiTokens>()!;
        expect(theme.scaffoldBackgroundColor, Colors.black);
        expect(ui.low, Color(night ? 0xff100404 : 0xff121216));
        expect(ui.tonal, Color(night ? 0xff260909 : 0xff12263a));
        expect(ui.accent, isNot(ui.tonal));
        expect(
          theme.textTheme.bodyMedium!.fontFeatures,
          contains(const FontFeature.tabularFigures()),
        );
      }
    },
  );
  test('temperature labels flip and preserve a five pixel safe area', () {
    for (final size in [const Size(256, 192), const Size(192, 256)]) {
      final frame = Offset.zero & size;
      for (final marker in [
        frame.topRight,
        frame.topLeft,
        frame.bottomLeft,
        frame.bottomRight,
        frame.center,
      ]) {
        const label = Size(68, 18);
        final origin = temperatureLabelOrigin(
          size,
          marker,
          label,
          reach: 8,
          inset: 5,
        );
        final rect = origin & label;
        expect(rect.intersect(frame.deflate(5)), rect);
        if (marker.dx == size.width) {
          expect(rect.right, lessThan(marker.dx - 8));
        }
      }
    }
  });
  testWidgets('live hero and Chinese diagnostics use the current readouts', (
    tester,
  ) async {
    final fixture = await _mount(tester, preferences: {'appLanguage': 'zh'});
    final c = fixture.c;
    expect(find.byKey(const ValueKey('camera-hero')), findsOneWidget);
    c.simulateConnection(busy: false);
    c.fps = 24.9;
    await tester.pumpAndSettle();
    expect(find.text('24.9 fps'), findsOneWidget);
    c.fps = 25;
    c.frameTick.value++;
    await tester.pump();
    expect(find.text('25.0 fps'), findsOneWidget);
    c.stats = const FrameStats(
      minCount: 1,
      maxCount: 3,
      meanCount: 2,
      stdDev: 1,
      centerCount: 2,
      minTemp: 13.5,
      maxTemp: 14,
      centerTemp: 13.8,
      centerTempAlt: 13.8,
      pointTempAlt: null,
      pointCount: null,
      pointTemp: null,
      hottest: (0, 0),
      coldest: (255, 0),
      nanCount: 0,
      scaleLow: 13,
      scaleHigh: 15,
    );
    await _tap(tester, 'Test thermal camera');
    await _tap(tester, '诊断');
    await _show(tester, find.text('中心'));
    expect(find.text('Centre'), findsNothing);
    expect(find.text('13.5 °C'), findsOneWidget);
  });

  testWidgets('app icon shows launcher selection and changes it', (
    tester,
  ) async {
    const channel = MethodChannel('t2s_thermal/icon');
    final messenger = tester.binding.defaultBinaryMessenger;
    var current = 'lens';
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setIcon') current = call.arguments as String;
      return current;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _mount(tester);
    await _show(tester, find.text('App icon'));
    await tester.pumpAndSettle();
    expect(find.text('Dual lens'), findsOneWidget);
    await _tap(tester, 'App icon');
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(Image),
      ),
      findsNWidgets(4),
    );
    await tester.tap(find.text('Forest owl'));
    await tester.pumpAndSettle();
    expect(current, 'scops_forest');
    expect(find.text('Forest owl'), findsOneWidget);
  });

  testWidgets(
    'home groups, guidance and about replace repeated image controls',
    (tester) async {
      await _mount(tester);
      for (final label in [
        'No camera connected',
        'View & display',
        'Keys & shortcuts',
        'Temperature & data',
        'Appearance & general',
      ]) {
        await _show(tester, find.text(label));
        expect(find.text(label).hitTestable(), findsOneWidget);
        for (final removed in [
          'Super-resolution & detail mode',
          'Sharpening strength',
          'Detail enhancement (DDE)',
          'Anti-cold-sky contrast (Plateau HE)',
        ]) {
          expect(find.text(removed), findsNothing);
        }
      }
      await _tap(tester, 'About');
      expect(find.byType(AboutDialog), findsOneWidget);
      expect(find.text('1.15.0+24'), findsOneWidget);
      expect(find.text('GNU General Public License v3.0'), findsOneWidget);
    },
  );

  testWidgets('bottom sheets and switches persist through the existing keys', (
    tester,
  ) async {
    final (:c, :prefs, capture: _) = await _mount(tester);
    await _choose(
      tester,
      'Screen orientation',
      'Lock portrait',
      selected: 'Auto',
    );
    expect(c.orientationMode, ScreenOrientationMode.portrait);
    expect(prefs.getString('orientationMode'), 'portrait');
    await _tap(tester, 'Viewer shortcuts');
    await _choose(
      tester,
      'Toolbar shortcut button',
      'Highlight',
      selected: 'Palette',
    );
    expect(c.primaryToolbarAction, QuickAction.highlight);
    expect(prefs.getString('primaryToolbarAction'), 'highlight');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await _tap(tester, 'Portrait scale in margin');
    await _tap(tester, 'Immersive pure view');
    expect(prefs.getBool('marginScale'), isFalse);
    expect(prefs.getBool('immersivePure'), isTrue);
    await _tap(tester, 'Night vision UI');
    await _tap(tester, 'Focus assist');
    await _tap(tester, 'Volume key shortcuts');
    expect(c.nightUi, isTrue);
    expect(c.focusAssistEnabled, isFalse);
    expect(prefs.getBool('nightUi'), isTrue);
    expect(prefs.getBool('focusAssistEnabled'), isFalse);
    expect(prefs.getBool('volumeKeysEnabled'), c.volumeKeysEnabled);
    await _choose(tester, 'Language', '中文', selected: 'Follow system');
    expect(c.appLanguage, AppLanguage.zh);
    expect(prefs.getString('appLanguage'), 'zh');
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('语言'), findsOneWidget);
  });

  testWidgets(
    'temperature controls persist and fixed scale disables minimum span',
    (tester) async {
      final (:c, :prefs, capture: _) = await _mount(tester);
      final slider = find.byType(Slider);
      await _show(tester, slider);
      await tester.tapAt(tester.getCenter(slider) + const Offset(100, 0));
      await tester.pumpAndSettle();
      expect(prefs.getDouble('minSpan'), c.minSpan);
      expect(c.minSpan, greaterThan(10));

      await _tap(tester, 'Fixed temperature scale');
      expect(prefs.getBool('fixedScale'), isTrue);
      expect(tester.widget<Slider>(slider).onChanged, isNull);
      expect(
        find.text('Paused while fixed temperature scale is active'),
        findsOneWidget,
      );
      final range = find.byType(RangeSlider);
      await _show(tester, range);
      final before = c.fixedMax;
      final bounds = tester.getRect(range);
      await tester.tapAt(
        Offset(bounds.left + bounds.width * .7, bounds.center.dy),
      );
      await tester.pumpAndSettle();
      expect(c.fixedMax, greaterThan(before));
      expect(prefs.getDouble('fixedMax'), c.fixedMax);
      expect(prefs.getDouble('fixedMin'), c.fixedMin);
      await _tap(tester, 'Fixed temperature scale');
      expect(tester.widget<Slider>(slider).onChanged, isNotNull);
    },
  );

  for (final language in [AppLanguage.en, AppLanguage.zh]) {
    testWidgets(
      'dual camera is optional in both shortcut settings ${language.name}',
      (tester) async {
        final (:c, :prefs, capture: _) = await _mount(
          tester,
          preferences: {'appLanguage': language.name},
        );
        final l = AppStrings.forLocale(language.locale!);
        final name = l.quickActionName(QuickAction.dualCamera);
        await _tap(tester, l.text('Viewer shortcuts'));
        await _choose(
          tester,
          l.text('Toolbar shortcut button'),
          name,
          selected: l.quickActionName(QuickAction.palette),
        );
        expect(prefs.getString('primaryToolbarAction'), 'dualCamera');
        expect(find.text(l.text('Primary button')), findsOneWidget);
        expect(c.quickActions, QuickAction.defaults);
        final check = find.widgetWithText(CheckboxListTile, name);
        await _show(tester, check);
        await tester.tap(check);
        await tester.pumpAndSettle();
        expect(prefs.getStringList('quickActions'), [
          ...QuickAction.encode(QuickAction.defaults),
          'dualCamera',
        ]);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(find.text(l.text('{0} selected', [6])), findsOneWidget);
        expect(c.primaryToolbarAction, QuickAction.dualCamera);
      },
    );
  }

  testWidgets('center ring defaults on and persists independently', (
    tester,
  ) async {
    final (:c, :prefs, capture: _) = await _mount(tester);
    expect(c.dualCenterGuide, isTrue);
    expect(prefs.containsKey('dualCenterGuide'), isFalse);
    expect(c.dualGuidePos, const Offset(.5, .5));
    expect(find.textContaining('Centered ·'), findsOneWidget);
    await c.setDualGuidePos(const Offset(.6, .4));
    await tester.pumpAndSettle();
    expect(find.textContaining('Calibrated ·'), findsOneWidget);
    await _tap(tester, 'Visible alignment ring');
    expect(find.textContaining('Calibrated ·'), findsNothing);
    expect(prefs.getBool('dualCenterGuide'), isFalse);
    expect(c.viewSettings()['dualCenterGuide'], isFalse);
    final restored = _Controller();
    addTearDown(restored.dispose);
    await restored.loadPreferences();
    expect(restored.dualCenterGuide, isFalse);
    expect(restored.dualGuidePos, const Offset(.6, .4));
    await prefs.setDouble('dualGuideX', double.nan);
    await prefs.setDouble('dualGuideY', -3);
    await restored.loadPreferences();
    expect(restored.dualGuidePos, const Offset(.5, .05));
    await c.applySetting('dualCenterGuide', true);
    expect(prefs.getBool('dualCenterGuide'), isTrue);
    expect(c.viewSettings()['dualCenterGuide'], isTrue);
    await tester.pumpAndSettle();
    await _tap(tester, 'Reset');
    expect(c.dualGuideIsCentered, isTrue);
    expect(prefs.getDouble('dualGuideX'), .5);
    expect(prefs.getDouble('dualGuideY'), .5);
  });

  testWidgets('shortcut order persists and restoring defaults can be undone', (
    tester,
  ) async {
    final (:c, :prefs, capture: _) = await _mount(tester);
    await _tap(tester, 'Viewer shortcuts');
    expect(find.text('Enabled · Drag to reorder'), findsOneWidget);
    expect(find.text('Disabled · Tap to add'), findsOneWidget);
    final order = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    order.onReorderItem!(0, 2);
    await tester.pumpAndSettle();
    expect(c.quickActions[2], QuickAction.palette);
    expect(
      prefs.getStringList('quickActions'),
      QuickAction.encode(c.quickActions),
    );
    await _tap(tester, 'Reset defaults');
    expect(c.quickActions, QuickAction.defaults);
    await _tap(tester, 'Undo');
    expect(c.quickActions[2], QuickAction.palette);
  });

  testWidgets('shortcut page persists selection, updates summary and resets', (
    tester,
  ) async {
    final (:c, :prefs, capture: _) = await _mount(tester);
    await _tap(tester, 'Viewer shortcuts');
    expect(
      find.byType(CheckboxListTile),
      findsNWidgets(QuickAction.values.length),
    );
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Palette'));
    await tester.pumpAndSettle();
    expect(prefs.getStringList('quickActions'), isNot(contains('palette')));
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('4 selected'), findsOneWidget);
    await _tap(tester, 'Viewer shortcuts');
    await _tap(tester, 'Zoom');
    expect(c.quickActions, contains(QuickAction.zoom));
    await _tap(tester, 'Reset defaults');
    expect(c.quickActions, QuickAction.defaults);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('5 selected'), findsOneWidget);
  });

  testWidgets(
    'device page responds to connection and busy state, and opens diagnostics',
    (tester) async {
      final (:c, :prefs, capture: _) = await _mount(tester);
      await _tap(tester, 'No camera connected');
      final measure = find.widgetWithText(ListTile, 'Measure lens shading');
      expect(tester.widget<ListTile>(measure).onTap, isNull);
      expect(
        find.text('Available after connecting the camera'),
        findsOneWidget,
      );
      expect(find.text('Measure lens shading first to enable'), findsOneWidget);
      c.simulateConnection(busy: true);
      await tester.pumpAndSettle();
      expect(find.text('Test thermal camera'), findsNothing);
      expect(
        find.text('Wait for the current camera operation to finish'),
        findsOneWidget,
      );
      expect(tester.widget<ListTile>(measure).enabled, isFalse);
      c.simulateConnection(busy: false);
      await tester.pumpAndSettle();
      await _tap(tester, 'Measure lens shading');
      expect(find.byType(AlertDialog), findsOneWidget);
      await _tap(tester, 'Cancel');
      await _tap(tester, 'Automatic shutter');
      expect(prefs.getBool('autoShutter'), isFalse);
      await _tap(tester, 'Diagnostics');
      expect(find.byType(ProbePage), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await _show(tester, find.text('Test thermal camera'));
      expect(find.text('Test thermal camera'), findsOneWidget);
    },
  );

  testWidgets(
    'recording page retains settings, reports stream errors and refreshes counts',
    (tester) async {
      final (:capture, :prefs, c: _) = await _mount(tester);
      capture.controller.rawCapture.last = (
        path: '/storage/example/thermal_123.rawseq',
        count: 125,
      );
      await _tap(tester, 'Recording & sharing');
      expect(find.text('thermal_123.rawseq'), findsOneWidget);
      expect(find.textContaining('/storage/'), findsNothing);
      expect(find.byTooltip('Copy path'), findsOneWidget);
      expect(find.textContaining('PIN below'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Capture RAW frame')).dx,
        tester.getTopLeft(find.text('Record 5-second RAW sequence')).dx,
      );
      expect(
        tester
            .widget<ListTile>(
              find.widgetWithText(ListTile, 'Capture RAW frame'),
            )
            .enabled,
        isFalse,
      );
      expect(
        tester
            .widget<ListTile>(
              find.widgetWithText(ListTile, 'Record 5-second RAW sequence'),
            )
            .enabled,
        isFalse,
      );
      await _tap(tester, 'CSV logging');
      await _tap(tester, '5 s');
      expect(prefs.getBool('csvEnabled'), isTrue);
      expect(prefs.getDouble('csvInterval'), 5);

      capture.liveServer.failStart = true;
      await _tap(tester, 'Stream to browsers');
      expect(find.textContaining('Live stream failed:'), findsOneWidget);
      capture.liveServer.failStart = false;
      await _tap(tester, 'Stream to browsers');
      expect(capture.needsThermalFrames, isTrue);
      await _tap(tester, 'Allow remote control');
      await _tap(tester, '25 fps');
      expect(prefs.containsKey('streaming'), isFalse);
      expect(prefs.getBool('remoteControl'), isTrue);
      expect(prefs.getInt('streamFps'), 25);
      final address = find.byKey(const ValueKey('stream-url'));
      final pin = find.byKey(const ValueKey('stream-pin'));
      expect(pin, findsNothing);
      await _tap(tester, 'Require access PIN');
      expect(prefs.getBool('streamPinEnabled'), isTrue);
      await _show(tester, pin);
      final first = tester.widget<SelectableText>(pin).data!;
      expect(first, matches(r'^[0-9]{6}$'));
      expect(capture.liveServer.accessPin, first);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'] as String;
          }
          return null;
        },
      );
      await tester.tap(find.byTooltip('Copy PIN'));
      await tester.pumpAndSettle();
      expect(copied, first);
      await tester.tap(find.byTooltip('New PIN'));
      await tester.pumpAndSettle();
      expect(tester.widget<SelectableText>(pin).data, isNot(first));
      expect(capture.liveServer.accessPin, capture.streamPin);
      await _tap(tester, 'Require access PIN');
      expect(prefs.getBool('streamPinEnabled'), isFalse);
      expect(capture.liveServer.accessPin, isNull);
      expect(pin, findsNothing);
      await _show(tester, address);
      expect(
        tester.widget<SelectableText>(address).data,
        'http://192.0.2.1:8080/',
      );
      expect(find.byTooltip('Copy'), findsOneWidget);
      expect(find.byTooltip('Share'), findsOneWidget);
      capture.liveServer.viewerCount = 2;
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('2 viewer(s) connected'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('CSV paused · Live on (2)'), findsOneWidget);
    },
  );

  for (final size in [
    const Size(320, 640),
    const Size(412, 915),
    const Size(915, 412),
  ]) {
    for (final language in [AppLanguage.en, AppLanguage.zh]) {
      testWidgets(
        'settings fit ${size.width}×${size.height} in ${language.name} night mode',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          final (:capture, c: _, prefs: _) = await _mount(
            tester,
            preferences: {
              'nightUi': true,
              'appLanguage': language.name,
              'fixedScale': true,
              'csvEnabled': true,
              'csvInterval': 2.5,
              'streaming': true,
            },
          );
          expect(capture.streaming, isFalse);
          await capture.setStreaming(true);
          await capture.setRequirePin(true);
          await tester.pumpAndSettle();
          final l = AppStrings.forLocale(language.locale!);
          void checkList() {
            final rect = tester.getRect(find.byType(ListView).first);
            expect(rect.width, lessThanOrEqualTo(560));
            expect(rect.center.dx, closeTo(size.width / 2, 1));
            final cards = tester
                .widgetList<Material>(find.byType(Material))
                .where(
                  (m) =>
                      m.shape is RoundedRectangleBorder &&
                      m.clipBehavior == Clip.antiAlias,
                );
            expect(cards, isNotEmpty);
            expect(cards.map((m) => m.color).toSet(), {
              const Color(0xFF140505),
            });
            expect(tester.takeException(), isNull);
          }

          checkList();
          await _tap(tester, l.text('Viewer shortcuts'));
          await _tap(tester, l.text('Toolbar shortcut button'));
          final sheet = find.byType(BottomSheet);
          final choices = find.descendant(
            of: sheet,
            matching: find.byType(ListView),
          );
          final rect = tester.getRect(choices);
          expect(rect.width, lessThanOrEqualTo(560));
          expect(rect.center.dx, closeTo(size.width / 2, 1));
          Navigator.of(tester.element(sheet)).pop();
          await tester.pumpAndSettle();
          await tester.tap(find.byType(BackButton));
          await tester.pumpAndSettle();
          for (final label in [
            'Viewer shortcuts',
            'No camera connected',
            'Recording & sharing',
          ]) {
            await _tap(tester, l.text(label));
            checkList();
            final last = switch (label) {
              'Viewer shortcuts' => find.text(
                l.quickActionName(QuickAction.shutter),
              ),
              'No camera connected' => find.text(l.text('Diagnostics')),
              _ => find.byKey(const ValueKey('stream-pin')),
            };
            await _show(tester, last);
            checkList();
            await tester.tap(find.byType(BackButton));
            await tester.pumpAndSettle();
          }
        },
      );
    }
  }
}
