import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/models/photo_report_reason.dart';
import 'package:flutter_app/services/report_categories.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// What the report sheet is offered: the admins' list wherever the server
/// sends one, the shipped list whenever it cannot.
///
/// The two halves pinned here are the ones that are easy to get wrong. The
/// label is the server's, because admins rename a category and the app must
/// not keep saying the old word; the icon is ours, because the server never
/// sends one -- which means a key this build predates needs a fallback icon
/// rather than being dropped. And none of it may stand between a traveller
/// and reporting a photo: a failed call is the six shipped reasons, never an
/// empty sheet.
void main() {
  /// Every request the fetch put on the wire, so a test can read its method
  /// and path.
  late List<http.Request> sent;

  setUp(() => sent = []);

  /// Every test here installs its own client, so there is nothing to put
  /// back: reading the shipped field even once would build the real
  /// `IOClient` that the lazy seam exists to avoid. What is left behind
  /// refuses instead, so a test added later that forgets `serve` fails
  /// loudly rather than reaching api.goyonders.com.
  tearDown(() => SupportService.client =
      MockClient((_) async => http.Response('no client in this test', 503)));

  /// Answer every request with [body] and [status].
  void serve(String body, {int status = 200}) {
    SupportService.client = MockClient((req) async {
      sent.add(req);
      return http.Response(body, status,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
  }

  /// Fail every request the way a dead zone does.
  void breakDown(Object error) {
    SupportService.client = MockClient((req) async {
      sent.add(req);
      throw error;
    });
  }

  /// The icon the shipped list gives [key], for saying "ours, not the
  /// fallback" without copying the icon into the expectation.
  IconData shippedIcon(String key) =>
      kPhotoReportReasons.firstWhere((r) => r.key == key).icon;

  test('a key this build has never heard of is offered with a flag', () async {
    serve(jsonEncode({
      'categories': [
        {'key': 'dangerous', 'label': 'Dangerous activity'},
      ],
    }));

    final reasons = await fetchReportReasons();

    expect(sent.single.method, 'GET');
    expect(sent.single.url,
        Uri.parse('${ApiConfig.baseUrl}/api/app/report-categories'));
    expect(reasons.single.key, 'dangerous');
    expect(reasons.single.label, 'Dangerous activity',
        reason: "the server's label is all we have for a new category");
    expect(reasons.single.icon, Icons.flag_outlined);
  });

  test("a renamed key keeps our icon and takes the server's label", () async {
    serve(jsonEncode({
      'categories': [
        {'key': 'spam', 'label': 'Junk or advertising'},
      ],
    }));

    final reasons = await fetchReportReasons();

    expect(reasons.single.key, 'spam');
    expect(reasons.single.label, 'Junk or advertising',
        reason: 'showing the shipped "Spam" here would be stale wording');
    expect(reasons.single.icon, shippedIcon('spam'));
    expect(reasons.single.icon, isNot(Icons.flag_outlined));
  });

  test("the order is the server's, not the shipped order", () async {
    serve(jsonEncode({
      'categories': [
        {'key': 'legal', 'label': 'Copyright or legal issue'},
        {'key': 'dangerous', 'label': 'Dangerous activity'},
        {'key': 'spam', 'label': 'Spam'},
      ],
    }));

    final reasons = await fetchReportReasons();

    expect([for (final r in reasons) r.key], ['legal', 'dangerous', 'spam']);
  });

  test('a dead zone falls back to exactly the shipped reasons', () async {
    breakDown(const SocketException('no route to host'));

    expect(await fetchReportReasons(), orderedEquals(kPhotoReportReasons));
    expect(sent, hasLength(1), reason: 'the call was really attempted');
  });

  test('a server that refuses falls back to exactly the shipped reasons',
      () async {
    serve(jsonEncode({'detail': 'Something went wrong'}), status: 500);

    expect(await fetchReportReasons(), orderedEquals(kPhotoReportReasons));
  });

  test('a 200 that cannot be read falls back to exactly the shipped reasons',
      () async {
    serve('<html>502 Bad Gateway</html>');

    expect(await fetchReportReasons(), orderedEquals(kPhotoReportReasons));
  });

  test('no reasons at all falls back rather than showing an empty sheet',
      () async {
    serve(jsonEncode({'categories': []}));

    expect(await fetchReportReasons(), orderedEquals(kPhotoReportReasons));
  });

  test('a row with no key is dropped, the rest of the list still offered',
      () async {
    serve(jsonEncode({
      'categories': [
        {'key': '', 'label': 'Nameless'},
        {'key': 'spam', 'label': 'Spam'},
      ],
    }));

    final reasons = await fetchReportReasons();

    expect([for (final r in reasons) r.key], ['spam']);
  });

  test('a row with no words is dropped too: it could be chosen, unread',
      () async {
    // The other way round from the key. A reason with no key cannot be sent
    // at all; one with no label CAN be, which is worse -- the popover offers
    // an icon with nothing beside it and the report goes in under a reason
    // the traveller never read. Spaces count as none.
    serve(jsonEncode({
      'categories': [
        {'key': 'blank', 'label': ''},
        {'key': 'spaces', 'label': '   '},
        {'key': 'missing'},
        {'key': 'spam', 'label': 'Spam'},
      ],
    }));

    final reasons = await fetchReportReasons();

    expect([for (final r in reasons) r.key], ['spam']);
  });
}
