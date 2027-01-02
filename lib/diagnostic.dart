import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'engine.dart';
import 'failure.dart';
import 'live_timing.dart';
import 'pattern_preview.dart' show PatternPainter;
import 'patterns.dart' show patternBytes, patternCapacity;
import 'round.dart' show Board, PatternConflict;
import 'session.dart' show items;
import 'updates.dart' show appName, appVersion;

part 'pick_comparison.dart';
part 'pattern_comparison.dart';

const _testBuild = String.fromEnvironment('TILE_TEST_LABEL');

String _buttonSummary(List<int> buttons) {
  const labels = ['移出', '撤回', '洗牌'];
  const states = {1: '亮', 0: '暗'};
  return [
    for (final (i, label) in labels.indexed)
      '$label${states[buttons[i]] ?? "未知"}',
  ].join(' · ');
}

// Store summaries only. Nothing here retains a Board, pixels, or a window ID.
class DiagnosticHistory {
  final _clock = Stopwatch()..start();
  final _events = <({int at, String text, bool progress})>[];
  int? _verifiedAt;

  void clear() {
    _events.clear();
    _verifiedAt = null;
  }

  void _add(String text, {bool progress = false}) {
    if (_events.isNotEmpty) {
      if (_events.last.text == text) return;
      if (progress && _events.last.progress) _events.removeLast();
    }
    if (_events.length == 6) _events.removeAt(0);
    _events
        .add((at: _clock.elapsedMilliseconds, text: text, progress: progress));
  }

  void waiting() {
    if (_verifiedAt != null) _add('离开牌面，等待重新识别');
  }

  void progress(int skipped, int length) {
    if (_verifiedAt != null && skipped > 0 && skipped < length) {
      _add('多步显示第 ${skipped + 1}/$length 张，待核对', progress: true);
    }
  }

  void observe(Board b) {
    final a = b.advice;
    if (a['newOpening'] == true || a['intro'] == true) {
      clear();
    }
    final steps = a['verifiedSteps'];
    if (steps is! int || a['intro'] == true) return;
    if (a['outOfSync'] == true || a['awaitingMove'] == true) {
      _add('第 $steps 步后待核对 · 底槽 ${b.hand.length}/7');
      return;
    }
    if (a['calibration'] == null) _verifiedAt = _clock.elapsedMilliseconds;
    final used = items[a['usedItem']];
    final proposed = items[a['item']];
    final recovered = a['recovered'];
    final best = b.best;
    _add([
      if (a['estimatedSteps'] case final int estimate)
        '推算第 $estimate 步（已确认 $steps 步）'
      else if (a['calibration'] == 'visible')
        '按当前牌面提示（已确认 $steps 步）'
      else
        '第 $steps 步',
      '底槽 ${b.hand.length}/7',
      if (used != null) '已用$used',
      if (recovered is int && recovered > 0) '补算 $recovered 张',
      if (proposed != null)
        '建议$proposed'
      else if (b.pickOffset > 0)
        '继续第 ${b.pickOffset + 1}/${b.groupLength} 张'
      else if (b.numbered.isNotEmpty)
        '推荐 ${b.numbered.length} 张'
      else if (best != null)
        '金框 (${best.x},${best.y})'
    ].join(' · '));
  }

  String snapshot({required bool multiStep}) {
    if (_events.isEmpty) return '';
    final now = _clock.elapsedMilliseconds;
    return [
      '最近记录 · 多步${multiStep ? "开" : "关"}',
      if (_verifiedAt case final at?) '距上次确认 ${now - at} ms',
      for (final e in _events) '${now - e.at} ms 前  ${e.text}'
    ].join('\n');
  }
}

// Freeze the counters with the failing sample. Never consult a later board,
// grab a replacement image, or include exception strings or window handles.
class Diagnostic {
  Diagnostic(this.issue, Map<String, dynamic> stats, int? patterns,
      {String? system, String? resolution, String history = ''})
      : time = DateTime.now(),
        _timing = issue.timing,
        system = system ?? (Platform.isAndroid ? 'Android' : 'Windows'),
        resolution = issue.sample == null
            ? resolution
            : '${issue.sample!.board.captureWidth}×${issue.sample!.board.captureHeight}' {
    final b = issue.sample?.board;
    if (issue.code == 'R07' && b != null && b.valid && !b.offBoard) {
      _patterns = _PatternComparison.read(b);
    }
    if (b != null &&
        b.valid &&
        !b.offBoard &&
        (issue.code == 'P01' || issue.code == 'P04')) {
      _comparison = _PickComparison.read(b.advice['comparison']);
    }
    final cloud = stats['cloudMap'];
    final steps = stats['verifiedSteps'];
    final count = patterns ?? stats['patterns'];
    final geometry = [
      if (b != null &&
          !b.offBoard &&
          b.error != 'blank' &&
          !(b.error == 'scan' &&
              (issue.code == 'P05' || issue.code == 'H01'))) ...[
        if (b.trayY > 0) '底槽 Y=${b.trayY} · 宽 ${b.trayWidth}' else '未定位底槽',
        if (b.valid)
          '底槽 ${b.hand.length} / 7 · 明牌 ${b.tiles.length}'
        else if (b.trayY > 0)
          '底槽已读 ${b.filled} / 7',
        if (b.failedSlot > 0)
          '第 ${b.failedSlot} 格 · ${b.reason}'
        else if (b.error.isNotEmpty)
          '识别阶段 ${b.error}',
      ],
      if (b != null && b.theme.isNotEmpty) '样式 ${b.theme}',
      if (b != null && !b.offBoard && b.valid && b.buttons.length == 3)
        '按钮  ${_buttonSummary(b.buttons)}',
    ];
    final progress = [
      if (_testBuild.isNotEmpty) '测试包 $_testBuild',
      if (steps is int) '上次确认第 $steps 步',
      if (count is int) '本地图案 $count / $patternCapacity',
      if (cloud is Map)
        '上次匹配${cloud["kind"] == "daily" ? "每日挑战" : "大世界"}'
      else if (steps is int)
        '未匹配云地图',
    ];
    final dimensions = [
      if (b != null && b.scaledForScan) ...[
        '屏幕采集 ${b.captureWidth}×${b.captureHeight}',
        '识别 ${b.width}×${b.height}',
      ]
    ];
    _facts = [
      dimensions,
      geometry,
      if (issue.captureFacts case final facts?) [facts],
      progress,
      if (history.isNotEmpty) [history]
    ]
        .where((group) => group.isNotEmpty)
        .map((group) => group.join('  ·  '))
        .join('\n');
  }
  final FrameIssue issue;
  final DateTime time;
  final String system;
  final String? resolution;
  late final String _facts;
  _PickComparison? _comparison;
  _PatternComparison? _patterns;
  LiveTiming? _timing;
  String get facts => [
        if (_facts.isNotEmpty) _facts,
        if (_comparison case final comparison?) comparison.summary,
        if (_patterns case final patterns?) patterns.summary,
        if (_timing != null) _timing!.text,
      ].join('\n');

  // Safe to retain across a return to the board. No captured pixels, file
  // paths, process IDs or user-provided window titles belong here.
  String get description => [
        '$appName $appVersion · $system${resolution == null ? "" : " · $resolution"}',
        time.toString().split('.').first,
        '${issue.code} · ${issue.title}',
        if (issue.code != 'P02') issue.detail,
        facts,
      ].where((line) => line.isNotEmpty).join('\n');

  void recordDisplay(int id, Map timing) {
    if (_timing?.id != id ||
        _timing?.phase == 'done' ||
        issue.code == 'P05' ||
        issue.code == 'H01') return;
    _timing = _timing!.withDisplay(timing);
  }

  final elapsed = Stopwatch()..start();

  Map<String, dynamic> get banner {
    final b = issue.sample?.board;
    final label = [issue.code, appVersion, if (resolution != null) resolution!]
        .join(' · ');
    return {
      'heading': issue.title,
      'action': issue.action.isEmpty ? issue.detail : issue.action,
      'label': label,
      if (b != null &&
          issue.code == 'R04' &&
          b.failedSlot >= 1 &&
          b.failedSlot <= 7 &&
          b.trayWidth > 0 &&
          b.trayY > 0)
        'slot': [
          b.left +
              (b.playWidth - b.trayWidth) ~/ 2 +
              ((b.failedSlot - .5) * b.trayWidth / 7).floor(),
          b.trayY + b.trayWidth ~/ 14,
          b.trayWidth ~/ 7,
        ],
    };
  }

  Future<Uint8List> encode() async {
    final frame = issue.frame;
    final age = elapsed.elapsed.inSeconds;
    final original = frame == null ? null : await render(frame);
    try {
      final width = original?.width ?? 900;
      final offset = original?.height ?? 0;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      if (original != null) canvas.drawImage(original, Offset.zero, Paint());
      // Append the panel, never rescale or annotate the source pixels.
      final scale = width / 900;
      canvas.translate(0, offset.toDouble());
      canvas.scale(scale);
      final lines = <TextPainter>[];
      void line(String text, double size, Color color, {bool bold = false}) {
        if (text.isEmpty) return;
        lines.add(_text(text, size, color, bold: bold)..layout(maxWidth: 824));
      }

      line(
          [
            '$appName  $appVersion',
            system,
            if (resolution != null && issue.sample?.board.scaledForScan != true)
              resolution!,
          ].join('    ·    '),
          28,
          _mint);
      line('${issue.code}   ${issue.title}', 40, _amber, bold: true);
      line(issue.detail, 32, const Color(0xffffffff));
      if (issue.action.isNotEmpty &&
          issue.code.startsWith('R') &&
          !issue.detail.contains(issue.action)) {
        line(issue.action, 30, _amber);
      }
      line(_facts, 28, _mint);
      final comparison = _comparison;
      if (comparison != null) {
        line(comparison.summary, 28, _amber, bold: true);
      }
      final patterns = _patterns;
      if (patterns != null) line(patterns.summary, 28, _amber, bold: true);
      final diagramAfter = lines.length;
      if (_timing case final timing?) {
        line(timing.summary, 28, const Color(0xffffffff), bold: true);
        line(timing.details, 28, _mint);
      }
      line(
          '${time.toString().split(".").first} 确认    ·    ${_timing == null ? "已观察" : "告警后观察"} $age 秒${frame == null ? "    ·    无可导出画面" : ""}',
          25,
          _mint);
      final height = (lines.fold<double>(
                  56 + (comparison?.height ?? 0) + (patterns?.height ?? 0),
                  (sum, t) => sum + t.height + 15) *
              scale)
          .ceil();
      canvas.drawRect(
          Rect.fromLTWH(0, 0, 900, height / scale), Paint()..color = _dark);
      var y = 30.0;
      for (final (i, line) in lines.indexed) {
        line.paint(canvas, Offset(38, y));
        y += line.height + 15;
        line.dispose();
        if (i + 1 == diagramAfter && comparison != null) {
          comparison.paint(canvas, y);
          y += comparison.height;
        }
        if (i + 1 == diagramAfter && patterns != null) {
          patterns.paint(canvas, y);
          y += patterns.height;
        }
      }
      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(width, offset + height);
        try {
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          if (data == null) throw StateError('PNG');
          return Uint8List.sublistView(data);
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
      }
    } finally {
      original?.dispose();
    }
  }
}

const _dark = Color(0xff102f2b),
    _amber = Color(0xffffd472),
    _mint = Color(0xffbce9d6);
TextPainter _text(String value, double size, Color color,
        {bool bold = false}) =>
    TextPainter(
        text: TextSpan(
            text: value,
            style: TextStyle(
                fontSize: size,
                color: color,
                height: 1.25,
                fontFamily: Platform.isWindows ? 'Microsoft YaHei UI' : null,
                fontWeight: bold ? FontWeight.bold : FontWeight.normal)),
        textDirection: TextDirection.ltr);

// Restrict the two text lines to the header above the native tile search.
void paintDiagnostic(Canvas canvas, Size size, Diagnostic report) {
  final data = report.banner;
  final w = size.width;
  final unit = math.min(w * .038, size.height * .032);
  final rect = Rect.fromLTWH(w * .025, unit * .12, w * .95, unit * 2.85);
  canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(unit * .42)),
      Paint()..color = _dark);
  void label(
      String text, double x, double y, double font, double room, Color color,
      {bool bold = false}) {
    final p = _text(text, font, color, bold: bold)..layout();
    final k = math.min(1.0, room / p.width);
    canvas.save();
    canvas.translate(x, y - p.height * k / 2);
    canvas.scale(k);
    p.paint(canvas, Offset.zero);
    canvas.restore();
    p.dispose();
  }

  label(data['heading'], w * .05, unit * .89, unit, w * .55, _amber,
      bold: true);
  label(data['label'], w * .62, unit * .89, unit * .68, w * .33, _mint);
  label(data['action'], w * .05, unit * 2.16, unit * .9, w * .9,
      const Color(0xffffffff));
  final slot = data['slot'] as List<int>?;
  if (slot == null || slot[2] < 1) return;
  final d = slot[2].toDouble();
  final box = Rect.fromCenter(
      center: Offset(slot[0].toDouble(), slot[1].toDouble()),
      width: d * .98,
      height: d * .98);
  final paint = Paint()
    ..color = const Color(0xffff4747)
    ..style = PaintingStyle.stroke
    ..strokeWidth = d * .062;
  final path = Path()
    ..addRRect(RRect.fromRectAndRadius(box, Radius.circular(d * .14)));
  for (final metric in path.computeMetrics()) {
    for (double i = 0; i < metric.length; i += d * .25) {
      canvas.drawPath(metric.extractPath(i, i + d * .16), paint);
    }
  }
}
