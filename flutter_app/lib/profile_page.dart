import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'api_config.dart';
import 'app_theme.dart';
import 'services/app_sync.dart';
import 'services/avatar_cache.dart';
import 'services/json_body.dart';
import 'services/load_state.dart';
import 'services/photo_crop.dart';
import 'services/photo_safety.dart';
import 'services/plurals.dart';
import 'services/profile_cache.dart';
import 'services/saved_spots_store.dart';
import 'services/tab_refresh.dart';
import 'account_settings_page.dart';
import 'travel_preferences_page.dart';
import 'refer_friend_page.dart';
import 'help_page.dart';
import 'legal_pages.dart';
import 'widgets/action_popover.dart';
import 'widgets/feedback_popover.dart';
import 'widgets/soft.dart';

class ProfilePage extends StatefulWidget {
  final VoidCallback onLogout;
  final VoidCallback? onOpenSaved;
  final VoidCallback? onOpenItinerary;

  const ProfilePage(
      {super.key, required this.onLogout, this.onOpenSaved, this.onOpenItinerary});

  /// Swappable for tests. In production the pinned client every other call
  /// goes through; static, so it is built on first use.
  @visibleForTesting
  static http.Client uploadClient = http.pinnedClient;

  /// The same seam for the support badge read, kept apart from
  /// [uploadClient]: that one is named for the multipart avatar PUT and is
  /// stubbed by tests that are about a picture going up, which would then be
  /// answering a GET they know nothing about -- and an upload test's
  /// stand-in would be the thing deciding whether a dot appears. Static and
  /// built on first read, so a test that swaps it never builds the real
  /// pinned client.
  @visibleForTesting
  static http.Client supportClient = http.pinnedClient;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  /// Anchor the two menus to the controls that raise them, so each card
  /// unfolds out of its own button.
  final GlobalKey _photoKey = GlobalKey();
  final GlobalKey _logoutKey = GlobalKey();

  String _userName = 'Traveler';
  String _userEmail = '';
  String _userInitial = 'T';
  String _profileImageUrl = '';

  /// The avatar as a loadable URL, or null when there is nothing to show.
  String? get _avatarUrl => _profileImageUrl.isEmpty
      ? null
      : ApiConfig.mediaUrl(_profileImageUrl,
          // A 88 px circle at 3x needs ~264 px; the thumb variant is
          // ~320 px, so it is the right one to ask for.
          variant: ImageVariant.thumb);
  /// Null until measured, on disk or by the server. It started at 0 and
  /// rendered ungated, so every cold open said "0 saved spots" until the
  /// request came back.
  int? _savedCount;

  /// Support messages waiting to be read, across the general thread and
  /// every case. Null until the server has said -- not asked, or asked and
  /// not answered -- and null is never zero: see [_loadSupportUnread].
  int? _supportUnread;
  bool _isUploading = false;

  /// Photo uploads that have landed. A refresh that began before one may
  /// carry the /user answer from before it; see [_loadUserData].
  int _uploadsLanded = 0;

  /// False until there is a real level to show: ProgressSync's live copy,
  /// the last one on disk ([ProfileCache]), or the server's answer.
  ///
  /// Level, XP and the bar all start at 0, and rendered as facts while the
  /// requests were in flight -- so every cold open of this tab told the
  /// traveller they were Level 0 with 0 XP and 0 spots completed, whatever
  /// was true. Zero is a real score; not having asked yet is not.
  bool _progressLoaded = false;

  // Explorer progression (XP earned by completing spots)
  int _totalXp = 0;
  int _level = 0;
  int _xpIntoLevel = 0;
  int _xpForNext = 10;
  double _levelProgress = 0;
  int _completedCount = 0;

  @override
  void initState() {
    super.initState();
    _loadUserData();
    // Live updates: the XP bar climbs the instant a spot is completed, and
    // the saved-spots count tracks bookmark changes — no manual refresh.
    ProgressSync.instance.addListener(_onProgressSync);
    SavedSpotsStore.instance.addListener(_onSavedSpots);
    TabRefresh.request.addListener(_onTabRefresh);
  }

  /// The page's pull-to-refresh, so a hold on the tab can show the same
  /// spinner.
  final _pullKey = GlobalKey<RefreshIndicatorState>();

  /// A hold on Profile's nav-bar tab (TabRefresh): exactly what a pull does,
  /// spinner and all.
  void _onTabRefresh() {
    if (!mounted || !TabRefresh.isFor(TabRefresh.profile)) return;
    final pull = _pullKey.currentState;
    if (pull != null) {
      pull.show();
    } else {
      unawaited(_loadUserData());
    }
  }

  void _onProgressSync() {
    // Sign-out's clear() and the offline queue's notify() fire with no data
    // behind them; taking either as an answer put "Level 0 · 0 XP" on screen
    // as fact.
    if (!mounted || !ProgressSync.instance.hasData) return;
    final progress = _liveProgress();
    // A push from ProgressSync is a real answer too -- it carries the
    // server's totals from a completion response.
    setState(() => _showProgress(progress));
    // Through to disk, so the next cold open paints the level just earned
    // rather than the one before it.
    // Best effort: a prefs failure costs the next cold open its head start,
    // and must not surface as an unhandled error from a listener.
    if (_userEmail.isNotEmpty) {
      unawaited(ProfileCache.instance
          .writeProgress(_userEmail, progress)
          .catchError((Object _) {}));
    }
  }

  /// ProgressSync's six display fields, in the `/progress` shape that
  /// [ProfileCache] stores.
  static Map<String, dynamic> _liveProgress() {
    final p = ProgressSync.instance;
    return {
      'total_xp': p.totalXp,
      'level': p.level,
      'xp_into_level': p.xpIntoLevel,
      'xp_for_next_level': p.xpForNext,
      'level_progress': p.levelProgress,
      'completed_count': p.completedCount,
    };
  }

  /// Puts a `/progress`-shaped map on screen. Call inside setState.
  ///
  /// Any number is taken (7.0 is level 7): a disk or server map is not
  /// typed, and a throw here escapes the unawaited load as a crash.
  void _showProgress(Map<String, dynamic> d) {
    int n(String key, int fallback) {
      final v = d[key];
      return v is num ? v.toInt() : fallback;
    }

    final progress = d['level_progress'];
    _progressLoaded = true;
    _totalXp = n('total_xp', 0);
    _level = n('level', 0);
    _xpIntoLevel = n('xp_into_level', 0);
    _xpForNext = n('xp_for_next_level', 10);
    _levelProgress = progress is num ? progress.toDouble() : 0;
    _completedCount = n('completed_count', 0);
  }

  /// The count from SavedSpotsStore, which already holds every bookmark made
  /// anywhere: each one used to cost this page its own /saved-places GET.
  /// Only a real answer for this account counts -- unknown, failed, or the
  /// guest's IDs the store still holds right after sign-in, and the number
  /// on screen stands. Written through, so the next cold open paints it.
  void _onSavedSpots() {
    if (!mounted || _userEmail.isEmpty) return;
    final store = SavedSpotsStore.instance;
    if (store.status != SavedSpotsStatus.loaded || store.isGuest) return;
    final n = store.ids.length;
    if (n == _savedCount) return;
    setState(() => _savedCount = n);
    unawaited(ProfileCache.instance
        .writeSavedCount(_userEmail, n)
        .catchError((Object _) {}));
  }

  @override
  void dispose() {
    TabRefresh.request.removeListener(_onTabRefresh);
    ProgressSync.instance.removeListener(_onProgressSync);
    SavedSpotsStore.instance.removeListener(_onSavedSpots);
    super.dispose();
  }

  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString('user_name') ?? 'Traveler';
    final email = prefs.getString('user_email') ?? '';

    // The canonical path, as the shell stores it. Prefixing the API host made
    // it absolute, which mediaUrl returns untouched, so the hero's "thumb"
    // was the full original. Warmed before the setState that first builds it.
    final avatar =
        ApiConfig.mediaPath(prefs.getString('profile_image_url')) ?? '';
    AvatarCache.instance.warm(avatar);

    if (mounted) {
      setState(() {
        _userName = name;
        _userEmail = email;
        _userInitial = name.isNotEmpty ? name[0].toUpperCase() : 'T';
        _profileImageUrl = avatar;
      });
    }

    if (email.isEmpty) return;

    // Out in parallel and never awaited: the badge is one small mark on one
    // row, and nothing else on the page should wait behind it. Signed out,
    // the line above has already returned -- the route is addressed by the
    // account and refuses anyone else's.
    unawaited(_loadSupportUnread(email));

    // Paint what is already known before asking: the live copy if another
    // page has applied one (it is newer than any disk write), else the last
    // numbers on disk. Read after the await, so a completion that lands
    // meanwhile still wins.
    final snap = await ProfileCache.instance.read(email);
    if (!mounted) return;
    final disk = snap?.progress;
    setState(() {
      if (ProgressSync.instance.hasData) {
        _showProgress(_liveProgress());
      } else if (disk != null) {
        _showProgress(disk);
      }
      if (snap?.savedCount != null) _savedCount = snap!.savedCount;
    });

    // The count from the store: its copy on disk at once, then its one
    // request, shared with Explore and Saved. load() on every open: right
    // after sign-in the store still holds the guest's IDs until a load
    // claims this account. The count is taken once it lands too, as a load
    // that answers the set already held notifies nobody.
    unawaited(SavedSpotsStore.instance
        .load(maxAge: SavedSpotsStore.fresh)
        .then((_) {
      _onSavedSpots();
    }));

    // Then /user and /progress at once. /user goes out on every open even
    // with a full cache: the server reactivates a soft-deleted account there.
    // A part that failed comes back null, and what is on screen stays.
    final uploadsBefore = _uploadsLanded;
    final r = await ProfileCache.instance.refresh(email);
    if (!mounted) return;
    // A photo uploaded while /user was out: the server may have answered
    // from before it, and painting that put the old picture back over the
    // new one, in prefs too, until the next open.
    final path = _uploadsLanded == uploadsBefore ? r.avatarPath : null;
    if (path != null) {
      // Canonical, never mediaUrl's absolute form: the shell reads and
      // rewrites this key too, and the two forms would keep replacing each
      // other.
      if (path != prefs.getString('profile_image_url')) {
        unawaited(prefs.setString('profile_image_url', path));
      }
      AvatarCache.instance.warm(path);
    }
    if (path != null) setState(() => _profileImageUrl = path);
    // Not shown here: _onProgressSync puts it on screen for this page and
    // every other listener, and writes it through. apply() is strictly
    // typed (a non-int id throws), and the old catch-all swallowed that;
    // now it would escape the unawaited load as a crash. The server did
    // answer, so this page still shows it.
    final progress = r.progress;
    if (progress == null) return;
    try {
      ProgressSync.instance.apply(progress);
    } catch (_) {
      setState(() => _showProgress(progress));
    }
  }

  /// What support is waiting on, from `GET /api/app/support/unread/{email}`
  /// (backend/main.py:7705). That route counts support-sent unread messages
  /// in every conversation of the account, the general thread and each case
  /// alike, which is exactly what one mark on Get help should mean.
  ///
  /// Every way of not knowing leaves the count untouched, so no dot appears:
  /// a transport failure, a deadline, a non-200, a body that is not a JSON
  /// object, and an `unread` that is not a number. A dot is a claim that
  /// something is waiting, and only the server can make it -- drawing one
  /// because the request failed is this project's "network failure as fact",
  /// and it would teach the traveller that the dot means nothing.
  ///
  /// Decoded only after the status check, never before: a 500 answers with an
  /// HTML error page, and decoding first is how one of those once became a
  /// "no network" branch (see [decodeJsonMap]).
  Future<void> _loadSupportUnread(String email) async {
    try {
      final r = await ProfilePage.supportClient
          .get(Uri.parse('${ApiConfig.baseUrl}/api/app/support/unread/'
              '${Uri.encodeComponent(email)}'))
          .timeout(http.kRequestTimeout);
      if (!mounted || r.statusCode != 200) return;
      final n = decodeJsonMap(r.body)?['unread'];
      if (n is! num) return;
      setState(() => _supportUnread = n.toInt());
    } catch (_) {
      // Unknown. Unknown shows nothing.
    }
  }

  /// Cropped round first. A cancel at the picker or the cropper is a change
  /// of mind and says nothing; a plugin that fails is said.
  Future<void> _pickImage(ImageSource source) async {
    Uint8List? bytes;
    try {
      bytes = await PhotoCrop.pick(source: source, shape: PhotoShape.avatar);
    } catch (e) {
      _snack(PhotoCrop.failureMessage(e));
      return;
    }
    if (bytes != null) {
      // Checked on the phone before it goes anywhere; the server checks too.
      final refusal =
          PhotoSafety.refusalForOwnPicture(await PhotoSafety.check(bytes));
      if (refusal != null) {
        _snack(refusal);
        return;
      }
      await _uploadImage(bytes);
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _uploadImage(Uint8List bytes) async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email');
    if (email == null || !mounted) return;

    setState(() => _isUploading = true);

    try {
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('${ApiConfig.baseUrl}/api/app/user/profile-image'),
      );
      request.fields['email'] = email;

      // Always a JPEG now, whatever was picked: the cropper re-encodes it.
      request.files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: 'avatar.jpg'));

      final streamedResponse = await ProfilePage.uploadClient.send(request);
      final response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        // Canonical, as everywhere else this key is written: the absolute
        // form defeats the thumb. Warmed so the new photo lands on disk.
        final newUrl = ApiConfig.mediaPath(data['url'] as String?);
        if (newUrl != null) {
          _uploadsLanded++;
          await prefs.setString('profile_image_url', newUrl);
          AvatarCache.instance.warm(newUrl);
          if (mounted) {
            setState(() => _profileImageUrl = newUrl);
          }
        }
      } else {
        // Both of these used to be swallowed, so a refused photo simply
        // never appeared. The server's reason is written for people.
        String detail = 'Upload failed (${response.statusCode}).';
        try {
          detail = jsonDecode(response.body)['detail'] ?? detail;
        } catch (_) {}
        _snack(detail);
      }
    } catch (e) {
      _snack(LoadOutcome.failed(classifyError(e)).message);
    } finally {
      if (mounted) {
        setState(() => _isUploading = false);
      }
    }
  }

  /// Two choices and nothing to read: a menu, so it belongs in a popover
  /// anchored to the camera button rather than a sheet climbing half the
  /// screen to offer them.
  void _showPhotoSheet() {
    ActionPopover.show(
      context: context,
      anchorKey: _photoKey,
      actions: [
        PopoverAction(
          icon: Icons.photo_library_rounded,
          label: 'Choose from gallery',
          onSelected: () => _pickImage(ImageSource.gallery),
        ),
        PopoverAction(
          icon: Icons.photo_camera_rounded,
          label: 'Take a photo',
          onSelected: () => _pickImage(ImageSource.camera),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: GoYo.ground,
      child: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          key: _pullKey,
          color: GoYo.accent,
          onRefresh: _loadUserData,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(
                GoYoSpace.xl, GoYoSpace.lg, GoYoSpace.xl, 120),
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Profile',
                    style: GoYoType.display,
                  ),
                  // Dark / light toggle: animated sun ↔ moon in the corner.
                  const _ThemeToggleButton(),
                ],
              ),
              const SizedBox(height: GoYoSpace.lg),

              // ── Profile hero card ──
              // A raised panel holding the identity, XP progress and
              // shortcuts. It was frosted glass over the page, which blurred
              // nothing: there is no imagery behind it, only the ground.
              SoftSurface(
                    radius: GoYoRadius.sheet,
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
                    child: Column(
                      children: [
                        Stack(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(color: GoYo.accent, width: 2.5),
                              ),
                              child: CircleAvatar(
                                radius: 44,
                                // Was an off-palette navy (#25355F).
                                backgroundColor: GoYo.surfaceInset,
                                // Through mediaUrl, never raw. Stored paths
                                // are mixed-format: an in-app upload is
                                // relative ("/uploads/x.jpg") and a social
                                // sign-in stores the provider's absolute URL.
                                // A raw NetworkImage on a relative path
                                // resolves to nothing and leaves an empty
                                // circle, because backgroundImage has no error
                                // path -- the `child` placeholder only renders
                                // when no image is set at all.
                                backgroundImage: _avatarUrl == null
                                    ? null
                                    : NetworkImage(_avatarUrl!),
                                onBackgroundImageError: _avatarUrl == null
                                    ? null
                                    : (_, _) {
                                        // Fall back to the initial rather than
                                        // an empty disc.
                                        if (mounted) {
                                          setState(
                                              () => _profileImageUrl = '');
                                        }
                                      },
                                child: _isUploading
                                    ? CircularProgressIndicator(
                                        color: GoYo.accent, strokeWidth: 2.5)
                                    : (_profileImageUrl.isEmpty
                                        ? Text(
                                            _userInitial,
                                            style: TextStyle(
                                              fontSize: 34,
                                              fontWeight: FontWeight.w800,
                                              color: GoYo.accent,
                                            ),
                                          )
                                        : null),
                              ),
                            ),
                            Positioned(
                              bottom: 0,
                              right: 0,
                              // The photo menu anchors to this key.
                              child: SoftIconButton(
                                key: _photoKey,
                                icon: Icons.photo_camera_rounded,
                                tooltip: 'Change profile photo',
                                filled: true,
                                circle: true,
                                size: 36,
                                onPressed: _showPhotoSheet,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Text(
                          _userName,
                          style: GoYoType.title,
                        ),
                        if (_userEmail.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            _userEmail,
                            style: GoYoType.subtle,
                          ),
                        ],
                        const SizedBox(height: GoYoSpace.lg),
                        // ── Explorer progress: level medallion + XP bar ──
                        // Brass marks the level — the palette's colour for
                        // something earned; the bar is progress, in accent.
                        Row(
                          children: [
                            SizedBox(
                              width: 48,
                              height: 48,
                              child: SoftSurface(
                                color: GoYo.brass,
                                radius: GoYoRadius.pill,
                                child: Center(
                                  child: Text(
                                    _progressLoaded ? '$_level' : '—',
                                    style: GoYoType.heading
                                        .copyWith(color: GoYo.onBrass),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: GoYoSpace.md),
                            Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  _progressLoaded
                                      ? 'Explorer progress · Level $_level'
                                      : 'Explorer progress',
                                  style: GoYoType.strongSmall.copyWith(letterSpacing: 0.2),
                                ),
                                Text(
                                  _progressLoaded ? '$_totalXp XP' : '—',
                                  style: GoYoType.strongSmall.copyWith(color: GoYo.brassInk),
                                ),
                              ],
                            ),
                            const SizedBox(height: GoYoSpace.sm),
                            // An empty bar reads as 0%, so it waits for a
                            // real level like the text around it.
                            _progressLoaded
                                ? SoftProgressBar(
                                    value: _levelProgress,
                                    semanticLabel:
                                        'Progress to level ${_level + 1}',
                                  )
                                // Full width: this Column is start-aligned,
                                // so a skeleton with no width is zero wide.
                                : const SoftSkeleton(
                                    width: double.infinity,
                                    height: 10,
                                    radius: GoYoRadius.pill),
                            const SizedBox(height: 6),
                            Text(
                              _progressLoaded
                                  ? '$_xpIntoLevel / $_xpForNext XP to level ${_level + 1} · $_completedCount spot${_completedCount == 1 ? '' : 's'} completed'
                                  : 'Loading your progress…',
                              style: GoYoType.caption
                                  .copyWith(fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                            ),
                          ],
                        ),
                        const SizedBox(height: GoYoSpace.lg),
                        // ── Shortcuts: saved spots + itinerary creation ──
                        Row(
                          children: [
                            Expanded(
                              child: _glassAction(
                                Icons.bookmark_rounded,
                                _savedCount == null
                                    ? 'Saved spots'
                                    : countLabel(_savedCount!, 'saved spot'),
                                'View collection',
                                widget.onOpenSaved,
                              ),
                            ),
                            const SizedBox(width: GoYoSpace.sm),
                            Expanded(
                              child: _glassAction(
                                Icons.route_rounded,
                                'Create trip',
                                'Build an itinerary',
                                widget.onOpenItinerary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
              ),
              const SizedBox(height: GoYoSpace.xxl),

              // ── Account ──
              _sectionLabel('Account'),
              const SizedBox(height: GoYoSpace.md),
              _menuCard([
                _menuItem(
                  Icons.settings_rounded,
                  'Account settings',
                  'Personal info, login and security',
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        // Not const: a const page is never rebuilt, so it
                        // keeps the palette it was built with (see
                        // test/route_rebuild_test.dart).
                        builder: (context) => AccountSettingsPage()),
                  ),
                ),
                _menuItem(
                  Icons.interests_rounded,
                  'Travel preferences',
                  'What you like and what you eat',
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => TravelPreferencesPage()),
                  ),
                ),
              ]),
              const SizedBox(height: 20),

              // ── Perks ──
              _sectionLabel('Perks'),
              const SizedBox(height: 10),
              _menuCard([
                _menuItem(
                  Icons.people_alt_rounded,
                  'Refer a friend',
                  'Invite friends to GoYo',
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => ReferFriendPage()),
                  ),
                ),
                // "Wallet — payments and credits" removed for the same reason
                // as the Payments row in Account settings: it advertised money
                // handling the app does not do, on a listing that declares no
                // financial features.
              ]),
              const SizedBox(height: 20),

              // ── Support ──
              _sectionLabel('Support'),
              const SizedBox(height: 10),
              _menuCard([
                _menuItem(
                  Icons.help_rounded,
                  'Get help',
                  'FAQs and contact us',
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => HelpPage()),
                  ),
                  trailing: _supportMark(),
                  // The dot is invisible to a screen reader, so the count
                  // rides on the row's own announcement -- the same place the
                  // home page's bell puts it.
                  semanticLabel: (_supportUnread ?? 0) > 0
                      ? 'Get help, $_supportUnread new from support'
                      : null,
                ),
                _menuItem(
                  Icons.rate_review_rounded,
                  'Send feedback',
                  'Tell us what to fix or add',
                  () => FeedbackPopover.show(
                      context: context, screen: 'profile'),
                ),
              ]),
              const SizedBox(height: 20),

              // ── Legal ──
              _sectionLabel('Legal'),
              const SizedBox(height: 10),
              _menuCard([
                _menuItem(
                  Icons.description_rounded,
                  'Terms of Service',
                  'The rules for using GoYo',
                  () => _openLegal(LegalDoc.terms),
                ),
                _menuItem(
                  Icons.privacy_tip_rounded,
                  'Privacy Policy',
                  'How we handle your data',
                  () => _openLegal(LegalDoc.privacy),
                ),
              ]),
              const SizedBox(height: 24),

              // ── Log out ──
              // The confirmation popover anchors to this key.
              SoftGroup(
                key: _logoutKey,
                children: [
                  SoftListRow(
                    icon: Icons.logout_rounded,
                    title: 'Log out',
                    destructive: true,
                    chevron: false,
                    onTap: () => _showLogoutSheet(context),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Center(
                child: Text(
                  'GoYo · Version 1.0.0',
                  style: GoYoType.caption,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// A raised shortcut tile inside the hero (saved spots, itinerary creation).
  Widget _glassAction(
      IconData icon, String title, String subtitle, VoidCallback? onTap) {
    return SoftPressable(
      onTap: onTap,
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.control,
        pressed: s.pressed,
        enabled: s.enabled,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(
          children: [
            Icon(icon, size: GoYoIconSize.regular, color: GoYo.accent),
            const SizedBox(width: GoYoSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoYoType.strongSmall,
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: GoYo.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(String title) => SoftSectionHeader(title: title);

  Widget _menuCard(List<Widget> children) => SoftGroup(children: children);

  Widget _menuItem(
      IconData icon, String title, String subtitle, VoidCallback onTap,
      {Widget? trailing, String? semanticLabel}) {
    return SoftListRow(
      icon: icon,
      title: title,
      subtitle: subtitle,
      onTap: onTap,
      trailing: trailing,
      semanticLabel: semanticLabel,
    );
  }

  /// The mark on Get help, or null when there is nothing to mark.
  ///
  /// A dot and not the bell's number: the bell badges a list you scan, while
  /// this row raises one question -- is support waiting on me -- and one dot
  /// answers it. It keeps the bell's colour, so the two are one visual
  /// language, and it is drawn beside the chevron rather than instead of it,
  /// because [SoftListRow] gives trailing the chevron's place and the row
  /// still goes somewhere.
  ///
  /// Null for an unknown count as much as for zero: the row is then built
  /// exactly as it was before any of this existed.
  Widget? _supportMark() {
    if ((_supportUnread ?? 0) <= 0) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          key: const Key('support-unread-dot'),
          width: 10,
          height: 10,
          decoration: BoxDecoration(
              color: GoYo.danger, shape: BoxShape.circle),
        ),
        const SizedBox(width: GoYoSpace.sm),
        Icon(Icons.chevron_right_rounded,
            size: GoYoIconSize.regular, color: GoYo.textMuted),
      ],
    );
  }


  void _openLegal(LegalDoc doc) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => LegalDocumentPage(doc: doc),
      ),
    );
  }

  /// A destructive confirmation, so it keeps its explanation but loses the
  /// sheet: the card carries the question in its header and offers the one
  /// action underneath. Cancel is the backdrop, which is where a finger
  /// already goes to back out.
  void _showLogoutSheet(BuildContext context) {
    ActionPopover.show(
      context: context,
      anchorKey: _logoutKey,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Log out of GoYo?', style: GoYoType.heading),
          const SizedBox(height: 4),
          Text(
            "You'll need to sign in again to reach your saved places and trips.",
            style: GoYoType.caption,
          ),
        ],
      ),
      actions: [
        PopoverAction(
          icon: Icons.logout_rounded,
          label: 'Log out',
          destructive: true,
          onSelected: widget.onLogout,
        ),
      ],
    );
  }
}

/// Circular theme toggle with an animated sun ↔ moon icon.
///
/// The icon rotates and scales through the switch, the sun in amber and the
/// moon in teal, on a subtle glass chip that follows the active palette.
class _ThemeToggleButton extends StatelessWidget {
  const _ThemeToggleButton();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: ThemeController.instance,
      builder: (context, dark, _) {
        return SoftPressable(
          semanticLabel: dark ? 'Switch to light mode' : 'Switch to dark mode',
          onTap: () => ThemeController.instance.toggle(),
          builder: (context, s) => SizedBox(
              width: 44,
              height: 44,
              child: SoftSurface(
                radius: GoYoRadius.pill,
                pressed: s.pressed,
                ring: s.focused ? GoYo.accent : null,
                ringWidth: 2,
              child: AnimatedSwitcher(
                duration: GoYoMotion.momentum,
                switchInCurve: Curves.easeOutBack,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (child, animation) => RotationTransition(
                  turns: Tween<double>(begin: 0.65, end: 1.0).animate(animation),
                  child: ScaleTransition(
                    scale: animation,
                    child: FadeTransition(opacity: animation, child: child),
                  ),
                ),
                child: Icon(
                  dark ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
                  key: ValueKey<bool>(dark),
                  size: GoYoIconSize.regular,
                  // brassInk, not the metallic: a 20px glyph on the light
                  // ground needs 3:1, and brass reaches 2.6.
                  color: dark ? GoYo.accent : GoYo.brassInk,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
