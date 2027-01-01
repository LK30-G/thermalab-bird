import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/app/app_strings.dart';
import 'package:t2s_thermal/app/quick_actions.dart';
import 'package:t2s_thermal/app/rear_probe.dart';
import 'package:t2s_thermal/render/palette.dart';
import 'package:t2s_thermal/render/thermal_enhance.dart';

void main() {
  const Locale en = Locale('en');
  final AppStrings english = AppStrings.forLocale(en);
  final AppStrings chinese = AppStrings.forLocale(const Locale('zh', 'CN'));

  test('crosshair choices are localized', () {
    for (final label in [
      'Dot',
      'Cross + dot',
      'Cross',
      'Ring',
      'Cyan',
      'Green',
      'White',
      'Amber',
      'Red',
    ]) {
      expect(chinese.text(label), isNot(label));
      expect(english.text(label), label);
    }
  });

  test('super-resolution names distinguish panel and shortcuts', () {
    for (final (mode, zh, full, compact) in [
      (EnhanceMode.off, '原图', 'Off', 'Off'),
      (EnhanceMode.v1, '常规超分', 'Smooth SR', 'Smooth'),
      (EnhanceMode.bird, '观鸟超分', 'Bird SR', 'Bird SR'),
    ]) {
      expect(chinese.enhanceLabel(mode), zh);
      expect(chinese.enhanceLabel(mode, compact: true), switch (mode) {
        EnhanceMode.off => '原图',
        EnhanceMode.v1 => '常规超分',
        EnhanceMode.bird => '观鸟超分',
      });
      expect(english.enhanceLabel(mode), full);
      expect(english.enhanceLabel(mode, compact: true), compact);
    }
  });

  test('bird enhancement labels and boost use the active language', () {
    expect(english.text('Bird'), 'Bird');
    expect(chinese.text('Bird'), '观鸟');
    expect(english.text('Target boost {0}%', [60]), 'Target boost 60%');
    expect(chinese.text('Target boost {0}%', [60]), '热源增强 60%');
  });

  test('all translations are populated and preserve numbered placeholders', () {
    final pattern = RegExp(r'\{\d+\}');
    Set<String> slots(String text) =>
        pattern.allMatches(text).map((match) => match.group(0)!).toSet();
    for (final entry in AppStrings.zhEntries.entries) {
      expect(entry.key.trim(), isNotEmpty);
      expect(entry.value.trim(), isNotEmpty, reason: entry.key);
      expect(slots(entry.value), slots(entry.key), reason: entry.key);
    }
    for (final palette in Palette.all) {
      expect(
        AppStrings.paletteEntries[palette.name]?.trim(),
        isNotEmpty,
        reason: palette.name,
      );
    }
  });

  test('camera, overlay and capture messages have Chinese translations', () {
    for (final key in [
      RearProbeController.releasedMessage,
      'First frame timeout',
      'No rear camera available',
      'Preview unavailable',
      'Calibrate overlay',
      'Calibrate',
      'No camera image',
      'Could not fit the shading',
      'Could not render the photo',
      'No permission to save to the gallery',
      'Recording produced no file',
      'At most {0} points',
      'Tiny1-C thermal camera',
      'Xtherm thermal camera',
      'Dual camera diagnostics',
      'Try 720p / 30',
      'Try 480p / 15',
      'Copy diagnostics',
      'Aim both cameras at an object with clear edges that is warmer or colder than its surroundings, 0.5 to 2 m away: a window frame, a mug of hot water in front of a wall, a hand against a cool background. Hold still and tap Calibrate.',
      'Mirror thermal image and retry',
      'Save',
      'No usable picture yet. Wait for both cameras and try again.',
      'good',
      'fair',
      'weak - aim at something with clearer edges',
      'Match {0} % ({1}). Thermal field = {2} % of the camera width.{3}',
      '\nThe thermal image looks mirrored.',
      'Remote control is switched off on the phone',
      'Photo saved on the phone',
      'Video saved on the phone',
      'CSV logging is switched off on the phone',
      'CSV logging running',
      'CSV logging paused',
      'Log closed. The next CSV recording starts a new file.',
    ]) {
      expect(english.text(key), key);
      expect(
        chinese.text(key),
        matches(RegExp(r'[\u4e00-\u9fff]')),
        reason: key,
      );
      expect(chinese.text(key), isNot(key), reason: key);
    }
    expect(chinese.text('InfiRay T2S+ V2'), 'InfiRay T2S+ V2');
    expect(
      chinese.text(
        'Match {0} % ({1}). Thermal field = {2} % of the camera width.{3}',
        [
          87,
          chinese.text('good'),
          65,
          chinese.text('\nThe thermal image looks mirrored.'),
        ],
      ),
      '匹配度 87%（良好）。热像视场宽度为可见光画面宽度的 65%。\n热像画面似乎左右颠倒了。',
    );
  });

  test('live stream access messages in both languages', () {
    const translations = {
      'Requires the 6-digit PIN below to view the stream or download CSV.':
          '观看直播或下载 CSV 需要输入下方的 6 位 PIN 码。',
      'Anyone on the same Wi-Fi can view the stream and download CSV without a password.':
          '连接同一 Wi-Fi 的任何人都能免密观看直播和下载 CSV。',
      'Require access PIN': '需要访问 PIN 码',
      'Generate a 6-digit PIN required for viewing, CSV downloads and remote control.':
          '生成 6 位 PIN 码，观看直播、下载 CSV 和远程控制时均需输入。',
      'Access PIN': '访问 PIN 码',
      'Copy PIN': '复制 PIN 码',
      'New PIN': '重新生成 PIN 码',
    };
    translations.forEach((key, value) {
      expect(english.text(key), key);
      expect(chinese.text(key), value);
    });
  });

  test('stream and calibration messages in both languages', () {
    const translations = {
      'Camera stream stalled': '热像画面已断流',
      'Camera stream lost': '热像流连接已断开',
      'Raw mode command failed': '切换原始数据模式失败',
      'Camera frames could not be decoded': '热像画面解析失败',
      'No frames received from camera': '未收到热像仪画面',
      'Shutter calibration failed': '快门校准失败',
      'Camera is busy': '热像仪正忙',
      'Camera disconnected': '热像仪已断开',
      'Retry': '重试',
      'Reconnect': '重连',
    };
    translations.forEach((key, value) {
      expect(english.text(key), key);
      expect(chinese.localizeStatus(key), value);
    });
  });

  test('language preferences use stable names with a system fallback', () {
    expect(AppLanguage.parse(null), AppLanguage.system);
    expect(AppLanguage.parse('unsupported'), AppLanguage.system);
    expect(AppLanguage.parse(1), AppLanguage.system);
    for (final AppLanguage language in AppLanguage.values) {
      expect(AppLanguage.parse(language.name), language);
    }
    expect(AppLanguage.system.locale, isNull);
    expect(AppLanguage.zh.locale, const Locale('zh'));
    expect(AppLanguage.en.locale, en);
    expect(
      AppStrings.forLocale(const Locale('fr')).text('Settings'),
      'Settings',
    );
  });

  test('display translations preserve stable palette names', () {
    expect(Palette.all.map((p) => chinese.paletteName(p.name)), [
      '铁红',
      '白热',
      '黑热',
      '彩虹',
      '观鸟红热',
      '夜观琥珀',
    ]);
    for (final Palette palette in Palette.all) {
      expect(english.paletteName(palette.name), palette.name);
    }
    expect(chinese.paletteName('Custom'), 'Custom');
    expect(chinese.paletteName('Settings'), 'Settings');
  });

  test(
    'all twelve shortcut names, short labels and settings copy translate',
    () {
      const names = [
        ('Palette', '滤镜'),
        ('Super-res', '超分'),
        ('Anti-sky', '天空压制'),
        ('Crosshair', '电子准星'),
        ('Screen orientation', '屏幕方向'),
        ('AE lock', '锁温标'),
        ('Zoom', '变焦'),
        ('Focus assist', '对焦辅助'),
        ('Night vision UI', '夜观暗红界面'),
        ('Highlight', '高温高亮'),
        ('Shutter', '快门校准'),
        ('Dual camera', '后置镜头'),
        ('RAW capture', 'RAW 抓帧'),
      ];
      const short = {
        QuickAction.rawCapture: ('RAW', 'RAW'),
        QuickAction.enhanceMode: ('SR', '超分'),
        QuickAction.dualCamera: ('Dual', '后置'),
        QuickAction.plateauHe: ('Sky', '天空压制'),
        QuickAction.crosshair: ('Aim', '准星'),
        QuickAction.highlight: ('Heat', '高亮'),
        QuickAction.orientation: ('Turn', '方向'),
        QuickAction.focusAssist: ('Focus', '对焦'),
        QuickAction.nightUi: ('Night', '夜观'),
      };
      expect(QuickAction.values, hasLength(names.length));
      for (final action in QuickAction.values) {
        final (en, zh) = names[action.index];
        final (shortEn, shortZh) = short[action] ?? (en, zh);
        expect(english.quickActionName(action), en);
        expect(chinese.quickActionName(action), zh);
        expect(english.quickActionShortName(action), shortEn);
        expect(chinese.quickActionShortName(action), shortZh);
      }
      for (final (en, zh) in [
        ('Visible alignment ring', '可见光定位圆'),
        (
          'Visible preview only. Drag in the viewer editor to calibrate. Never saved to photos or video.',
          '只显示在后置镜头画面里，点主界面编辑可拖动对齐，不会拍进照片或录像。',
        ),
        ('Alignment ring position', '定位圆位置'),
        ('Centered · Open dual camera and tap Edit to calibrate', '居中 · 开启后置镜头后，点右上角编辑可校准'),
        ('Calibrated · Open dual camera and tap Edit to adjust', '已手动校准 · 开启后置镜头后，点右上角编辑可重调'),
        ('Reset', '复位'),
        ('Alignment ring', '定位圆'),
        ('Calibrate ring', '校准位置'),
        ('Centre ring', '复位居中'),
        ('Drag the ring to align with the thermal crosshair. Turn calibration off or tap Done to lock.', '在后置镜头画面里拖动圆圈，对准热像准星后点“完成”锁定。'),
        ('Dismiss error', '清除提示'),
        ('Reset exposure', '曝光归零'),
        ('Digital', '数字'),
        ('System', '系统'),
        ('Starting…', '启动中…'),
        ('Close dual camera', '关闭后置镜头'),
        ('Swap views', '交换画面'),
        ('Dismiss', '关闭提示'),
        ('Rear camera released. Tap Dual to retry.', '后置镜头已释放，点“后置镜头”重试'),
        ('No rear camera available', '没有可用的后置镜头'),
        ('Preview unavailable', '无预览'),
        ('First frame timeout', '首帧超时'),
        ('First', '首帧'),
        ('Swap', '交换'),
        ('Thermal recording only', '仅录热像'),
        ('Toolbar shortcut button', '拍照键旁快捷按钮'),
        (
          'Drag the clock or crosshair to move it. Colour bar sits in the margin in landscape.',
          '拖动时钟或准星可调整位置。横屏下温标条位于黑边栏，拍照与录像仍保留在画面内。',
        ),
        (
          'Shown in the margin bar next to the shutter; scrolls when full.',
          '显示在拍照区旁的黑边栏里，放不下时可滑动。',
        ),
      ]) {
        expect(english.text(en), en);
        expect(chinese.text(en), zh);
      }
      expect(english.text('Hi {0}%', [15]), 'Hi 15%');
      expect(chinese.text('Hi {0}%', [15]), '高亮15%');
    },
  );

  test('P8 settings labels, summaries and guidance are bilingual', () {
    const translations = {
      'Viewing & controls': '取景与操控',
      'Image & temperature': '画面与测温',
      'Hardware & sharing': '硬件与记录',
      'General': '通用',
      'Device & calibration': '设备与校准',
      'Recording & sharing': '记录与分享',
      'Camera status': '热像仪状态',
      'Shutter & lens shading': '快门与镜头阴影',
      'No camera connected': '未连接热像仪',
      'Plug in the camera or open Device & calibration for diagnostics':
          '插入热像仪，或点此查看校准与诊断',
      'Plug in the camera to calibrate or run diagnostics': '请插入热像仪后进行校准或诊断',
      '{0} selected': '已选 {0} 项',
      'Reset defaults': '恢复默认',
      'Temperature range': '温度范围',
      'Paused while fixed temperature scale is active': '固定温标开启时暂不生效',
      'Appearance & enhancement': '画面外观与画质增强',
      'Adjust palette, highlight band, super-resolution, sharpening, DDE, anti-sky, label outline and layout via the top-right edit button on the main screen.':
          '滤镜、高温高亮、超分与细节、天空压制、温度字描边和画面布局，点主界面右上角编辑按钮即可实时调整。',
      'Available after connecting the camera': '连接热像仪后可用',
      'Measure lens shading first to enable': '尚未测量，请先完成一次镜头阴影测量',
      'Wait for the current camera operation to finish': '请等待当前热像仪操作完成',
      'Auto shutter {0} · Shading {1}': '自动快门{0} · 镜头阴影{1}',
      'CSV {0} · Live {1}': 'CSV {0} · 直播{1}',
      'calibrated': '已校准',
      'not set': '未测量',
      'recording': '记录中',
      'paused': '已暂停',
      'on ({0})': '开启（{0} 人）',
      'Focus bar with peak reset in the margin': '在黑边显示对焦条（可重置峰值）',
      'Advanced diagnostics': '高级诊断',
      'Temperature log (CSV)': '测温日志（CSV）',
      'Local browser live stream': '浏览器局域网直播',
    };
    for (final entry in translations.entries) {
      expect(english.text(entry.key), entry.key);
      expect(chinese.text(entry.key), entry.value);
    }
    expect(english.text('{0} selected', [4]), '4 selected');
    expect(
      chinese.text('Auto shutter {0} · Shading {1}', ['开启', '未测量']),
      '自动快门开启 · 镜头阴影未测量',
    );
    expect(
      chinese.text('CSV {0} · Live {1}', [
        '记录中',
        chinese.text('on ({0})', [2]),
      ]),
      'CSV 记录中 · 直播开启（2 人）',
    );
  });

  test('all nine connection phases translate and retain the device name', () {
    const Map<String, String> statuses = {
      'Not connected': '未连接',
      'Opening DV-DP09…': '正在打开 DV-DP09…',
      'Camera permission denied': '相机权限被拒绝',
      'Camera not supported': '不支持此相机',
      'Stream did not start': '视频流未启动',
      'Streaming': '正在接收热像',
      'Connect failed': '连接失败',
      'Shutter correction…': '正在执行快门校准…',
      'Measuring lens shading…': '正在测量镜头阴影…',
    };
    for (final entry in statuses.entries) {
      expect(english.localizeStatus(entry.key), entry.key);
      expect(chinese.localizeStatus(entry.key), entry.value);
    }
    expect(chinese.localizeStatus('New status'), 'New status');
  });

  test('highlight toggle and percentage labels translate', () {
    expect(english.text('Highlight'), 'Highlight');
    expect(chinese.text('Highlight'), '高温高亮');
    expect(english.text('Highlight {0}%', [35]), 'Highlight 35%');
    expect(chinese.text('Highlight {0}%', [35]), '高温高亮 35%');
  });

  test('diagnostics and crosshair labels translate', () {
    expect(english.text('Save locally'), 'Save locally');
    expect(chinese.text('Save locally'), '保存到本地');
    expect(english.text('Crosshair temp'), 'Crosshair temp');
    expect(chinese.text('Crosshair temp'), '准星测温');
  });

  test('capture and lens shading results translate with their details', () {
    const results = {
      'Saved 1 files to Downloads/thermaLab_Bird':
          '已保存 1 个文件至 下载/thermaLab_Bird',
      'Save failed: unavailable': '保存失败（unavailable）',
      'Exported 1 files': '已导出 1 个文件',
      'Export failed: unavailable': '导出失败（unavailable）',
      'Photo failed: gallery: unavailable': '拍照失败（gallery: unavailable）',
      'Recording failed: encoder': '录像失败（encoder）',
      'Saving the video failed: disk full': '视频保存失败（disk full）',
      'Live stream failed: port unavailable': '直播启动失败（port unavailable）',
      'Lens shading corrected (up to 3.2 °C at the edges)':
          '镜头阴影已校正（边缘最大修正量 3.2 °C）',
      'No image yet': '暂无热像画面',
      'Not enough frames': '有效画面不足',
    };
    for (final entry in results.entries) {
      expect(english.localizeResult(entry.key), entry.key);
      expect(chinese.localizeResult(entry.key), entry.value);
    }
  });
}
