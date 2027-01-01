import 'package:flutter/widgets.dart';

import '../render/thermal_enhance.dart' show EnhanceMode;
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
    if (args.isEmpty) return template;
    return template.replaceAllMapped(
      RegExp(r'\{(\d+)\}'),
      (match) => '${args[int.parse(match[1]!)]}',
    );
  }

  String paletteName(String key) => isZh ? _paletteZh[key] ?? key : key;

  String languageName(AppLanguage language) => switch (language) {
    AppLanguage.system => text('Follow system'),
    AppLanguage.zh => '中文',
    AppLanguage.en => 'English',
  };

  String enhanceLabel(EnhanceMode mode, {bool compact = false}) =>
      switch (mode) {
        EnhanceMode.off => isZh ? '原图' : 'Off',
        EnhanceMode.v1 =>
          isZh && compact ? '常规超分' : text(compact ? 'Smooth' : 'Smooth SR'),
        EnhanceMode.bird => isZh && compact ? '观鸟超分' : text('Bird SR'),
      };

  String quickActionName(QuickAction action) => text(action.metadata.name);

  String quickActionShortName(QuickAction action) =>
      text(action.metadata.short);

  String orientationName(String mode, {bool short = false}) =>
      text(switch (mode) {
        'landscape' => short ? 'Landscape' : 'Lock landscape',
        'portrait' => short ? 'Portrait' : 'Lock portrait',
        _ => 'Auto',
      });

  String localizeStatus(String raw) {
    if (raw.startsWith('Opening ')) {
      return text('Opening {0}', [raw.substring('Opening '.length)]);
    }
    return text(raw);
  }

  static final _lensShadingResult = RegExp(
    r'^Lens shading corrected \(up to (.+) at the edges\)$',
  );

  String localizeResult(String raw) {
    final saved = _savedResult.firstMatch(raw);
    if (saved != null) {
      return text('Saved {0} files to {1}', [saved[1], text(saved[2]!)]);
    }
    final exported = _exportedResult.firstMatch(raw);
    if (exported != null) return text('Exported {0} files', [exported[1]]);
    final Match? shading = _lensShadingResult.firstMatch(raw);
    if (shading != null) {
      return text('Lens shading corrected (up to {0} at the edges)', [
        shading[1],
      ]);
    }
    final int delimiter = raw.indexOf(': ');
    if (delimiter >= 0) {
      final String key = '${raw.substring(0, delimiter)}: {0}';
      if (_zh.containsKey(key)) {
        return text(key, [raw.substring(delimiter + 2)]);
      }
    }
    return text(raw);
  }

  static final _savedResult = RegExp(r'^Saved (\d+) files to (.+)$');
  static final _exportedResult = RegExp(r'^Exported (\d+) files$');

  @visibleForTesting
  static Map<String, String> get zhEntries => _zh;

  @visibleForTesting
  static Map<String, String> get paletteEntries => _paletteZh;

  static const _paletteZh = <String, String>{
    'Iron': '铁红',
    'White hot': '白热',
    'Black hot': '黑热',
    'Rainbow': '彩虹',
    'Bird alert': '观鸟红热',
    'Bird dusk': '夜观琥珀',
  };

  static const _zh = <String, String>{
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
    '  (known {0} ID)': '（已识别的 {0} 设备 ID）',
    'AE lock': '锁温标',
    'Zoom': '变焦',
    'Focus assist': '对焦辅助',
    'Reset focus peak': '重置对焦峰值',
    'Night vision UI': '夜观暗红界面',
    'Volume key shortcuts': '音量键快捷控制',
    'Volume up: zoom / Volume down: shutter correction': '音量+ 变焦 / 音量- 快门校准',
    'Toggle pure view': '切换纯屏',
    'Not connected': '未连接',
    'Opening {0}': '正在打开 {0}',
    'Camera permission denied': '相机权限被拒绝',
    'Camera not supported': '不支持此相机',
    'Stream did not start': '视频流未启动',
    'Streaming': '正在接收热像',
    'Connect failed': '连接失败',
    'Shutter correction…': '正在执行快门校准…',
    'Measuring lens shading…': '正在测量镜头阴影…',
    'Follow system': '跟随系统',
    'Auto': '自动',
    'Lock landscape': '锁定横屏',
    'Lock portrait': '锁定竖屏',
    'Landscape': '横屏',
    'Portrait': '竖屏',
    'Palette': '滤镜',
    'Lens shading not set up': '尚未校准镜头阴影',
    'Like most thermal cameras, this one reads the edges of the picture a few degrees warmer than the centre. A one-time measurement on an evenly warm surface corrects this. You can also do it later in Settings.':
        '这台热像仪边缘读数会比中心高几度。对准温度均匀的表面校准一次即可修正，也可以稍后在设置里做。',
    'Later': '稍后',
    'Set up now': '立即设置',
    'Thermal temperature log': '热像测温记录',
    'Overlay…': '正在启动叠加…',
    'Overlay (not calibrated)': '叠加（未校准）',
    'Overlay': '叠加',
    'CSV paused': 'CSV 已暂停',
    'Save CSV ({0})': '保存 CSV（{0}）',
    'Arrange display': '编辑画面布局',
    'LIVE · {0}': '直播 · {0}',
    'LIVE': '直播',
    'Shutter…': '快门校准中…',
    'On': '开启',
    'Dot': '小圆点',
    'Cross + dot': '十字加点',
    'Cross': '纯十字',
    'Ring': '空心环',
    'Cyan': '青色',
    'Green': '亮绿',
    'White': '纯白',
    'Amber': '暖黄',
    'Red': '鲜红',
    'Off': '关闭',
    'Fixed scale': '固定温标',
    'At most {0} points': '最多添加 {0} 个测温点',
    'PHOTO': '拍照',
    'VIDEO': '录像',
    'RAW capture': 'RAW 抓帧',
    'Capture RAW frame': '抓取单帧 RAW',
    'Record 5-second RAW sequence': '录制 5 秒 RAW 序列',
    'Stop RAW recording': '停止 RAW 短录',
    'Hold the RAW shortcut to record. Tap to stop.': '将 RAW 加到快捷栏后，长按可连录，轻点提前停止。',
    'RAW save failed': 'RAW 保存失败',
    'Saving RAW…': '正在保存 RAW…',
    '{0} · {1} frames': '{0} · {1} 帧',
    'Connect a camera and wait for live frames': '请连接热像仪并等待实时画面',
    'USB stop timed out. Reconnect camera': '热像仪响应超时，请重新插拔',
    'USB close failed. Reconnect camera': '热像仪断开异常，请重新插拔',
    'Shutter': '快门校准',
    'Stop recording': '停止录像',
    'Record video': '开始录像',
    'Take photo': '拍照',
    'Settings': '设置',
    'Start video': '开始录像',
    'Stop video': '停止录像',
    'Calibrating camera…': '正在校准热像仪…',
    'This takes a few seconds': '预计需要几秒钟',
    'Plug in the camera': '请插入热像仪',
    'Last update': '最后更新',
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
    'Connect': '连接',
    'Expand editing': '展开编辑',
    'Collapse editing': '收起编辑',
    'Reset layout': '重置布局',
    'Done': '完成',
    'Drag the clock, colour bar or crosshair to move it.':
        '拖动画面上的时钟、温标条或准星可调整位置。',
    'Drag the clock or crosshair to move it. Colour bar sits in the margin in landscape.':
        '拖动时钟或准星可调整位置。横屏下温标条位于黑边栏，拍照与录像仍保留在画面内。',
    'Show': '显示元素',
    'Clock': '时钟',
    'Colour bar': '温标条',
    'Crosshair temp': '准星测温',
    'Save locally': '保存到本地',
    'Saved {0} files to {1}': '已保存 {0} 个文件至 {1}',
    'Downloads/thermaLab_Bird': '下载/thermaLab_Bird',
    'Save failed: {0}': '保存失败（{0}）',
    'Exported {0} files': '已导出 {0} 个文件',
    'Export failed: {0}': '导出失败（{0}）',
    'Max': '最高',
    'Min': '最低',
    'Crosshair': '电子准星',
    'Image': '热像画面',
    'Mirror': '镜像',
    'Super-res': '超分',
    'SR': '超分',
    'Smooth': '常规超分',
    'Smooth SR': '常规超分',
    'Bird SR': '观鸟超分',
    'Anti-sky': '天空压制',
    'Highlight': '高温高亮',
    'Highlight {0}%': '高温高亮 {0}%',
    'Sharpness {0}%': '锐化 {0}%',
    'Bird': '观鸟',
    'Target boost {0}%': '热源增强 {0}%',
    'Label outline': '温度字描边',
    'Shadow': '阴影',
    'Normal': '普通',
    'Thick': '加粗',
    'Crosshair adjustment': '准星微调',
    'Up': '向上',
    'Down': '向下',
    'Left': '向左',
    'Right': '向右',
    'Centre crosshair': '准星归中',
    'Tiny1-C protocol: the camera calibrates itself': 'Tiny1-C 协议，相机自行校准',
    'Xtherm protocol, hardware revision {0}': 'Xtherm 协议，硬件版本 {0}',
    'Display': '显示',
    'Theme color': '主题色',
    'Optical Ice Blue': '光学冰蓝',
    'Aurora Mint': '极光青翠',
    'Leica Silver': '徕卡纯白银',
    'Thermal Coral': '红外珊瑚橙',
    'Soft Iris': '现代薰衣紫',
    'Cool and clear for everyday use': '清透冷蓝，适合日常观察',
    'Fresh green with a soft glow': '清新青绿，亮度柔和',
    'Neutral silver with strong contrast': '中性银白，明暗对比鲜明',
    'Warm orange makes controls stand out': '暖橙醒目，方便辨认控件',
    'Soft lavender for a calmer display': '柔和淡紫，画面更沉静',
    'Language': '语言',
    'Screen orientation': '屏幕方向',
    'Tap to cycle. Long press for direct selection.': '短按切换，长按展开直选悬浮条。',
    'Viewer shortcuts': '主界面快捷操作',
    'Toolbar shortcut button': '拍照键旁快捷按钮',
    'Shown in the margin bar next to the shutter; scrolls when full.':
        '显示在拍照区旁的黑边栏里，放不下时可滑动。',
    'Orientation': '方向',
    'Focus': '对焦',
    'Night UI': '夜观',
    'Hi {0}%': '高亮{0}%',
    'Palette, rotation, mirroring, labels, layout': '滤镜、旋转、镜像、标签和布局',
    'Tap the edit button at the top right of the main screen: all changes show live in the image.':
        '点按主界面右上方的编辑按钮，调整会实时显示在热像画面上。',
    'Fixed temperature scale': '固定温标',
    'Temperatures paused · retry shutter': '暂停测温 · 请手动重试快门',
    'Cold preview · temperatures paused': '低温防闪 · 暂停测温',
    'Off: the scale follows the scene': '关闭后，温标范围随画面自动变化',
    'Minimum colour span': '最小温标跨度',
    'The scale never gets narrower than {0} °C, so evenly warm scenes stay calm instead of showing sensor noise.':
        '温标跨度不低于 {0} °C，防止画面温差小时放大底噪。',
    'Super-resolution & detail mode': '超分辨率与细节增强',
    'Off: native bilinear scaling': '关闭（原生画面缩放）',
    'V1: scalar Clamped Catmull-Rom + RCAS sharpening':
        '常规超分（平滑插值 + 轻量锐化）',
    'Sharpening strength': '锐化强度',
    'RCAS edge contrast boost: {0} %': '边缘锐化强度 {0}%',
    'Detail enhancement (DDE)': '细节增强',
    'Noise-gated temperature-domain detail boost: {0} %': '降噪并增强画面细节 {0}%',
    'Anti-cold-sky contrast (Plateau HE)': '天空压制',
    'Compresses cold sky to highlight canopy and wildlife': '压低冷天空占比，突出树冠与目标',
    'Off: standard linear percentile scale': '关闭（按常规线性方式分配温标）',
    'Automatic shutter': '自动快门校准',
    'Re-calibrates on its own as the camera warms up.': '相机升温时自动重新校准。',
    'Lens shading correction': '镜头阴影校正',
    'Not measured yet': '尚未测量',
    'Evens out warmer edges and a cooler centre': '消除画面边缘偏高、中心偏低的温差',
    'Measure lens shading': '测量镜头阴影',
    'Point the camera at an evenly warm surface first': '先将热像仪对准温度均匀的表面',
    'Remove lens shading correction': '移除镜头阴影校正',
    'Camera overlay': '相机叠加',
    'Tiny1-C thermal camera': 'Tiny1-C 热像仪',
    'Xtherm thermal camera': 'Xtherm 热像仪',
    'Dual camera diagnostics': '后置镜头诊断',
    'Try 720p / 30': '尝试 720p / 30',
    'Try 480p / 15': '尝试 480p / 15',
    'Copy diagnostics': '复制诊断记录',
    'Aim both cameras at an object with clear edges that is warmer or colder than its surroundings, 0.5 to 2 m away: a window frame, a mug of hot water in front of a wall, a hand against a cool background. Hold still and tap Calibrate.':
        '将两台相机对准 0.5 至 2 米外边缘清晰、与周围有温差的物体，例如窗框、墙前的一杯热水，或较冷背景前的手。保持画面稳定，点按“校准”。',
    'Mirror thermal image and retry': '镜像热像画面并重试',
    'Save': '保存',
    'No usable picture yet. Wait for both cameras and try again.':
        '暂时没有可用画面。请等待两台相机都显示画面后重试。',
    'good': '良好',
    'fair': '一般',
    'weak - aim at something with clearer edges': '较弱，请对准边缘更清晰的物体',
    'Match {0} % ({1}). Thermal field = {2} % of the camera width.{3}':
        '匹配度 {0}%（{1}）。热像视场宽度为可见光画面宽度的 {2}%。{3}',
    '\nThe thermal image looks mirrored.': '\n热像画面似乎左右颠倒了。',
    'Remote control is switched off on the phone': '手机端未开启远程控制',
    'Photo saved on the phone': '照片已保存到手机',
    'Video saved on the phone': '视频已保存到手机',
    'CSV logging is switched off on the phone': '手机端未开启 CSV 记录',
    'CSV logging running': '正在记录 CSV',
    'CSV logging paused': 'CSV 记录已暂停',
    'Log closed. The next CSV recording starts a new file.':
        '日志已关闭。下次记录 CSV 时将创建新文件。',
    'Calibrate overlay': '校准叠加',
    'Not calibrated yet': '尚未校准',
    'Calibrated (match {0} %)': '已校准（匹配度 {0}%）',
    'Overlay style': '叠加样式',
    'Edges': '轮廓',
    'Blend': '混合',
    'Edge strength': '轮廓强度',
    'Camera share': '可见光画面占比',
    'Follow distance (parallax)': '跟随距离调整（视差）',
    'Keeps re-aligning while you move, since the two cameras are about 10 cm apart.':
        '两台相机相距约 10 厘米。移动时会持续重新对齐。',
    'Reset overlay calibration': '重置叠加校准',
    'Temperature log': '测温记录',
    'CSV logging': 'CSV 记录',
    'Adds a CSV record/pause button. Logs hottest, coldest, centre and measurement points over time.':
        '显示 CSV 记录与暂停按钮，按时间记录最高温、最低温、中心和自定义测温点。',
    'Log interval': '记录间隔',
    'Live stream': '直播',
    'Stream to browsers': '在浏览器观看',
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
    'Allow remote control': '允许远程控制',
    'Viewers can set measurement points, trigger the shutter, take photos, record videos and change display settings. Files are saved on this phone.':
        '观看者可设置测温点、触发快门校准、拍照、录像及调整显示设置。文件保存在本机。',
    'Stream frame rate': '直播帧率',
    'No Wi-Fi address found': '未找到 Wi-Fi 地址',
    '{0} viewer(s) connected': '已连接 {0} 位观看者',
    'Copy': '复制',
    'Share': '分享',
    'Thermal camera live view': '热像实时画面',
    'Advanced': '高级',
    'Diagnostics': '诊断',
    'Raw data, model options, manual calibration, log export':
        '原始数据、校准模型选项、手动校准和日志导出',
    'App icon': '应用图标',
    'Ironbow': '铁红热像',
    'Dual lens': '后置镜头',
    'Ironbow owl': '铁红萌鸮',
    'Forest owl': '森系萌鸮',
    'Could not change app icon': '无法切换应用图标',
    'View & display': '取景与显示',
    'Keys & shortcuts': '按键与快捷操作',
    'Temperature & data': '测温与数据',
    'Appearance & general': '外观与通用',
    'Portrait scale in margin': '竖屏温标外置',
    'Immersive pure view': '纯屏隐藏状态栏',
    'Double-tap or Back to exit': '双击 / 返回退出',
    'Tap exit or Back': '轻触退出按钮 / 返回退出',
    'Pure view': '纯屏',
    'Exit pure view': '退出纯屏',
    'Undo': '撤销',
    'Primary button': '已设为主按钮',
    'Launcher refresh may take a few seconds.': '桌面图标刷新可能需要几秒。',
    'Sky': '天空压制',
    'Aim': '准星',
    'Drag the clock or crosshair to move it.': '拖动时钟或准星即可移动。',
    'Turn': '方向',
    'Night': '夜观',
    'Heat': '高亮',
    'About': '关于',
    'Point the camera at a surface that has the same temperature everywhere: a plain wall, a closed door, or a sheet of paper held a few centimetres in front of the lens (blurry is fine). Keep it filling the whole picture and hold still for about three seconds.':
        '把热像仪对准温度均匀的平墙、关着的门，或镜头前几厘米的一张纸。让它铺满画面（失焦也没关系），拿稳约 3 秒。',
    'Visible alignment ring': '可见光定位圆',
    'Visible preview only. Drag in the viewer editor to calibrate. Never saved to photos or video.':
        '只显示在后置镜头画面里，点主界面编辑可拖动对齐，不会拍进照片或录像。',
    'Alignment ring position': '定位圆位置',
    'Centered · Open dual camera and tap Edit to calibrate':
        '居中 · 开启后置镜头后，点右上角编辑可校准',
    'Calibrated · Open dual camera and tap Edit to adjust':
        '已手动校准 · 开启后置镜头后，点右上角编辑可重调',
    'Reset': '复位',
    'Alignment ring': '定位圆',
    'Calibrate ring': '校准位置',
    'Enabled · Drag to reorder': '已启用 · 拖动排序',
    'Disabled · Tap to add': '未启用 · 点按添加',
    'Copy path': '复制路径',
    '{0} frames': '{0} 帧',
    'Camera capabilities and connection log': '查看相机能力与连接记录',
    'Enable to share on the same Wi-Fi': '开启后，同一 Wi-Fi 下的设备可用浏览器观看',
    'Calibration & diagnostics': '校准与诊断',
    'Centre': '中心',
    'Technical details': '技术详情',
    '{0} dropped': '{0} 丢帧',
    'Centre ring': '复位居中',
    'Drag the ring to align with the thermal crosshair. Turn calibration off or tap Done to lock.':
        '在后置镜头画面里拖动圆圈，对准热像准星后点“完成”锁定。',
    'Dismiss error': '清除提示',
    'Reset exposure': '曝光归零',
    'Digital': '数字',
    'System': '系统',
    'Dual camera': '后置镜头',
    'Dual': '后置',
    'Starting…': '启动中…',
    'Close dual camera': '关闭后置镜头',
    'Swap views': '交换画面',
    'Dismiss': '关闭提示',
    'Rear camera released. Tap Dual to retry.': '后置镜头已释放，点“后置镜头”重试',
    'No rear camera available': '没有可用的后置镜头',
    'Preview unavailable': '无预览',
    'First frame timeout': '首帧超时',
    'First': '首帧',
    'Swap': '交换',
    'Thermal recording only': '仅录热像',
    'Cancel': '取消',
    'Start': '开始',
    'Search devices': '搜索设备',
    'Export snapshot': '导出诊断快照',
    'Serial {0}{1}': '序列号 {0}{1}',
    ' (from frame metadata)': '（来自帧元数据）',
    'Enhance {0}  •  sharp {1}%{2}  •  anti-sky {3}  •  shader {4}':
        '增强 {0} · 锐化 {1}%{2} · 天空压制 {3} · 着色器 {4}',
    'on': '开启',
    'off': '关闭',
    'ready': '就绪',
    'fallback': '回退',
    'Mode {0}': '模式 {0}',
    '{0} fps  •  {1} frames  •  {2} undecodable':
        '{0} 帧/秒 · 共 {1} 帧 · {2} 帧解码失败',
    'No camera found. Plug in the T2S+ and tap the USB icon.':
        '未找到热像仪。请插入设备并点击 USB 图标。',
    'Waiting for frames…': '正在等待热像帧…',
    'Point': '测温点',
    'count {0}': '计数 {0}',
    'tap image': '点击画面选点',
    'mean count {0}  •  std {1}  •  NaN entries in table {2}/{3}':
        '平均计数 {0} · 标准差 {1} · 查找表 NaN 项 {2}/{3}',
    'Model': '校准模型',
    'V1 (camera corrects)': 'V1（相机校正）',
    'V2 (app corrects)': 'V2（应用校正）',
    'Shutter register': '快门寄存器',
    'Shutter = sensor temp': '快门＝传感器温度',
    'Corrected': '校正计数',
    'Raw counts': '原始计数',
    'shutter offset {0}\nuser offset {1}': '快门偏移 {0}\n用户偏移 {1}',
    'Shutter correction (V2)': '快门校准（V2）',
    'Shutter click': '触发快门',
    'Raw mode': '原始数据模式',
    'Write ε=0.95 params': '写入 ε=0.95 参数',
    'Range −20…120': '量程 −20…120',
    'Range 120…450': '量程 120…450',
    'Anchor at model level': '按模型基准对齐',
    'Auto shutter': '自动快门校准',
    'Calibrate centre…': '校准中心…',
    'Calibrate point…': '校准测温点…',
    'Reset calibration': '重置校准',
    'Clear correction': '清除快门校正',
    'Rotate ({0}°)': '旋转画面（{0}°）',
    'Disconnect': '断开',
    'Known temperature': '已知温度',
    'Measure the same spot with the Xtherm app or a thermometer and enter that value. Use a large, matte surface (a wall, a book, a mug of water) and let the camera warm up for a few minutes first. Tap the image first to calibrate a point instead of the centre.':
        '请先让热像仪预热几分钟，对准墙面、书本或水杯等较大的哑光表面，用温度计或 Xtherm 应用测出同一位置温度后填入。如需校准其他位置，先点画面选点。',
    'Calibrate': '校准',
    'Frame metadata': '帧元数据',
    'Log ({0})': '日志（{0}）',
    'No image yet': '暂无热像画面',
    'Could not render the photo': '无法生成照片',
    'No permission to save to the gallery': '没有保存到相册的权限',
    'Photo failed: {0}': '拍照失败（{0}）',
    'Recording failed: {0}': '录像失败（{0}）',
    'Recording produced no file': '录像未生成文件',
    'Saving the video failed: {0}': '视频保存失败（{0}）',
    'Live stream failed: {0}': '直播启动失败（{0}）',
    'No camera image': '暂无热像画面',
    'Not enough frames': '有效画面不足',
    'Could not fit the shading': '无法计算镜头阴影校正',
    'Lens shading corrected (up to {0} at the edges)': '镜头阴影已校正（边缘最大修正量 {0}）',
  };
}
