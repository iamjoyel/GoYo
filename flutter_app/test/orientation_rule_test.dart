import 'package:flutter/services.dart';
import 'package:flutter_app/services/orientation_rule.dart';
import 'package:flutter_test/flutter_test.dart';

/// Which orientations the app asks Android for, on which display.
void main() {
  late List<List<String>> requests;

  setUp(() => requests = []);

  void recordRequests(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          requests.add(List<String>.from(call.arguments as List));
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
  }

  /// A display, and a full-screen window on it.
  void useDisplay(WidgetTester tester, Size physical, double ratio) {
    tester.view.display.size = physical;
    tester.view.display.devicePixelRatio = ratio;
    tester.view.physicalSize = physical;
    tester.view.devicePixelRatio = ratio;
    addTearDown(tester.view.display.reset);
    addTearDown(tester.view.reset);
  }

  const portrait = [
    'DeviceOrientation.portraitUp',
    'DeviceOrientation.portraitDown',
  ];

  testWidgets('a phone is held in portrait', (tester) async {
    recordRequests(tester);
    useDisplay(tester, const Size(1080, 2400), 2.625); // 411 x 914 dp

    await OrientationRule().apply();

    expect(requests, [portrait]);
  });

  testWidgets('a tablet asks for no restriction', (tester) async {
    recordRequests(tester);
    useDisplay(tester, const Size(1600, 2560), 1.5); // 1067 x 1707 dp

    await OrientationRule().apply();

    expect(requests, [<String>[]]);
  });

  testWidgets('a tablet in landscape is judged by its short side',
      (tester) async {
    recordRequests(tester);
    useDisplay(tester, const Size(2560, 1600), 1.5); // 1707 x 1067 dp

    await OrientationRule().apply();

    expect(requests, [<String>[]]);
  });

  testWidgets('an unchanged display asks nothing again', (tester) async {
    recordRequests(tester);
    useDisplay(tester, const Size(1080, 2400), 2.625);
    final rule = OrientationRule();

    await rule.apply();
    rule.didChangeMetrics(); // the keyboard opening, say
    await tester.pump();

    expect(requests, [portrait]);
  });

  testWidgets('a display reported smaller than the window still frees a tablet',
      (tester) async {
    // Measured on Android 16: unfolding a locked app left the reported
    // display at the folded size while the window was already 841 x 701 dp.
    recordRequests(tester);
    useDisplay(tester, const Size(1080, 2400), 2.625); // stale: 411 dp
    tester.view.physicalSize = const Size(2208, 1840); // the real window
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);

    await OrientationRule().apply();

    expect(requests, [<String>[]]);
  });

  testWidgets('folding and unfolding re-decides', (tester) async {
    recordRequests(tester);
    useDisplay(tester, const Size(2076, 2152), 2.625); // unfolded, 791 dp
    final rule = OrientationRule();
    await rule.apply();

    tester.view.display.size = const Size(1080, 2424); // folded, 411 dp
    tester.view.physicalSize = const Size(1080, 2424);
    rule.didChangeMetrics();
    await tester.pump();

    tester.view.display.size = const Size(2076, 2152); // unfolded again
    tester.view.physicalSize = const Size(2076, 2152);
    rule.didChangeMetrics();
    await tester.pump();

    expect(requests, [<String>[], portrait, <String>[]]);
  });
}
