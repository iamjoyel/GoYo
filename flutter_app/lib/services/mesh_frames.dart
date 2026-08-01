import 'dart:typed_data';

/// Fragmentation for the mesh transport. Packets bigger than a link's MTU are
/// split into frames, each carrying a 4-byte header — [seqHi][seqLo][index]
/// [count] — and reassembled in index order on the far side. Pure logic, so it
/// can be unit-tested without a Bluetooth radio.
class MeshFrames {
  static const int headerLen = 4;

  /// Split [bytes] into frames whose payload is at most [fragData] bytes.
  static List<Uint8List> split(Uint8List bytes, int fragData, int seq) {
    final safe = fragData < 1 ? 1 : fragData;
    final count = (bytes.length / safe).ceil().clamp(1, 255);
    final frames = <Uint8List>[];
    for (var i = 0; i < count; i++) {
      final start = i * safe;
      final end = start + safe < bytes.length ? start + safe : bytes.length;
      final frame = Uint8List(headerLen + (end - start))
        ..[0] = (seq >> 8) & 0xFF
        ..[1] = seq & 0xFF
        ..[2] = i
        ..[3] = count;
      frame.setRange(headerLen, frame.length, bytes.sublist(start, end));
      frames.add(frame);
    }
    return frames;
  }

  static int seqOf(Uint8List f) => (f[0] << 8) | f[1];
  static int indexOf(Uint8List f) => f[2];
  static int countOf(Uint8List f) => f[3];
  static Uint8List dataOf(Uint8List f) => f.sublist(headerLen);
}
