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

  void useDisplay(WidgetTester tester, Size physical, double ratio) {
    tester.view.display.size = physical;
    tester.view.display.devicePixelRatio = ratio;
    addTearDown(tester.view.display.reset);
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

  group('shortestSideDp', () {
    test('is the short side in logical pixels, either way round', () {
      expect(OrientationRule.shortestSideDp(const Size(1080, 2400), 2.625),
          closeTo(411.4, 0.1));
      expect(OrientationRule.shortestSideDp(const Size(2560, 1600), 1.5),
          closeTo(1066.7, 0.1));
    });

    test('a display with no pixel ratio is unknown, which keeps the lock', () {
      // 1080 / 0 would be Infinity, and Infinity is no phone.
      expect(OrientationRule.shortestSideDp(const Size(1080, 2400), 0), 0);
      expect(OrientationRule.shortestSideDp(const Size(1080, 2400), -1), 0);
      expect(OrientationRule.shortestSideDp(
          const Size(1080, 2400), double.nan), 0);
    });
  });

  testWidgets('a request the platform refused is asked again', (tester) async {
    var refuse = true;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          if (refuse) throw PlatformException(code: 'detached');
          requests.add(List<String>.from(call.arguments as List));
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    useDisplay(tester, const Size(1080, 2400), 2.625);
    final rule = OrientationRule();

    await expectLater(rule.apply(), throwsA(isA<PlatformException>()));
    refuse = false;
    await rule.apply();

    expect(requests, [portrait]);
  });

  testWidgets('folding and unfolding re-decides', (tester) async {
    recordRequests(tester);
    useDisplay(tester, const Size(2076, 2152), 2.625); // unfolded, 791 dp
    final rule = OrientationRule();
    await rule.apply();

    tester.view.display.size = const Size(1080, 2424); // folded, 411 dp
    rule.didChangeMetrics();
    await tester.pump();

    tester.view.display.size = const Size(2076, 2152); // unfolded again
    rule.didChangeMetrics();
    await tester.pump();

    expect(requests, [<String>[], portrait, <String>[]]);
  });
}
