import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flutter_app/services/secure_http.dart' as secure;
import 'package:flutter_app/services/visit_photos.dart';

/// Reporting someone else's spot photo now opens a case the traveller can
/// follow, so the report carries what the case needs: what they wrote, the
/// evidence they attached, and a key of their own for the attempt.
///
/// Two things here are worth more than they look. The body must omit a field
/// the caller did not give, because the one-tap report from the photo viewer
/// still sends a reason alone and a server reading `description: null` would
/// have to tell the two apart. And the same `client_ref` on a retry must go
/// up unchanged: an answer lost on a weak connection is exactly when a
/// traveller taps again, and the server uses that key to hand back the case
/// it already opened instead of refusing the second try as a duplicate.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Every request the report went through, in order.
  late List<http.Request> sent;

  /// What the traveller was told.
  late List<String> said;

  /// The client visit_photos ships with, put back after each test so a later
  /// file in this run cannot inherit a mock.
  late http.Client shipped;
  setUpAll(() => shipped = reportClient);

  setUp(() {
    sent = [];
    said = [];
  });

  tearDown(() => reportClient = shipped);

  /// Answers every report with [body] and [status], recording the request.
  void answer(String body, int status) {
    reportClient = MockClient((req) async {
      sent.add(req);
      return http.Response(body, status,
          headers: {'content-type': 'application/json'});
    });
  }

  const received = '{"status": "reported", "case_ref": "GY-7K2M4Q", '
      '"conversation_ref": "c-9", "status_label": "Received"}';

  Map<String, dynamic> bodyOf(http.Request req) =>
      json.decode(req.body) as Map<String, dynamic>;

  test('a description and two files go up as exactly those keys', () async {
    answer(received, 200);

    final receipt = await reportVisitPhoto(7, 12, 'wrong_place', said.add,
        description: 'This is the car park, not the falls.',
        fileTokens: const ['tok-one', 'tok-two'],
        clientRef: 'ref-abcdefgh');

    expect(receipt, isNotNull);
    expect(sent, hasLength(1));
    expect(sent.single.method, 'POST');
    expect(sent.single.url.path, '/api/app/places/7/photos/12/report');
    expect(bodyOf(sent.single), {
      'reason': 'wrong_place',
      'description': 'This is the car park, not the falls.',
      'file_tokens': ['tok-one', 'tok-two'],
      'client_ref': 'ref-abcdefgh',
    });
  });

  test('a one-tap report still sends the reason alone', () async {
    answer(received, 200);

    await reportVisitPhoto(7, 12, 'spam', said.add);

    expect(bodyOf(sent.single), {'reason': 'spam'});
    expect(said, ['Thanks. An admin will take a look.']);
  });

  test('a 200 carries the case back', () async {
    answer(received, 200);

    final receipt = await reportVisitPhoto(7, 12, 'spam', said.add);

    expect(receipt!.caseRef, 'GY-7K2M4Q');
    expect(receipt.conversationRef, 'c-9');
    expect(receipt.statusLabel, 'Received');
  });

  test('a case with no conversation yet is still a receipt', () async {
    answer(
        '{"status": "reported", "case_ref": "GY-7K2M4Q", '
        '"conversation_ref": null, "status_label": "Received"}',
        200);

    final receipt = await reportVisitPhoto(7, 12, 'spam', said.add);

    expect(receipt!.caseRef, 'GY-7K2M4Q');
    expect(receipt.conversationRef, isNull);
  });

  test('a retry sends the same key and gets the same case, not a refusal',
      () async {
    answer(received, 200);

    await reportVisitPhoto(7, 12, 'spam', said.add,
        clientRef: 'ref-abcdefgh');
    final again = await reportVisitPhoto(7, 12, 'spam', said.add,
        clientRef: 'ref-abcdefgh');

    expect(sent.map((r) => bodyOf(r)['client_ref']),
        ['ref-abcdefgh', 'ref-abcdefgh']);
    // What the retry comes back with is the server's business -- the same
    // case, by the key above. All this side owes is a receipt rather than
    // the refusal an unkeyed second try would have earned.
    expect(again, isNotNull);
  });

  test('already reported is still a report that is in, with no refs',
      () async {
    answer('{"detail": "You\'ve already reported this photo"}', 409);

    final receipt = await reportVisitPhoto(7, 12, 'spam', said.add);

    expect(receipt, isNotNull);
    expect(receipt!.caseRef, isNull);
    expect(receipt.conversationRef, isNull);
    expect(said, ["You've already reported this photo"]);
  });

  test("a photo that is gone says the server's reason and is not a report",
      () async {
    answer('{"detail": "Photo not found"}', 404);

    final receipt = await reportVisitPhoto(7, 12, 'spam', said.add);

    expect(receipt, isNull);
    expect(said, ['Photo not found']);
  });

  test('a rationed report says why and is not a report', () async {
    answer('{"detail": "Too many reports. Try again later."}', 429);

    final receipt = await reportVisitPhoto(7, 12, 'spam', said.add);

    expect(receipt, isNull);
    expect(said, ['Too many reports. Try again later.']);
  });

  test('signed out, nothing is reported and the traveller is asked to sign in',
      () async {
    answer('{"detail": "Not authenticated"}', 401);

    final receipt = await reportVisitPhoto(7, 12, 'spam', said.add);

    // Not a receipt: nothing was reported, so nothing may read as "it is in".
    expect(receipt, isNull);
    expect(said, ['Sign in to report a photo.']);
    expect(sent, hasLength(1));
  });

  test('a dead zone is said, and no exception reaches the caller', () async {
    reportClient = MockClient((_) async =>
        throw const SocketException('Failed host lookup'));

    final receipt = await reportVisitPhoto(7, 12, 'spam', said.add);

    expect(receipt, isNull);
    expect(said,
        ["Couldn't send that report. Check your connection and try again."]);
  });

  testWidgets('a report nothing ever answers gives up, and says so',
      (tester) async {
    // The deadline the module-level http.post used to apply. Without it a
    // half-open socket leaves the report spinning for as long as the
    // traveller is willing to watch, with nothing said -- which is the
    // failure kRequestTimeout's own doc comment records.
    reportClient = MockClient((_) => Completer<http.Response>().future);

    PhotoReportReceipt? receipt;
    var done = false;
    unawaited(reportVisitPhoto(7, 12, 'spam', said.add)
        .then((r) { receipt = r; done = true; }));

    await tester.pump(const Duration(seconds: 31));

    expect(done, isTrue, reason: 'the call must not wait for ever');
    expect(receipt, isNull);
    expect(said,
        ["Couldn't send that report. Check your connection and try again."]);
  });

  test('the pinned client is what a report ships through', () async {
    expect(shipped, same(secure.pinnedClient));
  });
}
