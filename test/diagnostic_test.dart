import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/diagnostic.dart';
import 'package:tile_snapshot/failure.dart';
import 'package:tile_snapshot/game_hints.dart';
import 'package:tile_snapshot/main.dart';
import 'package:tile_snapshot/planner.dart';
import 'package:tile_snapshot/round.dart';
import 'reward_revival_test.dart' show frame, samples, tile;

Board scene(
        {String error = 'slot',
        String theme = '',
        bool private = false,
        int time = 1}) =>
    Board({
      'w': 400,
      'h': 800,
      'trayY': 600,
      'trayWidth': 350,
      'failedSlot': 4,
      'reason': 'rim',
      'filled': 3,
      'error': error,
      'theme': theme,
      'offBoard': private,
      'cards': [],
      'hand': []
    }, client: 17, capturedAt: time);

void main() {
  test(
      'recent progress is bounded, frozen on failure and cleared on a new game',
      () {
    final history = DiagnosticHistory();
    final board = Board({
      'w': 400,
      'h': 800,
      'trayY': 600,
      'error': '',
      'cards': [
        [90, 110, 48, 1, null]
      ],
      'hand': [4, 5],
      'buttons': [1, 0, -1]
    });
    for (int i = 100; i <= 109; i++) {
      board.apply({'verifiedSteps': i, 'index': 0});
      history.observe(board);
    }
    history.progress(1, 5);
    history.progress(2, 5);
    history.waiting();
    board.apply({
      'verifiedSteps': 111,
      'usedItem': 'revive',
      'recovered': 2,
      'index': 0
    });
    history.observe(board);
    board.apply({'verifiedSteps': 111, 'outOfSync': true});
    history.observe(board);
    final report = Diagnostic(
        FrameIssue.fromAdvice(board)!.withPixels(board, null), board.advice, 16,
        history: history.snapshot(multiStep: true));
    final facts = report.facts;
    expect(facts, contains('移出亮 · 撤回暗 · 洗牌未知'));
    expect(facts, contains('多步显示第 3/5 张'));
    expect(facts, isNot(contains('多步显示第 2/5 张')));
    expect(facts, contains('离开牌面'));
    expect(facts, contains('已用复活 · 补算 2 张'));
    expect(facts, contains('待核对'));
    expect(facts, contains('距上次确认'));
    expect(facts, isNot(contains('第 100 步')));
    expect('ms 前'.allMatches(facts), hasLength(6));
    board.apply({'verifiedSteps': 0, 'newOpening': true});
    history.observe(board);
    expect(history.snapshot(multiStep: false), isNot(contains('复活')));
    history.clear();
    expect(history.snapshot(multiStep: false), isEmpty);
    expect(report.facts, facts);
  });

  for (final repeat in [true, false]) {
    testWidgets(
        'pick comparison freezes both trays and highlighted sites, repeat=$repeat',
        (t) async {
      final sample = Uint8List(768);
      for (int i = 0; i < sample.length; i += 3) {
        sample.setRange(i, i + 3, [33, 67, 180]);
      }
      final tiles = [
        [180, 360, 1, 'board'],
        [450, 540, 1, 'board']
      ];
      final comparison = {
        'pitch': 90,
        'before': tiles,
        'after': repeat ? tiles : tiles.sublist(1),
        'beforeTray': [1],
        'afterTray': [1, 1],
        'lost': repeat ? [] : [tiles.first],
        'revealed': [],
        'candidates': repeat ? tiles : [],
        if (!repeat) 'check': 'stackFlag',
        if (!repeat) 'site': [450, 540],
        'samples': sample,
        'reason': repeat ? 'repeat' : 'board'
      };
      final board = Board({
        'w': 900,
        'h': 1600,
        'trayY': 1315,
        'error': '',
        'cards': [
          [450, 540, 90, 1, 0]
        ],
        'hand': [1, 1]
      })
        ..apply({
          'comparison': comparison,
          'outOfSync': true,
          'awaitingMove': repeat
        });
      final issue = repeat
          ? FrameIssue.describe('move', board)
          : FrameIssue.fromAdvice(board)!;
      final report = Diagnostic(issue.withPixels(board, null), {}, 1);
      expect(report.facts, contains(repeat ? '2 处同图案' : '1 处原牌消失'));
      if (!repeat) {
        expect(report.facts, contains('原位牌的叠牌标记'));
        expect(report.facts, contains('(450, 540)'));
      }
      tiles.clear();
      board.advice.clear();
      sample.fillRange(0, sample.length, 0);
      await t.runAsync(() async {
        final codec = await ui.instantiateImageCodec(await report.encode());
        final image = (await codec.getNextFrame()).image;
        final data = (await image.toByteData())!;
        int blue = 0, highlight = 0, rings = 0;
        for (int i = 0; i < data.lengthInBytes; i += 4) {
          final color = data.getUint32(i);
          if (color == 0x2143b4ff) blue++;
          if (color == 0x62caffff) rings++;
          if (color == (repeat ? 0xffd472ff : 0xff967dff)) highlight++;
        }
        expect(blue, greaterThan(4000));
        expect(highlight, greaterThan(100));
        expect(rings, repeat ? equals(0) : greaterThan(100));
        image.dispose();
        codec.dispose();
      });
    });
  }

  testWidgets(
      'R07 keeps failed icons from the worker and never updates the bank',
      (t) async {
    await t.runAsync(() async {
      final planner = Planner(memoryOnly: true);
      try {
        final tiles = [
          for (int i = 0; i < 16; i++)
            tile(i + 1, 135 + i % 4 * 135, 360 + i ~/ 4 * 135)
        ];
        await planner.send(frame(tiles, []));
        final original = Uint8List.fromList((await planner.templates())!);
        expect(original.length, 16 * 768);
        for (final full in [true, false]) {
          final icons = [...samples]..[1] =
              full ? List<int>.filled(768, 251) : samples[0];
          final bad = frame(tiles, [], icons: icons);
          await expectLater(planner.send(bad), throwsA('patterns'));
          expect(bad.patternConflict?.cause, full ? 'capacity' : 'collision');
          expect(bad.patternConflict?.faces, full ? [2] : [1, 2]);
          final report = Diagnostic(
              FrameIssue.describe('patterns', bad).withPixels(bad, null),
              {},
              16);
          expect(report.facts, contains(full ? '超过图库' : '同一个图库'));
          bad.patternConflict!.gallery.fillRange(0, original.length, 0);
          bad.patterns.fillRange(0, bad.patterns.length, 0);
          expect(await planner.templates(), orderedEquals(original));
          final codec = await ui.instantiateImageCodec(await report.encode());
          final image = (await codec.getNextFrame()).image;
          final data = (await image.toByteData())!;
          int saved = 0, failed = 0;
          for (int i = 0; i < data.lengthInBytes; i += 4) {
            final color = data.getUint32(i);
            if (color == 0x191950ff) saved++;
            if (color == 0xfbfbfbff) failed++;
          }
          expect(saved, greaterThan(6400));
          if (full) expect(failed, greaterThan(6400));
          image.dispose();
          codec.dispose();
        }
        expect((await planner.send(frame(tiles, [])))['steps'], 0);
      } finally {
        planner.close();
      }
    });
  });

  testWidgets(
      'diagnostic appends text below the exact failure and freezes counters',
      (t) async {
    final board = scene();
    final pixels = Uint8List(400 * 800 * 4)..fillRange(0, 400 * 800 * 4, 255);
    pixels[0] = 5;
    pixels[pixels.length - 4] = 27;
    final stats = {
      'verifiedSteps': 127,
      'cloudMap': {'kind': 'daily'}
    };
    final report = Diagnostic(
        FrameIssue.describe('slot', board).withPixels(board, pixels),
        stats,
        13);
    stats['verifiedSteps'] = 128;
    expect(report.facts, contains('127'));
    expect(report.facts, contains('每日挑战'));
    expect(report.banner['slot'], [200, 625, 50]);
    await t.runAsync(() async {
      final codec = await ui.instantiateImageCodec(await report.encode());
      final image = (await codec.getNextFrame()).image;
      expect(image.width, 400);
      expect(image.height, greaterThan(800));
      final bytes = (await image.toByteData())!;
      expect(bytes.getUint8(0), 5);
      expect(bytes.getUint8(pixels.length - 4), 27);
      expect(bytes.getUint8(400 * 600 * 4), 255);
      image.dispose();
      codec.dispose();
    });
  });

  testWidgets('blank and unconfirmed theme screens only export text',
      (t) async {
    for (final b in [
      scene(private: true, theme: 'faces', error: 'board'),
      scene(error: 'blank')
    ]) {
      final issue = FrameIssue.describe(b.error, b)
          .withPixels(b, Uint8List(400 * 800 * 4));
      expect(issue.frame, isNull);
      expect(issue.code, b.error == 'blank' ? 'C02' : 'T01');
      final report = Diagnostic(issue, {}, null);
      expect(report.banner['slot'], isNull);
      await t.runAsync(() async {
        final codec = await ui.instantiateImageCodec(await report.encode());
        final image = (await codec.getNextFrame()).image;
        expect(image.width, 900);
        expect(image.height, lessThan(800));
        image.dispose();
        codec.dispose();
      });
    }
  });

  testWidgets(
      'warning overlay renews, leaves slot interior visible, clears on blur',
      (t) async {
    final b = scene();
    final report = Diagnostic(
        FrameIssue.describe('slot', b).withPixels(b, null), {}, null);
    final calls = <String>[];
    final hints = GameHints(send: (frame, pixels) {
      calls.add(frame == null
          ? 'clear'
          : pixels == null
              ? 'renew'
              : 'draw');
      if (pixels != null) {
        int alpha(int x, int y) => pixels[4 * (y * 400 + x) + 3];
        expect(alpha(200, 625), 0);
        expect(alpha(200, 20), greaterThan(0));
        expect(alpha(200, 400), 0);
        expect(
            [for (int i = 180; i < 220; i++) alpha(i, 600)].any((a) => a != 0),
            isTrue);
      }
      return 1;
    });
    await t.runAsync(() async {
      await hints.showFailure(b, report);
      await hints.showFailure(scene(time: 2), report);
      await hints.showFailure(scene(time: 0), report);
    });
    expect(calls, ['draw', 'renew', 'clear']);
  });

  testWidgets(
      'private theme hint settles, provides no raw export, clears on leaving',
      (t) async {
    var theme = 'faces';
    await t.pumpWidget(TileApp(
        grab: (_, __) async => (
              board:
                  scene(private: true, time: 0, error: 'board', theme: theme),
              pixels: null
            )));
    await t.tap(find.text('启动提示'));
    await t.pump();
    expect(find.text('保存诊断图'), findsNothing);
    for (int i = 0; i < 3; i++) await t.pump(const Duration(milliseconds: 365));
    expect(find.textContaining('疑似使用了非经典主题'), findsOneWidget);
    expect(find.text('保存诊断图'), findsOneWidget);
    expect(find.text('保存异常截图'), findsNothing);
    theme = '';
    await t.pump(const Duration(milliseconds: 365));
    expect(find.text('保存诊断图'), findsNothing);
    await t.tap(find.text('停止提示'));
    await t.pump();
  });
}
