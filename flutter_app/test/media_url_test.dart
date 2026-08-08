import 'package:flutter_app/api_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final base = ApiConfig.baseUrl;

  test('relative upload paths are prefixed with the API origin', () {
    expect(ApiConfig.mediaUrl('/uploads/abc.jpg'), '$base/uploads/abc.jpg');
  });

  test('a path missing its leading slash still resolves correctly', () {
    expect(ApiConfig.mediaUrl('uploads/abc.jpg'), '$base/uploads/abc.jpg');
  });

  test('absolute provider avatars are returned untouched', () {
    // The regression: social sign-in stores the provider's own URL. Prefixing
    // it produced "https://api.goyonders.comhttps://lh3…" and never loaded.
    const google = 'https://lh3.googleusercontent.com/a/ACg8ocK=s96-c';
    expect(ApiConfig.mediaUrl(google), google);
    expect(ApiConfig.mediaUrl('http://example.com/a.png'),
        'http://example.com/a.png');
  });

  test('missing, empty and non-string values yield null for a placeholder', () {
    expect(ApiConfig.mediaUrl(null), isNull);
    expect(ApiConfig.mediaUrl(''), isNull);
    expect(ApiConfig.mediaUrl('   '), isNull);
    expect(ApiConfig.mediaUrl(42), isNull);
  });
}
