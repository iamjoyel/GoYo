import 'dart:async';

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
}

/// The accuracy beyond which a fix is Approximate rather than merely poor.
///
/// Android's Approximate mode reports 1-3 km. A genuinely weak fine fix is
/// tens to low hundreds of metres, so anything past this is a permission
/// state, not weather or a valley.
const double kApproximateAccuracyM = 500;

/// One way to ask for a position, so every screen gives the same answer.
///
/// Pass [requireFine] for anything that needs a real fix — checking in at a
/// spot, say — so an Approximate grant is reported as such instead of coming
/// back as a position that later fails a geofence for no stated reason.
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

    final pos = await Geolocator.getCurrentPosition(
      locationSettings: LocationSettings(
        accuracy: accuracy,
        timeLimit: timeLimit,
      ),
    );
    if (requireFine && pos.accuracy > kApproximateAccuracyM) {
      return const LocationResult.failure(LocationDenial.approximateOnly);
    }
    return LocationResult.success(pos);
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
