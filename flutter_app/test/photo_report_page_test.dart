import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/models/photo_report_reason.dart';
import 'package:flutter_app/photo_report_page.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/services/visit_photos.dart';
import 'package:flutter_app/widgets/place_image.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The page a traveller writes a photo report on.
///
/// Three of these tests are about one thing: the key the attempt carries.
/// It is made once, when the page opens, because the whole point of it is
/// that a traveller who taps Send again after an answer was lost gets the
/// case the first attempt already opened instead of a 409 -- a key made per
/// attempt would be worse than none at all. It also has to be a key the
/// server will take: `_CLIENT_REF_RE` (main.py:13582) answers anything else
/// with 400 "Invalid request key", and that wording would reach the
/// traveller as the reason their report failed.
///
/// The rest pin what the page may not do: send twice while a send is in
/// flight, send with no category, let what was typed past the server's cap,
/// or trap anyone on the page while a send is out.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  /// Every report that went up, in order.
  late List<http.Request> reports;

  setUp(() => reports = []);

  /// Both seams are installed by every test here, so there is nothing to put
  /// back: reading either shipped field even once would build the real
  /// `IOClient` that the lazy seam exists to avoid. What is left behind
  /// refuses, so a test added later that forgets to install one fails loudly
  /// rather than reaching api.goyonders.com.
  tearDown(() {
    reportClient =
        MockClient((_) async => http.Response('no client in this test', 503));
    SupportService.client =
        MockClient((_) async => http.Response('no client in this test', 503));
  });

  const received = '{"status":"reported","case_ref":"GY-7K2M4Q",'
      '"conversation_ref":"c-9","status_label":"Received"}';

  /// Answer every report with what [answer] gives, recording the request.
  void serveReports(FutureOr<http.Response> Function(http.Request) answer) {
    reportClient = MockClient((req) async {
      reports.add(req);
      return answer(req);
    });
  }

  /// The categories an admin has set, as the server sends them.
  void serveCategories(List<List<String>> rows) {
    SupportService.client = MockClient((_) async => http.Response(
        json.encode({
          'categories': [
            for (final row in rows) {'key': row[0], 'label': row[1]},
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'}));
  }

  final wrongPlace =
      kPhotoReportReasons.firstWhere((r) => r.key == 'wrong_place');

  /// What the page handed back, and whether it is gone.
  late PhotoReportReceipt? popped;
  late bool closed;

  /// Open the page over a host, the way the photo viewer will.
  Future<void> open(WidgetTester tester, {PhotoReportReason? reason}) async {
    popped = null;
    closed = false;
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    late BuildContext host;
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: Scaffold(body: Builder(builder: (c) {
        host = c;
        return const SizedBox.expand();
      })),
    ));
    unawaited(Navigator.of(host)
        .push(MaterialPageRoute<PhotoReportReceipt?>(
      builder: (_) => PhotoReportPage(
        placeId: 7,
        photoId: 12,
        placeName: 'Calton Hill',
        photoPath: '/uploads/p12.jpg',
        reason: reason,
      ),
    ))
        .then((value) {
      closed = true;
      popped = value;
    }));
    await tester.pumpAndSettle();
  }

  /// Press Send, scrolling it into view first: the page is a form, and on a
  /// short screen the button sits below the fold.
  Future<void> tapSend(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Send report'));
    await tester.pump();
    await tester.tap(find.text('Send report'), warnIfMissed: false);
    await tester.pump();
  }

  Map<String, dynamic> bodyOf(http.Request req) =>
      json.decode(req.body) as Map<String, dynamic>;

  /// What Send will do if pressed. Asserting this rather than the absence of
  /// a report is the difference between a button that is disabled and a tap
  /// that merely failed to land on it.
  VoidCallback? sendAction(WidgetTester tester) => tester
      .widget<SoftButton>(find.widgetWithText(SoftButton, 'Send report'))
      .onPressed;

  testWidgets('the photo, the place and the chosen category are on screen',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);

    expect(find.text('Calton Hill'), findsOneWidget);
    expect(find.text('Wrong place'), findsOneWidget);
    expect(tester.widget<PlaceImage>(find.byType(PlaceImage)).path,
        '/uploads/p12.jpg',
        reason: 'a reported photo is an ordinary public spot photo');
  });

  testWidgets('the description stops at the cap the server enforces',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tester.enterText(find.byType(TextField), 'x' * 1200);
    await tester.pump();

    expect(find.text('1000/1000'), findsOneWidget,
        reason: 'the count is live and says where the cap is');
    await tapSend(tester);
    await tester.pumpAndSettle();
    expect((bodyOf(reports.single)['description'] as String).length, 1000);
  });

  testWidgets('Send sends nothing twice while a send is in flight',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    final hold = Completer<http.Response>();
    serveReports((_) => hold.future);

    await open(tester, reason: wrongPlace);
    await tapSend(tester);

    expect(reports, hasLength(1));
    expect(find.text('Sending your report…'), findsOneWidget,
        reason: 'a disabled button says why it is disabled');

    await tapSend(tester);
    expect(reports, hasLength(1));

    hold.complete(http.Response(received, 200));
    await tester.pumpAndSettle();
  });

  testWidgets('Send is disabled until a category is chosen, and says so',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester);

    expect(find.text("Choose what's wrong with this photo to send your report."),
        findsOneWidget);
    // The gate itself, not the absence of an effect: a tap that simply
    // missed the button would satisfy `reports` being empty just as well.
    expect(sendAction(tester), isNull);
    await tapSend(tester);
    expect(reports, isEmpty);
  });

  testWidgets('the category changes from a popover out of the row it is on',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
      ['spam', 'Spam'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tester.tap(find.text('Wrong place'));
    await tester.pumpAndSettle();
    expect(find.text('Spam'), findsOneWidget, reason: 'the admins\' list');

    await tester.tap(find.text('Spam'));
    await tester.pumpAndSettle();
    expect(find.text('Spam'), findsOneWidget);
    expect(find.text('Wrong place'), findsNothing);

    await tapSend(tester);
    await tester.pumpAndSettle();
    expect(bodyOf(reports.single)['reason'], 'spam');
  });

  testWidgets('what the traveller wrote goes up with the report',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tester.enterText(
        find.byType(TextField), 'This is the car park, not the falls.');
    await tapSend(tester);
    await tester.pumpAndSettle();

    expect(bodyOf(reports.single)['description'],
        'This is the car park, not the falls.');
  });

  testWidgets('the request key is one the server will accept', (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    // _CLIENT_REF_RE, main.py:13582. Anything else is 400 "Invalid request
    // key", shown to the traveller as the reason their report failed.
    expect(bodyOf(reports.single)['client_ref'],
        matches(RegExp(r'^[A-Za-z0-9_-]{8,64}$')));
  });

  testWidgets('a retry after a lost answer carries the same request key',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    var attempt = 0;
    serveReports((_) => ++attempt == 1
        ? http.Response('{"detail":"Service unavailable"}', 503)
        : http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();
    expect(find.byType(PhotoReportPage), findsOneWidget,
        reason: 'a failed send leaves them on the page to try again');

    await tapSend(tester);
    await tester.pumpAndSettle();

    expect(reports, hasLength(2));
    expect(bodyOf(reports[1])['client_ref'], bodyOf(reports[0])['client_ref'],
        reason: 'the same attempt, so the server hands back the same case');
  });

  testWidgets('Back works while a send is in flight', (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    final hold = Completer<http.Response>();
    serveReports((_) => hold.future);

    await open(tester, reason: wrongPlace);
    await tapSend(tester);

    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoReportPage), findsNothing);
    expect(closed, isTrue);
    expect(popped, isNull, reason: 'nothing to hand back: they left');

    // The answer landing after the page is gone must not throw.
    hold.complete(http.Response(received, 200));
    await tester.pumpAndSettle();
  });

  testWidgets('the receipt goes back to whoever opened the page',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    expect(find.byType(PhotoReportPage), findsNothing);
    expect(popped?.caseRef, 'GY-7K2M4Q');
    expect(popped?.conversationRef, 'c-9');
  });

  testWidgets('the admins\' own wording replaces what this build shipped with',
      (tester) async {
    // The rename trap report_categories.dart documents, one layer up: the
    // viewer hands over whatever the build shipped with, and the page must
    // show what the admins have since called it.
    serveCategories([
      ['wrong_place', 'Not this place at all'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);

    expect(find.text('Not this place at all'), findsOneWidget);
    expect(find.text('Wrong place'), findsNothing,
        reason: "the shipped label is this build's, not the admins'");
  });

  testWidgets('a reason the admins have switched off is not left on screen',
      (tester) async {
    // It would be refused -- the server answers 400 "Choose a reason" for a
    // key it no longer offers -- and a refusal arriving while the reason sits
    // plainly on the row reads as a fault in the app.
    serveCategories([
      ['spam', 'Spam'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);

    expect(find.text('Wrong place'), findsNothing);
    expect(find.text('Choose a reason'), findsOneWidget);
    expect(sendAction(tester), isNull,
        reason: 'nothing may be sent under a reason the server will refuse');
    expect(
      find.text("Choose what's wrong with this photo to send your report."),
      findsOneWidget,
    );
  });

  testWidgets('the reasons it shipped with stand in when the list will not come',
      (tester) async {
    // Reporting a photo must not depend on that call: an empty chooser is a
    // dead end, and these are the keys the server takes when no admin has
    // changed anything.
    SupportService.client =
        MockClient((_) async => http.Response('{"detail":"nope"}', 503));
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);

    expect(find.text('Wrong place'), findsOneWidget);
    expect(sendAction(tester), isNotNull);
  });

  testWidgets('the chooser works before the admins\' list has arrived',
      (tester) async {
    // The window the fallback in fetchReportReasons cannot cover: the call
    // is still out. A chooser that waits for it is a dead end for as long as
    // the round trip takes, on a page opened precisely to report something.
    SupportService.client =
        MockClient((_) => Completer<http.Response>().future);
    serveReports((_) => http.Response(received, 200));

    popped = null;
    closed = false;
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: PhotoReportPage(
        placeId: 7,
        photoId: 12,
        placeName: 'Calton Hill',
        photoPath: '/uploads/p12.jpg',
        reason: wrongPlace,
      ),
    ));
    await tester.pump();   // the fetch never answers; one frame is the point

    await tester.tap(find.text('Wrong place'));
    await tester.pumpAndSettle();

    expect(find.text('Spam'), findsOneWidget,
        reason: 'the shipped reasons stand in until the admins\' list lands');

    // Close it, then let the request's own 30-second deadline fall due:
    // `Future.timeout` is a real timer, and flutter_test refuses to end a
    // test still holding one.
    Navigator.of(tester.element(find.text('Spam'))).pop();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();

    // And the fallback lands, so the page is never left without reasons.
    expect(find.text('Wrong place'), findsOneWidget);
  });

  testWidgets('two pages do not share a request key', (tester) async {
    // A key fixed in the source would satisfy every other test here and
    // defeat the point: the server would hand the second report the first
    // one's case.
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    expect(reports, hasLength(2));
    expect(bodyOf(reports.first)['client_ref'],
        isNot(bodyOf(reports.last)['client_ref']));
  });

  testWidgets('choosing a reason is a popover, never a sheet', (tester) async {
    // The house rule. A bottom sheet with the same labels would pass every
    // other assertion about the chooser.
    serveCategories([
      ['wrong_place', 'Wrong place'],
      ['spam', 'Spam'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tester.tap(find.text('Wrong place'));
    await tester.pumpAndSettle();

    expect(find.text('Spam'), findsOneWidget, reason: 'the chooser is open');
    expect(find.byType(BottomSheet), findsNothing);
  });
}
