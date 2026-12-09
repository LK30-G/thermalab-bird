import 'package:flutter/widgets.dart';

import 'quick_actions.dart';

enum AppLanguage {
  system,
  zh,
  en;

  static AppLanguage parse(Object? value) => values.firstWhere(
    (language) => language.name == value,
    orElse: () => system,
  );

  Locale? get locale => this == system ? null : Locale(name);
}

class AppStrings {
  const AppStrings._(this.isZh);

  final bool isZh;

  static AppStrings of(BuildContext context) =>
      forLocale(Localizations.localeOf(context));

  static AppStrings forLocale(Locale locale) =>
      AppStrings._(locale.languageCode == 'zh');

  String text(String english, [List<Object?> args = const []]) {
    final template = isZh ? _zh[english] ?? english : english;
    return template.replaceAllMapped(
      RegExp(r'\{(\d+)\}'),
      (match) => '${args[int.parse(match[1]!)]}',
    );
  }

  String paletteName(String key) => text(key);

  String languageName(AppLanguage language) => switch (language) {
    AppLanguage.system => text('Follow system'),
    AppLanguage.zh => '中文',
    AppLanguage.en => 'English',
  };

  String quickActionName(QuickAction action) => text(switch (action) {
    QuickAction.palette => 'Palette',
    QuickAction.enhanceMode => 'Enhance',
    QuickAction.plateauHe => 'Anti-sky',
    QuickAction.crosshair => 'Crosshair',
    QuickAction.orientation => 'Screen orientation',
    QuickAction.fixedScale => 'Fixed temperature scale',
  });

  String localizeStatus(String raw) {
    if (raw.startsWith('Opening ')) {
      return text('Opening {0}', [raw.substring('Opening '.length)]);
    }
    return text(raw);
  }

  String localizeResult(String raw) {
    final int delimiter = raw.indexOf(': ');
    if (delimiter >= 0) {
      final String key = '${raw.substring(0, delimiter)}: {0}';
      if (_zh.containsKey(key))
        return text(key, [raw.substring(delimiter + 2)]);
    }
    return text(raw);
  }

  static const _zh = <String, String>{
    'Iron': '铁红',
    'White hot': '白热',
    'Rainbow': '彩虹',
    'Bird alert': '观鸟红热',
    'Bird dusk': '夜观琥珀',
    'Not connected': '未连接',
    'Opening {0}': '正在打开 {0}',
    'Camera permission denied': '相机权限被拒绝',
    'Camera not supported': '不支持此相机',
    'Stream did not start': '视频流未启动',
    'Streaming': '正在接收热像',
    'Connect failed': '连接失败',
    'Shutter correction…': '正在执行快门校准…',
    'Measuring lens shading…': '正在测量镜头阴影…',
  };
}
