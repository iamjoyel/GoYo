import 'dart:async';

import 'api_cache.dart';
import 'avatar_cache.dart';
import 'case_file_cache.dart';
import 'offline_visit_queue.dart';
import 'people_cache.dart';
import 'profile_cache.dart';
import 'saved_spots_store.dart';

/// Every per-account cache that outlives `prefs.clear()`, for sign-out and
/// account deletion alike.
///
/// The wipe takes what is on disk, but these also hold the account in
/// memory (or in a store of their own), and the next person to sign in on
/// the phone saw the last one's saved spots, feed, bell, pending ticks and
/// picture until each happened to refetch. One place, so the two ways out
/// of an account cannot drift apart again.
class AccountCaches {
  AccountCaches._();

  /// Right before `prefs.clear()`, with no await in between.
  ///
  /// ApiCache before the wipe, not after: its clear cuts every request in
  /// flight loose, and one landing between the wipe and a later clear would
  /// have put the signed-out account's answer back on disk while still
  /// current.
  static void clearBeforeWipe() {
    ApiCache.instance.clearMemory();
    ProfileCache.instance.forgetInFlight();
    OfflineVisitQueue.instance.clearForSignOut();
    unawaited(AvatarCache.instance.clear());
    // Other travellers' faces, seen in Connect from this account: on a
    // shared phone they should not outlive it, any more than its own does.
    unawaited(PeopleCache.clear());
    // One traveller's evidence on a case, held in memory while the thread
    // is read: on a shared phone the next account must ask the server for
    // it and be refused, not paint it out of this process's RAM.
    CaseFileCache.instance.clear();
  }

  /// Right after `prefs.clear()`.
  ///
  /// SavedSpotsStore after the wipe, not before: its clear notifies, and a
  /// page reloading on that while prefs still named the signed-out account
  /// would have painted that account's copy from disk again.
  static void clearAfterWipe() => SavedSpotsStore.instance.clear();
}
