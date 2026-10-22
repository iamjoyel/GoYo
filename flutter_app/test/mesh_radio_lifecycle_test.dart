import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_app/services/mesh_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// What Nearby does when Bluetooth changes under it. Before this, nothing
/// listened: switching Bluetooth off and on left the phone advertising
/// nothing, holding dead links, and still saying "On".
void main() {
  const on = BluetoothLowEnergyState.poweredOn;
  const off = BluetoothLowEnergyState.poweredOff;
  const unknown = BluetoothLowEnergyState.unknown;
  const unauthorized = BluetoothLowEnergyState.unauthorized;

  RadioAction act({
    bool wanted = true,
    required bool running,
    required BluetoothLowEnergyState central,
    required BluetoothLowEnergyState peripheral,
  }) =>
      radioActionFor(
          wanted: wanted,
          running: running,
          central: central,
          peripheral: peripheral);

  test('either radio role going off suspends a running mesh', () {
    expect(act(running: true, central: off, peripheral: on), RadioAction.suspend);
    expect(act(running: true, central: on, peripheral: off), RadioAction.suspend);
    expect(act(running: true, central: unauthorized, peripheral: on),
        RadioAction.suspend);
  });

  test('resume waits for both roles', () {
    // Android reports the central on before the peripheral has reopened its
    // GATT server; resuming then would host a service on a closed server.
    expect(act(running: false, central: on, peripheral: off), RadioAction.none);
    expect(act(running: false, central: on, peripheral: on), RadioAction.resume);
  });

  test('an iPhone peripheral that has not reported yet does not block resume', () {
    expect(act(running: false, central: on, peripheral: unknown),
        RadioAction.resume);
    expect(act(running: true, central: on, peripheral: unknown), RadioAction.none,
        reason: 'unknown is not a reason to tear a working mesh down');
  });

  test('nothing happens unless the traveller switched Nearby on', () {
    expect(act(wanted: false, running: false, central: on, peripheral: on),
        RadioAction.none);
    expect(act(wanted: false, running: false, central: off, peripheral: off),
        RadioAction.none);
  });

  test('no change is no action', () {
    expect(act(running: true, central: on, peripheral: on), RadioAction.none);
    expect(act(running: false, central: off, peripheral: off), RadioAction.none);
  });

  test('peripheral link events are read only where the platform has them', () {
    // On iOS the plugin throws as soon as connectionStateChanged is read, so
    // subscribing there would stop Nearby starting on every iPhone.
    expect(peripheralLinkEventsSupported(TargetPlatform.android), isTrue);
    expect(peripheralLinkEventsSupported(TargetPlatform.iOS), isFalse);
    expect(peripheralLinkEventsSupported(TargetPlatform.macOS), isFalse);
  });
}
