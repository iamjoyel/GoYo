import 'package:flutter_app/services/mesh_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('normal above the saver threshold when off charge', () {
    expect(meshPowerFor(100, false), MeshPower.normal);
    expect(meshPowerFor(31, false), MeshPower.normal);
  });

  test('saver from the low threshold down to the critical one', () {
    expect(meshPowerFor(30, false), MeshPower.saver);
    expect(meshPowerFor(16, false), MeshPower.saver);
  });

  test('off at or below the critical threshold', () {
    expect(meshPowerFor(15, false), MeshPower.off);
    expect(meshPowerFor(3, false), MeshPower.off);
  });

  test('charging always stays normal, even critically low', () {
    expect(meshPowerFor(5, true), MeshPower.normal);
    expect(meshPowerFor(15, true), MeshPower.normal);
    expect(meshPowerFor(100, true), MeshPower.normal);
  });
}
