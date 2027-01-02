import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/diagnostic.dart';
import 'package:tile_snapshot/failure.dart';
import 'package:tile_snapshot/home.dart';
import 'package:tile_snapshot/main.dart';
import 'package:tile_snapshot/planner.dart';
import 'package:tile_snapshot/round.dart';

class _Projection extends MethodChannel {
  _Projection() : super('test/frames');

  Future<dynamic> Function(MethodCall)? handler;
  final requests = <(String, int)>[];
  final commands = <String>[];
  var pixels = Uint8List(320 * 590 * 4)
    ..[0] = 73
    ..[3] = 255;
  bool superseded = false;

  @override
  void setMethodCallHandler(Future<dynamic> Function(MethodCall)? callback) {
    handler = callback;
  }

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (method == 'stopLive' || method == 'startLive') {
      commands.add(method);
      return null;
    }
    requests.add((method, arguments as int));
    return superseded ? null : pixels as T;
  }

  Future<dynamic> send(String method, [Object? args]) =>
      handler!(MethodCall(method, args));

  Future<dynamic> scan(int id, {String? json}) => send('liveBoard', {
        'id': id,
        'timing': {
          'phase': 'flutter',
          'scan': 47,
          'settle': 164,
          'total': 211,
          'wait': 164,
          'scans': 1,
        },
        'w': 320,
        'h': 590,
        'json': json ??
            jsonEncode({
              'w': 320,
              'h': 590,
              'trayY': 450,
              'pitch': 32,
              'error': '',
              'hand': [1, 2],
              'cards': [
                [80, 120, 32, 1, 0]
              ],
              'observed': [
                {'face': 1, 'x': 80, 'y': 120, 'parents': []}
              ]
            }),
      });
}

class _Scoring extends Planner {
  bool returned = false;
  Map<String, dynamic> advice = {'verifiedSteps': 69, 'index': 0};
  bool fail = false;
  Completer<void>? calculating;
  @override
  Future<Uint8List?> templates() async => null;
  @override
  Future<Map<String, dynamic>> send(Board? b,
      [Map<String, dynamic> options = const {}, PlanProgress? progress]) async {
    progress?.call(PlanStage.match, null);
    returned = options['returned'] == true;
    progress?.call(PlanStage.match, 12);
    progress?.call(PlanStage.score, null);
    if (calculating != null) await calculating!.future;
    progress?.call(PlanStage.score, 86);
    if (fail) throw 'planner';
    return advice;
  }
}

void main() {
  late _Projection service;
  late _Scoring planner;
  Future<void> start(WidgetTester t) async {
    service = _Projection();
    planner = _Scoring();
    await t.pumpWidget(MaterialApp(
        home: ReviewPage(grab: null, live: service, planner: planner)));
    await service.send('liveStarted');
    await t.pump();
  }

  AssistantHome home(WidgetTester t) =>
      t.widget<AssistantHome>(find.byType(AssistantHome));

  testWidgets('P02 with a usable pick keeps Android marks and diagnostics',
      (t) async {
    await start(t);
    planner.advice = {
      'index': 0,
      'verifiedSteps': 10,
      'checkpointWarning': '本局断点未保存'
    };
    final output = await service.scan(14);
    await t.pump();
    expect(output['marks'], isNotEmpty);
    expect(output['issue'], isNull);
    expect(home(t).issue, isNull);
    expect(home(t).lastWarning, 'P02');
    expect(home(t).onInspect, isNotNull);
    expect(home(t).onDiagnostic, isNull);
    expect(service.requests, isEmpty);
    await service.send('liveStopped');
  });

  testWidgets(
      'Android saves the original projection and keeps scan coordinates',
      (t) async {
    await start(t);
    const width = 1080, height = 2400;
    final pixels = service.pixels = Uint8List(width * height * 4);
    final corners = [0, width - 1, width * (height - 1), width * height - 1];
    for (final (i, corner) in corners.indexed) {
      pixels[4 * corner] = 101 + i;
      pixels[4 * corner + 3] = 255;
    }
    final result = await service.send('liveBoard', {
      'id': 35,
      'captureWidth': width,
      'captureHeight': height,
      'w': 900,
      'h': 2000,
      'json': jsonEncode({
        'w': 900,
        'h': 2000,
        'trayY': 1642,
        'trayWidth': 843,
        'failedSlot': 1,
        'error': 'slot',
        'reason': 'rim',
        'hand': [],
        'cards': [],
      }),
    });
    expect(result['diagnostic']['slot'], [88, 1702, 120]);
    expect(service.requests, [('errorPixels', 35)]);
    await service.send('liveStopped');
    await t.pump();
    final report = Diagnostic(home(t).issue!, {}, 11);
    expect(report.facts, contains('屏幕采集 1080×2400'));
    expect(report.facts, contains('识别 900×2000'));
    final frame = report.issue.frame!;
    expect(frame.pixels, same(pixels));
    expect(frame.board.width, 900);
    expect(
        report.issue.withPixels(frame.board, Uint8List(900 * 2000 * 4)).frame,
        isNull);
    await t.runAsync(() async {
      for (final diagnostic in [false, true]) {
        final png =
            diagnostic ? await report.encode() : await encodeFailure(frame);
        final codec = await ui.instantiateImageCodec(png);
        final image = (await codec.getNextFrame()).image;
        expect(image.width, width);
        expect(image.height, diagnostic ? greaterThan(height) : equals(height));
        final data = (await image.toByteData())!;
        for (final (i, corner) in corners.indexed) {
          expect(data.getUint8(4 * corner), 101 + i);
        }
        image.dispose();
        codec.dispose();
      }
    });
  });

  testWidgets('a warning before board delivery keeps the original pixel size',
      (t) async {
    await start(t);
    final pixels = Uint8List(960 * 2133 * 4);
    await service.send('liveWarning', {
      'id': 12,
      'cause': 'timeout',
      'text': '提示更新超时',
      'w': 900,
      'h': 2000,
      'captureWidth': 960,
      'captureHeight': 2133,
      'pixels': pixels,
    });
    await t.pump();
    final frame = home(t).issue!.frame!;
    expect(frame.pixels, same(pixels));
    expect(frame.board.captureHeight, 2133);
    expect(frame.board.height, 2000);
  });

  testWidgets('P05 captures a running score and the matching parsed board',
      (t) async {
    await start(t);
    planner.calculating = Completer<void>();
    final pending = service.scan(42);
    await t.pump(const Duration(seconds: 10));
    await service.send('liveWarning', {
      'id': 42,
      'cause': 'timeout',
      'text': '提示更新超时',
      'w': 320,
      'h': 590,
      'pixels': service.pixels,
      'timing': {
        'phase': 'flutter',
        'scan': 47,
        'settle': 164,
        'flutter': 1500,
        'total': 1711,
        'wait': 10002,
        'scans': 4,
      },
    });
    await t.pump();
    final issue = home(t).issue!;
    expect(issue.code, 'P05');
    expect(issue.frame!.board.trayY, 450);
    expect(issue.frame!.pixels, same(service.pixels));
    final report = Diagnostic(issue, {}, 16);
    final facts = report.facts;
    expect(facts, contains('底槽 Y=450'));
    expect(facts, contains('累计等待 10002 ms  ·  扫描 4 次  ·  本帧 1711 ms'));
    expect(facts, contains('牌面识别 47 ms'));
    expect(facts, contains('等待稳定 164 ms'));
    expect(facts, contains('图案匹配 12 ms'));
    expect(facts, matches(RegExp(r'策略评分 \d+ ms（进行中）')));
    expect(facts, contains('悬浮绘制 未开始'));
    expect(facts, isNot(contains('识别阶段 scan')));
    await t.runAsync(() async {
      final codec = await ui.instantiateImageCodec(await report.encode());
      final png = (await codec.getNextFrame()).image;
      expect(png.width, 320);
      expect(png.height, greaterThan(590));
      expect((await png.toByteData())!.getUint8(0), service.pixels.first);
      png.dispose();
      codec.dispose();
    });
    planner.calculating!.complete();
    await pending;
    await t.pump();
    report.recordDisplay(42, {'phase': 'done', 'draw': 9, 'total': 2345});
    expect(report.facts, facts);
    expect(home(t).issue, isNull);
  });

  testWidgets(
      'a pending native scan has timing only, with no previous board or pixels',
      (t) async {
    await start(t);
    await service.scan(10);
    await service.send('liveWarning', {
      'id': 11,
      'cause': 'timeout',
      'text': '提示更新超时',
      'w': 320,
      'h': 590,
      'timing': {
        'phase': 'scan',
        'scan': 8102,
        'total': 8102,
        'wait': 10001,
        'scans': 2,
      },
    });
    await t.pump();
    final report = Diagnostic(home(t).issue!, {}, 16);
    expect(report.facts, contains('牌面识别 8102 ms（进行中）'));
    expect(report.facts, contains('等待稳定 未开始'));
    expect(report.facts, isNot(contains('底槽')));
    expect(report.issue.frame, isNull);
    expect(service.requests, isEmpty);
  });

  testWidgets(
      'P05 before delivery does not borrow tray or timing from a prior frame',
      (t) async {
    await start(t);
    await service.scan(7);
    await service.send('liveWarning', {
      'id': 8,
      'cause': 'timeout',
      'text': '提示更新超时',
      'w': 320,
      'h': 590,
      'pixels': service.pixels,
      'timing': {
        'phase': 'settle',
        'scan': 25,
        'settle': 103,
        'total': 128,
        'wait': 10000,
        'scans': 12,
      },
    });
    await t.pump();
    final report = Diagnostic(home(t).issue!, {}, 16);
    expect(report.facts, contains('等待稳定 103 ms（进行中）'));
    expect(report.facts, contains('图案匹配 未开始'));
    expect(report.facts, isNot(contains('底槽')));
    expect(report.facts, isNot(contains('识别阶段 scan')));
    expect(report.facts, isNot(contains('86 ms')));
    expect(report.issue.frame!.pixels, same(service.pixels));
  });

  testWidgets('only the first draw for this diagnostic updates display time',
      (t) async {
    await start(t);
    planner.fail = true;
    await service.scan(37);
    await t.pump();
    final report = Diagnostic(home(t).issue!, {}, 16);
    expect(report.facts, contains('策略评分 86 ms'));
    expect(report.facts, contains('确认异常帧'));
    final draw = {'phase': 'done', 'draw': 18, 'total': 1048};
    report.recordDisplay(36, draw);
    expect(report.facts, isNot(contains('绘制 18 ms')));
    report.recordDisplay(37, draw);
    report.recordDisplay(37, {...draw, 'draw': 60});
    expect(report.facts, contains('悬浮绘制 18 ms'));
    expect(report.facts, contains('本帧 1048 ms'));
    await service.send('liveDrawn', {'id': 37, 'timing': draw});
    expect(home(t).issue!.code, 'P03');
  });

  testWidgets('overlay warning includes finished scoring and pending draw',
      (t) async {
    await start(t);
    await service.scan(27);
    await service.send('liveWarning', {
      'id': 27,
      'cause': 'overlay',
      'text': '绘制异常',
      'pixels': service.pixels,
      'timing': {
        'phase': 'draw',
        'scan': 47,
        'settle': 164,
        'draw': 10001,
        'total': 10330,
        'wait': 10283,
        'scans': 1,
      },
    });
    await t.pump();
    final issue = home(t).issue!;
    expect(issue.code, 'H01');
    expect(issue.timing!.text, contains('悬浮绘制 10001 ms（进行中）'));
    expect(issue.timing!.text, contains('策略评分 86 ms'));
    expect(issue.timing!.text, contains('图案匹配 12 ms'));
  });

  testWidgets(
      'rotation invalidates in-flight advice and resumes at the saved game',
      (t) async {
    await start(t);
    await service.scan(1);
    planner.calculating = Completer<void>();
    final pending = service.scan(2);
    await t.pump();
    await service.send('liveLandscape', true);
    planner.calculating!.complete();
    expect(await pending, isNull);
    expect(await service.scan(3), isNull);
    await service.send('liveLandscape', false);
    expect(await service.scan(4), isNotNull);
    expect(planner.returned, true);
    await service.send('livePaused', true);
    await service.send('liveLandscape', true);
    await service.send('liveLandscape', false);
    expect(await service.scan(5), isNull);
    await service.send('liveStopped');
    await t.pump();
  });

  testWidgets('Android pending move uses the ten second window', (t) async {
    await start(t);
    planner.advice = {'awaitingMove': true, 'outOfSync': true};
    await service.scan(4);
    await t.pump(const Duration(milliseconds: 9999));
    expect(home(t).issue, isNull);
    await t.pump(const Duration(milliseconds: 1));
    expect(home(t).issue!.code, 'P04');
    expect(home(t).issue!.timing!.id, 4);
  });

  testWidgets('Android P04 retains the original before the service releases it',
      (t) async {
    await start(t);
    planner.advice = {
      'awaitingMove': true,
      'outOfSync': true,
      'verifiedSteps': 69
    };
    expect((await service.scan(23))['settling'], true);
    expect(service.requests, [('errorPixels', 23)]);
    await t.pump();
    expect(home(t).issue, isNull);
    final banner = await service
        .send('liveWarning', {'id': 23, 'cause': 'move', 'text': '等待核对'});
    expect(banner['label'], contains('P04'));
    await t.pump(const Duration(seconds: 4));
    await service.send('liveStopped');
    await t.pump();
    expect(home(t).issue!.frame!.pixels, same(service.pixels));
    expect(service.requests, hasLength(1));
  });

  testWidgets(
      'a superseded Android verdict and a delayed warning cannot export',
      (t) async {
    await start(t);
    planner.advice = {'awaitingMove': true, 'outOfSync': true};
    service.superseded = true;
    expect(await service.scan(7), isNull);
    service.superseded = false;
    planner.advice = {'index': 0};
    await service.scan(8);
    await service
        .send('liveWarning', {'id': 7, 'cause': 'move', 'text': '等待核对'});
    await t.pump(const Duration(seconds: 4));
    expect(home(t).issue, isNull);
    expect(service.requests, [('errorPixels', 7)]);
  });

  testWidgets('a re-score failure uses only the matching Android board',
      (t) async {
    await start(t);
    await service.scan(18);
    await t.pump();
    expect(service.requests, isEmpty);
    planner.fail = true;
    home(t).onItem!('undo');
    await t.pump();
    expect(service.requests, [('storedPixels', 18)]);
    expect(home(t).issue!.code, 'P03');
    expect(home(t).issue!.frame!.pixels, same(service.pixels));
    expect(home(t).issue!.timing!.text, contains('策略评分 86 ms'));
  });

  for (final (cause, code) in [('overlay', 'H01'), ('timeout', 'P05')]) {
    testWidgets('Android $code uses the image attached to the warning',
        (t) async {
      await start(t);
      await service.scan(18);
      await service.send('liveWarning', {
        'id': cause == 'overlay' ? 18 : 19,
        'cause': cause,
        'text': '提示未更新',
        'w': 320,
        'h': 590,
        'pixels': service.pixels,
      });
      await t.pump();
      expect(home(t).issue!.code, code);
      expect(home(t).issue!.frame!.pixels, same(service.pixels));
      expect(service.requests, isEmpty);
      await service.scan(20);
      await t.pump();
      expect(home(t).issue, isNull);
    });
  }

  testWidgets('an overlay error never strips the original diagnostic',
      (t) async {
    await start(t);
    planner.fail = true;
    await service.scan(31);
    await service
        .send('liveWarning', {'id': 31, 'cause': 'overlay', 'text': '绘制失败'});
    await t.pump();
    expect(home(t).issue!.code, 'P03');
    expect(home(t).issue!.frame!.pixels, same(service.pixels));
  });

  testWidgets('a missing or truncated projection never reuses a game frame',
      (t) async {
    await start(t);
    await service.scan(5, json: '{');
    await t.pump();
    expect(home(t).issue!.frame!.pixels, same(service.pixels));
    await service.send('liveWarning', {'cause': 'projection', 'text': '空画面'});
    await t.pump();
    expect(home(t).issue!.code, 'C02');
    expect(home(t).issue!.frame, isNull);
    await service.send('liveWarning', {
      'cause': 'noBoard',
      'text': '未识别牌面',
      'w': 320,
      'h': 590,
      'pixels': Uint8List(10),
    });
    await t.pump();
    expect(home(t).issue!.frame, isNull);
    expect(find.textContaining('诊断图只含文字'), findsOneWidget);
    expect(find.text('保存异常截图'), findsNothing);
  });

  testWidgets('only sharing warnings with a received frame offer screenshots',
      (t) async {
    await start(t);
    await service.scan(1);
    var id = 2;
    for (final (cause, code, step) in [
      ('noFrame', 'C01', '其他录屏'),
      ('projection', 'C02', '屏幕共享保护'),
      ('noBoard', 'C04', '第二关'),
      ('hiddenProjection', 'C05', '切到前台'),
      ('coveredProjection', 'C06', '屏幕共享保护'),
      ('blurredProjection', 'C07', '屏幕共享保护'),
    ]) {
      await service.send('liveWaiting');
      await service.send('liveWarning', {
        'id': id++,
        'cause': cause,
        'text': '共享自检',
        'w': 320,
        'h': 590,
        'pixels': service.pixels,
        'timing': {'phase': 'projection', 'wait': 15000, 'total': 15000},
      });
      await t.pump();
      final issue = home(t).issue!;
      expect(issue.code, code);
      expect(issue.detail, contains(step));
      if (cause == 'blurredProjection') {
        expect(issue.title, contains('疑似隐私保护'));
        expect(issue.detail, contains('重新检测'));
        expect(Diagnostic(issue, {}, null).banner, isNot(contains('slot')));
      }
      final received = cause != 'noFrame' && cause != 'hiddenProjection';
      if (received) {
        expect(issue.frame!.pixels, same(service.pixels));
        expect(issue.frame!.board.offBoard, isTrue);
        expect(find.textContaining('分享前请给个人信息打码'), findsOneWidget);
        expect(find.text('保存异常截图'), findsOneWidget);
      } else {
        expect(issue.frame, isNull);
        expect(find.text('保存异常截图'), findsNothing);
      }
      expect(find.text('保存诊断图'), findsOneWidget);
      expect(find.text('重新授权'), findsOneWidget);
      expect(home(t).stats['verifiedSteps'], 69);
      await service.scan(id++);
      await t.pump();
      expect(planner.returned, true);
      expect(home(t).issue, isNull);
      expect(find.text('重新授权'), findsNothing);
      expect(service.commands, isEmpty);
    }
  });

  testWidgets('C04 keeps the shared pixels and timing after stopping',
      (t) async {
    await start(t);
    await service.scan(1);
    await service.send('liveWaiting');
    final pixels = service.pixels;
    await service.send('liveWarning', {
      'id': 2,
      'cause': 'noBoard',
      'text': '未识别牌面',
      'w': 160,
      'h': 295,
      'captureWidth': 320,
      'captureHeight': 590,
      'pixels': pixels,
      'timing': {'phase': 'projection', 'wait': 15000, 'total': 15000},
    });
    service.pixels = Uint8List(pixels.length);
    await service.send('liveStopped');
    await t.pump();
    final report = Diagnostic(home(t).issue!, {}, null);
    expect(report.issue.frame!.pixels, same(pixels));
    expect(report.facts, contains('屏幕采集 320×590'));
    expect(report.facts, contains('15000 ms'));
    expect(report.facts, isNot(contains('底槽 Y=')));
    expect(service.requests, isEmpty);
    expect(find.text('保存诊断图'), findsOneWidget);
    await t.runAsync(() async {
      final codec = await ui.instantiateImageCodec(await report.encode());
      final image = (await codec.getNextFrame()).image;
      expect(image.width, 320);
      expect(image.height, greaterThan(590));
      expect((await image.toByteData())!.getUint8(0), 73);
      image.dispose();
      codec.dispose();
    });
  });

  testWidgets('Android theme warnings keep the shared frame without a board',
      (t) async {
    await start(t);
    await service.scan(1,
        json: jsonEncode({
          'w': 320,
          'h': 590,
          'trayY': 0,
          'error': 'board',
          'theme': 'faces',
          'offBoard': true,
          'cards': [],
          'hand': [],
        }));
    await t.pump();
    expect(home(t).issue!.code, 'T01');
    expect(home(t).issue!.frame!.pixels, same(service.pixels));
  });

  testWidgets('new consent needs a user tap and a stopped session', (t) async {
    await start(t);
    await service.send('liveWarning', {'cause': 'noFrame', 'text': '未收到画面'});
    await t.pump();
    final renew = home(t).onReauthorize!;
    renew();
    renew();
    await t.pump();
    expect(service.commands, ['stopLive']);
    await service.send('liveStopped');
    await t.pump();
    expect(service.commands, ['stopLive', 'startLive']);
    await service.send('liveStopped', '未共享屏幕，提示未启动。');
    await t.pump();
    expect(home(t).running, isFalse);
    expect(home(t).starting, isFalse);
    expect(home(t).notice, contains('未共享屏幕'));
    expect(service.commands, ['stopLive', 'startLive']);
  });
}
