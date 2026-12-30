import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/engine.dart';
import 'package:tile_snapshot/game_window.dart';
import 'package:tile_snapshot/main.dart';

const GameWindow first =
    (handle: 70, pid: 31, title: '小游戏', width: 320, height: 550, x: 20, y: 30);
const GameWindow second = (
  handle: 76,
  pid: 31,
  title: '小游戏',
  width: 400,
  height: 750,
  x: -500,
  y: 50
);

Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('selection shows permissions without raising a capture alert',
      (t) async {
    const access =
        WindowAccess(ProcessAccess(8192, 0, 0), ProcessAccess(12288, 1, 0));
    var checks = 0;
    await t.pumpWidget(MaterialApp(
        home: ReviewPage(
            loadWindows: () async => [first, second],
            windowAccess: (key) {
              checks++;
              expect(key, (handle: first.handle, pid: first.pid));
              return access;
            },
            grab: (_, __) async => throw 'window')));
    await tap(t, find.text('选择窗口'));
    expect(checks, 0);
    await tap(t, find.textContaining('320 × 550'));
    final tooltip = find.byTooltip('小游戏\n${access.summary}');
    expect(tooltip, findsOneWidget);
    expect(find.text('C03'), findsNothing);
    await tap(t, find.text('选择窗口'));
    await tap(t, find.text('自动查找'));
    expect(tooltip, findsNothing);
    expect(checks, 1);
  }, skip: !Platform.isWindows);

  testWidgets(
      'refresh, disambiguate identical titles, cancel and return to automatic',
      (t) async {
    await t.binding.setSurfaceSize(const Size(340, 510));
    addTearDown(() => t.binding.setSurfaceSize(null));
    var loads = 0;
    var grabs = 0;
    await t.pumpWidget(MaterialApp(
        home: ReviewPage(loadWindows: () async {
      loads++;
      if (loads == 1) throw StateError('enumeration failed');
      return loads == 2 ? [] : [first, second];
    }, grab: (_, __) async {
      grabs++;
      throw 'window';
    })));
    expect(loads, 0);
    await tap(t, find.text('选择窗口'));
    expect(find.textContaining('无法读取窗口列表'), findsOneWidget);
    await tap(t, find.text('刷新'));
    expect(find.textContaining('没有可选窗口'), findsOneWidget);
    await tap(t, find.text('刷新'));
    expect(find.text('小游戏'), findsNWidgets(2));
    await tap(t, find.textContaining('400 × 750'));
    expect(find.text('已选窗口 · 小游戏'), findsOneWidget);
    await tap(t, find.text('选择窗口'));
    final selected = t
        .widgetList<ListTile>(find.byType(ListTile))
        .singleWhere((tile) => tile.selected);
    expect((selected.subtitle as Text).data, contains('-500'));
    await tap(t, find.text('取消'));
    expect(find.text('已选窗口 · 小游戏'), findsOneWidget);
    expect(grabs, 0);
    await tap(t, find.text('启动提示'));
    expect(find.textContaining('还原后自动继续'), findsOneWidget);
    await tap(t, find.text('选择窗口'));
    await tap(t, find.text('自动查找'));
    expect(find.textContaining('已选窗口'), findsNothing);
    expect(find.textContaining('等待游戏窗口'), findsOneWidget);
    await tap(t, find.text('停止提示'));
    expect(t.takeException(), isNull);
  }, skip: !Platform.isWindows);

  testWidgets(
      'switch while capturing ignores a late result and stops on lost target',
      (t) async {
    final pending = Completer<ScanResult>();
    var calls = 0;
    var status = 'waiting';
    await t.pumpWidget(MaterialApp(
        home: ReviewPage(
            loadWindows: () async => [first],
            grab: (_, last) async {
              if (++calls == 1) return pending.future;
              expect(last, isNull);
              throw status;
            })));
    await tap(t, find.text('启动提示'));
    await tap(t, find.text('选择窗口'));
    await tap(t, find.text('小游戏'));
    pending.completeError('closed');
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('停止提示'), findsOneWidget);
    expect(find.textContaining('等待所选窗口'), findsOneWidget);
    status = 'closed';
    await t.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('请重新选择窗口'), findsOneWidget);
    expect(find.text('启动提示'), findsOneWidget);
    final stopped = calls;
    await t.pump(const Duration(seconds: 2));
    expect(calls, stopped);
  }, skip: !Platform.isWindows);

  if (Platform.isWindows && Platform.environment.containsKey('TILE_LIBRARY')) {
    test('invalid manual target cannot fall back to an automatic capture',
        () async {
      const missing = (
        handle: 0,
        pid: 1,
        title: 'closed',
        width: 320,
        height: 550,
        x: 0,
        y: 0
      );
      await expectLater(
          capture(true, null, null, null, missing), throwsA('closed'));
      expect(
          readWindowAccess((handle: missing.handle, pid: missing.pid)), isNull);
    });
  }
}
