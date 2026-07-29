import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'dart:convert';
import 'api_config.dart';
import 'app_theme.dart';
import 'services/app_sync.dart';
import 'placeholder_page.dart';
import 'coming_soon_page.dart';
import 'account_settings_page.dart';
import 'refer_friend_page.dart';
import 'legal_pages.dart';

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
  String _userName = 'Traveler';
  String _userEmail = '';
  String _userInitial = 'T';
  String _profileImageUrl = '';
  int _savedCount = 0;
  bool _isUploading = false;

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
        var imageUrl = (data['profile_image_url'] ?? '').toString();
        if (imageUrl.startsWith('/')) {
          imageUrl = '${ApiConfig.baseUrl}$imageUrl';
        }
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
    if (email == null) return;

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

  void _showPhotoSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 30),
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: GoYo.line,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              'Profile photo',
              style: GoogleFonts.inter(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: GoYo.ink,
              ),
            ),
            const SizedBox(height: 14),
            _sheetAction(Icons.photo_library_rounded, 'Choose from gallery', () {
              Navigator.pop(ctx);
              _pickImage(ImageSource.gallery);
            }),
            const SizedBox(height: 10),
            _sheetAction(Icons.photo_camera_rounded, 'Take a photo', () {
              Navigator.pop(ctx);
              _pickImage(ImageSource.camera);
            }),
          ],
        ),
      ),
    );
  }

  Widget _sheetAction(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: BoxDecoration(
          color: GoYo.bg,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(icon, size: 20, color: GoYo.tealDark),
            const SizedBox(width: 12),
            Text(
              label,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: GoYo.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: GoYo.bg,
      child: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: GoYo.tealDark,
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
                    style: GoogleFonts.inter(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink,
                      letterSpacing: -0.5,
                    ),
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
                borderRadius: BorderRadius.circular(28),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
                    decoration: BoxDecoration(
                      color: GoYo.dark
                          ? const Color(0xFF161B28).withValues(alpha: 0.55)
                          : Colors.white.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: GoYo.dark ? 0.14 : 0.75),
                        width: 1.2,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: GoYo.dark
                              ? Colors.black.withValues(alpha: 0.45)
                              : GoYo.navy.withValues(alpha: 0.12),
                          blurRadius: 24,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Column(
                      children: [
                        Stack(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(color: GoYo.teal, width: 2.5),
                              ),
                              child: CircleAvatar(
                                radius: 44,
                                backgroundColor: const Color(0xFF25355F),
                                backgroundImage: _profileImageUrl.isNotEmpty
                                    ? NetworkImage(_profileImageUrl)
                                    : null,
                                child: _isUploading
                                    ? const CircularProgressIndicator(
                                        color: GoYo.teal, strokeWidth: 2.5)
                                    : (_profileImageUrl.isEmpty
                                        ? Text(
                                            _userInitial,
                                            style: const TextStyle(
                                              fontSize: 34,
                                              fontWeight: FontWeight.w800,
                                              color: GoYo.teal,
                                            ),
                                          )
                                        : null),
                              ),
                            ),
                            Positioned(
                              bottom: 2,
                              right: 2,
                              child: GestureDetector(
                                onTap: _showPhotoSheet,
                                child: Container(
                                  padding: const EdgeInsets.all(7),
                                  decoration: BoxDecoration(
                                    color: GoYo.teal,
                                    shape: BoxShape.circle,
                                    border:
                                        Border.all(color: GoYo.navy, width: 2),
                                  ),
                                  child: Icon(
                                    Icons.photo_camera_rounded,
                                    size: 14,
                                    color: GoYo.navy,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Text(
                          _userName,
                          style: GoogleFonts.inter(
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                            color: GoYo.ink,
                            letterSpacing: -0.3,
                          ),
                        ),
                        if (_userEmail.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            _userEmail,
                            style: TextStyle(
                              fontSize: 13,
                              color: GoYo.textMuted,
                            ),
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
                                  'Explorer progress · Level $_level',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: GoYo.ink,
                                    letterSpacing: 0.2,
                                  ),
                                ),
                                Text(
                                  '$_totalXp XP',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w900,
                                    color: Color(0xFF22C55E),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: TweenAnimationBuilder<double>(
                                tween: Tween(begin: 0, end: _levelProgress),
                                duration: const Duration(milliseconds: 700),
                                curve: Curves.easeOutCubic,
                                builder: (_, value, _) => LinearProgressIndicator(
                                  value: value,
                                  minHeight: 10,
                                  backgroundColor:
                                      GoYo.line.withValues(alpha: 0.45),
                                  valueColor: const AlwaysStoppedAnimation<Color>(
                                      Color(0xFF22C55E)),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '$_xpIntoLevel / $_xpForNext XP to level ${_level + 1} · $_completedCount spot${_completedCount == 1 ? '' : 's'} completed',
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
                        builder: (context) => const AccountSettingsPage()),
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
                        builder: (_) => const ReferFriendPage()),
                  ),
                ),
                _menuItem(
                  Icons.account_balance_wallet_rounded,
                  'Wallet',
                  'Payments and credits',
                  () => _openComingSoon('Wallet'),
                ),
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
                  () => _openInfo('Get help'),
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
                onTap: () => _showLogoutSheet(context),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  decoration: BoxDecoration(
                    color: GoYo.dangerTint,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.logout_rounded,
                          size: 19, color: GoYo.danger),
                      SizedBox(width: 8),
                      Text(
                        'Log out',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: GoYo.danger,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Center(
                child: Text(
                  'GoYo · Version 1.0.0',
                  style: TextStyle(fontSize: 12, color: GoYo.textMuted),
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
          color: GoYo.teal.withValues(alpha: GoYo.dark ? 0.12 : 0.16),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: GoYo.teal.withValues(alpha: 0.35),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 19, color: GoYo.tealDark),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink,
                    ),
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
            color: GoYo.teal,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          title,
          style: GoogleFonts.inter(
            fontSize: 15.5,
            fontWeight: FontWeight.w800,
            color: GoYo.ink,
            letterSpacing: -0.2,
          ),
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
        borderRadius: BorderRadius.circular(18),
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
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: GoYo.teal.withValues(alpha: 0.13),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 19, color: GoYo.tealDark),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: GoYo.ink,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: GoYo.textMuted,
                    ),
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

  void _openComingSoon(String title) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ComingSoonPage(featureName: title),
      ),
    );
  }

  void _openInfo(String title) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => PlaceholderPage(title: title),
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

  void _showLogoutSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.fromLTRB(24, 14, 24, 30),
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: GoYo.line,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 20),
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: GoYo.dangerTint,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.logout_rounded,
                  color: GoYo.danger, size: 24),
            ),
            const SizedBox(height: 14),
            Text(
              'Log out of GoYo?',
              style: GoogleFonts.inter(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: GoYo.ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              "You'll need to sign in again to access your saved places and trips.",
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13.5, color: GoYo.textMuted),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(ctx),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: GoYo.ink,
                      side: BorderSide(color: GoYo.line, width: 1.5),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text('Cancel',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      widget.onLogout();
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: GoYo.danger,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text('Log out',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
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
              duration: const Duration(milliseconds: 350),
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: GoYo.card,
                shape: BoxShape.circle,
                border: Border.all(color: GoYo.line, width: 1.2),
                boxShadow: [
                  BoxShadow(
                    color: (dark ? GoYo.teal : const Color(0xFFFFB020))
                        .withValues(alpha: 0.25),
                    blurRadius: 12,
                  ),
                ],
              ),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 450),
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
                  color: dark ? GoYo.teal : const Color(0xFFFFB020),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
