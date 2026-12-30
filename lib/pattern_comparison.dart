part of 'diagnostic.dart';

// Freeze the samples from the rejected frame, never the next live gallery.
class _PatternComparison {
  _PatternComparison(this.gallery, this.current, this.summary);
  final Uint8List gallery, current;
  final String summary;

  static _PatternComparison? read(Board board) {
    final PatternConflict? conflict = board.patternConflict;
    if (conflict == null ||
        conflict.gallery.isEmpty ||
        conflict.gallery.length > patternBytes * patternCapacity ||
        conflict.gallery.length % patternBytes != 0) return null;
    final cause = switch (conflict.cause) {
      'collision' => '多个不同图案匹配到同一个图库位置',
      'capacity' => '本帧新增的图案超过图库剩余容量',
      _ => '本帧图案无法与图库一一对应',
    };
    final current = BytesBuilder();
    for (final id in conflict.faces.take(patternCapacity)) {
      if (id < 1 || id * patternBytes > board.patterns.length) continue;
      current.add(Uint8List.sublistView(
          board.patterns, (id - 1) * patternBytes, id * patternBytes));
    }
    return _PatternComparison(
        Uint8List.fromList(conflict.gallery),
        current.toBytes(),
        [
          cause,
          '请对照下方图案，检查是否有遮挡、残缺或重复。',
        ].join('\n'));
  }

  static int _rows(Uint8List data) => (data.length ~/ patternBytes + 7) ~/ 8;
  double get height =>
      64 +
      96.0 * _rows(gallery) +
      (current.isEmpty ? 0 : 64 + 96.0 * _rows(current));

  void paint(Canvas canvas, double top) {
    void group(String label, Uint8List pixels, Color color) {
      final n = pixels.length ~/ patternBytes;
      final title = _text('$label · $n 个', 26, color, bold: true)
        ..layout(maxWidth: 824);
      title.paint(canvas, Offset(38, top));
      title.dispose();
      top += 48;
      for (int i = 0; i < n; i++) {
        canvas.save();
        canvas.translate(38 + 104.0 * (i % 8), top + 96.0 * (i ~/ 8));
        PatternPainter(pixels, i).paint(canvas, const Size.square(84));
        canvas.restore();
      }
      top += 16 + 96.0 * _rows(pixels);
    }

    if (current.isNotEmpty) group('本帧需要核对的图案', current, _amber);
    group('匹配前的本地图案', gallery, _mint);
  }
}
