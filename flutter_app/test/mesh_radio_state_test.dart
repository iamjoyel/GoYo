import 'dart:async';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter_app/services/mesh_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const short = Duration(milliseconds: 50);

  test('a known state is used at once, without waiting for an event', () async {
    final changes = StreamController<BluetoothLowEnergyState>.broadcast();
    addTearDown(changes.close);
    expect(
        await settledBleState(
            () => BluetoothLowEnergyState.poweredOn, changes.stream,
            timeout: short),
        BluetoothLowEnergyState.poweredOn);
  });

  test('unknown waits for the first real state', () async {
    final changes = StreamController<BluetoothLowEnergyState>.broadcast();
    addTearDown(changes.close);
    final settled = settledBleState(
        () => BluetoothLowEnergyState.unknown, changes.stream,
        timeout: const Duration(seconds: 1));
    changes.add(BluetoothLowEnergyState.unknown);
    changes.add(BluetoothLowEnergyState.poweredOff);
    expect(await settled, BluetoothLowEnergyState.poweredOff,
        reason: 'an iPhone reports unknown until CoreBluetooth answers; '
            'deciding before then told users with Bluetooth on to turn it on');
  });

  test('no event before the timeout re-reads the live state', () async {
    var live = BluetoothLowEnergyState.unknown;
    final changes = StreamController<BluetoothLowEnergyState>.broadcast();
    addTearDown(changes.close);
    final settled = settledBleState(() => live, changes.stream, timeout: short);
    // The real state arrived between the first read and the subscription,
    // so no event will come — only a fresh read can see it.
    live = BluetoothLowEnergyState.poweredOn;
    expect(await settled, BluetoothLowEnergyState.poweredOn);
  });

  test('still unknown after the timeout stays unknown', () async {
    final changes = StreamController<BluetoothLowEnergyState>.broadcast();
    addTearDown(changes.close);
    expect(
        await settledBleState(
            () => BluetoothLowEnergyState.unknown, changes.stream,
            timeout: short),
        BluetoothLowEnergyState.unknown);
  });
}
