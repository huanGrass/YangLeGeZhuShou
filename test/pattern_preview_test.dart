import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/pattern_preview.dart';
import 'package:tile_snapshot/session.dart';

Future<void> _open(WidgetTester t, Future<Uint8List?> samples) async {
  await t.pumpWidget(MaterialApp(
      home: Builder(
          builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => PatternPreview(samples: samples)),
              child: const Text('预览')))));
  await t.tap(find.text('预览'));
  await t.pump();
}

void main() {
  testWidgets('shows the learned samples in order and leaves empty slots grey',
      (t) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.binding.setSurfaceSize(const Size(320, 510));
    final load = Completer<Uint8List?>();
    await _open(t, load.future);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final samples = Uint8List(patternBytes * 14)
      ..setRange(0, 3, [210, 25, 38])
      ..setRange(patternBytes, patternBytes + 3, [18, 27, 203]);
    load.complete(samples);
    await t.pumpAndSettle();
    expect(find.text('14 / 16'), findsOneWidget);
    expect(find.byIcon(Icons.remove_rounded), findsNWidgets(2));
    final first = find.bySemanticsLabel('图案 1，已学习');
    final second = find.bySemanticsLabel('图案 2，已学习');
    final fifth = find.bySemanticsLabel('图案 5，已学习');
    expect(t.getCenter(first).dx, t.getCenter(fifth).dx);
    expect(t.getCenter(first).dy, t.getCenter(second).dy);
    expect(first, paints..rect(color: const Color(0xffd21926)));
    expect(second, paints..rect(color: const Color(0xff121bcb)));
    expect(find.bySemanticsLabel('图案 16，未学习'), findsOneWidget);
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    expect(find.byType(PatternPreview), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('empty, full and incomplete samples stay distinct', (t) async {
    for (final count in [0, 16, -1]) {
      await _open(
          t, Future.value(Uint8List(count < 0 ? 1 : count * patternBytes)));
      await t.pumpAndSettle();
      if (count < 0) {
        expect(find.textContaining('读取失败'), findsOneWidget);
        expect(find.byType(GridView), findsNothing);
      } else {
        expect(find.text('$count / 16'), findsOneWidget);
        expect(find.byIcon(Icons.remove_rounded), findsNWidgets(16 - count));
        expect(find.textContaining('自动学习'),
            count == 0 ? findsOneWidget : findsNothing);
      }
      await t.tap(find.byTooltip('关闭'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }
  });
}
