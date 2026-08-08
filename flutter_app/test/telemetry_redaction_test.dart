import 'package:flutter_app/services/telemetry_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// GoYo's API paths carry the account email and other identifiers, so latency
/// reporting would quietly become a log of who uses the app unless every path
/// is templated first. This is the function that prevents that.
void main() {
  String r(String p) => TelemetryService.redactPath(p);

  test('an email in the path is replaced', () {
    expect(r('/api/app/user/ada@example.com'), '/api/app/user/{email}');
    expect(r('/api/connect/profile/ada@example.com/details'),
        '/api/connect/profile/{email}/details');
    expect(r('/api/app/users/ada@example.com/saved-places/42'),
        '/api/app/users/{email}/saved-places/{id}');
  });

  test('numeric ids are replaced', () {
    expect(r('/api/app/places/17/visit'), '/api/app/places/{id}/visit');
    expect(r('/api/connect/chat/9/messages'), '/api/connect/chat/{id}/messages');
  });

  test('long hex identifiers are replaced', () {
    // Upload keys and mesh node ids are long hex — distinctive enough to be
    // an identifier, so they must not survive into telemetry.
    expect(r('/uploads/8f14e45fceea167a5a36dedd4bea2543'), '/uploads/{id}');
    expect(r('/api/app/mesh/9a0ca4bb8911e8fad4d08e9b'), '/api/app/mesh/{id}');
  });

  test('ordinary route words survive, so the metric stays useful', () {
    expect(r('/api/app/places'), '/api/app/places');
    expect(r('/api/app/itinerary/build'), '/api/app/itinerary/build');
    expect(r('/api/auth/signup/send-code'), '/api/auth/signup/send-code');
    expect(r('/api/app/categories'), '/api/app/categories');
  });

  test('short alphanumerics are not mistaken for identifiers', () {
    // "in-bounds" and "v2" are route words, not ids.
    expect(r('/api/app/places/in-bounds'), '/api/app/places/in-bounds');
    expect(r('/api/v2/home'), '/api/v2/home');
  });

  test('edge cases do not throw', () {
    expect(r(''), '');
    expect(r('/'), '/');
    expect(r('/api/app/user/'), '/api/app/user/');
  });
}
