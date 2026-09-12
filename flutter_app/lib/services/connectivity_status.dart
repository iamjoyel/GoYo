import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

/// Is the phone on a network right now?
///
/// The app had no way to say so. Every screen that failed to load rendered its
/// empty state instead -- "No places match your search", "No more travellers
/// right now", "No matches yet", and on the blocked list, a safety screen,
/// "You haven't blocked anyone". Each of those is a claim about the world made
/// from a question that was never asked.
///
/// Rather than teach thirty screens to explain themselves, one banner says the
/// thing they all have in common. A screen still has to avoid asserting an
/// empty state it did not verify, but the traveller is no longer left to guess
/// why GoYo appears to have gone blank.
///
/// This reports the RADIO, not reachability: connectivity_plus knows there is
/// a network, not that our server answers on it. It is the honest half of the
/// answer, and cheap. The other half is each loader's own failure state.
class ConnectivityStatus {
  ConnectivityStatus._();
  static final ConnectivityStatus instance = ConnectivityStatus._();

  /// True when the device has no network interface at all.
  final ValueNotifier<bool> offline = ValueNotifier<bool>(false);

  StreamSubscription<List<ConnectivityResult>>? _sub;

  Future<void> start() async {
    if (_sub != null) return;
    try {
      _apply(await Connectivity().checkConnectivity());
      _sub = Connectivity().onConnectivityChanged.listen(_apply);
    } catch (_) {
      // A platform that will not answer is treated as online: showing an
      // offline banner to someone who is not offline is its own lie.
      offline.value = false;
    }
  }

  void _apply(List<ConnectivityResult> results) {
    offline.value =
        results.isEmpty || results.every((r) => r == ConnectivityResult.none);
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
  }
}
