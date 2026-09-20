import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';

/// Why a location request could not be served, and what to tell the traveller.
///
/// Six call sites used to work this out independently and reached four
/// different answers. Two problems ran through all of them:
///
///  * **`deniedForever` read as `denied` in five of the six.** The message said
///    "Location permission is needed", which implies a prompt is coming. It is
///    not: `requestPermission()` returns immediately once permission is denied
///    for good, so the traveller taps, nothing happens, and there is no route
///    out of the loop from inside the app.
///  * **Approximate location was never detected at all.** GoYo declares both
///    coarse and fine, so Android 12+ offers a Precise/Approximate toggle. On
///    Approximate, `checkPermission()` still returns `whileInUse` and every
///    check passes -- then the fix arrives accurate to 1-3 km, the 150 m
///    geofence rejects it, and the traveller is told "GPS signal too weak --
///    move to open sky and retry". They can stand in an open field forever.
///    The cause is a toggle in Settings that nothing in the app ever read.
enum LocationDenial {
  /// Location is switched off for the whole device.
  servicesOff,

  /// Declined this time. Asking again is worthwhile.
  denied,

  /// Declined for good. Only Settings can undo it.
  deniedForever,

  /// Granted, but only to the nearest kilometre or so.
  approximateOnly,

  /// Granted and asked for, but no fix arrived in time.
  noFix,

  /// The traveller said no to Google's Location Accuracy prompt, and the
  /// device could not place them without it either.
  accuracyOff,

  /// Geolocator could not say. Rare, and not the same as a refusal.
  unknown,
}

/// A location fix, or the reason there isn't one.
class LocationResult {
  final Position? position;
  final LocationDenial? denial;

  const LocationResult.success(this.position) : denial = null;
  const LocationResult.failure(this.denial) : position = null;

  bool get ok => position != null;

  /// What to show the traveller. One sentence, and it names the real cause —
  /// the whole point of this class is that "move to open sky" was being shown
  /// to people whose problem was a permission toggle.
  String get message {
    switch (denial) {
      case LocationDenial.servicesOff:
        return 'Turn on location services to see where you are';
      case LocationDenial.denied:
        return 'Location permission is needed to show your position';
      case LocationDenial.deniedForever:
        return 'Location is blocked for GoYo — enable it in Settings';
      case LocationDenial.approximateOnly:
        return 'GoYo has approximate location only. Switch on Precise '
            'location in Settings to check in at a spot.';
      case LocationDenial.noFix:
        return 'Could not get a GPS fix — try again outdoors';
      case LocationDenial.accuracyOff:
        return "Couldn't find you with Location Accuracy off. Turn it on in "
            'location settings, or try again outdoors.';
      case LocationDenial.unknown:
      case null:
        return 'Could not get your location — try again';
    }
  }

  /// Whether the traveller has to leave the app to fix this. Offer
  /// [Geolocator.openAppSettings] alongside the message when true.
  bool get needsSettings =>
      denial == LocationDenial.deniedForever ||
      denial == LocationDenial.approximateOnly;

  /// Whether the fix is in the device's *location* settings rather than the
  /// app's. Offer [Geolocator.openLocationSettings] when true.
  bool get opensLocationSettings => denial == LocationDenial.accuracyOff;
}

/// The accuracy beyond which a fix is Approximate rather than merely poor.
///
/// Android's Approximate mode reports 1-3 km. A genuinely weak fine fix is
/// tens to low hundreds of metres, so anything past this is a permission
/// state, not weather or a valley.
const double kApproximateAccuracyM = 500;

/// Set once the traveller has said no to Google's Location Accuracy prompt.
/// Later requests go straight to the device's own location instead of putting
/// the same prompt in front of every tap -- until GoYo next comes back from the
/// background, because they may have been to Settings and turned Location
/// Accuracy on, which is what the message after a failed fix asks them to do.
bool _accuracyPromptDeclined = false;
AppLifecycleListener? _forgetDeclineOnReturn;

void _rememberDecline() {
  _accuracyPromptDeclined = true;
  _armForgetOnReturn();
}

/// Arms the listener that forgets a decline — but not before GoYo is back in
/// front. Android hands the prompt's answer to the activity before resuming
/// it, so at this point GoYo may still be behind the prompt, and coming back
/// from the prompt is not the trip to Settings the message asks for. Arming
/// now would let that very return clear what was just remembered, and the
/// next tap would put the same prompt up again.
Future<void> _armForgetOnReturn() async {
  if (_forgetDeclineOnReturn != null) return;
  if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
    // Not back within the minute: arm anyway rather than remember for good.
    await _untilResumed(_promptReturnLimit);
  }
  if (!_accuracyPromptDeclined) return;
  _forgetDeclineOnReturn ??= AppLifecycleListener(onShow: _forgetDecline);
}

void _forgetDecline() {
  _accuracyPromptDeclined = false;
  _forgetDeclineOnReturn?.dispose();
  _forgetDeclineOnReturn = null;
}

/// Forgets a remembered decline, for tests.
@visibleForTesting
void resetLocationSession() => _forgetDecline();

/// How long to wait for GoYo to come back after a time-out behind the prompt
/// before calling it no fix after all.
const Duration _promptReturnLimit = Duration(seconds: 60);

/// One way to ask for a position, so every screen gives the same answer.
///
/// Pass [requireFine] for anything that needs a real fix — checking in at a
/// spot, say — so an Approximate grant is reported as such instead of coming
/// back as a position that later fails a geofence for no stated reason.
///
/// On Android an ordinary request goes through Play services, which shows
/// Google's Location Accuracy prompt when that setting is off (QA A-07). Two
/// things went wrong around it. The [timeLimit] ran while the prompt was up,
/// so a traveller who read it timed out behind it: the "no fix" message
/// expired unseen, the request was cancelled, and their answer then went
/// nowhere. And a quick "No thanks" was reported as location services being
/// off, which they were not. A declined or outlasted prompt now falls back
/// once to Android's own location, which never shows it.
Future<LocationResult> getLocation({
  Duration timeLimit = const Duration(seconds: 15),
  LocationAccuracy accuracy = LocationAccuracy.high,
  bool requireFine = false,
}) async {
  try {
    if (!await Geolocator.isLocationServiceEnabled()) {
      return const LocationResult.failure(LocationDenial.servicesOff);
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.deniedForever) {
      return const LocationResult.failure(LocationDenial.deniedForever);
    }
    if (permission == LocationPermission.denied) {
      return const LocationResult.failure(LocationDenial.denied);
    }
    if (permission == LocationPermission.unableToDetermine) {
      // Previously fell straight through to getCurrentPosition, which threw,
      // and the throw was reported as "try again outdoors".
      return const LocationResult.failure(LocationDenial.unknown);
    }

    final pos = await _positionPastThePrompt(accuracy, timeLimit);
    if (requireFine && pos.accuracy > kApproximateAccuracyM) {
      return const LocationResult.failure(LocationDenial.approximateOnly);
    }
    return LocationResult.success(pos);
  } on _PromptDeclinedNoFix {
    return const LocationResult.failure(LocationDenial.accuracyOff);
  } on TimeoutException {
    return const LocationResult.failure(LocationDenial.noFix);
  } on LocationServiceDisabledException {
    return const LocationResult.failure(LocationDenial.servicesOff);
  } on PermissionDeniedException {
    return const LocationResult.failure(LocationDenial.deniedForever);
  } catch (_) {
    return const LocationResult.failure(LocationDenial.noFix);
  }
}

/// A position, asked for the ordinary way unless the traveller has already
/// declined Google's prompt, with one device-only retry when the prompt got in
/// the way. Location services are known to be on when this is called.
Future<Position> _positionPastThePrompt(
    LocationAccuracy accuracy, Duration timeLimit) async {
  if (_accuracyPromptDeclined) {
    try {
      return await _position(accuracy, timeLimit, deviceOnly: true);
    } on TimeoutException {
      throw const _PromptDeclinedNoFix();
    }
  }

  // Whether something covered GoYo while it waited: the prompt is a separate
  // screen, so waiting on it takes the app out of the foreground.
  var covered = false;
  final listener = AppLifecycleListener(onInactive: () => covered = true);
  try {
    return await _position(accuracy, timeLimit, deviceOnly: false);
  } on LocationServiceDisabledException {
    // Services were on a moment ago. With the prompt over GoYo this is the
    // traveller declining it. Without, Play services failed some other way
    // (no activity mid-rotation, say): the device's own location is still
    // worth a try, but nothing was declined, so nothing is remembered.
    if (covered) _rememberDecline();
    try {
      return await _position(accuracy, timeLimit, deviceOnly: true);
    } on TimeoutException {
      if (covered) throw const _PromptDeclinedNoFix();
      rethrow;
    }
  } on TimeoutException {
    if (!covered) rethrow;
    // The limit ran out behind the prompt and the request was abandoned, so
    // whatever the traveller answered never reaches this call. Ask again once
    // GoYo is back, the way that works whichever answer it was. The answer
    // itself is unknown, so it is not remembered as a decline.
    if (!await _untilResumed(_promptReturnLimit)) rethrow;
    return _position(accuracy, timeLimit, deviceOnly: true);
  } finally {
    listener.dispose();
  }
}

Future<Position> _position(LocationAccuracy accuracy, Duration timeLimit,
    {required bool deviceOnly}) {
  final settings = deviceOnly && defaultTargetPlatform == TargetPlatform.android
      // Android's own LocationManager: the platform fused provider on
      // Android 12+, GPS before. It needs no Google prompt.
      ? AndroidSettings(
          accuracy: accuracy,
          timeLimit: timeLimit,
          forceLocationManager: true,
        )
      : LocationSettings(accuracy: accuracy, timeLimit: timeLimit);
  return Geolocator.getCurrentPosition(locationSettings: settings);
}

/// Whether GoYo is back in the foreground within [limit]. A covered wait can
/// also be a phone call or the traveller switching apps, and a request should
/// not hang on those indefinitely.
Future<bool> _untilResumed(Duration limit) {
  if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
    return Future.value(true);
  }
  final back = Completer<bool>();
  late final AppLifecycleListener listener;
  late final Timer timer;
  void finish(bool resumed) {
    if (back.isCompleted) return;
    timer.cancel();
    listener.dispose();
    back.complete(resumed);
  }

  listener = AppLifecycleListener(onResume: () => finish(true));
  timer = Timer(limit, () => finish(false));
  return back.future;
}

/// The prompt was declined and the device could not place the traveller
/// without it either.
class _PromptDeclinedNoFix implements Exception {
  const _PromptDeclinedNoFix();
}
