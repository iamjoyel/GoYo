// The Notifications page must not say phone alerts are on while Android is
// dropping every one of them. It says so under the group, points at Android's
// settings for GoYo, and takes the note away once the traveller has switched
// them back on there -- without leaving the page.
//
// Pumped signed out, so the preferences come from the local cache and no
// request is made.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/notification_settings_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _permissions = MethodChannel('flutter.baseflow.com/permissions/methods');

final _note = find.textContaining('Android is blocking');

void main() {
  late bool blocked;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    blocked = true;
    NotificationSettingsPage.debugBlockedBySystem = () async => blocked;
  });

  tearDown(() => NotificationSettingsPage.debugBlockedBySystem = null);

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(home: NotificationSettingsPage()),
    );
    await tester.pumpAndSettle();
  }

  Switch deviceSwitch(WidgetTester tester) => tester.widget<Switch>(
        find.descendant(
          of: find.ancestor(
            of: find.text('Device notifications'),
            matching: find.byType(Row),
          ),
          matching: find.byType(Switch),
        ),
      );

  testWidgets('says so when Android blocks phone alerts that are on',
      (tester) async {
    await pumpPage(tester);

    expect(_note, findsOneWidget);
    expect(find.text('Open settings'), findsOneWidget);
    // The toggle itself is left alone: it is the traveller's choice, and it
    // is still on.
    expect(deviceSwitch(tester).value, isTrue);
  });

  testWidgets('Open settings opens Android settings for GoYo', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(_permissions, (call) async {
      calls.add(call.method);
      return true;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(_permissions, null));
    await pumpPage(tester);

    await tester.tap(find.text('Open settings'));
    await tester.pumpAndSettle();

    expect(calls, ['openAppSettings']);
  });

  testWidgets('no note when Android lets them through', (tester) async {
    blocked = false;
    await pumpPage(tester);

    expect(_note, findsNothing);
    expect(find.text('Open settings'), findsNothing);
  });

  testWidgets('no note while phone alerts are off; turning them on shows it',
      (tester) async {
    SharedPreferences.setMockInitialValues({'notif_device': false});
    blocked = false;
    await pumpPage(tester);
    expect(_note, findsNothing);

    // Android's answer changed since the page loaded; switching the toggle
    // on asks again rather than trusting the old one.
    blocked = true;
    await tester.tap(find.text('Device notifications'));
    await tester.pumpAndSettle();

    expect(deviceSwitch(tester).value, isTrue);
    expect(_note, findsOneWidget);
  });

  testWidgets('goes when phone alerts are switched off here', (tester) async {
    // Still blocked by Android, but nothing is being promised any more.
    await pumpPage(tester);
    expect(_note, findsOneWidget);

    await tester.tap(find.text('Device notifications'));
    await tester.pumpAndSettle();

    expect(deviceSwitch(tester).value, isFalse);
    expect(_note, findsNothing);
  });

  testWidgets('goes when the traveller comes back having allowed them',
      (tester) async {
    await pumpPage(tester);
    expect(_note, findsOneWidget);

    // Off to Android's settings, the switch flipped there, and back.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    blocked = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(_note, findsNothing);
  });

  testWidgets('never shows where push cannot work (no Firebase here)',
      (tester) async {
    // The real check: a test run has no Firebase, like an install without
    // google-services.json, so there is nothing in Android to point at.
    NotificationSettingsPage.debugBlockedBySystem = null;
    await pumpPage(tester);

    expect(_note, findsNothing);
  });
}
