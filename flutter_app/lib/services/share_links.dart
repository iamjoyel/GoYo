import 'dart:async';
import 'dart:convert';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';

import '../api_config.dart';
import 'app_routing.dart';
import 'app_sync.dart';
import 'secure_http.dart' as http;
import '../trips/trip_link_api.dart' show WaitingTripLink;

/// Share Place: a completed spot's public link, and opening one in the app.
/// Links to a trip arrive here too ([tripTokenFromUri]).
///
/// A link is `https://goyonders.com/p/<token>`, where the token is an opaque
/// 16-character HMAC of the place id minted by the backend
/// (backend/share_page.py). Only the backend can turn a token back into a
/// spot, so opening a link asks it, then hands the id to Explore the way the
/// Home page's spot rows do.

/// The only host links are minted for, and the only one the Android intent
/// filter and the iOS entitlement claim.
const String shareLinkHost = 'goyonders.com';

final RegExp _token = RegExp(r'^[A-Za-z0-9_-]{16}$');

/// The share token in a GoYo share link, or null for any other URI. Strict
/// on purpose: whatever the platform delivers is matched against exactly
/// the shape the backend mints, so no other link reaches the resolver.
String? placeTokenFromUri(Uri uri) => _tokenUnder('p', uri, _token);

final RegExp _tripToken = RegExp(r'^[A-Za-z0-9_-]{22}$');

/// The token in a link to a trip, `https://goyonders.com/t/<token>`, or null
/// for any other URI. Only the server knows what is behind it, and for whom.
String? tripTokenFromUri(Uri uri) => _tokenUnder('t', uri, _tripToken);

String? _tokenUnder(String folder, Uri uri, RegExp shape) {
  if (uri.scheme != 'https' || uri.host != shareLinkHost) return null;
  if (uri.hasPort && uri.port != 443) return null;
  final segments = uri.pathSegments;
  if (segments.length != 2 || segments[0] != folder) return null;
  return shape.hasMatch(segments[1]) ? segments[1] : null;
}

/// What asking for a spot's share link came to.
sealed class ShareLinkResult {
  const ShareLinkResult();
}

class ShareLinkOk extends ShareLinkResult {
  const ShareLinkOk(this.url);
  final String url;
}

/// The server has no completed visit for this account: most often a
/// completion still queued offline, which has not reached it yet.
class ShareLinkNotVisited extends ShareLinkResult {
  const ShareLinkNotVisited();
}

/// The session was refused: signed out elsewhere, or expired.
class ShareLinkSignedOut extends ShareLinkResult {
  const ShareLinkSignedOut();
}

/// The spot is not public (any more), so it has no link.
class ShareLinkUnavailable extends ShareLinkResult {
  const ShareLinkUnavailable();
}

/// No answer: offline, a timeout, or a server error.
class ShareLinkOffline extends ShareLinkResult {
  const ShareLinkOffline();
}

/// A GET the share code makes. The pinned client in production, which adds
/// the session token for our own API; tests pass their own.
typedef ShareGet = Future<http.Response> Function(Uri url);

Future<http.Response> _get(Uri url) =>
    http.get(url, timeout: const Duration(seconds: 10));

/// Asks the backend for [placeId]'s share link. It answers only for an
/// account with a recorded visit to an approved spot.
Future<ShareLinkResult> fetchShareLink(int placeId, {ShareGet? get}) async {
  try {
    final res = await (get ?? _get)(
        Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/share-link'));
    switch (res.statusCode) {
      case 200:
        final body = jsonDecode(res.body);
        final url = body is Map ? body['url'] : null;
        if (url is String && placeTokenFromUri(Uri.parse(url)) != null) {
          return ShareLinkOk(url);
        }
        return const ShareLinkOffline();
      case 401:
        return const ShareLinkSignedOut();
      case 403:
        return const ShareLinkNotVisited();
      case 404:
        return const ShareLinkUnavailable();
      default:
        return const ShareLinkOffline();
    }
  } catch (_) {
    return const ShareLinkOffline();
  }
}

/// What resolving a share token came to.
sealed class SharedPlaceResult {
  const SharedPlaceResult();
}

class SharedPlaceFound extends SharedPlaceResult {
  const SharedPlaceFound(this.placeId);
  final int placeId;
}

/// The token names no public spot: removed, rejected, or never real.
class SharedPlaceGone extends SharedPlaceResult {
  const SharedPlaceGone();
}

class SharedPlaceOffline extends SharedPlaceResult {
  const SharedPlaceOffline();
}

/// Turns a share token into a place id. Public on the server: the token is
/// the capability, and only approved spots resolve.
Future<SharedPlaceResult> resolveSharedPlace(String token,
    {ShareGet? get}) async {
  try {
    final res = await (get ?? _get)(
        Uri.parse('${ApiConfig.baseUrl}/api/app/places/shared/$token'));
    if (res.statusCode == 404) return const SharedPlaceGone();
    if (res.statusCode != 200) return const SharedPlaceOffline();
    final body = jsonDecode(res.body);
    final id = body is Map ? body['id'] : null;
    return id is int ? SharedPlaceFound(id) : const SharedPlaceOffline();
  } catch (_) {
    return const SharedPlaceOffline();
  }
}

/// Where opened links come from: app_links in the app, a fake in tests.
abstract class LinkSource {
  /// Every opened link, the one that launched the app included.
  Stream<Uri> get links;
}

class AppLinksSource implements LinkSource {
  AppLinksSource([AppLinks? appLinks]) : _appLinks = appLinks ?? AppLinks();
  final AppLinks _appLinks;

  /// app_links' stream carries the launch link as well as later ones (its
  /// README: "initial link and further"). Asking getInitialLink too handed the
  /// launch link over twice, seconds apart on a slow start, and the spot was
  /// requested twice.
  @override
  Stream<Uri> get links => _appLinks.uriLinkStream;
}

/// Opens share links: resolves the token, then asks Explore to open the
/// spot and the shell to switch to Explore.
///
/// The tab switch goes through [AppRouting.openTab] so a cold start works
/// the way a push tap does: the intent waits there until the shell knows
/// who is signed in. Explore keeps the place request until its spots have
/// loaded, so neither has to be ready when the link arrives. Guests can
/// open a shared spot too: Explore is guest-visible.
class ShareLinkRouter {
  ShareLinkRouter({SharedPlaceResolver? resolve})
      : _resolve = resolve ?? resolveSharedPlace;

  static final ShareLinkRouter instance = ShareLinkRouter();

  final SharedPlaceResolver _resolve;
  StreamSubscription<Uri>? _sub;
  void Function(String message)? _snack;
  String? _lastToken;
  DateTime? _lastAt;

  /// Starts listening, once; a second call only replaces [snack].
  Future<void> start(
      {LinkSource? source, required void Function(String message) snack}) async {
    _snack = snack;
    if (_sub != null) return;
    final from = source ?? AppLinksSource();
    _sub = from.links.listen(handle, onError: (_) {});
  }

  Future<void> stop() async {
    // Cleared before the await, so a start() that comes in meanwhile
    // subscribes again instead of finding a subscription about to end.
    final sub = _sub;
    _sub = null;
    await sub?.cancel();
  }

  /// Opens one link. Anything that is not a GoYo share link is ignored. The
  /// same link twice within two seconds is opened once, so a platform that
  /// repeats a delivery cannot stack two sheets.
  @visibleForTesting
  Future<void> handle(Uri uri) async {
    final trip = tripTokenFromUri(uri);
    final token = trip ?? placeTokenFromUri(uri);
    if (token == null) return;
    final now = DateTime.now();
    if (token == _lastToken &&
        _lastAt != null &&
        now.difference(_lastAt!) < const Duration(seconds: 2)) {
      return;
    }
    _lastToken = token;
    _lastAt = now;
    if (trip != null) {
      // Kept first: they may have to sign in before the shell can open it.
      await WaitingTripLink.hold(trip);
      AppRouting.openTab.value = NotificationTarget.tripLink;
      return;
    }
    switch (await _resolve(token)) {
      case SharedPlaceFound(:final placeId):
        ExploreFocus.instance.openPlace(placeId);
        AppRouting.openTab.value = NotificationTarget.explore;
      case SharedPlaceGone():
        _snack?.call("That spot isn't available any more");
      case SharedPlaceOffline():
        _snack?.call("Couldn't open that link. Check your connection.");
    }
  }
}

typedef SharedPlaceResolver = Future<SharedPlaceResult> Function(String token);
