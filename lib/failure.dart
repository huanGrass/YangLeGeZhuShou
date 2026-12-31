import 'dart:io';
import 'package:flutter/services.dart';
import 'dart:ui' as ui;
import 'round.dart';
import 'engine.dart';
import 'live_timing.dart';

const images = MethodChannel('dev.huangrass.tiles/images');

/// Only the problematic sample is kept. Never fall back to a later screen grab.
class FrameIssue {
  FrameIssue(this.title, this.detail,
      {this.code = 'R00',
      this.action = '',
      this.sample,
      this.timing,
      this.captureFacts});
  final String title, detail, code, action;
  final String? captureFacts;
  final ScanResult? sample;
  final LiveTiming? timing;
  FrameIssue withTiming(LiveTiming value) => FrameIssue(title, detail,
      code: code,
      action: action,
      sample: sample,
      timing: value,
      captureFacts: captureFacts);

  static FrameIssue fromCapture(WindowCaptureFailure failure) {
    if (failure.possiblePermissionIssue) {
      return FrameIssue(
          '游戏窗口权限高于助手', '游戏以管理员权限运行，助手是普通权限，可能影响取图。请先用普通权限重启游戏，或以管理员身份运行助手。',
          code: 'C03', action: '请先用普通权限重启游戏', captureFacts: failure.facts);
    }
    if (failure.stage == CaptureStage.hung) {
      return FrameIssue('游戏窗口暂时没有响应', '请等游戏恢复响应后重试。',
          code: 'C01', captureFacts: failure.facts);
    }
    final issue = FrameIssue.describe(
        failure.stage == CaptureStage.blank ? 'blank' : 'grab', null);
    return FrameIssue(issue.title, issue.detail,
        code: issue.code, action: issue.action, captureFacts: failure.facts);
  }

  ScanResult? get frame => sample?.pixels == null ? null : sample;
  static const _waitNote = '已保留上次确认的进度。请停手等自动核对。仍未恢复时，请先保存诊断图，再在游戏中重开。';
  static const _waitAction = '先停手等核对，仍未恢复请保存诊断图后在游戏中重开';

  static bool awaitingPick(Board b) =>
      b.advice['awaitingMove'] == true && b.advice['outOfSync'] == true;

  static FrameIssue? fromAdvice(Board b) {
    final a = b.advice;
    if (a['intro'] == true || a['awaitingMove'] == true) return null;
    if (a['outOfSync'] == true) {
      final count = a['missing'];
      final prior = a['previousTrayCount'];
      return FrameIssue(
          '第 ${a["verifiedSteps"] ?? 0} 步后未能确认取牌',
          [
            if (a['awaitingColor'] == true)
              '变色牌的图案尚未稳定。'
            else if (count is int && count > 0)
              '有 $count 张明牌不在原位。'
            else
              '当前牌面与上一步对不上。',
            if (prior is int) '底槽 $prior → ${b.hand.length} 张。',
            _waitNote,
          ].join(),
          code: 'P01',
          action: a['awaitingColor'] == true ? '请等变色动画结束' : _waitAction);
    }
    final warnings = [
      for (final k in ['issue', 'storageWarning', 'checkpointWarning'])
        if (a[k] is String && (a[k] as String).isNotEmpty) a[k] as String
    ];
    if (warnings.isNotEmpty)
      return FrameIssue('本局记录异常', warnings.join('。'),
          code: 'P02', action: warnings.first);
    return null;
  }

  factory FrameIssue.describe(String code, Board? b) {
    final size = b == null ? '' : '${b.width} × ${b.height}，';
    if (b != null && b.theme.isNotEmpty && b.error == code) {
      final part = switch (b.theme) {
        'floor' => '多个底槽空格的颜色',
        'faces' => '多张牌的底色',
        _ => '底槽边框颜色'
      };
      return FrameIssue('疑似使用了非经典主题', '$part与已支持的样式不符。请切回「经典主题」，无需清除本地图案。',
          code: 'T01', action: '$part不符，请切回「经典主题」');
    }
    final reason = switch (b?.reason) {
      'rim' => '无法判断这一格是否有牌',
      'gap' => '前面有空格，这一格却检测到牌',
      'icon' => '图案无法匹配',
      'triple' => '同一图案出现三次，可能还没消除',
      _ => '无法确定这一格的图案',
    };
    return switch (code) {
      'slot' => FrameIssue(
          b != null && b.failedSlot > 0
              ? '底槽第 ${b.failedSlot} 格识别失败'
              : '底槽识别失败',
          '$reason。已认出 ${b?.filled ?? 0} 张底槽牌。',
          code: 'R04',
          action: switch (b?.reason) {
            'rim' => '请等底槽稳定，确认整条底槽清晰可见',
            'gap' => '前方有空格，请检查底槽是否被遮挡',
            'triple' => '同图案出现三次，请等消除结束',
            _ => '图案无法确认，请检查底槽是否被遮挡'
          }),
      'size' => FrameIssue('画面尺寸不合适', '${size}请保持竖屏并完整显示游戏。',
          code: 'R01', action: '请竖屏完整显示游戏'),
      'tray' => FrameIssue('没找到底槽', '${size}请检查游戏下方是否被遮挡或裁切。',
          code: 'R02', action: '检查下方遮挡或裁切，换过主题请切回经典'),
      'board' => FrameIssue('明牌数量异常', '${size}检测到 ${b?.found ?? 0} 张明牌，暂时无法评分。',
          code: 'R03', action: '检测到 ${b?.found ?? 0} 张，请检查遮挡和主题'),
      'motion' when b?.valid == true => FrameIssue(
          '等待变色结束', '变色牌上的图案疑似仍在缩放，暂不录入。',
          code: 'R05', action: '请等图案稳定后再取牌'),
      'motion' => FrameIssue('牌面一直未稳定', '牌块边缘有重叠或位置正在变化，暂时无法评分。',
          code: 'R05', action: '请先停止取牌，等动画结束'),
      'unknown' => FrameIssue('明牌图案无法确认', '已认出 ${b?.found ?? 0} 张明牌，另有图案无法匹配。',
          code: 'R06', action: '已识别 ${b?.found ?? 0} 张，请检查遮挡或变色动画'),
      'patterns' => FrameIssue(
          '图案与本地图库不匹配', '请移开遮挡牌面的浮窗，确认已用经典主题。可保存诊断图对照本地图案，检查是否有残缺或重复。',
          code: 'R07', action: '请检查遮挡和主题，保存诊断图对照图库'),
      'planner' => FrameIssue('评分计算失败', '本次没有得到选牌结果，请稍后重试。',
          code: 'P03', action: '未得到选牌结果，请稍后重试'),
      'overlay' => FrameIssue('无法显示悬浮提示', '已识别牌面，但标记未能显示在游戏上。',
          code: 'H01', action: '请检查悬浮窗权限'),
      'timeout' => FrameIssue('提示更新超时', '等待提示更新已满 10 秒，请暂停后继续识别。',
          code: 'P05', action: '请暂停后继续识别'),
      'grab' => FrameIssue('游戏窗口没有返回画面', '请检查窗口是否被最小化或停止响应。', code: 'C01'),
      'blank' => FrameIssue('采集画面为空', '游戏窗口返回了黑屏或白屏。',
          code: 'C02', action: '请检查游戏窗口是否正常显示'),
      'projection' => FrameIssue('共享画面为空',
          '如果手机上能看到游戏，请在系统设置中搜索「屏幕共享保护」，检查微信或抖音是否受保护。确认共享整个屏幕后，切回游戏重试。',
          code: 'C02', action: '若游戏可见，请检查「屏幕共享保护」和共享范围'),
      'noFrame' => FrameIssue('尚未收到共享画面', '请结束其他录屏或投屏，点「重新授权」，选择共享整个屏幕，再切回游戏。',
          code: 'C01', action: '请重新授权共享整个屏幕'),
      'noBoard' => FrameIssue('已收到画面，未识别到牌面',
          '请进入第二关并收起弹窗。若牌面已经可见，请确认共享整个屏幕，检查「屏幕共享保护」和游戏主题，再点悬浮球里的「重新检测」。',
          code: 'C04', action: '已进第二关请检查共享范围、屏幕共享保护和主题'),
      'hiddenProjection' => FrameIssue(
          '共享内容不可见', '请把游戏切到前台，退出分屏或小窗。内容可见后会自动继续。若共享了其他应用，请重新授权共享整个屏幕。',
          code: 'C05', action: '请切回游戏，或重新授权共享整个屏幕'),
      'coveredProjection' => FrameIssue('共享画面中部大面积纯色',
          '请先收起弹窗。如果能看到完整牌面，请在系统设置中搜索「屏幕共享保护」，检查微信或抖音是否受保护，再确认共享整个屏幕。受保护的内容可能无法共享。',
          code: 'C06', action: '请收起弹窗，检查屏幕共享保护和共享范围'),
      'blurredProjection' => FrameIssue('共享画面模糊，疑似隐私保护',
          '如果手机上的牌面清晰，请在系统设置中搜索「屏幕共享保护」或「隐私保护」，检查微信或抖音是否受保护。确认共享整个屏幕后，点悬浮球里的「重新检测」。',
          code: 'C07', action: '请检查「屏幕共享保护」和共享范围'),
      'move' => FrameIssue(
          '还不能确定取走了哪张牌',
          [
            if (b?.advice['previousTrayCount'] case final int prior)
              '底槽 $prior → ${b!.hand.length} 张。',
            _waitNote
          ].join(),
          code: 'P04',
          action: _waitAction),
      _ => FrameIssue('牌面识别失败', '识别模块未返回有效结果，请检查程序文件。', action: '请重新启动助手'),
    };
  }

  FrameIssue withPixels(Board board, Uint8List? pixels,
      {LiveTiming? timing, bool sharedScreen = false}) {
    if ((!sharedScreen && (board.offBoard || board.error == 'blank')) ||
        pixels == null ||
        pixels.isEmpty ||
        board.captureWidth <= 0 ||
        board.captureHeight <= 0 ||
        pixels.length != board.captureWidth * board.captureHeight * 4) {
      pixels = null;
    }
    return FrameIssue(title, detail,
        code: code,
        action: action,
        captureFacts: captureFacts,
        sample: (board: board, pixels: pixels),
        timing: timing ?? this.timing);
  }
}

Future<Uint8List> encodeFailure(ScanResult frame) async {
  final image = await render(frame);
  try {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) throw StateError('PNG');
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } finally {
    image.dispose();
  }
}

Future<String?> saveFailure(ScanResult frame, {Directory? folder}) async {
  return savePng(await encodeFailure(frame), folder: folder);
}

Future<String?> savePng(Uint8List png, {Directory? folder}) async {
  final name = 'tile-${DateTime.now().millisecondsSinceEpoch}.png';
  if (Platform.isAndroid && folder == null) {
    return images
        .invokeMethod<String>('saveImage', {'name': name, 'bytes': png});
  }
  final dir = folder ??
      Directory('${File(Platform.resolvedExecutable).parent.path}/screenshots');
  await dir.create(recursive: true);
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(png, flush: true);
  return '工具目录下的 screenshots 文件夹';
}
