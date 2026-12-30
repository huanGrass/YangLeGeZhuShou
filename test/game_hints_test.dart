import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart' show Switch, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/game_hints.dart';
import 'package:tile_snapshot/main.dart';
import 'package:tile_snapshot/mobile.dart';
import 'package:tile_snapshot/round.dart';

Board position(
        {int client = 42,
        int time = 120,
        int width = 344,
        List<int> buttons = const [1, 1, 1]}) =>
    Board({
      'w': width,
      'h': 590,
      'left': 12,
      'playWidth': 320,
      'trayY': 456,
      'pitch': 32,
      'buttons': buttons,
      'buttonRects': [
        for (final x in [49, 142, 235]) [x, 538, 60, 44]
      ],
      'error': '',
      'hand': <int>[],
      'cards': [
        [80, 110, 32, 1, 95.12],
        [210, 170, 32, 1, 44.3],
        [155, 220, 32, 2, 2.8],
        [250, 300, 32, 3, -2]
      ],
      'order': [0]
    }, client: client, capturedAt: time);

void main() {
  test('a legacy number grid clears tile hints on both platforms', () async {
    final grid = Board({
      'w': 344,
      'h': 590,
      'trayY': 0,
      'error': '',
      'hand': [],
      'cards': [],
      'ten': '5' * 160,
      'grid': [22, 60, 300, 480],
    }, client: 42, capturedAt: 150);
    expect(grid.valid, isFalse);
    expect(mobileHints(grid, 1), isEmpty);
    expect(mobileWatchAreas(grid), isEmpty);

    final sent = <Board?>[];
    final hints = GameHints(
        draw: (_, __) async => Uint8List(4),
        send: (frame, _) {
          sent.add(frame);
          return 1;
        });
    final tiles = position();
    await hints.sync(tiles, tiles, 1);
    await hints.sync(tiles, grid, 1);
    await hints.sync(grid, grid, 1);
    expect(sent, [tiles, null]);
    expect(hints.displayed, isFalse);
    hints.close();
  });

  testWidgets('normal game hints leave the area above the tray transparent',
      (tester) async {
    final b = position();
    final bytes = (await tester.runAsync(() => drawHints(b, 1)))!;
    final start = (b.trayY - b.pitch * 2) * b.width * 4;
    expect(bytes.getRange(start, b.trayY * b.width * 4).any((v) => v != 0),
        isFalse);
  });

  test('regenerate on option change, heartbeat only for stable matches',
      () async {
    final b = position();
    final calls = <String>[];
    final h = GameHints(
        draw: (board, limit) async => Uint8List.fromList([limit]),
        send: (frame, bytes) {
          calls.add(frame == null
              ? 'hide'
              : '${frame.capturedAt} ${bytes?.first ?? "keep"}');
          return 1;
        });
    await h.sync(b, b, 3);
    await h.sync(b, position(time: 150), 3);
    await h.sync(b, position(time: 190), 1);
    await h.sync(b, position(time: 0), 1);
    await h.sync(b, position(client: 0), 1);
    await h.sync(b, position(client: 51), 1);
    await h.sync(b, position(width: 345), 1);
    expect(b.sameAs(position(client: 51)), isFalse);
    await h.sync(b, position(time: 221), 1);
    h.close();
    expect(calls, ['120 3', '150 keep', '190 1', 'hide', '221 1', 'hide']);
  });
  test('a covered hint retries without repainting and reports its state',
      () async {
    final b = position();
    final results = [-2, 1, -2, 0, 1];
    final calls = <bool>[];
    final h = GameHints(
        draw: (_, __) async => Uint8List(4),
        send: (frame, bytes) {
          if (frame == null) return 0;
          calls.add(bytes != null);
          return results.removeAt(0);
        });
    await h.sync(b, b, 1);
    expect(h.occluded, isTrue);
    expect(h.displayed, isFalse);
    await h.sync(b, position(time: 200), 1);
    expect(h.displayed, isTrue);
    expect(h.occluded, isFalse);
    await h.sync(b, position(time: 300), 1);
    expect(h.occluded, isTrue);
    await h.sync(b, position(time: 400), 1);
    expect(h.displayed || h.occluded, isFalse);
    await h.sync(b, position(time: 500), 1);
    expect(calls, [true, false, false, false, true]);
    h.close();
    expect(h.displayed || h.occluded, isFalse);
  });
  test('motion starts on first visible retry and stays running on refresh',
      () async {
    final board = position();
    final results = [-2, -2, 1, 1, 1];
    int paints = 0, animations = 0;
    final h = GameHints(
      draw: (_, __) async {
        paints++;
        return Uint8List(4);
      },
      motion: (_, __) async {
        animations++;
        return null;
      },
      send: (frame, _) => frame == null ? 0 : results.removeAt(0),
    );
    await h.sync(board, board, 1);
    await h.sync(board, position(time: 200), 1);
    expect(animations, 0);
    await h.sync(board, position(time: 300), 1);
    expect(animations, 1);
    await h.sync(board, position(time: 400), 1);
    expect((paints, animations), (1, 1));
    await h.sync(board, position(time: 500), 3);
    expect((paints, animations), (2, 2));
    h.close();
  });
  test('offline, unsafe, first level and out of sync positions never draw',
      () async {
    final h = GameHints(
        send: (_, __) => fail('unexpected window'),
        draw: (_, __) async => fail('unexpected paint'));
    for (final data in [
      {'intro': true, 'index': 0},
      {'outOfSync': true, 'index': 0, 'awaitingMove': true},
      {'index': null},
    ]) {
      final b = position()..apply(data);
      await h.sync(b, b, 3);
    }
    final b = position(client: 0, time: 0);
    await h.sync(b, b, 3);
    h.close();
  });
  test('late rasterization cannot resurrect a cleared hint', () async {
    final image = Completer<Uint8List>();
    final h = GameHints(
        draw: (_, __) => image.future, send: (_, __) => fail('late overlay'));
    final b = position();
    final pending = h.sync(b, b, 1);
    h.close();
    image.complete(Uint8List(1));
    await pending;
  });
  testWidgets(
      'one outline even for legacy sequences, with separate scores and tools',
      (tester) async {
    final b = position();
    Uint8List bytes = Uint8List(0);
    Future<void> paint(int limit) async {
      bytes = (await tester.runAsync(() => drawHints(b, limit)))!;
      expect(bytes.length, b.width * b.height * 4);
    }

    int alpha(int x, int y) => bytes[(x + y * b.width) * 4 + 3];
    await paint(1);
    expect(alpha(80, 110), 0);
    expect(alpha(80, 95), 255);
    expect(alpha(80, 85), 0);
    for (final dx in [-15, 15]) {
      for (final dy in [-15, 15]) {
        expect(alpha(80 + dx, 110 + dy), greaterThan(0));
      }
    }
    expect(alpha(210, 181), 0);
    await paint(3);
    expect(alpha(210, 181), 255);
    expect(alpha(250, 311), 0);
    await paint(110);
    expect(alpha(250, 311), 255);
    b.apply({
      'sequence': [1, 0],
      'index': 1,
      'scores': [183.18, 1104.09, 666.86, 496.84]
    });
    expect(b.ranked(3), [1, 2, 3]);
    expect(b.ranked(110), [1, 2, 3, 0]);
    expect(b.scoreLabel(1), '1104.09');
    for (final limit in [1, 3, 110]) {
      await paint(limit);
      expect(alpha(210, 155), 255);
      expect(alpha(80, 95), 0);
      expect(alpha(80, 121), limit == 110 ? 255 : 0);
      expect(alpha(80, 110), 0);
      expect(alpha(210, 170), 0);
    }
    for (int k = 0; k < 3; k++) {
      b.apply({
        'item': ['move_out', 'undo', 'shuffle'][k]
      });
      await paint(3);
      for (int i = 0; i < 3; i++) {
        expect(
            alpha((12 + 320 * (.21 + .29 * i)).round(), 538), i == k ? 255 : 0);
      }
      expect(alpha(80, 95), 0);
    }
    b.apply({'item': 'revive'});
    await paint(3);
    expect(alpha(172, 538), 0);
    expect(alpha(172, 528), 255);
    b.buttons[1] = -1;
    b.apply({'item': 'undo'});
    await paint(3);
    expect(alpha(172, 538), 0);
  });
  testWidgets('rotation and four moving corners leave the icon and score fixed',
      (t) async {
    final b = position();
    final m = (await t.runAsync(() => drawMotion(b, 3)))!;
    expect(m.frames, 48);
    List<int> pixel(int frame, int x, int y) {
      final i = 4 *
          ((frame ~/ 8 * m.h + y - m.y) * m.w * 8 + frame % 8 * m.w + x - m.x);
      return m.pixels.sublist(i, i + 4);
    }

    for (final dx in [-1, 1]) {
      for (final dy in [-1, 1]) {
        var changes = 0;
        for (int x = 17; x < 24; x++) {
          for (int y = 17; y < 24; y++) {
            final a = 80 + dx * x, c = 110 + dy * y;
            if (pixel(0, a, c)[3] != pixel(12, a, c)[3]) changes++;
          }
        }
        expect(changes, greaterThan(0));
      }
    }
    expect(pixel(0, 80, 95), isNot(pixel(6, 80, 95)));
    for (int f = 0; f < m.frames; f++) {
      expect(pixel(f, 80, 110)[3], 0);
      expect(pixel(f, 80, 119), pixel(0, 80, 119));
    }
  });

  testWidgets(
      'each tool animates the frame and all four corners without covering its icon',
      (t) async {
    final b = position();
    for (final (k, key) in ['move_out', 'undo', 'shuffle'].indexed) {
      b.apply({'item': key, 'index': 0});
      final m = (await t.runAsync(() => drawMotion(b, 1)))!;
      final cx = b.buttonRects[k][0] + 30;
      const cy = 560;
      expect(m.x, greaterThanOrEqualTo(0));
      expect(m.y + m.h, lessThanOrEqualTo(b.height));
      expect(m.w, greaterThan(m.h));
      expect(m.w, lessThan(93));
      int pixel(int frame, int x, int y) {
        final i =
            (frame ~/ 8 * m.h + y - m.y) * m.w * 8 + frame % 8 * m.w + x - m.x;
        return m.pixels.buffer.asUint32List(m.pixels.offsetInBytes)[i];
      }

      for (final dx in [-1, 1]) {
        for (final dy in [-1, 1]) {
          int changes = 0;
          for (int x = 29; x <= 36; x++) {
            for (int y = 21; y <= 28; y++) {
              final a = cx + dx * x, c = cy + dy * y;
              if ((pixel(0, a, c) == 0) != (pixel(12, a, c) == 0)) changes++;
            }
          }
          expect(changes, greaterThan(0), reason: '$key corner $dx,$dy');
        }
      }
      expect(pixel(0, cx, 538), isNot(pixel(6, cx, 538)));
      for (int f = 0; f < m.frames; f++) {
        expect(pixel(f, cx, cy), 0);
      }
    }
    for (final item in ['revive', 'unknown']) {
      b.apply({'item': item});
      expect(await drawMotion(b, 1), isNull);
    }
    b.apply({'item': 'undo'});
    for (final state in [-1, 0]) {
      b.buttons[1] = state;
      expect(await drawMotion(b, 1), isNull);
    }
    b.buttons[1] = 1;
    b.buttonRects[1] = [0, 0, 0, 0];
    expect(await drawMotion(b, 1), isNull);
  });

  test('relocating a button refreshes the cached Windows overlay', () {
    final a = position(), b = position();
    b.buttonRects[0][1] -= 1;
    expect(a.sameAs(b), isTrue);
    b.buttonRects[0][1] -= 30;
    expect(a.sameAs(b), isFalse);
  });
  testWidgets('the only start button toggles the Windows monitor',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(384, 597));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    int calls = 0;
    await tester.pumpWidget(TileApp(grab: (auto, last) async {
      expect(auto, isTrue);
      calls++;
      throw 'window';
    }));
    final multi = find.byType(Switch);
    expect(tester.widget<Switch>(multi).value, isFalse);
    expect(find.textContaining('会略微降低通关率'), findsOneWidget);
    await tester.tap(multi);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(multi).value, isTrue);
    await tester.tap(find.text('多步推荐'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(multi).value, isFalse);
    expect(find.text('截图评分'), findsNothing);
    expect(find.text('本局统计').hitTestable(), findsOneWidget);
    expect(find.textContaining('共享整个屏幕'), findsNothing);
    expect(calls, 0);
    await tester.tap(find.text('启动提示'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, 2);
    expect(find.textContaining('等待游戏窗口'), findsOneWidget);
    expect(find.text('停止提示'), findsOneWidget);
    expect(find.text('分析牌局，推荐当前最优走法。').hitTestable(), findsOneWidget);
    expect(find.byTooltip('更多'), findsNothing);
    expect(find.text('疑难解答'), findsOneWidget);
    expect(find.text('保存异常截图'), findsNothing);
    await tester.tap(find.text('停止提示'));
    await tester.pump();
    final stopped = calls;
    await tester.pump(const Duration(seconds: 2));
    expect(calls, stopped);
    expect(find.text('启动提示'), findsOneWidget);
    expect(find.textContaining('等待游戏窗口'), findsNothing);
    expect(tester.takeException(), isNull);
  }, skip: !Platform.isWindows);
}
