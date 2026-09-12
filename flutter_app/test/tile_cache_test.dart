import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/services/tile_cache.dart';

/// tile_cache.dart was written in response to a production map incident and
/// had no test file at all, which is how its hardcoded User-Agent came to sit
/// on OpenStreetMap's blocklist unnoticed for a whole release.
///
/// The block is the thing worth pinning: OSM answers a refused request with
/// **HTTP 200 carrying a valid 256x256 PNG that reads "403 Access blocked"**,
/// plus an `x-blocked` header. Status code and magic bytes both pass, so the
/// refusal was written into the permanent cache as if it were map data, and
/// every later view of that tile served it back.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The first bytes of a real PNG.
  Uint8List png([int size = 64]) {
    final b = Uint8List(size);
    b[0] = 0x89;
    b[1] = 0x50;
    b[2] = 0x4E;
    b[3] = 0x47;
    return b;
  }

  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('goyo_tiles_test');
    TileCache.instance.resetForTest(dir: tmp);
  });
  tearDown(() {
    TileCache.instance.client = http.Client();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  File tileFile(int z, int x, int y) =>
      File('${tmp.path}${Platform.pathSeparator}${z}_${x}_$y.png');

  group('a blocked response is refused, not cached', () {
    test('an x-blocked 200 carrying a valid PNG still fails the tile', () async {
      TileCache.instance.client = MockClient((_) async => http.Response.bytes(
            png(6987), // a valid PNG, exactly as OSM sends it
            200,
            headers: {
              'content-type': 'image/png',
              'x-blocked':
                  'Access denied. See https://operations.osmfoundation.org/'
                      'policies/tiles/',
            },
          ));

      await expectLater(
        TileCache.instance.tileBytes('https://tile.example/5/15/10.png',
            5, 15, 10, const {}),
        throwsA(isA<Exception>()),
      );
    });

    test('and nothing is written to disk for it', () async {
      TileCache.instance.client = MockClient((_) async => http.Response.bytes(
            png(6987),
            200,
            headers: {'x-blocked': 'Access denied'},
          ));
      try {
        await TileCache.instance.tileBytes(
            'https://tile.example/5/15/10.png', 5, 15, 10, const {});
      } catch (_) {}
      expect(tileFile(5, 15, 10).existsSync(), isFalse,
          reason: 'caching the refusal is what turned a temporary block into '
              'permanent holes in the map');
    });

    test('a good tile has no such header and is kept', () async {
      TileCache.instance.client =
          MockClient((_) async => http.Response.bytes(png(21851), 200));
      final bytes = await TileCache.instance.tileBytes(
          'https://tile.example/5/15/10.png', 5, 15, 10, const {});
      expect(bytes.length, 21851);
      expect(tileFile(5, 15, 10).existsSync(), isTrue);
    });
  });

  group('the User-Agent actually sent', () {
    test('is the identifying one, not a generic string', () async {
      String? sent;
      TileCache.instance.client = MockClient((req) async {
        sent = req.headers['User-Agent'];
        return http.Response.bytes(png(), 200);
      });
      await TileCache.instance
          .tileBytes('https://tile.example/1/2/3.png', 1, 2, 3, const {});

      expect(sent, ApiConfig.userAgent);
      expect(sent, isNot(contains('offline maps')),
          reason: 'that exact string is the one OSM blocks');
      expect(sent, contains('goyonders.com'),
          reason: "OSM's policy wants a way to contact whoever is asking");
    });

    test('a caller-supplied agent wins, because flutter_map supplies one',
        () async {
      String? sent;
      TileCache.instance.client = MockClient((req) async {
        sent = req.headers['User-Agent'];
        return http.Response.bytes(png(), 200);
      });
      await TileCache.instance.tileBytes('https://tile.example/1/2/3.png', 1, 2,
          3, const {'User-Agent': 'flutter_map (com.goyonders.goyo)'});
      expect(sent, 'flutter_map (com.goyonders.goyo)');
    });
  });

  group('a corrupt cached tile', () {
    test('is thrown away and refetched, not served forever', () async {
      // What a kill mid-write used to leave behind.
      tileFile(4, 7, 5)
        ..createSync(recursive: true)
        ..writeAsBytesSync(Uint8List.fromList([0, 1, 2, 3, 4, 5, 6, 7, 8]));

      var fetched = 0;
      TileCache.instance.client = MockClient((_) async {
        fetched++;
        return http.Response.bytes(png(120), 200);
      });

      final bytes = await TileCache.instance
          .tileBytes('https://tile.example/4/7/5.png', 4, 7, 5, const {});
      expect(fetched, 1, reason: 'the junk on disk must not be returned');
      expect(bytes.length, 120);
      expect(TileCache.looksLikePng(tileFile(4, 7, 5).readAsBytesSync()),
          isTrue);
    });

    test('a good cached tile is served without a request', () async {
      tileFile(4, 7, 5)
        ..createSync(recursive: true)
        ..writeAsBytesSync(png(99));

      var fetched = 0;
      TileCache.instance.client = MockClient((_) async {
        fetched++;
        return http.Response.bytes(png(), 200);
      });

      final bytes = await TileCache.instance
          .tileBytes('https://tile.example/4/7/5.png', 4, 7, 5, const {});
      expect(fetched, 0, reason: 'this is what makes the map work offline');
      expect(bytes.length, 99);
    });
  });

  group('looksLikePng', () {
    test('accepts the magic bytes and rejects anything else', () {
      expect(TileCache.looksLikePng(png()), isTrue);
      expect(
          TileCache.looksLikePng(
              Uint8List.fromList('<html>502</html>'.codeUnits)),
          isFalse);
      expect(TileCache.looksLikePng(Uint8List(0)), isFalse);
      expect(TileCache.looksLikePng(Uint8List(4)), isFalse);
    });
  });

  group('isBlocked', () {
    test('reads the header, because the body looks legitimate', () {
      expect(
          TileCache.isBlocked(
              http.Response.bytes(png(), 200, headers: {'x-blocked': 'no'})),
          isTrue);
      expect(TileCache.isBlocked(http.Response.bytes(png(), 200)), isFalse);
    });
  });

  test('a non-200 fails the tile', () async {
    TileCache.instance.client =
        MockClient((_) async => http.Response('nope', 500));
    await expectLater(
      TileCache.instance
          .tileBytes('https://tile.example/9/1/1.png', 9, 1, 1, const {}),
      throwsA(isA<Exception>()),
    );
    expect(tileFile(9, 1, 1).existsSync(), isFalse);
  });
}
