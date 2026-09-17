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

    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await wait(tester, const Duration(seconds: 10));
    expect(ticks, 0);

    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    resume(tester);
    await wait(tester, period);

    expect(ticks, 1);
    poller.dispose();
  });

  testWidgets('a long time in the background ends in a refresh on return',
      (tester) async {
    await start(tester);

    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await wait(tester, const Duration(minutes: 5));
    expect(ticks, 0);

    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    resume(tester);
    await tester.pump();

    expect(ticks, 1, reason: 'the data is older than a period');
    poller.dispose();
  });

  testWidgets('coming back on screen after a period refreshes at once',
      (tester) async {
    await start(tester);
    poller.active = false;
    await wait(tester, const Duration(seconds: 45));

    poller.active = true;
    await tester.pump();

    expect(ticks, 1);
    poller.dispose();
  });

  testWidgets('coming back on screen within a period waits for the next tick',
      (tester) async {
    await start(tester);
    poller.active = false;
    await wait(tester, const Duration(seconds: 10));

    poller.active = true;
    await tester.pump();
    expect(ticks, 0);

    await wait(tester, period);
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
