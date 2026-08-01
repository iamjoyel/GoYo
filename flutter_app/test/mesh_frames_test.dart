import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_app/services/mesh_frames.dart';
import 'package:flutter_test/flutter_test.dart';

/// Reassemble frames the way MeshService._onFrame does: order by index, drop if
/// any fragment is missing.
Uint8List? reassemble(List<Uint8List> frames) {
  if (frames.isEmpty) return null;
  final count = MeshFrames.countOf(frames.first);
  final parts = List<Uint8List?>.filled(count, null);
  for (final f in frames) {
    final i = MeshFrames.indexOf(f);
    if (i < count) parts[i] = MeshFrames.dataOf(f);
  }
  final b = BytesBuilder();
  for (final p in parts) {
    if (p == null) return null;
    b.add(p);
  }
  return b.toBytes();
}

void main() {
  test('split → reassemble round-trips at every boundary', () {
    // Edge cases around the fragment boundary + a big multi-frame payload.
    for (final len in [0, 1, 49, 50, 51, 99, 100, 101, 5000]) {
      final data = Uint8List.fromList(
          List<int>.generate(len, (i) => (i * 31 + 7) & 0xFF));
      final frames = MeshFrames.split(data, 50, 1234);
      // Header fields are well-formed and frames fit the fragment size.
      for (final f in frames) {
        expect(MeshFrames.seqOf(f), 1234);
        expect(f.length - MeshFrames.headerLen, lessThanOrEqualTo(50));
      }
      expect(reassemble(frames), data, reason: 'len=$len must round-trip');
    }
  });

  test('reassembles correctly even when frames arrive out of order', () {
    final data =
        Uint8List.fromList(List<int>.generate(777, (i) => (i * 13) & 0xFF));
    final frames = MeshFrames.split(data, 40, 9)..shuffle(Random(1));
    expect(reassemble(frames), data);
  });

  test('a dropped fragment yields no packet (not a corrupt one)', () {
    final data = Uint8List.fromList(List<int>.filled(300, 0xAB));
    final frames = MeshFrames.split(data, 40, 3)..removeAt(2);
    expect(reassemble(frames), isNull);
  });
}
