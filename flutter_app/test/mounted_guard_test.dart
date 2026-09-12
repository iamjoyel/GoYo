import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Phase 3 crash, as a shape rather than as one page.
///
/// `_fetchSavedPlaces` cleared its spinner in a `finally` with no `mounted`
/// check, started from `initState`, with three requests in flight that had no
/// timeout. SavedPage is built and thrown away by the overlay stack in
/// main.dart, so pressing Back inside that window called `setState` on a
/// defunct State. In debug that is a red screen; in release it is a null check
/// on a null value inside `State.setState`, which takes the app down.
///
/// Driving the real page here would need the whole HTTP stack, SharedPreferences
/// and an ApiCache. What actually needs pinning is narrower and does not: that
/// `setState` after an `await` is only safe behind a `mounted` check, and that
/// `finally` is not an exception to that — which is exactly where the bug was.
void main() {
  testWidgets('setState after an await on a disposed State throws',
      (tester) async {
    // Establishes the failure this guard exists to prevent. If a future
    // Flutter release makes this benign, the guards are no longer load-bearing
    // and this test should be the thing that says so.
    final completer = Completer<void>();
    Object? caught;

    await tester.pumpWidget(MaterialApp(
      home: _Probe(
        gate: completer.future,
        guard: false,
        onError: (e) => caught = e,
      ),
    ));

    // Tear the page down while the await is still pending — the user pressing
    // Back inside the first second.
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    completer.complete();
    await tester.pump();

    expect(caught, isNotNull,
        reason: 'an unguarded setState after an await must still be an error, '
            'or the mounted guards are decoration');
  });

  testWidgets('the same code behind a mounted check is safe', (tester) async {
    final completer = Completer<void>();
    Object? caught;

    await tester.pumpWidget(MaterialApp(
      home: _Probe(
        gate: completer.future,
        guard: true,
        onError: (e) => caught = e,
      ),
    ));

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    completer.complete();
    await tester.pump();

    expect(caught, isNull);
  });

  testWidgets('a finally block is not an exception to the rule',
      (tester) async {
    // The actual saved_page shape: the spinner was cleared in a `finally`,
    // which runs on the way out of an early return too, so it was reached on
    // every path including the one where the page had already gone.
    final completer = Completer<void>();
    Object? caught;

    await tester.pumpWidget(MaterialApp(
      home: _FinallyProbe(gate: completer.future, onError: (e) => caught = e),
    ));

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    completer.completeError(Exception('request failed'));
    await tester.pump();

    expect(caught, isNull,
        reason: 'the guard in the finally is what stops the crash on the '
            'failure path, which is the common one offline');
  });
}

class _Probe extends StatefulWidget {
  final Future<void> gate;
  final bool guard;
  final void Function(Object) onError;
  const _Probe(
      {required this.gate, required this.guard, required this.onError});

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await widget.gate;
    try {
      if (widget.guard && !mounted) return;
      setState(() => _loading = false);
    } catch (e) {
      widget.onError(e);
    }
  }

  @override
  Widget build(BuildContext context) => Text('$_loading');
}

class _FinallyProbe extends StatefulWidget {
  final Future<void> gate;
  final void Function(Object) onError;
  const _FinallyProbe({required this.gate, required this.onError});

  @override
  State<_FinallyProbe> createState() => _FinallyProbeState();
}

class _FinallyProbeState extends State<_FinallyProbe> {
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await widget.gate;
    } catch (_) {
      // Swallowed, exactly as the real one does.
    } finally {
      try {
        if (mounted) setState(() => _loading = false);
      } catch (e) {
        widget.onError(e);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Text('$_loading');
}
