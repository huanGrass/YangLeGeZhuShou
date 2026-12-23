import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

final tileLibrary = DynamicLibrary.open(
    (const bool.fromEnvironment('dart.vm.product')
            ? null
            : Platform.environment['TILE_LIBRARY']) ??
        (Platform.isWindows ? 'tiles.dll' : 'libtiles.so'));
final _alloc = tileLibrary.lookupFunction<Pointer<Uint8> Function(Int32),
    Pointer<Uint8> Function(int)>('tile_alloc');
final releaseBuffer = tileLibrary.lookupFunction<Void Function(Pointer<Uint8>),
    void Function(Pointer<Uint8>)>('tile_free');
Pointer<Uint8> allocateBuffer(int n) {
  final p = _alloc(n);
  if (p == nullptr) throw 'memory';
  return p;
}

final _match = tileLibrary.lookupFunction<
    Int32 Function(
        Pointer<Uint8>, Int32, Pointer<Uint8>, Int32, Pointer<Uint8>, Int32),
    int Function(Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>,
        int)>('tile_map_faces');

// Return a mapping from the current frame's temporary IDs to the previous
// frame's ID space. No match is inferred from the numerical ID itself.
List<int>? matchPatterns(Uint8List prior, Uint8List current) {
  const capacity = 32;
  final length = prior.length + current.length;
  final bytes = allocateBuffer(length + capacity);
  try {
    final input = bytes.asTypedList(length);
    input.setAll(0, prior);
    input.setAll(prior.length, current);
    final out = bytes + length;
    final n = _match(bytes, prior.length, bytes + prior.length, current.length,
        out, capacity);
    if (n <= 0 || n > capacity) return null;
    return [0, ...out.asTypedList(n)];
  } finally {
    releaseBuffer(bytes);
  }
}
