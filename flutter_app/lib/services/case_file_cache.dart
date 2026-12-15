import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../api_config.dart';
import 'secure_http.dart' as http; // pinned client: Bearer token + telemetry

/// The bytes of support files — a traveller's evidence on a moderation case —
/// for as long as the session lasts, and nowhere else.
///
/// This holds what [CaseImage] used to hold on itself: the client, the bytes,
/// the fetches in flight and the bound on all of it. A widget's statics have
/// no sign-out; a service registered in [AccountCaches] does, and private
/// evidence is exactly the kind of thing that must not outlive the account it
/// belongs to. The next person to sign in on a shared phone would otherwise
/// have painted the last one's evidence out of this map, with no request for
/// the server to refuse.
///
/// Memory only, never the disk: the server answers with
/// `Cache-Control: private, no-store`, and [CaseImage]'s own comment spells
/// out what follows from that.
class CaseFileCache {
  CaseFileCache._();
  static final CaseFileCache instance = CaseFileCache._();

  /// Swappable for tests. In production it is the one pinned client every
  /// other call goes through, so the Bearer token and API telemetry still
  /// apply. `late` so it is built on first use, not with [instance]: a test
  /// that swaps it first never builds the real one.
  @visibleForTesting
  late http.Client client = http.pinnedClient;

  /// Bytes already fetched, newest insertion last — a Dart map keeps
  /// insertion order, so the first key is the oldest fetch.
  final Map<String, Uint8List> _cache = <String, Uint8List>{};

  /// Fetches in flight, so an evidence grid that lists the same ref twice
  /// still spends one request on it.
  final Map<String, Future<Uint8List>> _inFlight =
      <String, Future<Uint8List>>{};

  /// What [_cache] adds up to, kept as the map changes rather than summed on
  /// every store.
  int _heldBytes = 0;

  /// Which session the held bytes belong to. [clear] moves it on, so a fetch
  /// that was already out when the account went cannot store its answer into
  /// the next one's cache. `ApiCache` was bitten by exactly this shape, and
  /// `AccountCaches.clearBeforeWipe` says so above it: a request in flight
  /// across a wipe put the signed-out account's answer back after the clear.
  int _session = 0;

  /// How many refs the process keeps. A case thread shows at most three
  /// files per message, so this covers several screens of scrollback.
  static const int _maxRefs = 24;

  /// And how much they may add up to, which is the bound that actually
  /// bites. The server stores a support file at up to 2400 px on its long
  /// edge (`CASE_FILE_MAX_EDGE`) at JPEG quality 88 — around a megabyte for
  /// a photograph, far less for the screenshots most reports carry. So
  /// [_maxRefs] alone would be tens of megabytes of a phone's RAM for a
  /// thread of photographs, which is the kind of figure that gets an app
  /// killed in the background. Six megabytes is a few full-size files or a
  /// couple of dozen screenshots: enough that scrolling back up a thread
  /// repaints rather than refetches, and small beside the image cache the
  /// rest of the app is already using.
  static const int _maxBytes = 6 * 1024 * 1024;

  /// The bytes held for [ref], or null — so a widget can paint a ref it has
  /// seen before in the same frame, with no loading tile in between.
  Uint8List? held(String ref) => _cache[ref];

  /// The bytes for [ref], fetching them if they are not held. A second
  /// caller while a fetch is in flight joins that fetch.
  Future<Uint8List> bytes(String ref) {
    final held = _cache[ref];
    if (held != null) return Future<Uint8List>.value(held);
    return _inFlight[ref] ??= _request(ref);
  }

  /// Forgets one ref, for bytes that turned out not to be an image after
  /// all: without this a retry would find them still held and paint the same
  /// broken tile for the life of the process.
  void drop(String ref) {
    final gone = _cache.remove(ref);
    if (gone != null) _heldBytes -= gone.lengthInBytes;
  }

  /// Drops everything held, at sign-out and before any wipe
  /// ([AccountCaches.clearBeforeWipe]). Fetches in flight are cut loose
  /// with it: whoever is already awaiting one still gets its answer, because
  /// a widget mid-paint is owed one, but the answer is not kept and nobody
  /// new can join it.
  void clear() {
    _cache.clear();
    _inFlight.clear();
    _heldBytes = 0;
    _session++;
  }

  Future<Uint8List> _request(String ref) async {
    final session = _session;
    try {
      final res = await client
          .get(Uri.parse('${ApiConfig.baseUrl}/api/app/support/files/$ref'))
          .timeout(http.kRequestTimeout);
      if (res.statusCode != 200) {
        throw http.ClientException(
            'support file $ref answered ${res.statusCode}');
      }
      final bytes = res.bodyBytes;
      // A 200 is not by itself an answer. An empty body — a proxy that
      // closed early, a response cut short — would otherwise be stored as a
      // success for the life of the process, and every later mount of that
      // ref would paint a tile from bytes no decoder can read, with no
      // request to retry. Treated as the failure it is instead, so the
      // traveller gets the retry tile and the next tap really asks again.
      if (bytes.isEmpty) {
        throw http.ClientException('support file $ref answered 200 empty');
      }
      // Into the session that asked, and no other. Sign-out between the
      // request and its answer means these bytes belong to an account that
      // has gone, and the next one must ask the server and be refused.
      if (session == _session) _store(ref, bytes);
      return bytes;
    } finally {
      // Whether it arrived or failed, nothing is waiting on this one any
      // more — leaving it would make a retry hand back the same failure.
      //
      // Only while the session is the one that asked, which is the same test
      // the store above makes and for a neighbouring reason: [clear] empties
      // this map wholesale, so a fetch of the same ref started after it owns
      // the entry now, and removing it by key would cut that one loose while
      // it is still out. The next caller would then start a second request
      // for a file already on its way.
      if (session == _session) _inFlight.remove(ref);
    }
  }

  void _store(String ref, Uint8List bytes) {
    drop(ref); // replacing a ref: its old length leaves the total with it
    _cache[ref] = bytes;
    _heldBytes += bytes.lengthInBytes;
    // Oldest first until both bounds hold. Never down to nothing: one file
    // larger than [_maxBytes] all by itself is still the one on screen, and
    // evicting it would mean refetching it on every rebuild.
    while (_cache.length > 1 &&
        (_cache.length > _maxRefs || _heldBytes > _maxBytes)) {
      drop(_cache.keys.first);
    }
  }
}
