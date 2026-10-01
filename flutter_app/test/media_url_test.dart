import 'package:flutter_app/api_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final base = ApiConfig.baseUrl;
  final media = ApiConfig.mediaBase;

  group('uploads resolve to the CDN, not the API', () {
    // Going via the API meant a 302 round trip to our own server before the
    // bytes were even requested — paid once per image, on every load.
    test('an upload path points straight at the media host', () {
      expect(ApiConfig.mediaUrl('/uploads/abc.jpg'), '$media/abc.jpg');
    });

    test('a path missing its leading slash resolves the same way', () {
      expect(ApiConfig.mediaUrl('uploads/abc.jpg'), '$media/abc.jpg');
    });

    test('a non-upload relative path still goes to the API', () {
      expect(ApiConfig.mediaUrl('/static/logo.png'), '$base/static/logo.png');
    });

    test('a traversal attempt is not treated as an upload key', () {
      expect(ApiConfig.mediaUrl('/uploads/../secret'), isNot(contains(media)));
    });
  });

  group('variants pick a stored size', () {
    // These suffixes mirror variant_key() in main.py. The keys are derived,
    // never stored, so if the two ever disagree every image 404s.
    test('thumb and medium swap the extension for a webp suffix', () {
      expect(ApiConfig.mediaUrl('/uploads/abc.jpg', variant: ImageVariant.thumb),
          '$media/abc_th.webp');
      expect(ApiConfig.mediaUrl('/uploads/abc.jpg', variant: ImageVariant.medium),
          '$media/abc_md.webp');
    });

    test('full keeps the original key untouched', () {
      expect(ApiConfig.mediaUrl('/uploads/abc.jpg', variant: ImageVariant.full),
          '$media/abc.jpg');
    });

    test('a uuid name with dashes survives; only the extension changes', () {
      expect(
          ApiConfig.mediaUrl('/uploads/e7-33-98b.png',
              variant: ImageVariant.thumb),
          '$media/e7-33-98b_th.webp');
    });

    test('an absolute URL has no variants and is never rewritten', () {
      // Provider avatars and the picsum fallback are not ours to resize.
      const google = 'https://lh3.googleusercontent.com/a/ACg8ocK=s96-c';
      expect(ApiConfig.mediaUrl(google, variant: ImageVariant.thumb), google);
    });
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
    expect(ApiConfig.mediaUrl('/uploads/'), isNull);
  });

  group('mediaPath', () {
    // The signed-in avatar is stored in three forms. The two absolute ones
    // pass through mediaUrl untouched, so a thumb request for them fetched
    // the full original — in the locked nav bar too.
    test('missing and blank values yield null', () {
      expect(ApiConfig.mediaPath(null), isNull);
      expect(ApiConfig.mediaPath(''), isNull);
      expect(ApiConfig.mediaPath('   '), isNull);
    });

    test('an API-host upload URL becomes the relative upload path', () {
      expect(ApiConfig.mediaPath('$base/uploads/abc.jpg'), '/uploads/abc.jpg');
    });

    test('a CDN URL becomes the relative upload path', () {
      expect(ApiConfig.mediaPath('$media/abc.jpg'), '/uploads/abc.jpg');
    });

    test('a provider avatar is not ours and stays unchanged', () {
      const google = 'https://lh3.googleusercontent.com/a/abc=s96-c';
      expect(ApiConfig.mediaPath(google), google);
    });

    test('a relative path is already canonical and stays unchanged', () {
      expect(ApiConfig.mediaPath('/uploads/abc.jpg'), '/uploads/abc.jpg');
      expect(ApiConfig.mediaPath('uploads/abc.jpg'), 'uploads/abc.jpg');
    });

    test('surrounding whitespace is trimmed', () {
      expect(ApiConfig.mediaPath('  $base/uploads/abc.jpg \n'),
          '/uploads/abc.jpg');
      expect(ApiConfig.mediaPath(' /uploads/abc.jpg '), '/uploads/abc.jpg');
    });

    test('the canonical form gets the thumb that the absolute one could not', () {
      expect(
          ApiConfig.mediaUrl(ApiConfig.mediaPath('$base/uploads/abc.jpg'),
              variant: ImageVariant.thumb),
          ApiConfig.mediaUrl('/uploads/abc.jpg', variant: ImageVariant.thumb));
      expect(
          ApiConfig.mediaUrl(ApiConfig.mediaPath('$media/abc.jpg'),
              variant: ImageVariant.thumb),
          '$media/abc_th.webp');
    });
  });
}
