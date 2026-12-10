import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/app/app_strings.dart';
import 'package:t2s_thermal/app/quick_actions.dart';
import 'package:t2s_thermal/render/palette.dart';

void main() {
  const Locale en = Locale('en');
  final AppStrings english = AppStrings.forLocale(en);
  final AppStrings chinese = AppStrings.forLocale(const Locale('zh', 'CN'));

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
    'all eleven shortcut names, short labels and settings copy translate',
    () {
      const names = [
        ('Palette', '调色板'),
        ('Enhance', '图像增强'),
        ('Anti-sky', '冷天空压制'),
        ('Crosshair', '电子准星'),
        ('Screen orientation', '屏幕方向'),
        ('AE lock', '锁温标'),
        ('Zoom', '变焦'),
        ('Focus assist', '对焦辅助'),
        ('Night vision UI', '夜观暗红界面'),
        ('Highlight', '高亮带'),
        ('Shutter', '快门校准'),
      ];
      const short = {
        QuickAction.orientation: ('Orientation', '方向'),
        QuickAction.focusAssist: ('Focus', '对焦'),
        QuickAction.nightUi: ('Night UI', '夜观'),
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
        ('Toolbar shortcut button', '拍照键旁快捷按钮'),
        (
          'Drag the clock or crosshair to move it. Colour bar sits in the margin in landscape.',
          '拖动时钟或准星可调整位置。横屏下温标条位于黑边栏，拍照与录像仍保留在画面内。',
        ),
        (
          'Shown in the margin bar next to the shutter; scrolls when full.',
          '显示在拍照区旁的黑边栏中，超出时可滑动。',
        ),
      ]) {
        expect(english.text(en), en);
        expect(chinese.text(en), zh);
      }
      expect(english.text('Hi {0}%', [15]), 'Hi 15%');
      expect(chinese.text('Hi {0}%', [15]), '高亮 15%');
    },
  );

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
    expect(chinese.text('Highlight'), '高亮带');
    expect(english.text('Highlight {0}%', [35]), 'Highlight 35%');
    expect(chinese.text('Highlight {0}%', [35]), '高亮带 35%');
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
      'Live stream failed: port unavailable': '直播启动失败（port unavailable）',
      'Lens shading corrected (up to 3.2 °C at the edges)':
          '镜头阴影已校正（边缘最大修正量 3.2 °C）',
      'No image yet': '暂无热像画面',
      'Not enough frames': '采集帧数不足',
    };
    for (final entry in results.entries) {
      expect(english.localizeResult(entry.key), entry.key);
      expect(chinese.localizeResult(entry.key), entry.value);
    }
  });
}
