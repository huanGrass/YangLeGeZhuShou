import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/game_hints.dart';
import 'package:tile_snapshot/home.dart';
import 'package:tile_snapshot/mobile.dart';
import 'package:tile_snapshot/round.dart';
import 'package:tile_snapshot/ten.dart';
import 'package:tile_snapshot/ten_openings.dart';

const sample = '5996426228'
    '8684249585'
    '6829758159'
    '1585312422'
    '2133417161'
    '7716874343'
    '1976386187'
    '4952267332'
    '6317297146'
    '7863838261'
    '8415559845'
    '1941779111'
    '7513449717'
    '3426992471'
    '3521556517'
    '9435352731';

Board frame([String digits = sample]) => Board({
      'w': 360,
      'h': 680,
      'trayY': 0,
      'cards': [],
      'hand': [],
      'error': '',
      'ten': digits,
      'grid': [30, 90, 300, 480],
    }, client: 1, capturedAt: 20);

void main() {
  test('new opening prefers the highest verified replay of the exact board',
      () async {
    final dir = await Directory.systemTemp.createTemp('ten-replay-');
    addTearDown(() => dir.delete(recursive: true));
    // This test exercises score ordering and validation independently of disk speed.
    final archive =
        TenOpenings(() async => dir, replayBudget: const Duration(seconds: 5));
    final folder = await Directory('${dir.path}/ten_openings/replays')
        .create(recursive: true);
    Future<void> save(int score, List moves, {String digits = sample}) async {
      await File('${folder.path}/ten-10-$score.json').writeAsString(jsonEncode({
        'version': 1,
        'rows': [for (int i = 0; i < 160; i += 10) digits.substring(i, i + 10)],
        'moves': moves,
        'score': score,
      }));
    }

    await save(2, [
      [8, 18]
    ]);
    await save(4, [
      [8, 18],
      [17, 19]
    ]);
    await save(
        6,
        [
          [8, 18],
          [17, 19],
          [7, 9]
        ],
        digits: '1${sample.substring(1)}');
    await save(8, [
      [8, 18]
    ]);
    await save(9, [
      [8, 18],
      [8, 18]
    ]);
    await save(10, [
      ['8', 18]
    ]);
    await File('${folder.path}/ten-11-99.json').writeAsString('{');

    final plan = await archive.plan(frame().ten!, null);
    expect(plan.opening, 4);
    expect(plan.moves.last.cells, [17, 19]);
    final next = await archive.plan(frame(plan.moves.first.after).ten!, plan);
    expect(next.remaining, 2);
    expect(next.opening, 4);
    expect(next.moves.single, plan.moves.last);
  });

  test('missing or unavailable replay storage falls back to native search',
      () async {
    for (final archive in [
      TenOpenings(() async => throw const FileSystemException()),
      TenOpenings(() => Future<Directory>.delayed(
          const Duration(milliseconds: 100), () => Directory.systemTemp)),
    ]) {
      final plan = await archive.plan(frame('9' * 160).ten!, null);
      expect(plan.opening, 0);
      expect(plan.moves, isEmpty);
    }
  }, skip: Platform.environment['TILE_LIBRARY'] == null);

  test('only save a complete opening once and replay the exact original route',
      () async {
    final dir = await Directory.systemTemp.createTemp('ten-test-');
    addTearDown(() => dir.delete(recursive: true));
    final archive = TenOpenings(() async => dir);
    final first = TenPlan.replay(frame().ten!, [8, 18, 17, 19, 7, 9]);
    final partial = frame(first.moves.first.after).ten!;
    archive.accept(TenPlan.replay(partial, []));
    expect(archive.saved, isNull);
    expect(dir.listSync(), isEmpty);

    archive.accept(first);
    final writing = archive.saved!;
    archive.accept(await TenPlan.plan(frame().ten!, first));
    expect(archive.saved, same(writing));
    archive.accept(await TenPlan.plan(partial, first));
    expect(archive.saved, same(writing));
    expect(await writing, isTrue);

    final folder = Directory('${dir.path}/ten_openings');
    final file = folder.listSync().single as File;
    expect(file.path, endsWith('.json'));
    final record = jsonDecode(await file.readAsString()) as Map;
    expect(record.keys,
        unorderedEquals(['version', 'savedAt', 'rows', 'score', 'moves']));
    expect(record['version'], 1);
    expect(DateTime.parse(record['savedAt']).isUtc, isTrue);
    final rows = List<String>.from(record['rows']);
    expect(rows, hasLength(16));
    expect(rows, everyElement(hasLength(10)));
    expect(rows.join(), sample);
    final replay = TenPlan.replay(
        frame(rows.join()).ten!,
        (record['moves'] as List)
            .expand((pair) => List<int>.from(pair))
            .toList());
    expect(replay.total, record['score']);
    expect(replay.moves.last.after, first.moves.last.after);

    archive.accept(TenPlan.replay(frame('9' * 160).ten!, []));
    expect(await archive.saved!, isTrue);
    expect(folder.listSync(), hasLength(2));
    expect(jsonDecode(await file.readAsString()), record);
    archive.accept(null);
    expect(archive.saved, isNull);
  });
  test('storage failure is reported independently of the hints', () async {
    final archive = TenOpenings(() async => throw const FileSystemException());
    final plan = TenPlan.replay(frame().ten!, [8, 18]);
    archive.accept(plan);
    expect(await archive.saved!, isFalse);
    expect(plan.highlights, hasLength(1));
  });
  test('opening counts numbers, then reuses a verified suffix across gaps',
      () async {
    final start = frame();
    final plan = TenPlan.replay(start.ten!, [8, 18, 17, 19, 7, 9]);
    expect(plan.total, 6);
    expect(plan.opening, 6);
    expect(plan.moves[1].cells, [17, 19]);
    expect(plan.highlights, [
      const Rect.fromLTWH(270, 90, 30, 60),
      const Rect.fromLTWH(240, 120, 30, 30),
      const Rect.fromLTWH(300, 120, 30, 30),
    ]);
    expect(start.sameAs(frame()), isTrue);
    final after = frame(plan.moves[1].after);
    expect(after.sameAs(start), isFalse);
    final next = await TenPlan.plan(after.ten!, plan);
    expect(next.remaining, 2);
    expect(next.total, 6);
    expect(next.opening, 6);
    final done = await TenPlan.plan(frame(plan.moves.last.after).ten!, next);
    expect(done.moves, isEmpty);
    expect(done.total, 6);
    expect(done.highlights, isEmpty);
  });
  test('bad routes and invalid digits never produce a score', () {
    final grid = frame().ten!;
    for (final pairs in [
      [8],
      [0, 1],
      [8, 18, 8, 18],
      [8, 10],
      [1, 160],
      [-1, 0]
    ]) {
      expect(() => TenPlan.replay(grid, pairs), throwsFormatException);
    }
    expect(() => frame('x' * 160), throwsFormatException);
    expect(() => frame(sample.substring(1)), throwsFormatException);
  });
  testWidgets('both overlays show the opening projection without a tray',
      (t) async {
    final b = frame();
    final plan = b.tenPlan = TenPlan.replay(b.ten!, [8, 18, 17, 19, 7, 9]);
    final packet = mobileTenHints(plan);
    expect(packet['tip'], contains('路线可消 6 分'));
    expect(packet['marks'], hasLength(3));
    expect(packet['watch'], [
      [30, 90, 330, 570]
    ]);
    final data = (await t.runAsync(() => drawHints(b, 1)))!;
    expect(data.take(90 * 360 * 4).any((v) => v != 0), isTrue);
    expect(data.skip(90 * 360 * 4).any((v) => v != 0), isTrue);
    final hints =
        GameHints(send: (board, rgba) => 1, draw: (_, __) async => data);
    await hints.sync(b, b, 1);
    expect(hints.displayed, isTrue);
    hints.close();
  });
  testWidgets('home shows the opening score, estimated total and steps',
      (t) async {
    await t.binding.setSurfaceSize(const Size(340, 600));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final route = TenPlan.replay(frame().ten!, [8, 18, 17, 19, 7, 9]);
    final widget = AssistantHome(
        running: true,
        starting: false,
        notice: route.label,
        stats: route.stats,
        tenOpeningSaved: Future.value(true),
        inventory: const {},
        onToggle: () {},
        limit: 1,
        onLimit: (_) {},
        onItem: null,
        onReset: null,
        onChangeSkin: null,
        onUpdates: () {});
    await t.pumpWidget(MaterialApp(home: widget));
    await t.pump();
    expect(find.textContaining('牌面已保存'), findsOneWidget);
    expect(find.text('合了个十 · 预计 6 分'), findsOneWidget);
    expect(find.text('可消 6 分'), findsOneWidget);
    expect(find.text('3 步'), findsOneWidget);
    expect(find.text('可用道具'), findsNothing);
  });
  test('native search yields a replayable route and replans a deviation',
      () async {
    final first = await TenPlan.plan(frame().ten!, null);
    expect(first.total, greaterThanOrEqualTo(100));
    expect(first.opening, first.total);
    expect(first.moves.last.after.split('0').length - 1, first.total);
    final fake = TenPlan.replay(frame().ten!, [8, 18]);
    final other = TenPlan.replay(frame().ten!, [3, 4]);
    final grid = frame(other.moves.first.after).ten!;
    final changed = await TenPlan.plan(grid, fake);
    expect(changed.opening, 2);
    expect(changed.total, changed.remaining + 2);
    final late = await TenPlan.plan(grid, null);
    expect(late.opening, isNull);
    expect(late.total, late.remaining + 2);
  }, skip: Platform.environment['TILE_LIBRARY'] == null);
}
