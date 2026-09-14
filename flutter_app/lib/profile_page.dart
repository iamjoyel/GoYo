import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'dart:convert';
import 'api_config.dart';
import 'app_theme.dart';
import 'services/app_sync.dart';
import 'account_settings_page.dart';
import 'travel_preferences_page.dart';
import 'refer_friend_page.dart';
import 'help_page.dart';
import 'legal_pages.dart';
import 'widgets/action_popover.dart';
import 'dev/soft_gallery_page.dart';

class ProfilePage extends StatefulWidget {
  final VoidCallback onLogout;
  final VoidCallback? onOpenSaved;
  final VoidCallback? onOpenItinerary;

  const ProfilePage(
      {super.key, required this.onLogout, this.onOpenSaved, this.onOpenItinerary});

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
  int _savedCount = 0;
  bool _isUploading = false;

  /// False until the progress endpoint has actually answered.
  ///
  /// Level, XP and the saved count all start at 0 and render as facts
  /// while three sequential requests are still in flight -- so every
  /// cold open of this tab told the traveller they were Level 0 with 0
  /// XP and 0 spots completed, whatever was true. Zero is a real score;
  /// not having asked yet is not.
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
    SavedSpotsSync.instance.addListener(_onSavedSpotsSync);
  }

  void _onProgressSync() {
    if (!mounted) return;
    final p = ProgressSync.instance;
    setState(() {
      // A push from ProgressSync is a real answer too -- it carries the
      // server's totals from a completion response.
      _progressLoaded = true;
      _totalXp = p.totalXp;
      _level = p.level;
      _xpIntoLevel = p.xpIntoLevel;
      _xpForNext = p.xpForNext;
      _levelProgress = p.levelProgress;
      _completedCount = p.completedCount;
    });
  }

  Future<void> _onSavedSpotsSync() async {
    if (!mounted || _userEmail.isEmpty) return;
    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/users/$_userEmail/saved-places'),
      );
      if (response.statusCode == 200 && mounted) {
        final List<dynamic> data = jsonDecode(response.body);
        setState(() => _savedCount = data.length);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    ProgressSync.instance.removeListener(_onProgressSync);
    SavedSpotsSync.instance.removeListener(_onSavedSpotsSync);
    super.dispose();
  }

  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString('user_name') ?? 'Traveler';
    final email = prefs.getString('user_email') ?? '';

    String profileImageUrl = prefs.getString('profile_image_url') ?? '';
    if (profileImageUrl.startsWith('/')) {
      profileImageUrl = '${ApiConfig.baseUrl}$profileImageUrl';
    }

    if (mounted) {
      setState(() {
        _userName = name;
        _userEmail = email;
        _userInitial = name.isNotEmpty ? name[0].toUpperCase() : 'T';
        _profileImageUrl = profileImageUrl;
      });
    }

    if (email.isEmpty) return;

    // Fresh profile details from the backend
    try {
      final response = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/app/user/$email'));
      if (response.statusCode == 200 && mounted) {
        final data = jsonDecode(response.body);
        // Through the resolver, so an upload becomes a CDN URL rather than a
        // redirect through our own API, and a provider avatar is left alone.
        var imageUrl = (data['profile_image_url'] ?? '').toString();
        imageUrl = ApiConfig.mediaUrl(imageUrl) ?? imageUrl;
        if (imageUrl.isNotEmpty) {
          await prefs.setString('profile_image_url', imageUrl);
        }
        if (mounted) {
          setState(() {
            if (imageUrl.isNotEmpty) _profileImageUrl = imageUrl;
          });
        }
      }
    } catch (_) {}

    // Saved spots count
    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/users/$email/saved-places'),
      );
      if (response.statusCode == 200 && mounted) {
        final List<dynamic> data = jsonDecode(response.body);
        setState(() => _savedCount = data.length);
      }
    } catch (_) {}

    // Explorer XP / level progression
    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/users/$email/progress'),
      );
      if (response.statusCode == 200 && mounted) {
        final data = jsonDecode(response.body);
        setState(() {
          _totalXp = data['total_xp'] ?? 0;
          _level = data['level'] ?? 0;
          _xpIntoLevel = data['xp_into_level'] ?? 0;
          _xpForNext = data['xp_for_next_level'] ?? 10;
          _progressLoaded = true;
          _levelProgress = (data['level_progress'] ?? 0).toDouble();
          _completedCount = data['completed_count'] ?? 0;
        });
        // Seed the shared progression state for other pages.
        ProgressSync.instance.apply(data);
      }
    } catch (_) {}
  }

  Future<void> _pickImage(ImageSource source) async {
    final picker = ImagePicker();
    final pickedFile = await picker.pickImage(source: source);
    if (pickedFile != null) {
      await _uploadImage(pickedFile);
    }
  }

  Future<void> _uploadImage(XFile file) async {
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

      final bytes = await file.readAsBytes();
      request.files
          .add(http.MultipartFile.fromBytes('file', bytes, filename: file.name));

      final streamedResponse = await http.pinnedClient.send(request);
      final response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        String newUrl = data['url'];
        if (newUrl.startsWith('/')) {
          newUrl = '${ApiConfig.baseUrl}$newUrl';
        }
        await prefs.setString('profile_image_url', newUrl);
        if (mounted) {
          setState(() => _profileImageUrl = newUrl);
        }
      }
    } catch (_) {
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
      color: GoYo.bg,
      child: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: GoYo.accent,
          onRefresh: _loadUserData,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 120),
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
              const SizedBox(height: 18),

              // ── Profile hero card: liquid glass ──
              // A frosted, translucent panel (matching the nav bar's glass
              // language) holding the identity, XP progress and shortcuts.
              ClipRRect(
                borderRadius: BorderRadius.circular(GoYoRadius.sheet),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
                    decoration: BoxDecoration(
                      color: GoYo.card.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(GoYoRadius.sheet),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: GoYo.dark ? 0.14 : 0.75),
                        width: 1.2,
                      ),
                      boxShadow: GoYo.glassShadow,
                    ),
                    child: Column(
                      children: [
                        Stack(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(color: GoYo.verdigris, width: 2.5),
                              ),
                              child: CircleAvatar(
                                radius: 44,
                                backgroundColor: const Color(0xFF25355F),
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
                                    ? const CircularProgressIndicator(
                                        color: GoYo.verdigris, strokeWidth: 2.5)
                                    : (_profileImageUrl.isEmpty
                                        ? Text(
                                            _userInitial,
                                            style: const TextStyle(
                                              fontSize: 34,
                                              fontWeight: FontWeight.w800,
                                              color: GoYo.verdigris,
                                            ),
                                          )
                                        : null),
                              ),
                            ),
                            Positioned(
                              bottom: 2,
                              right: 2,
                              child: GestureDetector(
                                key: _photoKey,
                                onTap: _showPhotoSheet,
                                child: Container(
                                  padding: const EdgeInsets.all(7),
                                  decoration: BoxDecoration(
                                    color: GoYo.verdigris,
                                    shape: BoxShape.circle,
                                    border:
                                        Border.all(color: GoYo.card, width: 2),
                                  ),
                                  child: Icon(
                                    Icons.photo_camera_rounded,
                                    size: 14,
                                    color: GoYo.abyss,
                                  ),
                                ),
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
                        const SizedBox(height: 18),
                        // ── Explorer progress: green XP bar ──
                        Column(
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
                                  style: GoYoType.strongSmall.copyWith(color: GoYo.success),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(GoYoRadius.chip),
                              child: TweenAnimationBuilder<double>(
                                tween: Tween(begin: 0, end: _levelProgress),
                                duration: const Duration(milliseconds: 700),
                                curve: Curves.easeOutCubic,
                                builder: (_, value, _) => LinearProgressIndicator(
                                  value: value,
                                  minHeight: 10,
                                  backgroundColor:
                                      GoYo.line.withValues(alpha: 0.45),
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                      GoYo.success),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _progressLoaded
                                  ? '$_xpIntoLevel / $_xpForNext XP to level ${_level + 1} · $_completedCount spot${_completedCount == 1 ? '' : 's'} completed'
                                  : 'Loading your progress…',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: GoYo.textMuted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        // ── Shortcuts: saved spots + itinerary creation ──
                        Row(
                          children: [
                            Expanded(
                              child: _glassAction(
                                Icons.bookmark_rounded,
                                '$_savedCount saved spot${_savedCount == 1 ? '' : 's'}',
                                'View collection',
                                widget.onOpenSaved,
                              ),
                            ),
                            const SizedBox(width: 10),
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
                ),
              ),
              const SizedBox(height: 24),

              // ── Account ──
              _sectionLabel('Account'),
              const SizedBox(height: 10),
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
                ),
                // Review builds only; compiled out of every Play build.
                if (kSoftGallery)
                  _menuItem(
                    Icons.palette_rounded,
                    'Design gallery',
                    'Soft depth components and states',
                    () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => SoftGalleryPage()),
                    ),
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
              GestureDetector(
                key: _logoutKey,
                onTap: () => _showLogoutSheet(context),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  decoration: BoxDecoration(
                    color: GoYo.dangerTint,
                    borderRadius: BorderRadius.circular(GoYoRadius.control),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.logout_rounded,
                          size: 19, color: GoYo.danger),
                      SizedBox(width: 8),
                      Text(
                        'Log out',
                        style: GoYoType.strong.copyWith(color: GoYo.danger),
                      ),
                    ],
                  ),
                ),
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

  /// A translucent glass tile used for the hero shortcuts (saved spots,
  /// itinerary creation).
  Widget _glassAction(
      IconData icon, String title, String subtitle, VoidCallback? onTap) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: GoYo.verdigris.withValues(alpha: GoYo.dark ? 0.12 : 0.16),
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          border: Border.all(
            color: GoYo.verdigris.withValues(alpha: 0.35),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 19, color: GoYo.accent),
            const SizedBox(width: 9),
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

  Widget _sectionLabel(String title) {
    return Row(
      children: [
        Container(
          width: 4,
          height: 16,
          decoration: BoxDecoration(
            color: GoYo.verdigris,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          title,
          style: GoYoType.strong,
        ),
      ],
    );
  }

  Widget _menuCard(List<Widget> children) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      rows.add(children[i]);
      if (i != children.length - 1) {
        rows.add(Padding(
          padding: const EdgeInsets.only(left: 62),
          child: Container(height: 1, color: GoYo.line),
        ));
      }
    }
    return Container(
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(GoYoRadius.card),
        border: Border.all(color: GoYo.line),
        boxShadow: GoYo.softShadow,
      ),
      child: Column(children: rows),
    );
  }

  Widget _menuItem(
      IconData icon, String title, String subtitle, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(GoYoRadius.card),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: GoYo.verdigris.withValues(alpha: 0.13),
                borderRadius: BorderRadius.circular(GoYoRadius.chip),
              ),
              child: Icon(icon, size: 19, color: GoYo.accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: GoYoType.strong,
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    style: GoYoType.caption,
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: 20, color: GoYo.textMuted),
          ],
        ),
      ),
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
        return Semantics(
          label: dark ? 'Switch to light mode' : 'Switch to dark mode',
          button: true,
          child: GestureDetector(
            onTap: () => ThemeController.instance.toggle(),
            child: AnimatedContainer(
              duration: GoYoMotion.settle,
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: GoYo.card,
                shape: BoxShape.circle,
                border: Border.all(color: GoYo.line, width: 1.2),
                boxShadow: [
                  BoxShadow(
                    color: (dark ? GoYo.verdigris : GoYo.brass)
                        .withValues(alpha: 0.25),
                    blurRadius: 12,
                  ),
                ],
              ),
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
                  size: 22,
                  color: dark ? GoYo.verdigris : GoYo.brass,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
