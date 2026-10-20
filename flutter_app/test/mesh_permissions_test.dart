import 'package:flutter/foundation.dart';
import 'package:flutter_app/services/mesh_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  test('iOS asks for its one Bluetooth permission', () {
    expect(meshPermissionsFor(TargetPlatform.iOS), [Permission.bluetooth],
        reason: 'the Android 12+ trio always answers permanentlyDenied '
            'on iOS, so Nearby Chat could never start on an iPhone');
  });

  test('Android keeps the three Android 12+ Bluetooth permissions', () {
    expect(meshPermissionsFor(TargetPlatform.android), [
      Permission.bluetoothScan,
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
    ]);
  });
}
