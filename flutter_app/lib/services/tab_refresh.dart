import 'package:flutter/foundation.dart';

/// A hold on a nav-bar tab, asking that tab's page to reload.
///
/// The shell publishes the request and each tab's page listens for its own
/// index, the way [AppRouting] carries a notification's destination. A page
/// answers with what its pull-to-refresh already does, so a hold and a pull
/// can never drift into two different meanings of "refresh".
///
/// A page that is not built yet (a lazy tab opened by this very hold) is not
/// listening, and needs nothing: building it is a fresh load.
class TabRefresh {
  TabRefresh._();

  /// The shell's tab indexes, in nav-bar order.
  static const home = 0;
  static const explore = 1;
  static const connect = 2;
  static const profile = 3;

  /// The latest request. A counter rides along so holding the same tab twice
  /// still notifies: a ValueNotifier stays quiet when handed an equal value.
  static final ValueNotifier<({int tab, int seq})?> request =
      ValueNotifier(null);

  static int _seq = 0;

  static void ask(int tab) => request.value = (tab: tab, seq: ++_seq);

  /// True when the latest request is for [tab].
  static bool isFor(int tab) => request.value?.tab == tab;
}
