import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/failure.dart' show images;
import 'package:tile_snapshot/main.dart';
import 'package:tile_snapshot/project_info.dart';
import 'package:tile_snapshot/project_link.dart';
import 'package:tile_snapshot/updates.dart';

const _gift = 'assets/wechat-appreciation.jpg';

void _ignoreUpdates() {}

void main() {
  testWidgets('More and Back keep the current home selection', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(340, 510);
    addTearDown(t.view.reset);
    await t.pumpWidget(const TileApp());
    await t.tap(find.text('闪电'));
    await t.pumpAndSettle();
    await t.tap(find.text('更多'));
    await t.pumpAndSettle();
    expect(find.text('项目信息'), findsOneWidget);
    expect(find.text('检查更新').hitTestable(), findsOneWidget);
    expect(find.text('v$appVersion'), findsOneWidget);
    expect(find.text('启动提示'), findsNothing);
    expect(find.text('开源许可'), findsNothing);
    expect(find.text('反馈问题或建议').hitTestable(), findsOneWidget);
    expect(find.text('729752949').hitTestable(), findsOneWidget);
    await t.tap(find.text('版本说明'));
    await t.pumpAndSettle();
    expect(find.text('v$appVersion  ·  当前版本'), findsOneWidget);
    expect(find.textContaining('开源许可'), findsNothing);
    await t.tap(find.text('返回'));
    await t.pumpAndSettle();
    await t.tap(find.text('返回'));
    await t.pumpAndSettle();
    expect(find.text('检查更新'), findsNothing);
    expect(find.text('疑难解答'), findsOneWidget);
    expect(
        t
            .widgetList<Semantics>(find.ancestor(
                of: find.text('闪电'), matching: find.byType(Semantics)))
            .any((s) => s.properties.selected == true),
        isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets('External navigation requires a tap and provides a fallback',
      (t) async {
    final paths = <String>[];
    await t.pumpWidget(MaterialApp(
        home: ProjectInfoPage(
            desktop: false,
            onUpdates: _ignoreUpdates,
            openLink: (path) async {
              paths.add(path);
              throw const FormatException();
            })));
    await t.pumpAndSettle();
    expect(paths, isEmpty);
    await t.tap(find.text('项目主页'));
    await t.pumpAndSettle();
    expect(paths, ['']);
    expect(find.text('复制链接'), findsOneWidget);
    expect(find.text(projectUrl), findsOneWidget);
  });

  test('the retired issue link cannot launch a browser', () async {
    await expectLater(openProjectLink('/issues'), throwsArgumentError);
  });

  for (final desktop in [true, false]) {
    testWidgets('QQ group copies only its digits on tap (desktop=$desktop)',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(desktop ? 340 : 320, 534);
      addTearDown(t.view.reset);
      const group = '1234567890';
      final writes = <String>[];
      final paths = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          writes.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await t.pumpWidget(MaterialApp(
          home: ProjectInfoPage(
              desktop: desktop,
              onUpdates: _ignoreUpdates,
              qqGroup: group,
              openLink: (path) async => paths.add(path))));
      await t.pumpAndSettle();
      expect(find.text('问题反馈'), findsNothing);
      expect(find.text('QQ 群').hitTestable(), findsOneWidget);
      expect(find.text('反馈问题或建议').hitTestable(), findsOneWidget);
      expect(find.text('开源许可'), findsNothing);
      expect(find.text(group).hitTestable(), findsOneWidget);
      expect(writes, isEmpty);
      await t.tap(desktop ? find.text(group) : find.text('QQ 群'));
      await t.pumpAndSettle();
      expect(writes, [group]);
      expect(paths, isEmpty);
      expect(find.textContaining('群号已复制'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('no feedback row without a QQ group number', (t) async {
    await t.pumpWidget(const MaterialApp(
        home: ProjectInfoPage(
            desktop: true, onUpdates: _ignoreUpdates, qqGroup: '')));
    await t.pumpAndSettle();
    expect(find.text('问题反馈'), findsNothing);
    expect(find.text('QQ 群'), findsNothing);
    expect(find.text('反馈问题或建议'), findsNothing);
    expect(find.text('项目主页'), findsOneWidget);
  });

  testWidgets('clipboard failure keeps the group number available', (t) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'unavailable');
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await t.pumpWidget(const MaterialApp(
        home: ProjectInfoPage(
            desktop: false, onUpdates: _ignoreUpdates, qqGroup: '1234567890')));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.copy_rounded));
    await t.pumpAndSettle();
    expect(find.textContaining('复制失败'), findsOneWidget);
    expect(find.text('1234567890'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Opening the mobile code does not write until the user saves',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 534);
    addTearDown(t.view.reset);
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(images, (call) async {
      calls.add(call);
      return '相册';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(images, null));
    await t.pumpWidget(const MaterialApp(
        home: ProjectInfoPage(desktop: false, onUpdates: _ignoreUpdates)));
    if (!File(_gift).existsSync()) {
      await t.pumpAndSettle();
      expect(find.text('支持作者'), findsNothing);
      expect(find.text('开源许可'), findsNothing);
      expect(find.text('反馈问题或建议'), findsOneWidget);
      return;
    }
    await t.runAsync(() => precacheImage(
        const AssetImage(_gift), t.element(find.byType(ProjectInfoPage))));
    await t.pumpAndSettle();
    await t.tap(find.text('查看赞赏码'));
    await t.pumpAndSettle();
    expect(find.text('微信赞赏'), findsOneWidget);
    expect(calls, isEmpty);
    await t.ensureVisible(find.text('保存到相册'));
    await t.pumpAndSettle();
    await t.tap(find.text('保存到相册'));
    await t.runAsync(() => rootBundle.load(_gift));
    await t.pumpAndSettle();
    expect(calls.single.method, 'saveImage');
    expect(calls.single.arguments['name'], 'tile-appreciation.jpg');
    expect(calls.single.arguments['bytes'], File(_gift).readAsBytesSync());
    expect(find.text('已保存到相册'), findsOneWidget);
  });
}
