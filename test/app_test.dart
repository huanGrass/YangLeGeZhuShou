import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart'
    show BottomSheet, Size, SingleChildScrollView, Semantics;
import 'package:tile_snapshot/main.dart';
import 'package:tile_snapshot/engine.dart';
import 'package:tile_snapshot/planner.dart';

void main() {
  testWidgets('home hides the rule selector and keeps score controls',
      (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1020, 780));
    await tester.pumpWidget(const TileApp());
    await tester.pumpAndSettle();
    bool selected(String label) => tester
        .widgetList<Semantics>(find.ancestor(
            of: find.text(label), matching: find.byType(Semantics)))
        .any((s) => s.properties.selected == true);
    for (final label in ['当前玩法', '自动', '普通', '闪电', '变色']) {
      expect(find.text(label), findsNothing);
    }
    for (final label in ['全部', '最优', '前三']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(selected(label), isTrue);
      expect(find.byType(BottomSheet), findsNothing);
    }
    await tester.tap(find.text('更换图案包'));
    await tester.pumpAndSettle();
    expect(find.text('重新学习图案？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'the Windows dashboard fits without scrolling and exposes troubleshooting',
      (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final size in const [
      Size(384, 597),
      Size(340, 510),
      Size(360, 680),
      Size(416, 705)
    ]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(const TileApp());
      await tester.pumpAndSettle();
      for (final label in [
        '启动提示',
        '分析牌局，推荐当前最优走法。',
        '疑难解答',
        '本地图案',
        '牌面评分',
        '全部',
        '复活',
        '移出',
        '撤回',
        '洗牌',
        '地图记忆',
        '预览',
        '更换图案包'
      ]) {
        expect(find.text(label).hitTestable(), findsOneWidget);
      }
      expect(find.text('更多').hitTestable(), findsOneWidget);
      expect(find.textContaining('不读取任何游戏内部数据'), findsNothing);
      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(tester.takeException(), isNull);
    }
    for (final label in ['展开预览', '打开截图', '使用说明', '识别记录', '截图评分', '保存异常截图']) {
      expect(find.text(label), findsNothing);
    }
  }, skip: !Platform.isWindows);
  testWidgets('the desktop and narrow layouts render without overflow',
      (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final size in const [
      Size(1020, 780),
      Size(772, 874),
      Size(640, 510),
      Size(700, 600),
      Size(780, 610),
      Size(360, 720),
      Size(320, 590)
    ]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(const TileApp());
      await tester.pumpAndSettle();
      expect(find.text('羊了个助手'), findsOneWidget);
      expect(find.text('疑难解答').hitTestable(), findsOneWidget);
      expect(find.text('检查更新'), findsNothing);
      expect(find.text('启动提示').hitTestable(), findsOneWidget);
      expect(find.text('可用道具').hitTestable(), findsOneWidget);
      expect(find.text('连续推荐'), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });
  test('rejects invalid buffers before crossing FFI', () {
    expect(() => analyze(Uint8List(2), 3, 4), throwsA('size'));
  });
  if (Platform.environment.containsKey('TILE_LIBRARY')) {
    test('a missing tray waits on a menu but reports a visible board', () {
      const w = 640, h = 1160;
      final rgba = Uint8List(w * h * 4);
      void fill(int x, int y, int width, int height, int color) {
        for (int j = y; j < y + height; j++) {
          for (int i = x; i < x + width; i++) {
            final offset = 4 * (j * w + i);
            rgba[offset] = color >> 16;
            rgba[offset + 1] = color >> 8;
            rgba[offset + 2] = color;
            rgba[offset + 3] = 255;
          }
        }
      }

      fill(0, 0, w, h, 0x41a58f);
      final menu = analyze(rgba, w, h);
      expect(menu.error, 'tray');
      expect(menu.offBoard, true);
      for (int x = 100; x <= 500; x += 100) {
        fill(x, 450, 56, 56, 0xf6ffcd);
        fill(x + 18, 460, 20, 32, 0x105e62);
      }
      final board = analyze(rgba, w, h);
      expect(board.error, 'tray');
      expect(board.offBoard, false);
    });
    test('a blank surface is distinct from a missing tray', () {
      final b = analyze(Uint8List(400 * 720 * 4), 400, 720);
      expect(b.error, 'blank');
      expect(b.best, isNull);
      final colored = Uint8List(400 * 720 * 4)
        ..fillRange(0, 400 * 720 * 4, 110);
      expect(analyze(colored, 400, 720).error, 'tray');
    });
  }
  final example = Platform.environment['TILE_SAMPLE'];
  if (example != null) {
    testWidgets('PNG to RGBA to C++ and back', (tester) async {
      await tester.runAsync(() async {
        final (b, image) = await decode(await File(example).readAsBytes());
        expect(b.valid, isTrue);
        final planner = Planner(memoryOnly: true);
        try {
          b.apply(await planner.send(b));
          expect(b.best, isNotNull);
          expect(b.advice['known'], greaterThan(0));
          expect(b.advice['learning'], isTrue);
        } finally {
          planner.close();
        }
        image.dispose();
      });
    });
  }
}
