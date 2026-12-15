import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/models/photo_report_reason.dart';
import 'package:flutter_app/photo_report_page.dart';
import 'package:flutter_app/services/photo_crop.dart';
import 'package:flutter_app/services/photo_safety.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/services/visit_photos.dart';
import 'package:flutter_app/support_chat_page.dart';
import 'package:flutter_app/widgets/place_image.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';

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
///
/// The pictures a report carries are the last group. Two of those tests are
/// about limits the server also holds (`CASE_FILES_PER_REPORT` = 5 and
/// `CASE_FILE_MAX_BYTES` = 10 MB), caught here while the traveller is still
/// choosing rather than as a 400 against a finished report. One is about
/// what must NOT happen: the on-device NSFW check never sees these bytes,
/// because a report whose whole point is explicit content would be the first
/// thing that check refused.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  /// Every report that went up, in order.
  late List<http.Request> reports;

  /// Every picture that went up, in order.
  late List<http.Request> uploads;

  /// Every call SupportService made, in order -- the categories, the
  /// pictures, and anything written into a conversation, which is what lets
  /// [expectNoMessagePosted] assert on the last of those never happening.
  late List<http.Request> supportCalls;

  /// 'upload' or 'report', in the order each call left the page. Two counts
  /// cannot tell "both pictures, then the report" from the other way round.
  late List<String> calls;

  setUp(() {
    reports = [];
    uploads = [];
    supportCalls = [];
    calls = [];
  });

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

  /// The picker seams go back to refusing for the same reason, and the
  /// safety override with them: a test added later that picks without
  /// installing a seam must fail loudly rather than open the real gallery.
  tearDown(() {
    multiPickSeam =
        ({required int limit}) async => throw StateError('no picker here');
    PhotoCrop.pickSeam =
        ({required ImageSource source}) async => throw StateError('no picker');
    PhotoSafety.resetForTest();
  });

  const received = '{"status":"reported","case_ref":"GY-7K2M4Q",'
      '"conversation_ref":"c-9","status_label":"Received"}';

  /// Answer every report with what [answer] gives, recording the request.
  void serveReports(FutureOr<http.Response> Function(http.Request) answer) {
    reportClient = MockClient((req) async {
      reports.add(req);
      calls.add('report');
      return answer(req);
    });
  }

  /// The categories an admin has set, as the server sends them.
  void serveCategories(List<List<String>> rows) {
    SupportService.client = MockClient((req) async {
      supportCalls.add(req);
      return req.url.path.endsWith('/messages')
          ? _thread()
          : _categories(rows);
    });
  }

  /// Both of the page's SupportService calls, from the one client: the
  /// categories it opens with and the pictures it sends before the report.
  /// [upload] answers the nth picture, counting from 1; the default hands
  /// back a token named after it, so a report's tokens say which upload won
  /// them.
  void serveUploads(
      {FutureOr<http.Response> Function(int nth)? upload,
      List<List<String>> categories = const [
        ['wrong_place', 'Wrong place'],
      ]}) {
    SupportService.client = MockClient((req) async {
      supportCalls.add(req);
      if (req.url.path.endsWith('/messages')) return _thread();
      if (!req.url.path.endsWith('/api/app/support/files')) {
        return _categories(categories);
      }
      uploads.add(req);
      calls.add('upload');
      return upload == null
          ? _uploaded('tok-${uploads.length}')
          : await upload(uploads.length);
    });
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

  /// Let a send's awaits run on while it is still in flight.
  ///
  /// Not `pumpAndSettle`: the button spins for as long as the send is out, so
  /// settling would pump until the upload's own 60-second deadline
  /// (support_service.dart:345) fell due and the send failed of thirst.
  Future<void> runSend(WidgetTester tester) async {
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump();
    }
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

  // -- The receipt, in all three shapes the server sends one ---------------

  /// The one thing this page may never do, whatever the receipt holds: the
  /// server already wrote the receipt line into the reporter's thread
  /// (`CASE_RECEIVED_TEXT`, main.py:13583), so a message of the page's own
  /// would open the chat saying it twice.
  void expectNoMessagePosted() {
    expect(
      [...supportCalls, ...reports].where(
          (r) => r.method == 'POST' && r.url.path.endsWith('/messages')),
      isEmpty,
      reason: 'the server posts the receipt line itself',
    );
  }

  testWidgets('the case and the status the server sent become the page',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    expect(find.text('Case GY-7K2M4Q'), findsOneWidget);
    // The server's own word for where it stands, not this build's.
    expect(find.text('Received'), findsOneWidget);
    // The form is gone: a sent report is not a thing to edit and send again.
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Send report'), findsNothing);
    expectNoMessagePosted();
  });

  testWidgets('Open conversation opens the thread the server named',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Open conversation'));
    await tester.pumpAndSettle();

    // The ref itself, not merely that something was pushed: a chat opened on
    // the general thread would satisfy the weaker assertion and show the
    // traveller somebody else's conversation.
    expect(tester.widget<SupportChatPage>(find.byType(SupportChatPage)).ref,
        'c-9');
    // Replaced, not stacked: Back out of the chat belongs to the photo they
    // reported, never to a form that has already been sent.
    //
    // skipOffstage: false is the whole assertion. A route under an opaque
    // one is offstage, so the ordinary finder answers "nothing" for a page
    // that is still sitting in the stack -- it cannot tell pushReplacement
    // from push, which is exactly what this is here to tell.
    expect(find.byType(PhotoReportPage, skipOffstage: false), findsNothing);
    expectNoMessagePosted();
  });

  testWidgets('a case with no conversation yet offers nothing to open',
      (tester) async {
    // conversation_ref is null for a case that has none (visit_photos.dart:
    // 256). The case still stands, so the page says where the answer will
    // arrive rather than showing a button that leads nowhere.
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    // A status in words this build never shipped, so a hard-coded
    // 'Received' cannot pass for the server's own answer.
    serveReports((_) => http.Response(
        '{"status":"reported","case_ref":"GY-7K2M4Q",'
        '"status_label":"Under review"}',
        200));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    expect(find.text('Case GY-7K2M4Q'), findsOneWidget);
    expect(find.text('Under review'), findsOneWidget);
    expect(find.text('Open conversation'), findsNothing,
        reason: 'there is no conversation to open');
    expect(find.textContaining('GoYo Chat Support'), findsOneWidget,
        reason: 'not a dead end: it says where the answer arrives');
    expectNoMessagePosted();
  });

  testWidgets('a photo already reported reads as done, not as a blank page',
      (tester) async {
    // The 409: the report is in, and the server says nothing about the case
    // holding it, so every ref is null (visit_photos.dart:330). The page a
    // traveller reaches by reporting the same photo twice must not show
    // "Case null" or an action that cannot work.
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(
        '{"detail":"You have already reported this photo."}', 409));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    expect(find.text('Your report is in'), findsOneWidget);
    expect(find.textContaining('Case'), findsNothing,
        reason: 'there is no case number to show, so none is invented');
    expect(find.text('Open conversation'), findsNothing);
    expect(find.text('Send report'), findsNothing,
        reason: 'the report is in: this is a receipt, not a form to retry');
    expectNoMessagePosted();
  });

  testWidgets('Back from the receipt hands it to whoever opened the page',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();

    expect(find.byType(PhotoReportPage), findsNothing);
    expect(closed, isTrue);
    expect(popped?.caseRef, 'GY-7K2M4Q');
    expect(popped?.conversationRef, 'c-9');
    expectNoMessagePosted();
  });

  testWidgets('a swipe back hands the receipt over too', (tester) async {
    // The system's own Back, which on a phone is most of them. A page whose
    // header hands the receipt over and whose gesture hands back null is two
    // different pages depending on how the traveller leaves.
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(PhotoReportPage), findsNothing);
    expect(popped?.caseRef, 'GY-7K2M4Q');
    expectNoMessagePosted();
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
  // ── The pictures a report carries ────────────────────────────────────────

  /// A one-pixel PNG. The strip draws what it was handed, so a test's picks
  /// have to be bytes a decoder accepts.
  final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
      'AAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=');

  /// What the gallery was asked for, each time it was opened.
  late List<int> limits;

  /// The gallery hands back [files], whatever it was asked for: pickers do
  /// ignore the limit, which is the whole reason the page re-checks.
  void serveGallery(List<Uint8List> files) {
    limits = [];
    multiPickSeam = ({required int limit}) async {
      limits.add(limit);
      return [for (final bytes in files) XFile.fromData(bytes)];
    };
  }

  /// The camera hands back [bytes], or nothing when [bytes] is null.
  void serveCamera(Uint8List? bytes) {
    PhotoCrop.pickSeam =
        ({required ImageSource source}) async => XFile('/camera/shot.jpg');
    PhotoCrop.cropSeam = ({
      required String sourcePath,
      int? maxWidth,
      int? maxHeight,
      CropAspectRatio? aspectRatio,
      ImageCompressFormat compressFormat = ImageCompressFormat.jpg,
      int compressQuality = 90,
      List<PlatformUiSettings>? uiSettings,
    }) async =>
        bytes == null ? null : _InMemoryCrop(bytes);
  }

  /// The pictures on the strip. Each is drawn from the bytes in hand, which
  /// is what makes it a [MemoryImage] and not the page's [PlaceImage].
  Finder thumbs() => find.byWidgetPredicate(
      (w) => w is Image && w.image is MemoryImage,
      description: 'a picked picture');

  /// The row that opens the chooser, whichever of its two titles it carries.
  SoftListRow addRow(WidgetTester tester) => tester.widget<SoftListRow>(
      find.byWidgetPredicate((w) => w is SoftListRow && w.icon == Icons.add_photo_alternate_outlined));

  /// Open the chooser and take [from] -- 'Choose from gallery' or 'Take a
  /// photo'. The popover's own animation has to settle: flutter_test will
  /// not end a test still holding its timer.
  Future<void> addPicture(WidgetTester tester, String from) async {
    final row = find.text(addRow(tester).title);
    await tester.ensureVisible(row);
    await tester.pump();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing,
        reason: 'the house rule: a popover, never a sheet');
    await tester.tap(find.text(from));
    await tester.pumpAndSettle();
  }

  testWidgets('five pictures fill the strip, and the row then says so',
      (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));
    serveGallery([png, png, png]);

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Choose from gallery');
    expect(thumbs(), findsNWidgets(3));

    serveGallery([png, png]);
    await addPicture(tester, 'Choose from gallery');

    expect(thumbs(), findsNWidgets(5));
    expect(limits.single, 2, reason: 'the gallery is asked for what is left');
    // The cap reached is a disabled row that says why, not a row that
    // quietly does nothing when pressed.
    expect(addRow(tester).onTap, isNull);
    expect(addRow(tester).enabled, isFalse,
        reason: 'a row that takes no taps has to look like one');
    expect(find.text('Five pictures is all a report carries.'), findsOneWidget);
  });

  testWidgets('a sixth picture is refused, and the strip still holds five',
      (tester) async {
    // CASE_FILES_PER_REPORT = 5 (main.py:13579): the server claims the first
    // five and ignores the rest, so a sixth shown on the strip would be a
    // picture the traveller believes they sent.
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));
    serveGallery([png, png, png, png, png, png]);

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Choose from gallery');

    expect(thumbs(), findsNWidgets(5));
    expect(
        find.text(
            'A report carries 5 pictures, so the first 5 were kept.'),
        findsOneWidget);
  });

  testWidgets('taking one off frees a slot', (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));
    serveGallery([png, png, png, png, png]);

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Choose from gallery');
    expect(addRow(tester).onTap, isNull);

    await tester.tap(find.bySemanticsLabel('Remove this picture').first);
    await tester.pumpAndSettle();

    expect(thumbs(), findsNWidgets(4));
    expect(addRow(tester).onTap, isNotNull,
        reason: 'the slot that was freed can be filled again');
    expect(find.text('1 picture can still go with this report.'),
        findsOneWidget);
  });

  testWidgets('a picture over the limit is left out and the others go in',
      (tester) async {
    // CASE_FILE_MAX_BYTES = 10 MB (main.py:364). Said here, beside the ones
    // that went in, rather than as a 400 after Send.
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));
    final huge = Uint8List(kCaseFileMaxBytes + 1);
    serveGallery([png, huge, png]);

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Choose from gallery');

    expect(thumbs(), findsNWidgets(2), reason: 'its siblings still went in');
    expect(find.text('One picture was over 10 MB, so it was left out.'),
        findsOneWidget);
  });

  testWidgets('a cancelled pick says nothing', (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));
    serveGallery([]);

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Choose from gallery');

    expect(thumbs(), findsNothing);
    expect(find.byType(SnackBar), findsNothing,
        reason: 'a change of mind is not a failure');
  });

  testWidgets('a picker that fails says what to do about it', (tester) async {
    // A refused permission, the common one: no picture will work until it is
    // given back in Settings, so "try another photo" is the wrong advice.
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));
    final denied = PlatformException(code: 'photo_access_denied');
    multiPickSeam = ({required int limit}) async => throw denied;

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Choose from gallery');

    expect(thumbs(), findsNothing);
    expect(find.text(PhotoCrop.failureMessage(denied)), findsOneWidget);
  });

  testWidgets('the camera adds exactly one', (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));
    serveCamera(png);

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Take a photo');

    expect(thumbs(), findsOneWidget);
    expect(find.text('4 pictures can still go with this report.'),
        findsOneWidget);
  });

  testWidgets('a camera shot over the limit is left out too', (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));
    serveCamera(Uint8List(kCaseFileMaxBytes + 1));

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Take a photo');

    expect(thumbs(), findsNothing);
    expect(find.text('One picture was over 10 MB, so it was left out.'),
        findsOneWidget);
  });

  testWidgets('a camera shot nobody kept says nothing', (tester) async {
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));
    serveCamera(null);

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Take a photo');

    expect(thumbs(), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('the pictures cannot be changed while the report is going up',
      (tester) async {
    // The same rule the category row follows: nothing may be added or taken
    // off a report that is already on its way.
    serveUploads();
    final hold = Completer<http.Response>();
    serveReports((_) => hold.future);
    serveGallery([png]);

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Choose from gallery');
    expect(thumbs(), findsOneWidget);

    await tapSend(tester);
    await runSend(tester);

    expect(thumbs(), findsNothing);
    expect(find.byIcon(Icons.add_photo_alternate_outlined), findsNothing,
        reason: 'nothing to press while the report is in flight');

    hold.complete(http.Response(received, 200));
    await tester.pumpAndSettle();
  });

  testWidgets('the photo safety check never sees a report\'s pictures',
      (tester) async {
    // Deliberate, and the one assertion here that is about something not
    // happening. Evidence of explicit content is the whole point of an
    // explicit-content report, so PhotoSafety would refuse exactly the
    // reports that matter most. The server agrees: _store_case_file
    // (main.py:700) is the one upload path that skips the check.
    //
    // Reset before the override is installed: `check` caches its verdicts,
    // and a cached one would leave the override unused for the wrong reason.
    PhotoSafety.resetForTest();
    var consulted = false;
    PhotoSafety.classifierOverride = (bytes) async {
      consulted = true;
      return <double>[0, 1];
    };
    serveCategories([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReports((_) => http.Response(received, 200));
    serveGallery([png, png]);
    serveCamera(png);

    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Choose from gallery');
    await addPicture(tester, 'Take a photo');

    expect(thumbs(), findsNWidgets(3), reason: 'all three went in');
    expect(consulted, isFalse);
    expect(find.text(PhotoSafety.refusedMessage), findsNothing);
  });
  // -- Sending them: every picture first, then one report --------------------

  /// The tokens the report named, in order, or null when it named none.
  List<String>? tokensOf(http.Request req) =>
      (bodyOf(req)['file_tokens'] as List?)?.cast<String>();

  /// The pictures, then the report: pick [count] from the gallery and send.
  Future<void> pickAndSend(WidgetTester tester, int count) async {
    serveGallery([for (var i = 0; i < count; i++) png]);
    await open(tester, reason: wrongPlace);
    await addPicture(tester, 'Choose from gallery');
    await tapSend(tester);
  }

  testWidgets('both pictures go up before the one report that names them',
      (tester) async {
    // The order is the whole rule: `_claim_case_files` (main.py:13579) can
    // only claim a token that already exists, so a report sent first would
    // open a case with its evidence missing.
    serveUploads();
    serveReports((_) => http.Response(received, 200));

    await pickAndSend(tester, 2);
    await tester.pumpAndSettle();

    expect(calls, ['upload', 'upload', 'report']);
    expect(tokensOf(reports.single), ['tok-1', 'tok-2']);
  });

  testWidgets('a report with no pictures sends no upload at all',
      (tester) async {
    serveUploads();
    serveReports((_) => http.Response(received, 200));

    await open(tester, reason: wrongPlace);
    await tapSend(tester);
    await tester.pumpAndSettle();

    expect(uploads, isEmpty);
    expect(bodyOf(reports.single).containsKey('file_tokens'), isFalse,
        reason: 'no pictures is a field left out, not an empty list');
  });

  testWidgets('a retry re-sends neither a won token nor a new request key',
      (tester) async {
    // The two halves of a lost answer: the pictures are already on the
    // server, and the key still names the attempt the first Send began, so
    // the server hands back that case instead of refusing a duplicate.
    serveUploads();
    var attempt = 0;
    serveReports((_) => ++attempt == 1
        ? http.Response('{"detail":"Service unavailable"}', 503)
        : http.Response(received, 200));

    await pickAndSend(tester, 2);
    await tester.pumpAndSettle();
    expect(find.byType(PhotoReportPage), findsOneWidget,
        reason: 'a failed send leaves them on the page to try again');

    await tapSend(tester);
    await tester.pumpAndSettle();

    expect(uploads, hasLength(2), reason: 'both were already up');
    expect(tokensOf(reports[1]), ['tok-1', 'tok-2']);
    expect(bodyOf(reports[1])['client_ref'], bodyOf(reports[0])['client_ref']);
  });

  testWidgets('a picture that will not go up stops the send and is named',
      (tester) async {
    serveUploads(
        upload: (nth) async => nth == 2
            ? http.Response('{"detail":"That file is too big."}', 400)
            : _uploaded('tok-$nth'));
    serveReports((_) => http.Response(received, 200));

    await pickAndSend(tester, 3);
    await tester.pumpAndSettle();

    expect(reports, isEmpty,
        reason: 'a case opened now would be missing that picture');
    expect(uploads, hasLength(2), reason: 'the third was never attempted');
    expect(find.textContaining('Picture 2'), findsOneWidget);
    expect(find.textContaining('That file is too big.'), findsOneWidget);
    expect(find.byType(PhotoReportPage), findsOneWidget);
  });

  testWidgets('an upload that answers 200 with no token is a failure too',
      (tester) async {
    // support_service.dart:500 refuses it: the picture is on the server and
    // no report can ever claim it, so sending one that does not name it
    // would be a case with a picture missing.
    serveUploads(
        upload: (nth) async => http.Response('{"width":1,"height":1}', 200,
            headers: {'content-type': 'application/json; charset=utf-8'}));
    serveReports((_) => http.Response(received, 200));

    await pickAndSend(tester, 1);
    await tester.pumpAndSettle();

    expect(reports, isEmpty);
    expect(find.textContaining('Picture 1'), findsOneWidget);
  });

  testWidgets('a picture taken off the strip takes its token with it',
      (tester) async {
    // Bytes and token travel as one pair for exactly this: with two lists
    // side by side the indexes slip here, and the report names a token
    // belonging to a picture the traveller removed.
    final hold = Completer<http.Response>();
    serveUploads(
        upload: (nth) => nth == 3 ? hold.future : _uploaded('tok-$nth'));
    serveReports((_) => http.Response(received, 200));

    await pickAndSend(tester, 3);
    await tester.pumpAndSettle();
    // The third is still out; abandon it by going back to the strip.
    hold.complete(http.Response('{"detail":"Nope."}', 503));
    await tester.pumpAndSettle();
    expect(reports, isEmpty);

    await tester.tap(find.bySemanticsLabel('Remove this picture').first);
    await tester.pumpAndSettle();
    expect(thumbs(), findsNWidgets(2));

    await tapSend(tester);
    await tester.pumpAndSettle();

    expect(tokensOf(reports.single), ['tok-2', 'tok-4'],
        reason: 'the first picture left with its token; the third was '
            'uploaded again because it never won one');
  });

  testWidgets('the bar and the line count the pictures that have landed',
      (tester) async {
    // A true count, not an animation: uploadFile is one awaited send() with
    // no progress of its own (support_service.dart:477), so a bar that crept
    // along would be an invented number shown as a measurement.
    final hold = Completer<http.Response>();
    serveUploads(
        upload: (nth) => nth == 2 ? hold.future : _uploaded('tok-$nth'));
    serveReports((_) => http.Response(received, 200));

    await pickAndSend(tester, 2);
    await runSend(tester);

    expect(find.text('Picture 2 of 2'), findsOneWidget,
        reason: 'the first landed, so the second is the one going up');
    expect(
        tester.widget<SoftProgressBar>(find.byType(SoftProgressBar)).value, 0.5);
    expect(
        tester
            .widget<SoftProgressBar>(find.byType(SoftProgressBar))
            .semanticLabel,
        isNotNull);

    hold.complete(_uploaded('tok-2'));
    await tester.pumpAndSettle();

    expect(reports, hasLength(1));
  });
}

/// The categories answer, as the server sends it.
http.Response _categories(List<List<String>> rows) => http.Response(
    json.encode({
      'categories': [
        for (final row in rows) {'key': row[0], 'label': row[1]},
      ],
    }),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'});

/// One conversation with nothing said in it yet, as the messages route
/// answers: enough for the page the receipt opens to build on.
http.Response _thread() => http.Response(
    json.encode({
      'conversation': {
        'ref': 'c-9',
        'kind': 'case',
        'title': 'Case GY-7K2M4Q',
        'unread': 0,
      },
      'messages': <Object>[],
    }),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'});

/// One picture accepted, as `/api/app/support/files` answers.
http.Response _uploaded(String token) => http.Response(
    json.encode({'file_token': token, 'width': 1, 'height': 1, 'bytes': 70}),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'});

/// The cropper's output, without a file on disk: [PhotoCrop.pick] reads the
/// bytes and then deletes the path, and a path that is not there is already
/// handled.
class _InMemoryCrop implements CroppedFile {
  _InMemoryCrop(this._bytes);

  final Uint8List _bytes;

  @override
  String get path => '/cache/report_file_test.jpg';

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
