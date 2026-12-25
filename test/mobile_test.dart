import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/mobile.dart';
import 'package:tile_snapshot/home.dart';
import 'package:tile_snapshot/round.dart';
import 'package:tile_snapshot/updates.dart';

Board sample() => Board({
      'w': 900,
      'h': 2000,
      'trayY': 1590,
      'pitch': 90,
      'error': '',
      'cards': [
        [200, 550, 90, 1, 0],
        [340, 610, 90, 2, 0],
        [780, 670, 90, 3, 0]
      ],
      'hand': [1, 2],
      'order': []
    });

Widget _dashboard({
  bool desktop = false,
  bool waiting = false,
  double scale = 1,
  bool hasUpdate = false,
  VoidCallback? onUpdates,
}) =>
    MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!),
        home: AssistantHome(
            desktop: desktop,
            running: waiting,
            starting: false,
            notice: waiting ? '等待游戏牌面…' : '',
            showWaitingHelp: waiting,
            stats: const {},
            inventory: const {},
            limit: 1,
            onLimit: (_) {},
            onItem: null,
            onReset: null,
            onChangeSkin: null,
            onToggle: () {},
            hasUpdate: hasUpdate,
            onUpdates: onUpdates ?? () {}));

void main() {
  testWidgets('mobile version wraps below the title when space runs out',
      (t) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    for (final (width, scale, wraps) in [
      (412.0, 1.0, false),
      (320.0, 1.0, true),
      (390.0, 1.4, true),
      (320.0, 2.0, true),
    ]) {
      await t.binding.setSurfaceSize(Size(width, 760));
      await t.pumpWidget(_dashboard(scale: scale));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final name = t.getRect(find.text(appName));
      final version = t.getRect(find.text('v$appVersion'));
      expect(version.top >= name.bottom, wraps, reason: '$width at $scale');
      expect(name.width, greaterThan(75));
      expect(version.height, lessThan(name.height));
      expect(find.text('疑难解答').hitTestable(), findsOneWidget);
      expect(find.text('更多').hitTestable(), findsOneWidget);
    }
  });

  testWidgets('only More shows the update dot and opens the update action',
      (t) async {
    var checks = 0;
    await t.pumpWidget(_dashboard());
    final badge =
        find.ancestor(of: find.text('更多'), matching: find.byType(Badge));
    expect(t.widget<Badge>(badge).isLabelVisible, isFalse);
    await t.pumpWidget(_dashboard(hasUpdate: true, onUpdates: () => checks++));
    expect(t.widget<Badge>(badge).isLabelVisible, isTrue);
    await t.tap(find.text('更多'));
    await t.pumpAndSettle();
    expect(checks, 0);
    expect(t.getCenter(find.text('检查更新')).dy,
        lessThan(t.getCenter(find.text('版本说明')).dy));
    await t.tap(find.text('检查更新'));
    expect(checks, 1);
  });

  testWidgets('troubleshooting expands answers and filters the Android topic',
      (t) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.binding.setSurfaceSize(const Size(340, 640));
    for (final desktop in [true, false]) {
      await t.pumpWidget(_dashboard(desktop: desktop));
      expect(
          find.text('v$appVersion'), desktop ? findsNothing : findsOneWidget);
      await t.tap(find.text('疑难解答'));
      await t.pumpAndSettle();
      expect(find.byType(ExpansionTile), findsNWidgets(desktop ? 1 : 2));
      expect(find.textContaining('等待游戏画面'),
          desktop ? findsNothing : findsOneWidget);
      for (final (question, answer) in [
        if (!desktop) ('等待游戏画面', '悬浮窗权限'),
        ('玩到一半', '经典主题'),
      ]) {
        expect(find.textContaining(answer), findsNothing);
        await t.tap(find.textContaining(question));
        await t.pumpAndSettle();
        expect(find.textContaining(answer), findsOneWidget);
        await t.tap(find.textContaining(question));
        await t.pumpAndSettle();
        expect(find.textContaining(answer), findsNothing);
      }
      await t.tap(find.text('返回'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('waiting shortcut goes directly to the screen sharing answer',
      (t) async {
    await t.pumpWidget(_dashboard());
    expect(find.textContaining('查看解决方法'), findsNothing);
    await t.pumpWidget(_dashboard(waiting: true));
    await t.tap(find.textContaining('查看解决方法'));
    await t.pumpAndSettle();
    expect(find.textContaining('悬浮窗权限'), findsOneWidget);
    expect(find.textContaining('屏幕共享保护'), findsOneWidget);
    expect(find.textContaining('经典主题'), findsNothing);
    await t.tap(find.text('返回'));
    await t.pumpAndSettle();
    expect(find.text('停止提示并结束共享'), findsOneWidget);
  });

  test(
      'Android watches unranked tiles and all tray slots, excluding the header',
      () {
    final b = sample()..apply({'index': 1});
    final areas = mobileWatchAreas(b);
    bool watches(int x, int y) =>
        areas.any((r) => x >= r[0] && y >= r[1] && x < r[2] && y < r[3]);
    for (final t in b.tiles) {
      expect(watches(t.x, t.y), isTrue);
    }
    for (final x in [90, 450, 810]) {
      expect(watches(x, b.trayY + 57), isTrue);
      expect(watches(x, b.trayY - 1), isFalse);
    }
    expect(watches(200 + 45, 550), isFalse);
    expect(watches(200 + 30, 550), isTrue);
    expect(watches(125, 315), isFalse);
    expect(watches(880, 600), isFalse);
    b.tiles.clear();
    expect(mobileWatchAreas(b), isEmpty);
  });

  test('the home description stays out of Android game hints', () {
    final b = sample()..apply({'index': 1});
    final normal = mobileHints(b, 1);
    expect(normal.keys, unorderedEquals(['marks', 'tip', 'y']));
    expect(normal['tip'], isEmpty);
    b.apply({'item': 'move_out'});
    final tools = mobileHints(b, 1);
    expect(tools.keys, unorderedEquals(['marks', 'tip', 'y']));
    expect(tools['tip'], contains('移出'));
  });

  test('an unverified tray exit is labelled as a probe on the tile', () {
    final b = sample()
      ..apply({'index': 1, 'scoreMode': 'probe', 'risk': '没有确定三消。'});
    final hints = mobileHints(b, 1);
    expect(hints['tip'], '没有确定三消。');
    expect(hints['marks'], [
      [340, 610, 90, '试探', 'first']
    ]);
  });

  test('live hints keep one pick even with legacy sequence data', () {
    final b = sample()
      ..apply({
        'index': 1,
        'scores': [52, 91, 71]
      });
    expect(mobileHints(b, 1)['marks'], [
      [340, 610, 90, '首选', 'first']
    ]);
    expect((mobileHints(b, 3)['marks'] as List)[1],
        [780, 670, 90, '71.0', 'score']);
    b.apply({
      'index': 2,
      'sequence': [2, 0],
      'scores': [52, 91, 71]
    });
    expect(mobileHints(b, 1)['marks'], [
      [780, 670, 90, '首选', 'first']
    ]);
    for (final limit in [3, 110]) {
      expect(mobileHints(b, limit)['marks'], [
        [780, 670, 90, '首选', 'first'],
        [340, 610, 90, '91.0', 'score'],
        [200, 550, 90, '52.0', 'score']
      ]);
    }
  });

  test(
      'Android hints use only the selected visible button above a bottom inset',
      () {
    final b = sample();
    b.buttons.addAll([1, 1, 1]);
    b.buttonRects.addAll([
      for (final x in [100, 365, 630]) [x, 1810, 170, 124],
    ]);
    for (final (i, key) in ['move_out', 'undo', 'shuffle'].indexed) {
      b.apply({'item': key, 'index': 1});
      final data = mobileHints(b, 3);
      final x = 100 + 265 * i;
      expect(data['marks'], [
        [x + 85, 1872, 124 * .56, '', 'tool', 170, 124]
      ]);
      expect(data['tip'], '建议使用${['移出', '撤回', '洗牌'][i]}');
      expect(mobileWatchAreas(b).last, [x, 1810, x + 170, 1934]);
      for (final state in [-1, 0]) {
        b.buttons[i] = state;
        expect(mobileHints(b, 3)['marks'], isEmpty);
      }
      b.buttons[i] = 1;
    }
    b.apply({'item': 'revive'});
    expect(mobileHints(b, 3)['marks'], isEmpty);
    expect(mobileHints(b, 3)['tip'], '请确认能否复活');
    b.apply({'item': 'undo', 'outOfSync': true});
    expect(mobileHints(b, 3)['marks'], isEmpty);
    b.apply({'scoreMode': 'revive', 'index': 0});
    expect(mobileHints(b, 3)['tip'], '这一步可能需要复活');
    expect((mobileHints(b, 3)['marks'] as List).first.last, 'first');
  });

  test('no stale recommendations for tutorials, tools and unverified moves',
      () {
    final b = sample()..apply({'index': 2});
    b.apply({'intro': true});
    expect(mobileHints(b, 1), isEmpty);
    b.apply({'item': 'move_out', 'index': 1});
    expect(mobileHints(b, 1)['marks'], isEmpty);
    expect(mobileHints(b, 1)['tip'], contains('移出'));
    b.apply({'outOfSync': true, 'index': 1, 'awaitingMove': true});
    expect(mobileHints(b, 3), {'settling': true});
    b.apply({'outOfSync': true});
    expect(mobileHints(b, 3)['marks'], isEmpty);
    expect(mobileHints(b, 3)['tip'], contains('核对'));
  });

  test('wait for potential blind picks including triples and late movement',
      () {
    final old = sample();
    old.observed.add({'face': 1, 'parents': [], 'blind': true});
    expect(sample().needsStackSettle(old), isFalse);
    expect((sample()..hand.add(3)).needsStackSettle(old), isFalse);
    expect((sample()..hand.add(1)).needsStackSettle(old), isTrue);
    old.hand.add(1);
    expect((sample()..hand.remove(1)).needsStackSettle(old), isTrue);
    old.apply({'outOfSync': true, 'awaitingMove': true});
    expect((sample()..hand.add(1)).needsStackSettle(old), isTrue);
  });

  testWidgets('phone opens on stats with one action, no screenshot preview',
      (t) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    var taps = 0, resumes = 0;
    for (final size in const [Size(320, 610), Size(412, 890)]) {
      await t.binding.setSurfaceSize(size);
      for (final state in ['idle', 'starting', 'live', 'paused']) {
        final paused = state == 'paused';
        final running = state == 'live' || paused;
        await t.pumpWidget(MaterialApp(
            home: AssistantHome(
                running: running,
                starting: state == 'starting',
                notice: paused ? '系统仍在共享屏幕。' : '',
                lastWarning: running ? '共享画面为空，请检查屏幕共享' : null,
                onResume: paused ? () => resumes++ : null,
                stats: const {'verifiedSteps': 17, 'patterns': 12},
                inventory: const {},
                onToggle: () => taps++,
                limit: 1,
                onLimit: (_) {},
                onItem: (_) {},
                onReset: () {},
                onChangeSkin: () {},
                onUpdates: () {},
                desktop: false)));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.textContaining('最近一次异常'),
            running ? findsOneWidget : findsNothing);
        expect(find.text('更多').hitTestable(), findsOneWidget);
        expect(find.text('疑难解答').hitTestable(), findsOneWidget);
        expect(find.text('v$appVersion').hitTestable(), findsOneWidget);
        expect(find.text('检查更新'), findsNothing);
        expect(find.text('分析牌局，推荐当前最优走法。').hitTestable(), findsOneWidget);
        expect(find.textContaining('截图需手动保存'), findsNothing);
        expect(find.text('请确认悬浮窗和屏幕共享权限。'),
            state == 'starting' ? findsOneWidget : findsNothing);
        expect(find.text('打开截图'), findsNothing);
        expect(find.text('本局统计'), findsOneWidget);
        expect(find.text('已走 17 步'), findsOneWidget);
        expect(find.text('2/7'), findsNothing);
        expect(find.textContaining('不读取任何游戏内部数据'), findsNothing);
        if (paused) {
          expect(find.text('已暂停识别'), findsOneWidget);
          expect(find.textContaining('仍在共享'), findsOneWidget);
          await t.tap(find.text('继续识别'));
        } else {
          expect(find.text('继续识别'), findsNothing);
        }
        await t.tap(find.text(running
            ? '停止提示并结束共享'
            : state == 'idle'
                ? '启动提示'
                : '等待授权'));
        await t.pumpAndSettle();
      }
    }
    expect(taps, 6);
    expect(resumes, 2);
  });

  testWidgets('inline controls and map progress fit a short phone and Windows',
      (t) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    for (final desktop in [false, true]) {
      await t.binding.setSurfaceSize(
          desktop ? const Size(387, 600) : const Size(320, 580));
      final events = <String>[];
      await t.pumpWidget(MaterialApp(
          home: AssistantHome(
        desktop: desktop,
        running: true,
        starting: false,
        notice: '已在游戏中标记',
        stats: const {
          'verifiedSteps': 12,
          'profile': 'gold',
          'collected': 8,
          'learning': true,
          'known': 122,
          'covered': 32,
          'patterns': 14,
          'hidden': 25,
          'blind': 2,
        },
        inventory: const {'move_out': false},
        limit: 3,
        onLimit: (limit) => events.add('limit $limit'),
        onItem: events.add,
        onReset: () => events.add('reset'),
        onPreview: () => events.add('preview'),
        onChangeSkin: () => events.add('skin'),
        onUpdates: () {},
        onToggle: () {},
      )));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('3 / 4'), findsOneWidget);
      final description = find.text('分析牌局，推荐当前最优走法。');
      expect(description.hitTestable(), findsOneWidget);
      expect(t.getTopLeft(description).dy,
          greaterThan(t.getBottomLeft(find.bySubtype<FilledButton>()).dy));
      expect(t.getBottomLeft(description).dy,
          lessThan(t.getTopLeft(find.text('本局统计')).dy));
      expect(
          find.image(const AssetImage('assets/app_icon.png')), findsOneWidget);
      expect(find.text('已记 122 个牌位'), findsOneWidget);
      expect(find.textContaining('暗牌位'), findsNothing);
      expect(find.bySemanticsLabel('已收集闪电 8 张'), findsOneWidget);
      for (final label in ['当前玩法', '自动', '普通', '闪电', '变色']) {
        expect(find.text(label), findsNothing);
      }
      for (final name in ['当前牌面', '底槽占用', '可选明牌', '暗牌 25 张', '盲堆 2 处']) {
        expect(find.textContaining(name), findsNothing);
      }
      expect(find.text('14 / 16').hitTestable(), findsOneWidget);
      expect(t.widget<Text>(find.text('移出')).style!.decoration,
          TextDecoration.lineThrough);
      for (final name in [
        '全部',
        '复活',
        '移出',
        '撤回',
        '洗牌',
        '清空本局',
        '预览',
        '更换图案包'
      ]) {
        expect(find.text(name).hitTestable(), findsOneWidget);
        await t.tap(find.text(name));
      }
      await t.pumpAndSettle();
      expect(events, [
        'limit 110',
        'revive',
        'move_out',
        'undo',
        'shuffle',
        'reset',
        'preview',
        'skin'
      ]);
    }
  });
}
