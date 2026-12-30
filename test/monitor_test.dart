import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/diagnostic.dart';
import 'package:tile_snapshot/engine.dart';
import 'package:tile_snapshot/failure.dart';
import 'package:tile_snapshot/frame_stability.dart';
import 'package:tile_snapshot/game_window.dart';
import 'package:tile_snapshot/main.dart';
import 'package:tile_snapshot/home.dart';
import 'package:tile_snapshot/round.dart';

ScanResult sample(String error,
        {int red = 0,
        bool noPixels = false,
        bool offBoard = false,
        int slot = 3,
        int client = 0,
        int ownerPid = 0}) =>
    (
      board: Board({
        'w': 320,
        'h': 590,
        'trayY': 451,
        'trayWidth': 270,
        'failedSlot': error == 'slot' ? slot : 0,
        'reason': 'rim',
        'filled': 2,
        'error': error,
        'offBoard': offBoard,
        'cards': error.isEmpty
            ? [
                [50, 160, 34, 1, 70],
                [80, 230, 34, 2, 27]
              ]
            : [],
        'hand': <int>[1, 2],
        'order': [0]
      }, client: client, ownerPid: ownerPid),
      pixels: noPixels
          ? null
          : (Uint8List(320 * 590 * 4)
            ..[0] = red
            ..[3] = 255)
    );

Future<void> tick(WidgetTester t, [int n = 1]) async {
  for (int i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 365));
  }
}

void main() {
  const key = (handle: 4141414, pid: 12345678);
  const normal = ProcessAccess(8192, 0, 0);
  const admin = ProcessAccess(12288, 1, 0);
  const unknown = ProcessAccess(-1, -1, 5);
  const mismatch = WindowAccess(normal, admin);
  const denial = WindowCaptureFailure(key, mismatch, CaptureStage.print,
      first: 5, retry: 0);

  test('C03 requires both a confirmed difference and a relevant failure', () {
    for (final pair in [
      const WindowAccess(normal, normal),
      const WindowAccess(admin, admin),
      const WindowAccess(admin, normal),
      const WindowAccess(unknown, admin),
      const WindowAccess(normal, unknown),
      const WindowAccess(normal, ProcessAccess(8192, 1, 0)),
      const WindowAccess(normal, ProcessAccess(12288, 0, 0))
    ]) {
      final issue = FrameIssue.fromCapture(WindowCaptureFailure(
          key, pair, CaptureStage.print,
          first: 5, retry: 5));
      expect(issue.code, 'C01');
      expect(issue.detail, isNot(contains('管理员')));
      if (!pair.assistant.known || !pair.game.known) {
        expect(issue.captureFacts, contains('查询失败（Win32 5）'));
      }
      expect(
          FrameIssue.fromCapture(
                  WindowCaptureFailure(key, pair, CaptureStage.blank))
              .code,
          'C02');
    }
    for (final stage in CaptureStage.values) {
      final issue =
          FrameIssue.fromCapture(WindowCaptureFailure(key, mismatch, stage));
      expect(
          issue.code,
          [CaptureStage.print, CaptureStage.blank].contains(stage)
              ? 'C03'
              : 'C01');
    }
    expect(
        FrameIssue.fromCapture(const WindowCaptureFailure(
                key, mismatch, CaptureStage.bounds,
                error: 5))
            .code,
        'C03');
  });

  test('capture details cross the worker boundary and omit window identifiers',
      () async {
    await expectLater(Isolate.run<void>(() => throw denial),
        throwsA(isA<WindowCaptureFailure>()));
    final issue = FrameIssue.fromCapture(const WindowCaptureFailure(
            key, mismatch, CaptureStage.blank,
            first: -3, retry: -3))
        .withPixels(sample('blank').board, Uint8List(320 * 590 * 4));
    expect(issue.frame, isNull);
    final text = Diagnostic(issue, {}, null).description;
    expect(text, contains('C03'));
    expect(text, contains('PrintWindow 重试画面为空'));
    expect(text, isNot(contains('${key.pid}')));
    expect(text, isNot(contains('${key.handle}')));
  });

  testWidgets(
      'only sustained capture failures alert and recovery retains the record',
      (t) async {
    bool failed = true;
    await t.pumpWidget(TileApp(grab: (_, last) async {
      if (failed) throw denial;
      return sample('',
          noPixels: last != null, client: key.handle, ownerPid: key.pid);
    }));
    await t.tap(find.text('启动提示'));
    await t.pump();
    await tick(t, 2);
    expect(find.text('C03'), findsNothing);
    await tick(t, 2);
    expect(find.text('C03'), findsOneWidget);
    expect(find.text('游戏窗口权限高于助手'), findsOneWidget);
    expect(find.text('保存异常截图'), findsNothing);
    failed = false;
    await tick(t, 3);
    expect(t.widget<AssistantHome>(find.byType(AssistantHome)).issue, isNull);
    expect(find.text('最近一次异常 · C03'), findsOneWidget);
    await t.tap(find.text('停止提示'));
    await t.pump();
    await t.tap(find.text('查看记录'));
    await t.pumpAndSettle();
    final text = t.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(text, contains('助手权限 未提升（中，RID 8192）'));
    expect(text, contains('游戏权限 已提升（高，RID 12288）'));
    expect(text, contains('PrintWindow 首次失败，Win32 5'));
    expect(text, contains('PrintWindow 重试失败，未提供错误码'));
    expect(text, isNot(contains('${key.pid}')));
    expect(text, isNot(contains('${key.handle}')));
  });

  testWidgets('denial and blank frames accumulate only for the same owner',
      (t) async {
    var target = key;
    var reads = 0;
    await t.pumpWidget(TileApp(grab: (_, __) async {
      if (++reads % 2 == 1) {
        throw WindowCaptureFailure(target, mismatch, CaptureStage.print,
            first: 5, retry: 5);
      }
      throw WindowCaptureFailure(target, mismatch, CaptureStage.blank,
          first: -3,
          retry: -3,
          blankBoard: sample('blank',
                  client: target.handle, ownerPid: target.pid, noPixels: true)
              .board);
    }));
    await t.tap(find.text('启动提示'));
    await t.pump();
    await tick(t, 2);
    target = (handle: key.handle, pid: key.pid + 1);
    await tick(t, 3);
    expect(find.text('C03'), findsNothing);
    await tick(t);
    expect(find.text('C03'), findsOneWidget);
    await tick(t);
    expect(find.text('C03'), findsOneWidget);
    expect(find.text('保存异常截图'), findsNothing);
    target = key;
    await tick(t);
    expect(find.text('C03'), findsNothing);
    expect(find.text('查看记录'), findsNothing);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });

  test('held frames compare the same client, error details and actual pixels',
      () {
    final gate = FrameStability();
    void read(ScanResult f) => gate.observe(f.board.error, f.board, f.pixels);
    final original = sample('slot');
    for (int i = 0; i < 3; i++) {
      read(original);
      expect(gate.readyForIssue, false);
    }
    read(sample('slot', slot: 4));
    read(original);
    read(sample('slot', client: 11));
    read(original);
    expect(gate.readyForIssue, false);
    for (int i = 0; i < 3; i++) {
      read(original);
    }
    expect(gate.readyForIssue, true);
    expect(gate.matchesSavedFailure(original.board, original.pixels!), true);
    expect(
        gate.matchesSavedFailure(
            sample('slot', client: 11).board, original.pixels!),
        false);
    final changed = sample('slot');
    changed.pixels!.fillRange(4 * 320 * 450, 4 * 320 * 480, 255);
    expect(gate.matchesSavedFailure(changed.board, changed.pixels!), false);
    read(changed);
    expect(gate.readyForIssue, false);
  });

  testWidgets(
      'animation and mixed errors never accumulate into a visible alert',
      (t) async {
    int number = 0;
    bool moving = true;
    const errors = [
      'slot',
      'unknown',
      'tray',
      'patterns',
      'motion',
      'board',
      'blank',
      'size'
    ];
    await t.pumpWidget(TileApp(grab: (_, last) async {
      if (!moving) return sample('', noPixels: last != null);
      final i = number++;
      final frame = sample(i < errors.length ? errors[i] : 'slot');
      // Even a long animation can report exactly the same failed slot.
      final start = (i.isEven ? 200 : 446) * 320 * 4;
      frame.pixels!.fillRange(start, start + 320 * 4 * 24, 220);
      return frame;
    }));
    await t.tap(find.text('启动提示'));
    await t.pump();
    for (int i = 0; i < 18; i++) {
      await tick(t);
      expect(t.widget<AssistantHome>(find.byType(AssistantHome)).issue, isNull);
      expect(find.text('保存异常截图'), findsNothing);
    }
    moving = false;
    await tick(t);
    expect(t.widget<AssistantHome>(find.byType(AssistantHome)).onItem, isNull);
    await tick(t);
    expect(
        t.widget<AssistantHome>(find.byType(AssistantHome)).onItem, isNotNull);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });

  testWidgets('a temporary sync mismatch cannot show recovery buttons',
      (t) async {
    bool mismatch = true;
    await t.pumpWidget(TileApp(grab: (_, last) async {
      final f = sample('', noPixels: last != null, client: 11);
      if (mismatch) {
        f.board.apply({'outOfSync': true, 'verifiedSteps': 9});
      } else {
        // A new picture on the same client may initially report the very
        // same tile coordinates. It must still cancel pending recovery.
        f.pixels?.fillRange(4 * 320 * 210, 4 * 320 * 235, 240);
      }
      return f;
    }));
    await t.tap(find.text('启动提示'));
    await t.pump();
    await tick(t, 2);
    expect(find.textContaining('未能确认取牌'), findsNothing);
    expect(find.text('接着本局'), findsNothing);
    mismatch = false;
    await tick(t, 2);
    expect(find.textContaining('未能确认取牌'), findsNothing);
    expect(
        t.widget<AssistantHome>(find.byType(AssistantHome)).onItem, isNotNull);
    await t.tap(find.text('停止提示'));
    await t.pump();
    mismatch = true;
    await t.tap(find.text('启动提示'));
    await t.pump();
    await tick(t, 3);
    expect(find.textContaining('第 9 步后未能确认取牌'), findsOneWidget);
    expect(find.text('接着本局'), findsNothing);
    expect(find.textContaining('按新局评分'), findsNothing);
    expect(find.textContaining('在游戏中重开'), findsOneWidget);
    expect(find.text('保存诊断图'), findsOneWidget);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });

  testWidgets('a recovered warning leaves only a text record for this session',
      (t) async {
    final clipboard = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData')
        clipboard.add(call.arguments['text']);
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    bool left = false;
    await t.pumpWidget(TileApp(grab: (_, last) async {
      if (left) return sample('board', offBoard: true, noPixels: true);
      final f = sample('', noPixels: last != null);
      f.board.apply({'outOfSync': true, 'verifiedSteps': 37});
      return f;
    }));
    await t.tap(find.text('启动提示'));
    await tick(t, 5);
    expect(find.text('P01'), findsOneWidget);
    expect(find.text('查看记录'), findsOneWidget);
    left = true;
    await tick(t, 2);
    expect(find.text('保存诊断图'), findsNothing);
    expect(find.text('最近一次异常 · P01'), findsOneWidget);
    await t.tap(find.text('停止提示'));
    await t.pump();
    await t.tap(find.text('查看记录'));
    await t.pumpAndSettle();
    final record = t.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(record, contains('第 37 步'));
    expect(record, contains('P01'));
    expect(record, isNot(contains('client')));
    expect(clipboard, isEmpty);
    await t.tap(find.text('复制文字'));
    await t.pumpAndSettle();
    expect(clipboard, [record]);
    await t.tap(find.text('启动提示'));
    await tick(t);
    expect(find.text('查看记录'), findsNothing);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });

  testWidgets('a different capture window cannot inherit a diagnosis',
      (t) async {
    var client = 42;
    await t.pumpWidget(TileApp(grab: (_, last) async {
      if (client != 42)
        return sample('board', offBoard: true, client: client, noPixels: true);
      final f = sample('', client: client, noPixels: last != null);
      f.board.apply({'outOfSync': true, 'verifiedSteps': 31});
      return f;
    }));
    await t.tap(find.text('启动提示'));
    await tick(t, 5);
    expect(find.text('查看记录'), findsOneWidget);
    client = 51;
    await tick(t, 3);
    expect(find.text('查看记录'), findsNothing);
    expect(find.textContaining('最近一次异常'), findsNothing);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });

  testWidgets('a settling stack waits without warnings or manual selection',
      (t) async {
    var moved = false;
    await t.pumpWidget(TileApp(grab: (_, last) async {
      final f = sample('', noPixels: last != null && !moved);
      if (moved) {
        f.board.apply({'verifiedSteps': 43, 'index': 0});
      } else {
        f.board.apply(
            {'outOfSync': true, 'awaitingMove': true, 'verifiedSteps': 42});
      }
      return f;
    }));
    await t.tap(find.text('启动提示'));
    await tick(t, 5);
    AssistantHome home() => t.widget<AssistantHome>(find.byType(AssistantHome));
    expect(home().issue, isNull);
    expect(home().onNewRound, isNull);
    expect(home().notice, contains('等待牌面稳定'));
    expect(home().stats['verifiedSteps'], 42);
    moved = true;
    await tick(t, 2);
    expect(home().stats['verifiedSteps'], 42);
    await tick(t);
    expect(home().stats['verifiedSteps'], 43);
    expect(home().issue, isNull);
    await t.pump(const Duration(seconds: 4));
    expect(find.text('接着本局'), findsNothing);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });

  testWidgets('a static ambiguous pick preserves diagnostics until verified',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(340, 510);
    addTearDown(t.view.reset);
    Uint8List? original;
    var verified = false;
    await t.pumpWidget(TileApp(grab: (_, last) async {
      if (verified) {
        final next = sample('');
        next.board.apply({'verifiedSteps': 43, 'index': 0});
        return next;
      }
      final f = sample('', noPixels: last != null);
      if (f.pixels != null) original = f.pixels;
      f.board.apply({
        'outOfSync': true,
        'awaitingMove': true,
        'verifiedSteps': 42,
        'previousTrayCount': 4
      });
      return f;
    }));
    await t.tap(find.text('启动提示'));
    await t.pump();
    await tick(t);
    await t.pump(const Duration(milliseconds: 2900));
    expect(find.text('接着本局'), findsNothing);
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('接着本局'), findsNothing);
    expect(find.textContaining('按新局评分'), findsNothing);
    expect(find.text('保存异常截图'), findsOneWidget);
    final issue = t.widget<AssistantHome>(find.byType(AssistantHome)).issue!;
    expect(issue.code, 'P04');
    expect(issue.detail, contains('4 → 2'));
    expect(issue.detail, contains('自动核对'));
    expect(issue.action, contains('在游戏中重开'));
    expect(issue.frame!.pixels, same(original));
    expect(
        t
            .widget<AssistantHome>(find.byType(AssistantHome))
            .stats['verifiedSteps'],
        42);
    verified = true;
    await tick(t, 4);
    expect(
        t
            .widget<AssistantHome>(find.byType(AssistantHome))
            .stats['verifiedSteps'],
        43);
    expect(find.text('接着本局'), findsNothing);
    expect(find.text('保存异常截图'), findsNothing);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });

  testWidgets('waiting for a confirmed lightning payout is not a missing pick',
      (t) async {
    await t.pumpWidget(TileApp(grab: (_, last) async {
      final f = sample('', noPixels: last != null);
      f.board.apply({'awaitingMove': true, 'verifiedSteps': 42});
      return f;
    }));
    await t.tap(find.text('启动提示'));
    await tick(t, 12);
    expect(t.widget<AssistantHome>(find.byType(AssistantHome)).issue, isNull);
    expect(t.widget<AssistantHome>(find.byType(AssistantHome)).notice,
        contains('等待闪电奖励结算'));
    expect(find.text('接着本局'), findsNothing);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });

  testWidgets('a genuine late join is still identified', (t) async {
    await t.pumpWidget(TileApp(grab: (_, last) async {
      final f = sample('');
      f.board.apply({
        'learning': false,
        'verifiedSteps': 184,
      });
      return f;
    }));
    await t.tap(find.text('启动提示'));
    await tick(t, 2);
    expect(find.text('接入后 184 步'), findsOneWidget);
    expect(find.textContaining('中途接入'), findsOneWidget);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });

  testWidgets('stop cancels a pending warning but keeps a published report',
      (t) async {
    await t.pumpWidget(TileApp(grab: (_, last) async {
      final f = sample('', noPixels: last != null);
      f.board.apply({'outOfSync': true, 'awaitingMove': true});
      return f;
    }));
    await t.tap(find.text('启动提示'));
    await tick(t, 5);
    await t.tap(find.text('停止提示'));
    await t.pump();
    await tick(t, 10);
    expect(find.text('P04'), findsNothing);
    await t.tap(find.text('启动提示'));
    await tick(t, 7);
    expect(find.text('P04'), findsNothing);
    await tick(t, 6);
    expect(find.text('P04'), findsOneWidget);
    expect(find.text('接着本局'), findsNothing);
    await t.tap(find.text('停止提示'));
    await t.pump();
    expect(find.text('P04'), findsOneWidget);
    expect(find.text('保存诊断图'), findsOneWidget);
    await t.tap(find.text('启动提示'));
    await t.pump();
    expect(find.text('P04'), findsNothing);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });

  for (final code in ['P01', 'P02', 'P04']) {
    testWidgets('$code PNG keeps the triggering frame through blur and stop',
        (t) async {
      var grabs = 0;
      var away = false;
      await t.pumpWidget(TileApp(grab: (_, last) async {
        if (away) throw 'focus';
        final f = sample('', red: ++grabs, noPixels: last != null);
        f.board.apply({
          'verifiedSteps': 69,
          if (code == 'P02') 'issue': '记录失败' else 'outOfSync': true,
          if (code == 'P04') 'awaitingMove': true,
        });
        return f;
      }));
      await t.tap(find.text('启动提示'));
      await t.pump();
      await tick(t, 12);
      final home = t.widget<AssistantHome>(find.byType(AssistantHome));
      final error = home.issue!;
      expect(error.code, code);
      expect(grabs, greaterThan(4));
      // The second scan was scored. Later captures only confirmed the
      // result or renewed the overlay, even if they had new pixels.
      expect(error.frame!.pixels![0], 2);
      away = true;
      await tick(t);
      await t.tap(find.text('停止提示'));
      await t.pump();
      final stopped = t.widget<AssistantHome>(find.byType(AssistantHome));
      expect(stopped.issue, same(error));
      expect(stopped.onDiagnostic, isNotNull);
      await t.runAsync(() async {
        final png =
            await Diagnostic(stopped.issue!, stopped.stats, 16).encode();
        final image = await decodeImageFromList(png);
        try {
          expect(image.width, 320);
          expect(image.height, greaterThan(590));
          expect((await image.toByteData())!.getUint8(0), 2);
        } finally {
          image.dispose();
        }
      });
    });
  }

  testWidgets(
      'only a possible new opening offers explicit restart confirmation',
      (t) async {
    await t.pumpWidget(TileApp(grab: (_, last) async {
      final f = sample('', noPixels: last != null);
      f.board.hand.clear();
      f.board.apply({'outOfSync': true, 'verifiedSteps': 36});
      return f;
    }));
    await t.tap(find.text('启动提示'));
    await tick(t, 6);
    expect(find.textContaining('已在游戏中重开'), findsOneWidget);
    expect(find.text('接着本局'), findsNothing);
    expect(
        t
            .widget<AssistantHome>(find.byType(AssistantHome))
            .stats['verifiedSteps'],
        36);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });
  testWidgets(
      'loss of focus breaks the streak and motion retires a saved error',
      (t) async {
    bool away = false, moved = false;
    await t.pumpWidget(TileApp(grab: (_, __) async {
      if (away) throw 'focus';
      final f = sample('slot');
      if (moved) f.pixels!.fillRange(4 * 320 * 441, 4 * 320 * 461, 180);
      return f;
    }));
    await t.tap(find.text('启动提示'));
    await t.pump();
    await tick(t, 2);
    away = true;
    await tick(t);
    away = false;
    await tick(t, 3);
    expect(find.text('保存异常截图'), findsNothing);
    await tick(t);
    expect(find.text('保存异常截图'), findsOneWidget);
    moved = true;
    await tick(t);
    expect(find.text('保存异常截图'), findsNothing);
    await tick(t, 3);
    expect(find.text('保存异常截图'), findsOneWidget);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });
  testWidgets(
      'menus and a closed game clear stale warnings, but an unreadable tray on a board still warns',
      (t) async {
    var phase = 0;
    await t.pumpWidget(TileApp(grab: (_, last) async {
      if (phase == 1) throw 'window';
      if (phase == 2) return sample('tray', offBoard: true, noPixels: true);
      if (phase == 3) return sample('', noPixels: last != null);
      if (phase == 5) throw 'waiting';
      return sample('tray');
    }));
    await t.tap(find.text('启动提示'));
    await tick(t, 3);
    expect(find.text('保存异常截图'), findsOneWidget);
    phase = 1;
    await tick(t);
    expect(find.textContaining('等待游戏窗口'), findsOneWidget);
    expect(find.text('保存异常截图'), findsNothing);
    phase = 2;
    await tick(t, 6);
    expect(find.textContaining('等待进入游戏'), findsOneWidget);
    expect(find.text('没找到底槽'), findsNothing);
    phase = 3;
    await tick(t, 2);
    expect(
        t.widget<AssistantHome>(find.byType(AssistantHome)).onItem, isNotNull);
    phase = 4;
    await tick(t, 4);
    expect(find.text('没找到底槽'), findsOneWidget);
    phase = 5;
    await tick(t, 3);
    expect(find.textContaining('等待进入游戏'), findsOneWidget);
    expect(find.text('没找到底槽'), findsNothing);
    expect(find.text('保存异常截图'), findsNothing);
    phase = 3;
    await tick(t, 2);
    expect(
        t.widget<AssistantHome>(find.byType(AssistantHome)).onItem, isNotNull);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });
  test('the slot and failure reason are specific', () {
    final b = sample('slot').board;
    final issue = FrameIssue.describe('slot', b);
    expect(issue.title, contains('第 3 格'));
    expect(issue.detail, contains('无法判断这一格是否有牌'));
    expect(issue.action, isNot(contains('悬浮窗')));
    expect(issue.withPixels(b, Uint8List(3)).frame, isNull);
  });
  test(
      'out of sync reports the last confirmed step, missing tiles and tray delta',
      () {
    final b = sample('').board
      ..apply({
        'outOfSync': true,
        'missing': 3,
        'verifiedSteps': 19,
        'previousTrayCount': 5
      });
    final issue = FrameIssue.fromAdvice(b)!;
    expect(issue.title, contains('19'));
    expect(issue.detail, contains('3 张'));
    expect(issue.detail, contains('5 → 2'));
  });
  testWidgets(
      'save the precise failed frame after focus loss and stop, never a fresh grab',
      (t) async {
    await t.binding.setSurfaceSize(const Size(340, 510));
    addTearDown(() => t.binding.setSurfaceSize(null));
    ScanResult? saved;
    int calls = 0;
    bool away = false;
    await t.pumpWidget(TileApp(grab: (auto, last) async {
      expect(auto, true);
      calls++;
      if (away) throw 'focus';
      return sample('slot', red: calls);
    }, save: (frame) async {
      saved = frame;
      return '测试目录';
    }));
    await t.tap(find.text('启动提示'));
    await t.pump();
    await tick(t);
    expect(find.text('保存异常截图'), findsNothing);
    await tick(t, 2);
    expect(find.textContaining('底槽第 3 格').hitTestable(), findsOneWidget);
    expect(find.textContaining('无法判断这一格是否有牌'), findsOneWidget);
    expect(find.text('保存异常截图').hitTestable(), findsOneWidget);
    expect(saved, isNull);
    away = true;
    await tick(t);
    await t.tap(find.text('停止提示'));
    await t.pump();
    final stopped = calls;
    await t.tap(find.text('保存异常截图'));
    await t.pumpAndSettle();
    expect(saved!.pixels![0], 4);
    expect(calls, stopped);
    expect(t.takeException(), isNull);
    await t.tap(find.text('启动提示'));
    await t.pump();
    expect(find.text('保存异常截图'), findsNothing);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });
  testWidgets(
      'blank or missing buffers cannot save a stale picture, stable recovery clears failure',
      (t) async {
    var phase = 0;
    await t.pumpWidget(TileApp(grab: (auto, last) async {
      if (phase == 0) return sample('tray');
      if (phase == 1) throw 'grab';
      return sample('', noPixels: last != null);
    }));
    await t.tap(find.text('启动提示'));
    await t.pump();
    expect(find.text('保存异常截图'), findsNothing);
    await tick(t, 3);
    expect(find.text('保存异常截图'), findsOneWidget);
    phase = 1;
    await tick(t);
    expect(find.text('保存异常截图'), findsNothing);
    expect(find.textContaining('没有返回画面'), findsNothing);
    await tick(t, 3);
    expect(find.textContaining('没有返回画面'), findsOneWidget);
    expect(find.text('保存异常截图'), findsNothing);
    phase = 2;
    await tick(t, 2);
    expect(find.textContaining('没有返回画面'), findsNothing);
    expect(
        t.widget<AssistantHome>(find.byType(AssistantHome)).onItem, isNotNull);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });
  testWidgets(
      'no diagnostic log or sensitive exception strings, failed writes can retry',
      (t) async {
    bool broken = true;
    int saves = 0;
    await t.pumpWidget(TileApp(grab: (auto, last) async {
      if (broken) throw Exception('sensitive path');
      return sample('tray');
    }, save: (f) async {
      saves++;
      throw const FileSystemException('sensitive path');
    }));
    await t.tap(find.text('启动提示'));
    await t.pump();
    expect(find.textContaining('sensitive'), findsNothing);
    expect(find.text('保存异常截图'), findsNothing);
    broken = false;
    await tick(t, 4);
    await t.tap(find.text('保存异常截图'));
    await t.pump();
    expect(saves, 1);
    expect(find.textContaining('保存失败'), findsOneWidget);
    expect(find.textContaining('sensitive'), findsNothing);
    expect(find.text('保存异常截图').hitTestable(), findsOneWidget);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });
  testWidgets('PNG contains unannotated capture pixels at native dimensions',
      (t) async {
    await t.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('tile-error-');
      try {
        final failed = sample('slot', red: 154);
        await saveFailure(failed, folder: dir);
        final file = dir.listSync().single as File;
        expect(file.path, endsWith('.png'));
        final bytes = await file.readAsBytes();
        expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
        final image = await decodeImageFromList(bytes);
        try {
          expect(image.width, 320);
          expect(image.height, 590);
          expect((await image.toByteData())!.getUint8(0), 154);
        } finally {
          image.dispose();
        }
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}
