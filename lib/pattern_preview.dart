import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'preview.dart' show green, ink, line, mint, muted;
import 'session.dart' show patternBytes, patternCapacity, patternSide;

class PatternPreview extends StatelessWidget {
  const PatternPreview({super.key, required this.samples});

  final Future<Uint8List?> samples;

  @override
  Widget build(BuildContext context) => Dialog(
        insetPadding: const EdgeInsets.all(18),
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 352),
          child: FutureBuilder<Uint8List?>(future: samples, builder: _content),
        ),
      );

  Widget _content(BuildContext context, AsyncSnapshot<Uint8List?> snapshot) {
    final bank = snapshot.data;
    final ready = snapshot.connectionState == ConnectionState.done;
    final valid = bank != null &&
        bank.length % patternBytes == 0 &&
        bank.length <= patternCapacity * patternBytes;
    final count = valid ? bank.length ~/ patternBytes : null;
    return Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _header(context, count),
          const SizedBox(height: 10),
          if (!ready)
            const LinearProgressIndicator()
          else if (bank == null || count == null)
            const Text('本地图案读取失败，请稍后重试。')
          else
            Flexible(
                child: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
              GridView.count(
                  crossAxisCount: 4,
                  shrinkWrap: true,
                  primary: false,
                  physics: const NeverScrollableScrollPhysics(),
                  padding: EdgeInsets.zero,
                  crossAxisSpacing: 9,
                  mainAxisSpacing: 9,
                  children: [
                    for (int i = 0; i < patternCapacity; i++)
                      _slot(bank, i, i < count),
                  ]),
              if (count < patternCapacity) ...[
                const SizedBox(height: 14),
                Text(count == 0 ? '启动提示后，进入第二关即可自动学习图案。' : '灰格表示尚未学习的图案',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: muted, fontSize: 13)),
              ],
            ]))),
        ]));
  }

  Widget _header(BuildContext context, int? count) => Row(children: [
        Expanded(
            child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('本地图案',
                      style: TextStyle(
                          color: ink,
                          fontSize: 19,
                          fontWeight: FontWeight.w800)),
                  if (count != null) ...[
                    const SizedBox(width: 10),
                    Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                            color: mint,
                            borderRadius: BorderRadius.circular(8)),
                        child: Text('$count / $patternCapacity',
                            style: const TextStyle(
                                color: green,
                                fontSize: 13,
                                fontWeight: FontWeight.w600))),
                  ],
                ]))),
        IconButton(
            tooltip: '关闭',
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded, color: muted)),
      ]);

  Widget _slot(Uint8List bank, int index, bool learned) => Semantics(
        label: '图案 ${index + 1}，${learned ? "已学习" : "未学习"}',
        child: Container(
            clipBehavior: Clip.antiAlias,
            foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: line)),
            decoration: BoxDecoration(
                color: const Color(0xfff2f5f2),
                borderRadius: BorderRadius.circular(12)),
            child: learned
                ? CustomPaint(painter: _SamplePainter(bank, index))
                : const Icon(Icons.remove_rounded, color: Color(0xffc1cec6))),
      );
}

class _SamplePainter extends CustomPainter {
  const _SamplePainter(this.bank, this.index);
  final Uint8List bank;
  final int index;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..isAntiAlias = false;
    final dx = size.width / patternSide, dy = size.height / patternSide;
    var offset = index * patternBytes;
    for (var y = 0; y < patternSide; y++) {
      for (var x = 0; x < patternSide; x++) {
        paint.color = Color.fromARGB(
            255, bank[offset], bank[offset + 1], bank[offset + 2]);
        canvas.drawRect(Rect.fromLTWH(x * dx, y * dy, dx, dy), paint);
        offset += 3;
      }
    }
  }

  @override
  bool shouldRepaint(_SamplePainter old) =>
      old.bank != bank || old.index != index;
}
