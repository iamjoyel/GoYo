import 'package:flutter/widgets.dart';
import 'package:flutter_app/services/foreground_poller.dart';
import 'package:flutter_test/flutter_test.dart';

/// Home refreshed itself every 30 s from launch until the process died: on
/// every other tab and with the app in the background (QA A-09). A poll only
/// runs while its page is on screen and the app is in front.
void main() {
  const period = Duration(seconds: 30);

  late DateTime clock;
  late int ticks;
  late ForegroundPoller poller;

  void resume(WidgetTester tester) =>
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

  void background(WidgetTester tester) {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  void foreground(WidgetTester tester) {
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  /// Let [d] pass, on the fake timers and on the clock the poller reads.
  Future<void> wait(WidgetTester tester, Duration d) async {
    clock = clock.add(d);
    await tester.pump(d);
  }

  /// Each test disposes its poller in the body: the binding checks for live
  /// timers before any tear-down runs.
  Future<void> start(WidgetTester tester) async {
    resume(tester);
    clock = DateTime(2026, 9, 17, 12);
    ticks = 0;
    poller = ForegroundPoller(
      period: period,
      onTick: () => ticks++,
      now: () => clock,
    );
  }

  testWidgets('ticks every period while on screen and in front',
      (tester) async {
    await start(tester);

    await wait(tester, period * 3);

    expect(ticks, 3);
    poller.dispose();
  });

  testWidgets('does not tick while its page is not on screen', (tester) async {
    await start(tester);

    poller.active = false;
    await wait(tester, period * 4);

    expect(ticks, 0);
    poller.dispose();
  });

  testWidgets('does not tick in the background, and ticks again after',
      (tester) async {
    await start(tester);

    background(tester);
    await wait(tester, period * 3);
    expect(ticks, 0, reason: 'three periods passed in the background');

    foreground(tester);
    await tester.pump();
    expect(ticks, 1, reason: 'the data was older than a period');
    await wait(tester, period);

    expect(ticks, 2);
    poller.dispose();
  });

  testWidgets('a short trip away keeps the original schedule',
      (tester) async {
    await start(tester);

    await wait(tester, const Duration(seconds: 20));
    background(tester);
    await wait(tester, const Duration(seconds: 5));
    foreground(tester);

    await wait(tester, const Duration(seconds: 4)); // t29
    expect(ticks, 0);
    await wait(tester, const Duration(seconds: 1)); // t30
    expect(ticks, 1,
        reason: 'the rest of the period, not a fresh 30 s from the return');
    poller.dispose();
  });

  testWidgets('being put on screen while in the background does not start it',
      (tester) async {
    await start(tester);
    poller.active = false;
    background(tester);

    poller.active = true;
    await wait(tester, period * 3);

    expect(ticks, 0);
    poller.dispose();
  });

  testWidgets('a restart from detached polls again', (tester) async {
    await start(tester);
    background(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    await wait(tester, period * 2);
    expect(ticks, 0);

    resume(tester);
    await tester.pump();

    expect(ticks, 1);
    poller.dispose();
  });

  testWidgets('coming back on screen after a period refreshes at once',
      (tester) async {
    await start(tester);
    poller.active = false;
    await wait(tester, const Duration(seconds: 45));
    expect(ticks, 0);

    poller.active = true;
    await tester.pump();

    expect(ticks, 1);
    poller.dispose();
  });

  testWidgets('coming back on screen within a period waits out the rest of it',
      (tester) async {
    await start(tester);
    poller.active = false;
    await wait(tester, const Duration(seconds: 10));

    poller.active = true;
    await tester.pump();
    expect(ticks, 0);

    await wait(tester, const Duration(seconds: 19)); // t29
    expect(ticks, 0);
    await wait(tester, const Duration(seconds: 1)); // t30
    expect(ticks, 1);
    poller.dispose();
  });

  testWidgets('a dialog over the page does not stop it', (tester) async {
    await start(tester);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await wait(tester, period * 2);
    resume(tester);

    expect(ticks, 2);
    poller.dispose();
  });

  testWidgets('dispose stops it for good', (tester) async {
    await start(tester);

    poller.dispose();
    await wait(tester, period * 3);

    expect(ticks, 0);
    poller.dispose(); // a second dispose is harmless
  });
}
