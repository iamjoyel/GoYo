import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/json_body.dart';

/// Two completion paths decoded the response body BEFORE checking the status
/// code. A 500 answers with an HTML error page, so the decode threw, and the
/// catch that caught it was the store-and-forward branch commented "No network
/// (hill top, dead zone)". The claim was queued and the spot ticked locally;
/// the next sync replayed it, got the same rejection, and un-ticked it. The
/// traveller saw a green tick appear at the summit and vanish minutes later.
void main() {
  group('decodeJsonMap', () {
    test('a JSON object comes back as a map', () {
      final m = decodeJsonMap('{"level": 3, "detail": "ok"}');
      expect(m, isNotNull);
      expect(m!['level'], 3);
    });

    test('an HTML error page is not a crash and not a map', () {
      const body = '<html><head><title>502 Bad Gateway</title></head></html>';
      expect(decodeJsonMap(body), isNull,
          reason: 'this is the exact body that used to throw a '
              'FormatException and get mistaken for being offline');
    });

    test('an empty body is not a map', () {
      expect(decodeJsonMap(''), isNull);
    });

    test('a JSON array is valid JSON but is not an object', () {
      expect(decodeJsonMap('[1, 2, 3]'), isNull);
    });

    test('a bare JSON string or number is not an object either', () {
      expect(decodeJsonMap('"hello"'), isNull);
      expect(decodeJsonMap('42'), isNull);
      expect(decodeJsonMap('null'), isNull);
    });

    test('truncated JSON does not throw', () {
      expect(decodeJsonMap('{"detail": "half a mess'), isNull);
    });
  });

  group('detailFrom', () {
    test('reads the API error message', () {
      expect(detailFrom('{"detail": "Get within 150 m of the spot"}'),
          'Get within 150 m of the spot');
    });

    test('a body with no detail is an empty string, never null', () {
      expect(detailFrom('{"level": 2}'), '');
    });

    test('an unparseable body is an empty string, never a throw', () {
      expect(detailFrom('<html>502</html>'), '');
      expect(detailFrom(''), '');
    });

    test('a non-string detail is still readable', () {
      // FastAPI validation errors put a list here.
      expect(detailFrom('{"detail": 422}'), '422');
    });
  });
}
