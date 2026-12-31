import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:tile_snapshot/updates.dart';
import 'package:tile_snapshot/update_dialog.dart';

Map<String, dynamic> release(String v, String filename,
        {bool draft = false, bool preview = false}) =>
    {
      'tag_name': 'v$v',
      'draft': draft,
      'prerelease': preview,
      'assets': [
        {
          'state': 'uploaded',
          'name': filename,
          'browser_download_url': 'https://example.invalid/not-used'
        }
      ],
    };

void main() {
  const win = PackageTarget.windows;
  const arm = PackageTarget.arm64;
  final nextVersion = currentVersion.nextPatch.toString();
  final next = release(nextVersion, 'YangLeGeZhuShou2-$nextVersion-x64.zip');
  final old = release('1.0.17', 'YangLeGeZhuShou-1.0.17-x64.zip');
  group('public release page fallback', () {
    ReleaseResponse reply(int status,
            {String body = '', String? location, bool limited = false}) =>
        (status: status, body: body, location: location, rateLimited: limited);

    for (final code in [403, 429]) {
      test('HTTP $code checks only this project and the listed installers',
          () async {
        final requests = <Uri>[];
        final result = await readReleaseFeed((uri) async {
          requests.add(uri);
          if (uri.host == 'api.github.com') {
            return reply(code, limited: code == 403);
          }
          if (uri.toString() == '$releasesUrl/latest') {
            return reply(302, location: '$releasesUrl/tag/v$nextVersion');
          }
          expect(uri.toString(), '$releasesUrl/expanded_assets/v$nextVersion');
          final path = '/$repository/releases/download/v$nextVersion';
          return reply(200, body: '''
<a href="$path/YangLeGeZhuShou2-$nextVersion-x64.zip"></a>
<a href="$path/YangLeGeZhuShou2-$nextVersion-android-arm64-v8a.apk"></a>
<a href="https://example.invalid$path/app-x86_64-release.apk"></a>
<a href="$path/YangLeGeZhuShou2-$nextVersion-preview-x64.zip"></a>
''');
        });
        expect(requests.length, 3);
        expect(
            selectRelease(result, win, currentVersion)?.tag, 'v$nextVersion');
        expect(
            selectRelease(result, arm, currentVersion)?.tag, 'v$nextVersion');
        expect(
            selectRelease(result, PackageTarget.x64, currentVersion), isNull);
      });
    }
    test('no extra requests for successful, private or denied feeds', () async {
      for (final status in [200, 403, 404]) {
        var count = 0;
        final result = readReleaseFeed((_) async {
          count++;
          return reply(status, body: '[]');
        });
        if (status == 200) {
          expect(await result, isEmpty);
        } else {
          await expectLater(result, throwsA(isA<HttpException>()));
        }
        expect(count, 1);
      }
    });
    test('reject foreign redirects, preview tags and missing installers',
        () async {
      for (final location in [
        'https://example.invalid/$repository/releases/tag/v$nextVersion',
        '$releasesUrl/tag/v$nextVersion-beta.2',
        '$releasesUrl/tag/v$nextVersion',
      ]) {
        final result = readReleaseFeed((uri) async {
          if (uri.host == 'api.github.com') return reply(429);
          if (uri.toString() == '$releasesUrl/latest') {
            return reply(302, location: location);
          }
          expect(location, '$releasesUrl/tag/v$nextVersion');
          return reply(200, body: '<a href="/other/project/file.apk"></a>');
        });
        await expectLater(result, throwsA(isA<HttpException>()));
      }
    });
  });
  test('release package names match their platform and project', () {
    const suffixes = {
      win: 'x64.zip',
      arm: 'android-arm64-v8a.apk',
      PackageTarget.x64: 'android-x86_64.apk',
    };
    for (final entry in suffixes.entries) {
      final name = 'YangLeGeZhuShou2-$nextVersion-${entry.value}';
      final data = [release(nextVersion, name)];
      for (final target in PackageTarget.values) {
        final result = selectRelease(data, target, currentVersion);
        if (entry.key == target) {
          expect(result!.page.toString(),
              'https://github.com/huanGrass/YangLeGeZhuShou/releases/tag/v$nextVersion');
        } else {
          expect(result, isNull);
        }
      }
    }
  });
  testWidgets('a private release feed is not a network error or update',
      (t) async {
    final checker = UpdateChecker(
        win, () async => throw const FileSystemException(),
        fetch: () async => throw const HttpException('GitHub 404'));
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: UpdateDialog(
                checker: checker,
                openPage: (_) async => fail('unexpected launch'),
                onChecked: (_) => fail('no result')))));
    await t.pumpAndSettle();
    expect(find.textContaining('项目可能还未公开'), findsOneWidget);
    expect(find.text('前往下载'), findsNothing);
  });
  test('displayed version matches build metadata', () {
    final meta = File('pubspec.yaml')
        .readAsLinesSync()
        .singleWhere((s) => s.startsWith('version:'));
    expect(meta.substring(8).trim().split('+').first, appVersion);
  });
  test('independent installer names prevent cross-updates on a shared feed',
      () {
    for (final target in PackageTarget.values) {
      final mixed = [
        release('1.0.17', 'YangLeGeZhuShou-1.0.17-x64.zip'),
        release('1.0.17', 'YangLeGeZhuShou-1.0.17-android-arm64-v8a.apk'),
        release('1.0.17', 'YangLeGeZhuShou2-1.0.17-x64.zip'),
        for (final name in [
          'YangLeGeZhuShou-$nextVersion-x64.zip',
          'YangLeGeZhuShou-$nextVersion-android-arm64-v8a.apk',
          'TileSnapshot-$nextVersion-x64.zip',
          'app-arm64-v8a-release.apk',
          'app-x86_64-release.apk',
        ])
          release(nextVersion, name),
      ];
      expect(selectRelease(mixed, target, currentVersion), isNull);
    }
  });
  test(
      'matches the full package for the device and skips drafts, patches and sources',
      () {
    final data = [
      next,
      old,
      release('2.1.0', 'YangLeGeZhuShou2-2.1.0-source.zip'),
      release('2.1.1', 'YangLeGeZhuShou2-2.2.1-to-2.1.1-x64.zip'),
      release('2.1.2', 'YangLeGeZhuShou2-2.1.2-x64.zip', draft: true),
      release('2.2.2', 'YangLeGeZhuShou2-2.2.2-android-arm64-v8a.apk'),
      release('2.2.3', 'YangLeGeZhuShou2-2.2.3-android-x86_64.apk'),
      release('2.2.4', 'YangLeGeZhuShou2-2.2.3-x64.zip'),
      release('2.2.5', 'YangLeGeZhuShou2-2.2.5-android-x64.zip'),
      release('2.3.0/../other', 'YangLeGeZhuShou2-2.3.0-x64.zip'),
    ];
    expect(selectRelease(data, win, currentVersion)!.tag, 'v$nextVersion');
    expect(selectRelease(data, arm, currentVersion)!.tag, 'v2.2.2');
    expect(
        selectRelease(data, PackageTarget.x64, currentVersion)!.tag, 'v2.2.3');
    expect(selectRelease([old], arm, currentVersion), isNull);
    expect(selectRelease([old], win, currentVersion), isNull);
    expect(() => selectRelease({'message': 'error'}, win, currentVersion),
        throwsFormatException);
  });
  test('numeric ordering and preview channel', () {
    final preview = Version.parse('2.2.0-preview.25');
    final stable = Version.parse('2.2.0');
    final data = [
      for (final n in [9, 17, 100, 20])
        release('2.2.0-preview.$n', 'YangLeGeZhuShou2-2.2.0-preview.$n-x64.zip',
            preview: true)
    ];
    expect(selectRelease(data, win, preview)!.tag, 'v2.2.0-preview.100');
    expect(selectRelease(data, win, stable), isNull);
    data.add(release('2.2.0', 'YangLeGeZhuShou2-2.2.0-x64.zip'));
    expect(selectRelease(data, win, preview)!.version, stable);
    expect(selectRelease(data, win, stable)!.version, stable);
  });
  test('preview 25 finds the correct 2.3.0 package and stable skips previews',
      () {
    final preview = Version.parse('2.2.0-preview.25');
    final stable = Version.parse('2.3.0');
    const files = {
      win: 'YangLeGeZhuShou2-2.3.0-x64.zip',
      arm: 'YangLeGeZhuShou2-2.3.0-android-arm64-v8a.apk',
      PackageTarget.x64: 'YangLeGeZhuShou2-2.3.0-android-x86_64.apk',
    };
    final row = release('2.3.0', 'YangLeGeZhuShou2-2.3.0-source.zip');
    for (final file in files.values) {
      row['assets'].add({'state': 'uploaded', 'name': file});
    }
    for (final entry in files.entries) {
      final item = selectRelease([row], entry.key, preview)!;
      expect(item.file, entry.value);
      expect(item.version > preview, isTrue);
      final later = entry.value.replaceFirst('2.3.0', '2.3.1-preview.1');
      final data = [
        row,
        release('2.3.1-preview.1', later),
        release('2.3.1', entry.value.replaceFirst('2.3.0', '2.3.1'),
            preview: true),
      ];
      expect(selectRelease(data, entry.key, stable)!.version, stable);
    }
  });
  test(
      'daily cache survives restarts, manual checks refresh and requests coalesce',
      () async {
    final dir = await Directory.systemTemp.createTemp('tile-check-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/check.json');
    int requests = 0;
    UpdateChecker create() =>
        UpdateChecker(win, () async => file, fetch: () async {
          requests++;
          return [next];
        });
    final checker = create();
    await checker.atStartup();
    expect((await create().atStartup())!.tag, 'v$nextVersion');
    expect(requests, 1);
    await Future.wait([checker.check(), checker.check()]);
    expect(requests, 2);
    await file.writeAsString((await file.readAsString()).replaceFirst(
        RegExp(r'"checked":"[^"]+"'), '"checked":"2000-01-01T00:00:00Z"'));
    await checker.atStartup();
    expect(requests, 3);
    await file.writeAsString('truncated');
    await create().atStartup();
    expect(requests, 4);
  });
  testWidgets(
      'network errors can retry; a download is only opened on explicit confirmation',
      (t) async {
    var calls = 0;
    String? page;
    bool? badge;
    final checker = UpdateChecker(
        win, () async => throw const FileSystemException(), fetch: () async {
      if (++calls == 1) throw TimeoutException('timeout');
      return [next];
    });
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: UpdateDialog(
                checker: checker,
                openPage: (tag) async {
                  page = tag;
                },
                onChecked: (b) => badge = b))));
    await t.pumpAndSettle();
    expect(find.text('检查失败'), findsOneWidget);
    expect(find.text('前往下载'), findsNothing);
    expect(find.textContaining('QQ 群'), findsNothing);
    await t.tap(find.text('重试'));
    await t.pumpAndSettle();
    expect(badge, isTrue);
    expect(find.text('YangLeGeZhuShou2-$nextVersion-x64.zip'), findsOneWidget);
    expect(find.text('若网站打不开，可到QQ 群 729752949 下载'), findsOneWidget);
    expect(page, isNull);
    await t.tap(find.text('前往下载'));
    await t.pumpAndSettle();
    expect(page, 'v$nextVersion');
  });
  testWidgets('Android update shows the QQ download option on a narrow screen',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    addTearDown(t.view.reset);
    final file = 'YangLeGeZhuShou2-$nextVersion-android-arm64-v8a.apk';
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: UpdateDialog(
                checker: UpdateChecker(
                    arm, () async => throw const FileSystemException(),
                    fetch: () async => [release(nextVersion, file)]),
                openPage: (_) async => fail('unexpected launch'),
                onChecked: (available) => expect(available, isTrue)))));
    await t.pumpAndSettle();
    expect(find.text(file), findsOneWidget);
    expect(find.textContaining('QQ 群 729752949').hitTestable(), findsOneWidget);
    expect(find.text('前往下载').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('only a new matching build offers downloads', (t) async {
    final current = release(appVersion, 'YangLeGeZhuShou2-$appVersion-x64.zip');
    for (final (platform, build, message) in [
      (win, old, '没有适合'),
      (arm, old, '没有适合'),
      (win, current, '已是最新版本'),
    ]) {
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: UpdateDialog(
                  key: ValueKey(platform),
                  checker: UpdateChecker(
                      platform, () async => throw const FileSystemException(),
                      fetch: () async => [build]),
                  openPage: (_) async => fail('unexpected launch'),
                  onChecked: (b) => expect(b, isFalse)))));
      await t.pumpAndSettle();
      expect(find.text('前往下载'), findsNothing);
      expect(find.textContaining('QQ 群'), findsNothing);
      expect(find.textContaining(message), findsOneWidget);
    }
  });
}
