import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_config.dart';
import 'app_theme.dart';
import 'home_page.dart';
import 'explore_page.dart';
import 'profile_page.dart';
import 'login_page.dart';
import 'saved_page.dart';
import 'connect_page.dart';
import 'support_chat_page.dart';
import 'models/itinerary_state.dart';
import 'services/account_caches.dart';
import 'services/api_cache.dart';
import 'services/app_sync.dart';
import 'services/connectivity_status.dart';
import 'services/connect_crypto.dart';
import 'services/voice_note_service.dart';
import 'services/connect_service.dart';
import 'services/app_icon_service.dart';
import 'services/app_routing.dart';
import 'services/auth_service.dart';
import 'services/avatar_cache.dart';
import 'services/guest_store.dart';
import 'services/mesh_report_queue.dart';
import 'services/mesh_service.dart';
import 'services/offline_store.dart';
import 'services/offline_visit_queue.dart';
import 'services/orientation_rule.dart';
import 'services/proximity_alert_service.dart';
import 'services/push_service.dart';
import 'services/settings_service.dart';
import 'services/share_links.dart';
import 'services/passkey_store.dart';
import 'services/session_guard.dart';
import 'services/session_token_store.dart';
import 'services/tab_refresh.dart';
import 'services/telemetry_service.dart';
import 'trips/shared_trip_page.dart';
import 'trips/trip_link_api.dart';
import 'trips/trip_link_page.dart';
import 'widgets/hold_to_refresh.dart';
import 'widgets/offline_banner.dart';

void main() async {
  // runZonedGuarded catches errors thrown from async work that never reaches
  // FlutterError — between the two handlers below, every uncaught Dart error
  // is reported. Native crashes still take the process down unseen; only a
  // native crash reporter can see those.
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    // Portrait on a phone, free to rotate on a tablet, decided again if a
    // foldable folds (see OrientationRule).
    final orientationRule = OrientationRule();
    await orientationRule.apply();
    WidgetsBinding.instance.addObserver(orientationRule);

    // Inter ships inside the app (see google_fonts/ in pubspec assets), so
    // never reach for fonts.gstatic.com. Runtime fetching was the app's only
    // remaining source of errors in production — "Failed to load font with
    // url" — and it made first paint depend on the network. With this false,
    // a weight we forgot to bundle falls back visibly instead of silently
    // downloading.
    GoogleFonts.config.allowRuntimeFetching = false;
    LicenseRegistry.addLicense(() async* {
      // The OFL requires the licence to travel with the fonts.
      yield LicenseEntryWithLineBreaks(
        const <String>['google_fonts'],
        await rootBundle.loadString('google_fonts/OFL.txt'),
      );
    });

    // Started together, awaited together: both only touch SharedPreferences
    // and platform channels, and running them back to back put two disk round
    // trips in series in front of the first frame for no reason. init() starts
    // the cold-start stopwatch synchronously, so the measurement still covers
    // everything below.
    final telemetryReady = TelemetryService.instance.init();
    final themeReady = ThemeController.instance.load();

    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      TelemetryService.instance.recordError(details.exception, details.stack,
          context: details.context?.toString() ?? '');
      previousOnError?.call(details); // keep the red screen / console output
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      TelemetryService.instance.recordError(error, stack, context: 'platform');
      return false; // not handled — let the default behaviour continue
    };

    await Future.wait([telemetryReady, themeReady]);
    // Store-and-forward worker: syncs offline spot completions the moment
    // connectivity returns (and retries on a slow fallback tick).
    OfflineVisitQueue.instance.init();
    // Same pattern for reports filed on the offline mesh — they are written to
    // disk when there is no signal and delivered to moderation once there is.
    MeshReportQueue.instance.init();
    // Offline Connect history is kept per account now. The one file every
    // account used to share goes, rather than to whoever is signed in.
    unawaited(OfflineStore.instance.dropLegacy());
    // Phone notifications. Not awaited: nothing on the first frame depends on
    // Firebase, and a tap that cold-started the app is left on AppRouting for
    // the shell to pick up once it knows who is signed in (see _onOpenTab).
    unawaited(PushService.instance.init());
    // Launcher icon follows the app's theme. The swap itself is deferred
    // until the app is backgrounded — doing it while running disables the
    // alias the task was launched from and Android closes the app.
    AppIconService.instance.start();
    // Locking the Connect gate drops the keys; it has to drop what those keys
    // already opened too, or decrypted `.m4a` copies sit in the cache with
    // the lock shut. Registered here so connect_crypto need not know about
    // temp directories.
    ConnectCrypto.onLock
        .add(() => unawaited(VoiceNoteService.clearPlaybackCache()));
    // Under "Use device setting", the phone changing its own theme has to
    // reach the controller; nothing else is listening for it.
    WidgetsBinding.instance.platformDispatcher.onPlatformBrightnessChanged =
        () {
      ThemeController.instance.systemBrightnessChanged();
      AppIconService.instance.refresh();
    };
    runApp(const GoYoApp());
    // First frame is up: that is what "cold start" means to a user.
    WidgetsBinding.instance.addPostFrameCallback(
        (_) => TelemetryService.instance.markStartupComplete());
  }, (error, stack) {
    TelemetryService.instance.recordError(error, stack, context: 'zone');
  });
}

class MyCustomScrollBehavior extends MaterialScrollBehavior {
  const MyCustomScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
      };
}

class GoYoApp extends StatelessWidget {
  const GoYoApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Rebuild the whole tree when the light/dark switch flips; the GoYo
    // color tokens are read during build, so a rebuild restyles every page.
    return ValueListenableBuilder<bool>(
      valueListenable: ThemeController.instance,
      builder: (context, dark, _) {
        // Keep the launcher icon in step with whatever the theme resolved to.
        AppIconService.instance.refresh();
        // The phone's own clock, battery and signal are drawn ON our page,
        // so they are foreground colours like any other -- and the app had
        // never said which. With nothing declared, the icons keep whatever
        // the last screen happened to set, which is how the full-screen date
        // picker ended up drawing a white clock on a cream page.
        final systemBars = SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          // Android reads "icon brightness"; iOS reads the bar's own. They
          // are opposites, and naming both is the only way to be right on
          // each.
          statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
          statusBarBrightness: dark ? Brightness.dark : Brightness.light,
          systemNavigationBarColor: GoYo.ground,
          systemNavigationBarIconBrightness:
              dark ? Brightness.light : Brightness.dark,
        );
        SystemChrome.setSystemUIOverlayStyle(systemBars);

        return MaterialApp(
          title: 'GoYo',
          debugShowCheckedModeBanner: false,
          scrollBehavior: const MyCustomScrollBehavior(),
          // Built in app_theme.dart, which also explains what it leaves out
          // on purpose.
          theme: buildGoYoTheme(dark: dark, systemBars: systemBars),
          // Passing `dark` makes this a fresh widget on every toggle so the
          // whole shell re-builds with the new palette (state is preserved).
          home: AnnotatedRegion<SystemUiOverlayStyle>(
            value: systemBars,
            child: MainScreen(dark: dark),
          ),
        );
      },
    );
  }
}

class MainScreen extends StatefulWidget {
  final bool dark;
  const MainScreen({super.key, this.dark = false});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _selectedIndex = 0;

  /// Connect's slot in the tab stack. Named because two places open it and a
  /// bare 2 in both is how they drift apart.
  static const int _connectTab = 2;

  /// Tabs opened at least once this session.
  ///
  /// IndexedStack builds every child up front, so Explore and Connect ran
  /// their initState at launch even though only Home was on screen — together
  /// roughly eight API calls and a WebSocket, racing the photos Home was
  /// already fetching over the same connection. A tab nobody has opened now
  /// renders as an empty box; the moment it is opened it builds and STAYS
  /// built, so switching back to it is still instant and keeps its state.
  final Set<int> _builtTabs = {0};
  bool _isAuthenticated = false;
  bool _isLoadingAuth = true;
  // Logged-in profile photo shown as the Profile tab icon in the nav bar
  // (empty → grey placeholder avatar). Kept fresh on every tab switch so a
  // newly uploaded photo appears without restarting the shell.
  String _profileImageUrl = '';
  // Shows the saved-spots / itinerary pages as overlays inside the shell so
  // the bottom navigation stays visible (the nav slot they used to occupy
  // now hosts the Connect tab).
  bool _showSavedSpots = false;
  bool _showItinerary = false;
  // Bumped on every sign-in/sign-out/deletion and used as the tab stack's
  // key, so the tabs are torn down and rebuilt rather than carrying the
  // previous account's state into the next one — see [_onAuthChanged].
  int _authEpoch = 0;

  @override
  void initState() {
    super.initState();
    AuthSync.instance.addListener(_onAuthChanged);
    // Renews a live session on resume, and lets a dead one go (see
    // _releaseSession) instead of leaving every account screen failing.
    SessionGuard.instance.start(onSessionEnded: _releaseSession);
    // A push tapped while GoYo is running. One that cold-started it may be
    // waiting already, but there is no separate check after the first frame:
    // until _checkAuth answers there is nobody to open it for, and _checkAuth
    // collects it the moment it does.
    AppRouting.openTab.addListener(_onOpenTab);
    // goyonders.com/p/<token> links, the launch link included. They arrive
    // the way a push tap does: as an intent on AppRouting (see _onOpenTab).
    unawaited(ShareLinkRouter.instance.start(snack: (message) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(message)));
    }));
    unawaited(ConnectivityStatus.instance.start());
    _checkAuth();
  }

  @override
  void dispose() {
    AuthSync.instance.removeListener(_onAuthChanged);
    AppRouting.openTab.removeListener(_onOpenTab);
    unawaited(ShareLinkRouter.instance.stop());
    super.dispose();
  }

  /// Raise the Connect challenge, if it is due, when that tab is opened.
  ///
  /// It belongs on this door and nowhere else. The page's own `initState`
  /// was the wrong place because the tabs live in an `IndexedStack` and are
  /// all built at app start, so the prompt met people on the Home screen
  /// before they had asked for anything.
  ///
  /// A no-op when the day-long grace is still good, or when the traveller
  /// has switched the challenge off.
  ///
  /// The bind is not optional and not an optimisation. "Switched off" is a
  /// per-account setting living in secure storage, and the only thing that
  /// reads it back is [ConnectCrypto.bindAccount] -- which, until this
  /// method called it, ran from ConnectPage's own `_init`. That page is built
  /// lazily, on the frame AFTER this tap. So the first tap of every cold
  /// start asked `unlock` a question it could not answer yet, got the
  /// locked-by-default placeholder, and raised a fingerprint prompt at people
  /// who had turned the lock off. The second tap behaved, which is exactly
  /// what made it look intermittent.
  void _challengeForConnect() {
    unawaited(() async {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email');
      if (email == null || email.isEmpty) return;
      await ConnectCrypto.bindAccount(email);
      // Undecided means this phone has never stored a choice for the
      // account, and asking then is what met people with a fingerprint
      // prompt before they had a traveller card. ConnectPage's profile
      // lookup decides it, and asks once itself if the lock stays on.
      if (!ConnectCrypto.gateDecided) return;
      await ConnectCrypto.unlock(reason: 'Unlock your Connect messages');
    }());
  }

  /// The signed-in account changed somewhere in the app.
  ///
  /// Each of the three sites that cause this — sign-in, sign-out, account
  /// deletion — used to push a fresh `MainScreen`. That reset the tabs, but it
  /// also left the visible shell OUTSIDE the theme listener in [GoYoApp], and
  /// because a pushed `const MainScreen()` is the same canonicalised instance
  /// every rebuild, the shell then never rebuilt again: the palette froze
  /// until an unrelated `setState` (tapping a nav item) happened to refresh
  /// it. That is the "the dark theme button does nothing until I change page"
  /// bug, and `test/route_rebuild_test.dart` now fails if a second shell is
  /// ever constructed.
  ///
  /// Re-checking here gives the same clean slate without a second shell:
  /// re-keying the tab stack disposes every tab's state, and resetting the
  /// index and overlays matches what a freshly built shell looked like.
  void _onAuthChanged() {
    if (!mounted) return;
    setState(() {
      _authEpoch++;
      // Home, unless the traveller let an ended session go by asking to sign
      // in again (Home's "Please sign in again"): then the sign-in page.
      _selectedIndex = SessionGuard.instance.takeSignInRequest() ? 3 : 0;
      _showSavedSpots = false;
      _showItinerary = false;
      // A new session starts at Home with nothing else built, exactly like a
      // cold start — otherwise the next account eagerly mounts the tabs the
      // previous one happened to open.
      _builtTabs
        ..clear()
        ..add(0);
      // Back to the spinner until _checkAuth answers. Without this the tabs
      // build once against the PREVIOUS account: IndexedStack builds every
      // child, so a sign-out mounts a fresh ProfilePage that fires
      // authenticated requests with the token already cleared.
      _isLoadingAuth = true;
    });
    _checkAuth();
  }

  Future<void> _checkAuth() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email');
    if (!mounted) return;
    setState(() {
      _isAuthenticated = email != null && email.isNotEmpty;
      _isLoadingAuth = false;
    });
    // A push tapped while the spinner was up -- a cold-start tap that beat
    // this check, or one during a sign-in -- was left waiting for this answer.
    // Usually the cold-start tap arrives a moment later instead (Firebase has
    // to start first) and the listener takes it. Either way this runs after
    // _onAuthChanged's reset to Home, so that reset cannot undo it.
    _onOpenTab();
    // One they opened before they signed in.
    if (_isAuthenticated) unawaited(_openTripLink(forCard: false));
    await _refreshProfilePhoto();
    // Log this app-open in the device history, at most once every 12 hours.
    // A sign-in records itself in login_page.dart; this then finds that
    // recording in flight or freshly stamped, so it is not logged twice.
    if (_isAuthenticated) {
      // A week-old token is traded for a fresh one, so a session ends after
      // 30 days unused, not 30 days after sign-in. Resumes renew too.
      unawaited(SessionGuard.instance.renewIfDue(trigger: 'launch'));
      SettingsService.instance.recordAppOpen();
      // Every launch as well as every sign-in, but it posts only once a day
      // unless the token, session or account changed; a failed attempt is
      // retried next launch. Asks for the permission the first time.
      unawaited(PushService.instance.onSignedIn());
      // Guest saves the sign-in could not upload (offline, a 500) wait on the
      // device, out of sight and wiped at sign-out: this is their retry, on
      // every launch and sign-in. With nothing left over it sends nothing.
      if (email != null && email.isNotEmpty) {
        unawaited(GuestStore.migrateToAccount(email));
      }
    }
  }

  /// A tapped push asked for a tab (see [PushService]).
  ///
  /// The bell's `onOpenConnect` and `onOpenProfile`, plus clearing what is on
  /// top: the bell only exists on Home with nothing over it, but a push can be
  /// tapped while Saved, the itinerary, a place or a settings page is open,
  /// and switching the tab underneath would leave the traveller looking at
  /// the same page. Pages pushed on the root navigator are popped as well as
  /// the overlays closed -- tapping a notification is asking to go there, as
  /// tapping one in the bell's sheet closes the sheet. Connect raises its
  /// challenge here for the same reason the nav bar does, or the chat the
  /// push asked for opens on a locked panel.
  ///
  /// Nothing happens while auth is loading. A cold-start tap is published
  /// before this shell exists, and the shell starts on the spinner with
  /// [_isAuthenticated] still false; acting then would throw a real tap away
  /// as if nobody were signed in. It stays on [AppRouting] until [_checkAuth]
  /// calls this again.
  void _onOpenTab() {
    if (!mounted || _isLoadingAuth) return;
    final target = AppRouting.openTab.value;
    if (target == null) return;
    AppRouting.consumeTab();
    if (target == NotificationTarget.explore) {
      // An opened share link (services/share_links.dart). Before the guest
      // check: Explore is open to guests, and the spot waits on ExploreFocus
      // until Explore's places have loaded, so a cold start lands on it too.
      Navigator.of(context, rootNavigator: true)
          .popUntil((route) => route.isFirst);
      setState(() {
        _showSavedSpots = false;
        _showItinerary = false;
        _selectedIndex = 1;
      });
      return;
    }
    if (target == NotificationTarget.tripLink) {
      unawaited(_openTripLink());
      return;
    }
    if (!_isAuthenticated) {
      // A notification left in the shade from before a sign-out: there is
      // nothing of theirs to open. The chat it asked for goes too, or the
      // next account to sign in would be sent to it on first opening Connect.
      // The conversation with us is cleared for the same reason and it is
      // the sharper one: a support ref left lying here would open the
      // PREVIOUS account's case thread for whoever signs in next, which is
      // one stranger reading another's correspondence with us.
      AppRouting.consumeChat();
      AppRouting.consumeChatsList();
      AppRouting.consumeSupport();
      AppRouting.consumeGroup();
      AppRouting.takeTrip();
      return;
    }
    if (target != NotificationTarget.stay) {
      Navigator.of(context, rootNavigator: true)
          .popUntil((route) => route.isFirst);
    }
    switch (target) {
      case NotificationTarget.connect:
        setState(() {
          _showSavedSpots = false;
          _showItinerary = false;
          _selectedIndex = _connectTab;
        });
        _challengeForConnect();
      case NotificationTarget.profile:
        setState(() {
          _showSavedSpots = false;
          _showItinerary = false;
          _selectedIndex = 3;
        });
      case NotificationTarget.support:
        // No tab change at all -- see _openSupportChat for why this case
        // looks nothing like the two above it.
        _openSupportChat();
      case NotificationTarget.sharedTrip:
        unawaited(_openTrip());
      case NotificationTarget.planner:
        setState(() {
          _showSavedSpots = false;
          _showItinerary = true;
        });
      case NotificationTarget.stay:
      case NotificationTarget.explore:
      case NotificationTarget.tripLink:
        break;
    }
  }

  /// The trip somebody asked for with a link, now that they are connected.
  Future<void> _openTrip() async {
    final ref = AppRouting.takeTrip();
    final prefs = await SharedPreferences.getInstance();
    if (ref == null || !mounted) return;
    await Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
            builder: (_) => SharedTripPage(
                ref: ref,
                email: prefs.getString('user_email') ?? '',
                byLink: true)));
  }

  /// Open the link to a trip that waits, if one does. Somebody signed out is
  /// sent to sign in, and it goes on waiting. [forCard] as in
  /// [WaitingTripLink.take].
  Future<void> _openTripLink({bool forCard = true}) async {
    final token = await WaitingTripLink.take(forCard: forCard);
    if (token == null) return;
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email') ?? '';
    if (email.isEmpty) await WaitingTripLink.hold(token);
    if (!mounted) return;
    final navigator = Navigator.of(context, rootNavigator: true)
      ..popUntil((route) => route.isFirst);
    if (email.isEmpty) {
      setState(() {
        _showSavedSpots = false;
        _showItinerary = false;
        _selectedIndex = 3;
      });
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(
          content: Text('Sign in to open the trip you were sent.')));
      return;
    }
    // The page waits for an answer, which arrives live. Otherwise only Connect
    // listens, and they may not have been there.
    ConnectService.instance.connect(email);
    await navigator.push(MaterialPageRoute<void>(
        builder: (_) => TripLinkPage(token: token, email: email)));
  }

  /// Open the conversation with us that a tapped notification asked for.
  ///
  /// On the root navigator and with no tab change, deliberately unlike the
  /// `connect` case beside the call: that one opens the Connect tab and then
  /// raises its challenge, so routing support through a tab would meet a
  /// traveller who tapped "support has replied" with Connect's profile gate
  /// or its lock screen -- on the one screen they reached precisely because
  /// they needed help. The conversation with us holds nothing of another
  /// traveller's, so it owes that gate nothing.
  ///
  /// The pop above the switch still applies, and should: the chat belongs
  /// directly on the shell, not stacked on whatever settings page or place
  /// sheet happened to be open, or backing out of it would land the
  /// traveller somewhere they did not ask for. It also keeps this path and
  /// the bell's agreeing about where the page sits, since the bell only
  /// exists on Home with nothing over it, where the pop is a no-op.
  ///
  /// The ref is read defensively even though [AppRouting.openFromNotification]
  /// returns this target only with a non-empty string already published: the
  /// notifier is public, so a later caller could ask for the tab without it,
  /// and an empty chat is worse than none. A missing ref opens nothing rather
  /// than falling back to 'general', for the reason AppRouting gives at
  /// length -- somebody who tapped a notice about their own case would land
  /// in the shared thread and write their reply where nobody is looking.
  void _openSupportChat() {
    final ref = AppRouting.openSupportRef.value;
    // Consumed whether or not it opens, like every other intent: a rotation
    // or a theme change rebuilds this shell, and a replayed intent would put
    // a second copy of the chat on the stack on top of the first.
    AppRouting.consumeSupport();
    if (ref == null || ref.isEmpty) return;
    Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(builder: (_) => SupportChatPage(ref: ref)));
  }

  Future<void> _refreshProfilePhoto() async {
    final prefs = await SharedPreferences.getInstance();
    // The canonical path, not one prefixed with the API host: the nav bar asks
    // mediaUrl for the thumb, and mediaUrl returns an absolute URL untouched,
    // so it downloaded the full original for a ~30 px circle on every cold
    // start. An install that stored an absolute URL is migrated once, which
    // also takes Connect's _dpUrl (same key) off the API's 302. Not awaited:
    // prefs update their in-memory copy at once, and a sign-out landing
    // during the platform write would let this stale call put the previous
    // account's photo back in _profileImageUrl.
    final stored = prefs.getString('profile_image_url');
    final url = ApiConfig.mediaPath(stored) ?? '';
    if (url.isNotEmpty && url != stored) {
      unawaited(prefs.setString('profile_image_url', url));
    }
    // Before the setState: the locked nav bar builds a bare
    // Image.network(thumb), and seeding that key first is the only way its
    // first build paints from disk rather than starting a download.
    AvatarCache.instance.warm(url);
    if (mounted && url != _profileImageUrl) {
      setState(() => _profileImageUrl = url);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoadingAuth) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(color: GoYo.verdigris),
        ),
      );
    }

    return PopScope(
      canPop: !_showSavedSpots && !_showItinerary,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && (_showSavedSpots || _showItinerary)) {
          setState(() {
            _showSavedSpots = false;
            _showItinerary = false;
          });
        }
      },
      child: Scaffold(
        extendBody: true,
        // One banner for the whole app. Thirty screens used to answer a failed
        // load with their own empty state -- "No places match your search",
        // "No matches yet", and on a safety screen, "You haven't blocked
        // anyone" -- each of them a claim about the world made from a question
        // that was never asked. This says the thing they all have in common,
        // once, and makes room for itself above every page.
        body: OfflineBannerLayer(
          offline: ConnectivityStatus.instance.offline,
          child: _buildBody(),
        ),
        // Capped and centred: on a tablet the four slots spread across the
        // whole screen. The bar itself is unchanged, and no phone is this wide.
        bottomNavigationBar: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints:
                const BoxConstraints(maxWidth: GoYoLayout.navBarMaxWidth),
            // The frozen capsule holds a label at its designed size and no
            // larger: at 200 % it read "Ho…" (QA A-10), and on a 360 dp phone
            // even 115 % cut "Explore" and "Profile". Since the bar itself is
            // not ours to change, its text stops growing here; each tab's
            // full label still reaches screen readers through its Semantics.
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.0,
              // Hold a tab still and let go: that page reloads, as pulling it
              // down does. Around the bar rather than in it, since the bar is
              // frozen; HoldToRefresh says why it fires on release.
              child: HoldToRefresh(
              onHold: () => TabRefresh.ask(_selectedIndex),
              child: _LiquidGlassNavBar(
              items: _navItems,
              selectedIndex: _selectedIndex,
              profileImageUrl: _profileImageUrl,
              onSelect: (i) {
                _refreshProfilePhoto();
                setState(() {
                  _showSavedSpots = false;
                  _showItinerary = false;
                  _selectedIndex = i;
                });
                if (i == _connectTab) _challengeForConnect();
              },
              ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    return Stack(
      children: [
        // Hide the tab layer from touch and assistive tech while the
        // saved-spots overlay is on top.
        ExcludeSemantics(
          excluding: _showSavedSpots || _showItinerary,
          child: IgnorePointer(
            ignoring: _showSavedSpots || _showItinerary,
            child: _buildTabs(),
          ),
        ),
        if (_showSavedSpots)
          SavedPage(
            mode: SavedPageMode.savedSpots,
            onBack: () => setState(() => _showSavedSpots = false),
            onPlanTrip: () => setState(() {
              _showSavedSpots = false;
              _showItinerary = true;
            }),
            onBrowseMap: () => setState(() {
              _showSavedSpots = false;
              _selectedIndex = 1;
            }),
          ),
        if (_showItinerary)
          SavedPage(
            onBack: () => setState(() => _showItinerary = false),
            onBrowseMap: () => setState(() {
              _showItinerary = false;
              _selectedIndex = 1;
            }),
          ),
      ],
    );
  }

  Widget _buildTabs() {
    // Whatever is on screen counts as opened. Done here rather than at the
    // five places that assign _selectedIndex, so a new one can't forget.
    _builtTabs.add(_selectedIndex);
    return IndexedStack(
      // Re-keyed on every auth change so the next account never inherits the
      // last one's tab state — see [_onAuthChanged].
      key: ValueKey(_authEpoch),
      index: _selectedIndex,
      children: [
        HomePage(
          // On screen only as the selected tab with no overlay on top: its
          // 30-second refresh stops everywhere else (QA A-09).
          active: _selectedIndex == 0 && !_showItinerary && !_showSavedSpots,
          onExploreTap: () => setState(() => _selectedIndex = 1),
          onOpenItinerary: () => setState(() => _showItinerary = true),
          // Tapping a chat notification has to leave the Home tab; the
          // destination it wants is published via AppRouting and picked up by
          // whichever page owns it.
          onOpenConnect: () {
            setState(() => _selectedIndex = _connectTab);
            _challengeForConnect();
          },
          onOpenProfile: () => setState(() => _selectedIndex = 3),
        ),
        // Non-const so theme toggles rebuild the tab with the new palette.
        _lazyTab(
            1,
            () => ExplorePage(
                  // On screen only as the selected tab with no overlay on top:
                  // its 5-minute refresh stops everywhere else (QA A-09).
                  active: _selectedIndex == 1 &&
                      !_showItinerary &&
                      !_showSavedSpots,
                )),
        // Connect: swipe-to-match traveller discovery + chat. Needs an
        // account; guests get an invite plus a shortcut to trip planning
        // (itinerary lives on as an overlay — see _showItinerary).
        _lazyTab(
            _connectTab,
            () => ConnectPage(
                  onOpenTrips: () => setState(() => _showItinerary = true),
                )),
        _lazyTab(
            3,
            () => !_isAuthenticated
                ? LoginPage()
                : ProfilePage(
                    onOpenSaved: () => setState(() => _showSavedSpots = true),
                    onOpenItinerary: () => setState(() => _showItinerary = true),
                    onLogout: () => _logOut(context),
                  )),
      ],
    );
  }

  /// A tab's real content once it has been opened, an empty box before that.
  ///
  /// IndexedStack keeps every child alive, so this only ever defers the FIRST
  /// build — nothing is torn down or refetched by switching away and back.
  Widget _lazyTab(int index, Widget Function() build) =>
      _builtTabs.contains(index) ? build() : const SizedBox.shrink();

  /// A session the server no longer accepts (SessionGuard): let go of what
  /// this shell holds for the account in memory, the way [_logOut] does.
  ///
  /// Only the memory half. No `prefs.clear()`: the trips saved on this
  /// phone, guest saves, the visit queue and settings stay for the traveller
  /// to come back to -- reinstalling was the only way back in, and it took
  /// them all. The guard then removes the session from prefs and announces
  /// the change, so this must not bump AuthSync itself.
  Future<void> _releaseSession(String email) async {
    ItineraryGlobalState.instance.clear();
    ProgressSync.instance.clear();
    // As at sign-out: no Connect keys or answered challenge outlive it.
    unawaited(ConnectCrypto.forgetCachedKeys()
        .then((_) => ConnectCrypto.bindAccount(null)));
    ConnectService.instance.disconnect();
    // As at sign-out: Offline Connect stops and forgets the account.
    unawaited(MeshService.instance.signOut());
    // The dead session cannot unregister this phone's push row, so this
    // deletes the token at Google: a signed-out phone gets no account pushes.
    PushService.instance.signOut();
    ProximityAlertService.instance.syncWithPlan();
    ApiCache.instance.clearMemory();
    if (mounted) {
      Navigator.of(context, rootNavigator: true)
          .popUntil((route) => route.isFirst);
    }
  }

  /// Sign out, but keep this device's passkey.
  ///
  /// `prefs.clear()` used to take the passkey with it, which made the feature
  /// pointless: the shortcut only ever appears on the signed-out login screen,
  /// so wiping it on sign-out meant it could never be used. The metadata is
  /// therefore re-written afterwards (the token itself lives in the keystore
  /// and `clear()` never reached it). Signing in as a DIFFERENT account drops
  /// it — see `_completeOAuthSignIn`.
  ///
  /// The session now ends on the server too (`POST /api/auth/logout` through
  /// `AuthService.revokeSession`), which signs the account out everywhere;
  /// this device's passkey keeps working because its token is re-issued. If
  /// that answer is lost, the passkey's next use asks for a full sign-in.
  Future<void> _logOut(BuildContext context) async {
    ItineraryGlobalState.instance.clear();
    ProgressSync.instance.clear();
    AuthService.instance.signOut();
    // Drop the Connect keys and the answered challenge with the session.
    //
    // `forgetCachedKeys` had no production caller at all, so none of this was
    // being cleared: the master key, the chat keys and the unlock timestamp
    // all survived a sign-out. Since the passkey is deliberately preserved
    // below, whoever was handed the signed-out phone could tap it, land back
    // in the same account, and reach Connect with NO challenge -- `unlock`
    // saw a grace period the previous person had earned. Binding to null
    // afterwards stops the next sign-in short-circuiting on an unchanged
    // account name.
    unawaited(ConnectCrypto.forgetCachedKeys()
        .then((_) => ConnectCrypto.bindAccount(null)));
    // The websocket was authenticated as the person signing out and stayed
    // open until somebody else signed in, still delivering their messages.
    ConnectService.instance.disconnect();
    // Offline Connect likewise: its radio kept advertising, and its
    // conversations, connections and identity stayed in memory for the next
    // account. Before prefs.clear(), which its memory half finishes ahead of.
    unawaited(MeshService.instance.signOut());
    // Before prefs.clear(): it unregisters with the session it registered
    // under, then deletes the token at Google (see PushService.signOut).
    PushService.instance.signOut();
    ProximityAlertService.instance.syncWithPlan();
    final navigator = Navigator.of(context, rootNavigator: true);

    final passkey = await PasskeyStore.instance.read();
    final prefs = await SharedPreferences.getInstance();
    // The session is revoked on the server too, and `clear()` is about to
    // take its token, so the header is captured here. secure_http's automatic
    // header is no substitute: it reads prefs inside `send()`, which races the
    // wipe and can go out with no token -- a no-op on the server. Only the
    // signing-out account's own passkey gets its token re-issued.
    final auth = await AuthService.authHeaders();
    // Then the token goes, from the keystore and memory: prefs.clear() below
    // no longer reaches it. The passkey keeps its own copy.
    await SessionTokenStore.instance.clear();
    final ownPasskey =
        passkey != null && passkey.email == prefs.getString('user_email');
    AccountCaches.clearBeforeWipe();
    await prefs.clear();
    AccountCaches.clearAfterWipe();
    if (passkey != null) {
      await PasskeyStore.instance.save(
        email: passkey.email,
        name: passkey.name,
        token: passkey.token,
      );
    }
    // Revoked only now, with the passkey back in place: a fast answer
    // re-issuing its token then lands after the old token is re-saved, rather
    // than before it and then being overwritten by it. Fire-and-forget, so an
    // offline sign-out still finishes at once. Everyone is revoked, passkey or
    // not, which is why this sits outside the `if`.
    AuthService.instance.revokeSession(auth, keep: ownPasskey ? passkey : null);

    // Back to the shell's root, then let it start the tabs over. This used to
    // push a whole new MainScreen; see [_onAuthChanged] for why it must not.
    navigator.popUntil((route) => route.isFirst);
    AuthSync.instance.bump();
  }

  static const _navItems = [
    (Icons.home_outlined, Icons.home_rounded, 'Home'),
    (Icons.explore_outlined, Icons.explore_rounded, 'Explore'),
    (Icons.people_outline_rounded, Icons.people_rounded, 'Connect'),
    (Icons.person_outline_rounded, Icons.person_rounded, 'Profile'),
  ];

}

/// Transparent liquid-glass navigation bar (reference design): a barely-there
/// frosted pill with thin outlined icons, and a luminous glowing capsule on
/// the active tab showing its icon + label.
///
/// Interactions:
/// - Tap a tab to switch.
/// - **Press & hold, then drag**: the glowing capsule detaches and follows
///   your finger along the bar (with a haptic tick per tab it crosses);
///   release over a tab to switch to it.
class _LiquidGlassNavBar extends StatefulWidget {
  final List<(IconData, IconData, String)> items;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  /// Logged-in profile photo for the Profile slot; empty shows the grey
  /// placeholder avatar instead of a person icon.
  final String profileImageUrl;

  const _LiquidGlassNavBar({
    required this.items,
    required this.selectedIndex,
    required this.onSelect,
    this.profileImageUrl = '',
  });

  @override
  State<_LiquidGlassNavBar> createState() => _LiquidGlassNavBarState();
}

class _LiquidGlassNavBarState extends State<_LiquidGlassNavBar> {
  static const double _height = 66;
  static const double _capsuleInset = 6;

  bool _dragging = false;
  double _dragX = 0; // finger x within the bar while dragging
  int _hoverIndex = 0;

  int _slotAt(double x, double width) {
    final slot = width / widget.items.length;
    return (x ~/ slot).clamp(0, widget.items.length - 1);
  }

  /// Circular avatar for the Profile slot: the logged-in photo, or a grey
  /// placeholder head when no photo has been uploaded.
  Widget _profileAvatar(double size) {
    // Through mediaUrl, not raw: a stored path is relative for an in-app
    // upload and absolute for a social sign-in, and this had the raw value.
    // The thumb variant is the right size for a ~30 px circle.
    final url = ApiConfig.mediaUrl(widget.profileImageUrl,
            variant: ImageVariant.thumb) ??
        '';
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: Colors.white.withValues(alpha: GoYo.dark ? 0.35 : 0.9),
          width: 1.2,
        ),
      ),
      child: ClipOval(
        child: url.isNotEmpty
            ? Image.network(
                url,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => _greyHead(size),
              )
            : _greyHead(size),
      ),
    );
  }

  Widget _greyHead(double size) => Container(
        color: const Color(0xFF9AA3B2),
        alignment: Alignment.center,
        child: Icon(Icons.person_rounded,
            size: size * 0.62, color: Colors.white),
      );

  @override
  Widget build(BuildContext context) {
    final dark = GoYo.dark;
    const teal = GoYo.verdigris;
    final tealDark = GoYo.accent;

    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(_height / 2),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: Container(
            height: _height,
            decoration: BoxDecoration(
              // Water-clear glass: barely any fill, just blur, a bright
              // rim and a specular sheen (added below).
              color: GoYo.card.withValues(alpha: 0.26),
              borderRadius: BorderRadius.circular(_height / 2),
              border: Border.all(
                color: Colors.white.withValues(alpha: dark ? 0.18 : 0.8),
                width: 1.3,
              ),
              boxShadow: GoYo.glassShadow,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final slotWidth = width / widget.items.length;
                final activeIndex =
                    _dragging ? _hoverIndex : widget.selectedIndex;

                final capsuleWidth = slotWidth - _capsuleInset;
                final restingLeft =
                    widget.selectedIndex * slotWidth + _capsuleInset / 2;
                final draggingLeft = (_dragX - capsuleWidth / 2)
                    .clamp(0.0, width - capsuleWidth);

                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  // Plain taps switch instantly.
                  onTapUp: (d) =>
                      widget.onSelect(_slotAt(d.localPosition.dx, width)),
                  // No hold delay: the droplet lifts the moment a drag
                  // starts and glides with the finger.
                  onPanDown: (d) {
                    HapticFeedback.selectionClick();
                    setState(() {
                      _dragging = true;
                      _dragX = d.localPosition.dx;
                      _hoverIndex = _slotAt(d.localPosition.dx, width);
                    });
                  },
                  onPanUpdate: (d) {
                    final hover = _slotAt(
                        d.localPosition.dx.clamp(0.0, width - 0.1), width);
                    if (hover != _hoverIndex) {
                      HapticFeedback.selectionClick();
                    }
                    setState(() {
                      _dragX = d.localPosition.dx.clamp(0.0, width);
                      _hoverIndex = hover;
                    });
                  },
                  onPanEnd: (_) {
                    final target = _hoverIndex;
                    setState(() => _dragging = false);
                    widget.onSelect(target);
                  },
                  // The pan loses to the tap recognizer on a plain tap —
                  // just retract the droplet, onTapUp does the selecting.
                  onPanCancel: () => setState(() => _dragging = false),
                  child: Stack(
                    children: [
                      // Specular sheen along the top edge — the "wet"
                      // highlight of a water surface.
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius:
                                  BorderRadius.circular(_height / 2),
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.white
                                      .withValues(alpha: dark ? 0.10 : 0.30),
                                  Colors.white.withValues(alpha: 0.0),
                                ],
                                stops: const [0.0, 0.55],
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Thin outlined icons in even slots. While dragging
                      // they ALL stay visible so the droplet lens has
                      // something to magnify; at rest the selected one
                      // hides beneath its glowing capsule.
                      Row(
                        children:
                            List.generate(widget.items.length, (index) {
                          final (outlined, _, label) = widget.items[index];
                          final hidden = !_dragging &&
                              index == widget.selectedIndex;
                          return Expanded(
                            child: Semantics(
                              label: label,
                              button: true,
                              selected: index == widget.selectedIndex,
                              child: Opacity(
                                opacity: hidden ? 0 : 1,
                                child: Center(
                                  child: label == 'Profile'
                                      ? _profileAvatar(27)
                                      : Icon(
                                          outlined,
                                          size: 23,
                                          color: GoYo.ink
                                              .withValues(alpha: 0.62),
                                        ),
                                ),
                              ),
                            ),
                          );
                        }),
                      ),
                      // Resting state: the luminous labelled capsule.
                      if (!_dragging)
                        AnimatedPositioned(
                          duration: GoYoMotion.quick,
                          curve: Curves.easeOutCubic,
                          left: restingLeft,
                          top: _capsuleInset,
                          bottom: _capsuleInset,
                          width: capsuleWidth,
                          child: _GlowCapsule(
                            item: widget.items[activeIndex],
                            dark: dark,
                            teal: teal,
                            tealDark: tealDark,
                            avatar: widget.items[activeIndex].$3 == 'Profile'
                                ? _profileAvatar(24)
                                : null,
                          ),
                        ),
                      // Dragging state: a water droplet — a real magnifier
                      // lens that zooms whatever tab it glides over, with
                      // a glassy rim and soft glow.
                      if (_dragging)
                        Positioned(
                          left: draggingLeft,
                          top: 3,
                          width: capsuleWidth,
                          height: _height - 6,
                          child: IgnorePointer(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                RawMagnifier(
                                  size: Size(capsuleWidth, _height - 6),
                                  magnificationScale: 1.35,
                                  decoration: MagnifierDecoration(
                                    shape: RoundedRectangleBorder(
                                      borderRadius:
                                          BorderRadius.circular(GoYoRadius.pill),
                                      side: BorderSide(
                                        color: Colors.white.withValues(
                                            alpha: dark ? 0.45 : 0.9),
                                        width: 1.4,
                                      ),
                                    ),
                                    shadows: [
                                      BoxShadow(
                                        color:
                                            teal.withValues(alpha: 0.45),
                                        blurRadius: 18,
                                        offset: const Offset(0, 4),
                                      ),
                                    ],
                                  ),
                                ),
                                // Droplet sheen: a curved highlight so the
                                // lens reads as water, not just zoom.
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius:
                                        BorderRadius.circular(GoYoRadius.pill),
                                    gradient: LinearGradient(
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                      colors: [
                                        Colors.white
                                            .withValues(alpha: 0.28),
                                        Colors.white.withValues(alpha: 0),
                                        teal.withValues(alpha: 0.10),
                                      ],
                                      stops: const [0.0, 0.45, 1.0],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// The luminous active-tab capsule: soft teal glass with an outer glow,
/// filled icon + label.
class _GlowCapsule extends StatelessWidget {
  final (IconData, IconData, String) item;
  final bool dark;
  final Color teal;
  final Color tealDark;

  /// Replaces the filled icon — used for the Profile tab's photo avatar.
  final Widget? avatar;

  const _GlowCapsule({
    required this.item,
    required this.dark,
    required this.teal,
    required this.tealDark,
    this.avatar,
  });

  @override
  Widget build(BuildContext context) {
    final (_, filled, label) = item;
    return Container(
      decoration: BoxDecoration(
        color: teal.withValues(alpha: dark ? 0.24 : 0.28),
        borderRadius: BorderRadius.circular(GoYoRadius.sheet),
        border: Border.all(
          color: Colors.white.withValues(alpha: dark ? 0.30 : 0.95),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: teal.withValues(alpha: 0.40),
            blurRadius: 16,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          avatar ?? Icon(filled, size: 21, color: GoYo.accent),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                color: GoYo.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
