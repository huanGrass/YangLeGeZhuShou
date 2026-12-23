import 'dart:io';
import 'package:flutter/services.dart';
import 'dart:ui' as ui;
import 'round.dart';
import 'engine.dart';

const images = MethodChannel('dev.huangrass.tiles/images');

/// Only the problematic sample is kept. Never fall back to a later screen grab.
class FrameIssue {
  FrameIssue(this.title, this.detail, {this.frame});
  final String title, detail;
  final ScanResult? frame;

  static FrameIssue? fromAdvice(Board b) {
    final a = b.advice;
    if (a['intro'] == true) return null;
    if (a['outOfSync'] == true) {
      final count = a['missing'];
      final prior = a['previousTrayCount'];
      final choices = a['repeatChoices'] as List? ?? const [];
      return FrameIssue(
          '第 ${a["verifiedSteps"] ?? 0} 步后未能确认取牌',
          [
            if (choices.isNotEmpty)
              '有多张同图案的牌，无法确定点了哪张。'
            else if (a['awaitingColor'] == true)
              '变色牌的图案尚未稳定。'
            else if (count is int && count > 0)
              '有 $count 张明牌不在原位。'
            else
              '当前牌面与上一步对不上。',
            if (prior is int) '底槽 $prior → ${b.hand.length} 张。',
            '进度已保留。'
          ].join());
    }
    final warnings = [
      for (final k in ['issue', 'storageWarning', 'checkpointWarning'])
        if (a[k] is String && (a[k] as String).isNotEmpty) a[k] as String
    ];
    if (warnings.isNotEmpty) return FrameIssue('本局记录异常', warnings.join('。'));
    return null;
  }

  factory FrameIssue.describe(String code, Board? b) {
    final size = b == null ? '' : '${b.width} × ${b.height}，';
    final reason = switch (b?.reason) {
      'rim' => '牌的边框不完整',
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
          '$reason。已认出 ${b?.filled ?? 0} 张底槽牌。'),
      'size' => FrameIssue('画面尺寸不合适', '${size}请保持竖屏并完整显示游戏。'),
      'tray' => FrameIssue('没找到底槽', '${size}请检查游戏下方是否被遮挡或裁切。'),
      'board' =>
        FrameIssue('明牌数量异常', '${size}检测到 ${b?.found ?? 0} 张明牌，暂时无法评分。'),
      'motion' => FrameIssue('牌面一直未稳定', '牌块边缘有重叠或位置正在变化，暂时无法评分。'),
      'unknown' => FrameIssue('明牌图案无法确认', '已认出 ${b?.found ?? 0} 张明牌，另有图案无法匹配。'),
      'patterns' => FrameIssue('图案与本地图库不匹配', '如果换过图案，可在「本地图案」中重新学习。'),
      'planner' => FrameIssue('评分计算失败', '本次没有得到选牌结果，请稍后重试。'),
      'overlay' => FrameIssue('无法显示悬浮提示', '已识别牌面，但标记未能显示在游戏上。'),
      'grab' => FrameIssue('游戏窗口没有返回画面', '请检查窗口是否被最小化或停止响应。'),
      'blank' => FrameIssue('采集画面为空', '游戏窗口返回了黑屏或白屏。'),
      _ => FrameIssue('牌面识别失败', '识别模块未返回有效结果，请检查程序文件。'),
    };
  }

  FrameIssue withPixels(Board board, Uint8List? pixels) {
    if (pixels == null ||
        pixels.isEmpty ||
        pixels.length != board.width * board.height * 4) return this;
    return FrameIssue(title, detail, frame: (board: board, pixels: pixels));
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
  final png = await encodeFailure(frame);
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
