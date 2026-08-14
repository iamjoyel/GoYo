import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'connect_search_page.dart';
import 'nearby_mesh_page.dart';
import 'services/auth_service.dart';
import 'package:flutter/services.dart';
import 'services/connect_crypto.dart';
import 'services/message_filter.dart';
import 'services/app_routing.dart';
import 'services/voice_note_service.dart';
import 'widgets/message_bubble.dart';
import 'services/connect_service.dart';
import 'widgets/user_avatar.dart';

/// Ethnicity options — shared by the profile editor and the discovery filter,
/// so a selected filter reliably matches what profiles store.
const List<String> kEthnicityOptions = [
  'Asian',
  'Black / African',
  'East Asian',
  'Hispanic / Latino',
  'Middle Eastern',
  'Mixed',
  'Native American',
  'Pacific Islander',
  'South Asian',
  'White / Caucasian',
  'Other',
];

/// Connect tab: meet fellow travellers.
///
/// Two sub-pages — Discover (swipe-based user discovery with a
/// radius/age/gender filter engine) and Chats (matches + real-time chat).
/// Matching is mutual-opt-in: a conversation only opens when both sides
/// swiped right on each other.
class ConnectPage extends StatefulWidget {
  /// Lets guests jump to trip planning (Connect itself needs an account).
  final VoidCallback? onOpenTrips;

  const ConnectPage({super.key, this.onOpenTrips});

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  String? _email;
  bool _loading = true;
  Map<String, dynamic>? _profile;
  int _subPage = 0; // 0 = Discover, 1 = Chats
  StreamSubscription? _eventSub;
  final GlobalKey<_ChatsViewState> _chatsKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _init();
    AppRouting.openChatMatchId.addListener(_handleChatIntent);
    AppRouting.openChatsList.addListener(_handleChatsListIntent);
    // The tab may already have an intent waiting: the notification is tapped
    // on Home, which switches to Connect, so by the time this runs the value
    // is set. Without this the very first redirect of a session is dropped.
    _handleChatIntent();
    _handleChatsListIntent();
  }

  void _handleChatsListIntent() {
    if (!AppRouting.openChatsList.value) return;
    AppRouting.consumeChatsList();
    if (mounted) setState(() => _subPage = 1);
  }

  Future<void> _handleChatIntent() async {
    final matchId = AppRouting.openChatMatchId.value;
    if (matchId == null) return;
    AppRouting.consumeChat();
    if (!mounted) return;
    setState(() => _subPage = 1);
    final email = _email;
    if (email == null || email.isEmpty) return;
    // Look the conversation up rather than trusting the notification payload:
    // it may be hours old, and the chat needs the other person's current
    // identity key or nothing in it will decrypt.
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/matches/${Uri.encodeComponent(email)}'));
      if (res.statusCode != 200 || !mounted) return;
      final matches = (jsonDecode(res.body)['matches'] as List);
      final hit = matches.firstWhere(
        (m) => m['match_id'] == matchId,
        orElse: () => null,
      );
      if (hit == null || !mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => _ChatScreen(
              email: email,
              matchId: matchId,
              other: Map<String, dynamic>.from(hit['other'])),
        ),
      );
      _chatsKey.currentState?.refresh();
    } catch (_) {
      // A failed lookup still leaves them on the Chats list, which is the
      // right place to be — better than a dead end or an error dialog.
    }
  }

  @override
  void dispose() {
    AppRouting.openChatMatchId.removeListener(_handleChatIntent);
    AppRouting.openChatsList.removeListener(_handleChatsListIntent);
    _eventSub?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email');
    if (!mounted) return;
    if (email == null || email.isEmpty) {
      setState(() => _loading = false);
      return;
    }
    _email = email;
    // Bind BEFORE anything touches the key: the identity is per-account, and
    // a key derived under the wrong account would publish the wrong public
    // half and open nothing.
    await ConnectCrypto.bindAccount(email);
    await _fetchMyProfile();
    ConnectService.instance.connect(email);
    _eventSub = ConnectService.instance.events.listen(_onLiveEvent);
    if (mounted) setState(() => _loading = false);
  }

  /// Publish this device's public key so other people can encrypt to it.
  ///
  /// Only the public half leaves the phone; the private key stays in the
  /// keystore. Failure is silent by design — chat still works, it just falls
  /// back to unencrypted until the key gets through, and the lock icon in the
  /// conversation says which state it is in.
  Future<void> _publishIdentityKey() async {
    try {
      final key = await ConnectCrypto.publicKey();
      final published = (_profile?['identity_key'] ?? '').toString();
      if (published == key) return;
      // The account already had a DIFFERENT key: this phone is not the one
      // that sealed the older messages — a reinstall, or a new device. Note it
      // before overwriting, because publishing is what erases the evidence.
      if (published.isNotEmpty) await ConnectCrypto.noteKeyMismatch();
      await http.put(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/identity-key'),
        headers: {
          'Content-Type': 'application/json',
          ...await AuthService.authHeaders(),
        },
        body: jsonEncode({'email': _email, 'identity_key': key}),
      );
    } catch (_) {}
  }

  Future<void> _fetchMyProfile() async {
    try {
      // Owner view (coordinates, phone, hidden fields) — the server requires
      // a session token for it, so an email in the URL proves nothing.
      final res = await http.get(
          Uri.parse('${ApiConfig.baseUrl}/api/connect/profile/$_email'),
          headers: await AuthService.authHeaders());
      if (res.statusCode == 200) {
        _profile = Map<String, dynamic>.from(jsonDecode(res.body));
        // Make sure the key others encrypt to is the one this device holds.
        // Done on every open rather than once: a reinstall generates a new
        // identity, and a stale key on the server would mean messages arriving
        // that this phone cannot open.
        unawaited(_publishIdentityKey());
      } else {
        _profile = null;
      }
    } catch (_) {
      _profile = null;
    }
  }

  /// In-app alert layer for the live match/message push events.
  void _onLiveEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    if (event['type'] == 'match') {
      final other = Map<String, dynamic>.from(event['other'] ?? {});
      _showMatchDialog(other, event['match_id']);
      _chatsKey.currentState?.refresh();
    } else if (event['type'] == 'message') {
      _chatsKey.currentState?.refresh();
      if (_subPage != 1) {
        final msg = event['message'] ?? {};
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('New message: ${msg['text'] ?? ''}'),
          duration: const Duration(seconds: 2),
        ));
      }
    } else if (event['type'] == 'intro') {
      _chatsKey.currentState?.refresh();
      final sender = Map<String, dynamic>.from(event['sender'] ?? {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            '${sender['first_name'] ?? 'Someone'} sent you an intro message!'),
        duration: const Duration(seconds: 2),
      ));
    }
  }

  void _showMatchDialog(Map<String, dynamic> other, dynamic matchId) {
    final img = (other['images'] ?? {})['main'] as String?;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: GoYo.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.celebration_rounded, size: 40, color: GoYo.amber),
            const SizedBox(height: 10),
            Text("It's a match!",
                style: GoogleFonts.inter(
                    fontSize: 20, fontWeight: FontWeight.w900, color: GoYo.ink)),
            const SizedBox(height: 6),
            Text(
              'You and ${other['display_name'] ?? 'a traveller'} both want to connect.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: GoYo.textMuted),
            ),
            const SizedBox(height: 14),
            UserAvatar(
              path: img,
              radius: 42,
              background: GoYo.bg,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child:
                Text('Keep swiping', style: TextStyle(color: GoYo.textMuted)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: GoYo.teal, foregroundColor: GoYo.navy),
            onPressed: () {
              Navigator.pop(ctx);
              setState(() => _subPage = 1);
              _chatsKey.currentState?.refresh();
            },
            child: const Text('Say hi',
                style: TextStyle(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }

  void _openProfileEditor() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: GoYo.bg,
          appBar: AppBar(
            backgroundColor: GoYo.bg,
            elevation: 0,
            iconTheme: IconThemeData(color: GoYo.ink),
            title: Text('Your traveller card',
                style: TextStyle(
                    color: GoYo.ink, fontWeight: FontWeight.w800, fontSize: 17)),
          ),
          body: _ProfileSetupForm(
            email: _email!,
            existing: _profile,
            onSaved: (p) => setState(() => _profile = p),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(
          child: CircularProgressIndicator(color: GoYo.tealDark));
    }
    if (_email == null) return _guestInvite();
    if (_profile == null) {
      return SafeArea(
        child: _ProfileSetupForm(
          email: _email!,
          existing: null,
          onSaved: (p) => setState(() => _profile = p),
        ),
      );
    }

    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
            child: Row(
              children: [
                Text('Connect',
                    style: GoogleFonts.inter(
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        color: GoYo.ink,
                        letterSpacing: -0.5)),
                const Spacer(),
                // Find someone by username — for when you already know who
                // you are looking for and swiping is the wrong tool.
                GestureDetector(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => ConnectSearchPage(email: _email!)),
                  ),
                  child: Container(
                    width: 38,
                    height: 38,
                    margin: const EdgeInsets.only(right: 10),
                    decoration: BoxDecoration(
                      color: GoYo.card,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: GoYo.line),
                    ),
                    child: Icon(Icons.search_rounded,
                        size: 20, color: GoYo.tealDark),
                  ),
                ),
                GestureDetector(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const NearbyMeshPage()),
                  ),
                  child: Container(
                    width: 38,
                    height: 38,
                    margin: const EdgeInsets.only(right: 10),
                    decoration: BoxDecoration(
                      color: GoYo.card,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: GoYo.line),
                    ),
                    child: Icon(Icons.bluetooth_searching_rounded,
                        size: 20, color: GoYo.tealDark),
                  ),
                ),
                GestureDetector(
                  onTap: _openProfileEditor,
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: GoYo.card,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: GoYo.line),
                    ),
                    child: Icon(Icons.manage_accounts_rounded,
                        size: 20, color: GoYo.tealDark),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: GoYo.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: GoYo.line),
              ),
              child: Row(
                children: [
                  _segTab(0, Icons.style_rounded, 'Discover'),
                  _segTab(1, Icons.chat_bubble_rounded, 'Chats'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: IndexedStack(
              index: _subPage,
              children: [
                _DiscoverView(
                  email: _email!,
                  onMatchChat: () {
                    setState(() => _subPage = 1);
                    _chatsKey.currentState?.refresh();
                  },
                ),
                _ChatsView(key: _chatsKey, email: _email!),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _segTab(int index, IconData icon, String label) {
    final selected = _subPage == index;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          setState(() => _subPage = index);
          if (index == 1) {
            ConnectService.instance.unreadCount.value = 0;
            _chatsKey.currentState?.refresh();
          }
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: selected ? GoYo.navy : Colors.transparent,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 15, color: selected ? GoYo.teal : GoYo.textMuted),
              const SizedBox(width: 6),
              Text(label,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: selected ? Colors.white : GoYo.textMuted)),
              if (index == 1)
                ValueListenableBuilder<int>(
                  valueListenable: ConnectService.instance.unreadCount,
                  builder: (_, count, _) => count > 0
                      ? Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: GoYo.teal,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text('$count',
                              style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w900,
                                  color: GoYo.navy)),
                        )
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _guestInvite() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: GoYo.teal.withValues(alpha: 0.13),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.people_alt_rounded,
                  size: 38, color: GoYo.tealDark),
            ),
            const SizedBox(height: 18),
            Text('Meet fellow travellers',
                style: GoogleFonts.inter(
                    fontSize: 18, fontWeight: FontWeight.w800, color: GoYo.ink)),
            const SizedBox(height: 6),
            Text(
              'Swipe, match and chat with people exploring the same places.\nLog in from the Profile tab to start connecting.',
              textAlign: TextAlign.center,
              style:
                  TextStyle(color: GoYo.textMuted, fontSize: 13, height: 1.4),
            ),
            if (widget.onOpenTrips != null) ...[
              const SizedBox(height: 20),
              OutlinedButton.icon(
                onPressed: widget.onOpenTrips,
                style: OutlinedButton.styleFrom(
                  foregroundColor: GoYo.ink,
                  side: BorderSide(color: GoYo.line, width: 1.5),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.route_rounded, size: 18),
                label: const Text('Plan trips without an account',
                    style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Profile setup — text metadata + Main / Profile / Traveler image categories
// ═══════════════════════════════════════════════════════════════════════════
class _ProfileSetupForm extends StatefulWidget {
  final String email;
  final Map<String, dynamic>? existing;
  final ValueChanged<Map<String, dynamic>> onSaved;

  const _ProfileSetupForm(
      {required this.email, required this.existing, required this.onSaved});

  @override
  State<_ProfileSetupForm> createState() => _ProfileSetupFormState();
}

class _ProfileSetupFormState extends State<_ProfileSetupForm> {
  late final TextEditingController _firstName;
  late final TextEditingController _lastName;
  late final TextEditingController _phone;
  late final TextEditingController _bio;
  late final TextEditingController _interestInput;
  late final TextEditingController _jobTitle;
  late final TextEditingController _work;
  late final TextEditingController _ethnicity;
  late final TextEditingController _languageInput;

  String _gender = 'other';
  bool _showGender = true;
  final List<String> _interests = [];
  double? _lat;
  double? _lon;
  String _locationName = '';
  bool _locating = false;
  bool _discoverable = true;
  bool _saving = false;
  bool _uploadingMain = false;
  Map<String, dynamic>? _saved;
  String? _dpUrl;

  String? _education;
  String? _diet;
  DateTime? _dob;
  final List<String> _languages = [];
  List<String> _languageSuggestions = [];
  String _drinking = 'Prefer not to say';
  String _smoking = 'Prefer not to say';
  String _drugs = 'Prefer not to say';

  static const List<String> _countryCodes = [
    '+1', '+44', '+91', '+61', '+81', '+49', '+33', '+86', '+7', '+55', '+39', '+34', '+65', '+971', '+64'
  ];
  String _selectedCountryCode = '+44';

  void _parsePhone(String phone) {
    if (phone.isEmpty) {
      _selectedCountryCode = '+44';
      _phone.text = '';
      return;
    }
    for (final code in _countryCodes) {
      if (phone.startsWith(code)) {
        _selectedCountryCode = code;
        _phone.text = phone.substring(code.length);
        return;
      }
    }
    if (phone.startsWith('+')) {
      final match = RegExp(r'^\+(\d+)').firstMatch(phone);
      if (match != null) {
        final code = match.group(0)!;
        _selectedCountryCode = code;
        _phone.text = phone.substring(code.length);
        return;
      }
    }
    _selectedCountryCode = '+44';
    _phone.text = phone;
  }

  bool _showJobTitle = true;
  bool _showWork = true;
  bool _showEducation = true;
  bool _showLanguages = true;
  bool _showEthnicity = true;
  bool _showDiet = true;
  bool _showDrinking = true;
  bool _showSmoking = true;
  bool _showDrugs = true;

  static const int _maxInterests = 8;

  static const List<String> _allLanguages = [
    'English', 'Spanish', 'French', 'German', 'Chinese', 'Hindi', 'Arabic',
    'Portuguese', 'Bengali', 'Russian', 'Japanese', 'Punjabi',
    'Javanese', 'Telugu', 'Vietnamese', 'Korean', 'Marathi',
    'Tamil', 'Turkish', 'Italian', 'Thai', 'Urdu', 'Gujarati', 'Polish',
    'Ukrainian', 'Malayalam', 'Kannada', 'Odia', 'Dutch', 'Swedish',
    'Norwegian', 'Danish', 'Finnish', 'Greek', 'Hebrew', 'Czech',
    'Hungarian', 'Romanian', 'Malay', 'Indonesian', 'Tagalog', 'Persian',
    'Swahili', 'Zulu', 'Afrikaans'
  ];

  int? get _calculatedAge {
    if (_dob == null) return null;
    final today = DateTime.now();
    int age = today.year - _dob!.year;
    if (today.month < _dob!.month || (today.month == _dob!.month && today.day < _dob!.day)) {
      age--;
    }
    return age;
  }

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _saved = e;
    _firstName = TextEditingController(text: e?['first_name'] ?? '');
    _lastName = TextEditingController(text: e?['last_name'] ?? '');
    _phone = TextEditingController();
    _parsePhone(e?['phone'] ?? '');
    _bio = TextEditingController(text: e?['bio'] ?? '');
    _interestInput = TextEditingController();
    _jobTitle = TextEditingController(text: e?['job_title'] ?? '');
    _work = TextEditingController(text: e?['work'] ?? '');
    _ethnicity = TextEditingController(text: e?['ethnicity'] ?? '');
    _languageInput = TextEditingController();

    _fetchLatest();

    if (e != null) {
      _gender = e['gender'] ?? 'other';
      _showGender = e['show_gender'] ?? true;
      _interests.addAll((e['interests'] as List? ?? []).cast<String>());
      _discoverable = e['discoverable'] ?? true;
      _locationName = e['location_name'] ?? e['home_name'] ?? '';
      _lat = (e['lat'] as num?)?.toDouble();
      _lon = (e['lon'] as num?)?.toDouble();
      _education = e['education']?.toString().isEmpty == true ? null : e['education'];
      _diet = e['diet']?.toString().isEmpty == true ? null : e['diet'];
      if (e['dob'] != null && e['dob'].toString().isNotEmpty) {
        _dob = DateTime.tryParse(e['dob']);
      }
      _languages.addAll((e['languages'] as List? ?? []).cast<String>());
      _drinking = e['drinking'] ?? 'Prefer not to say';
      _smoking = e['smoking'] ?? 'Prefer not to say';
      _drugs = e['drugs'] ?? 'Prefer not to say';

      _showJobTitle = e['show_job_title'] as bool? ?? true;
      _showWork = e['show_work'] as bool? ?? true;
      _showEducation = e['show_education'] as bool? ?? true;
      _showLanguages = e['show_languages'] as bool? ?? true;
      _showEthnicity = e['show_ethnicity'] as bool? ?? true;
      _showDiet = e['show_diet'] as bool? ?? true;
      _showDrinking = e['show_drinking'] as bool? ?? true;
      _showSmoking = e['show_smoking'] as bool? ?? true;
      _showDrugs = e['show_drugs'] as bool? ?? true;
    }
    _loadDp();
  }

  Future<void> _fetchLatest() async {
    try {
      final res = await http.get(
          Uri.parse('${ApiConfig.baseUrl}/api/connect/profile/${widget.email}'),
          headers: await AuthService.authHeaders());
      if (res.statusCode == 200) {
        final e = Map<String, dynamic>.from(jsonDecode(res.body));
        if (!mounted) return;
        setState(() {
          _saved = e;
          _firstName.text = e['first_name'] ?? '';
          _lastName.text = e['last_name'] ?? '';
          _parsePhone(e['phone'] ?? '');
          _bio.text = e['bio'] ?? '';
          _jobTitle.text = e['job_title'] ?? '';
          _work.text = e['work'] ?? '';
          _ethnicity.text = e['ethnicity'] ?? '';
          
          _gender = e['gender'] ?? 'other';
          _showGender = e['show_gender'] ?? true;
          _interests.clear();
          _interests.addAll((e['interests'] as List? ?? []).cast<String>());
          _discoverable = e['discoverable'] ?? true;
          _locationName = e['location_name'] ?? e['home_name'] ?? '';
          _lat = (e['lat'] as num?)?.toDouble();
          _lon = (e['lon'] as num?)?.toDouble();
          _education = e['education']?.toString().isEmpty == true ? null : e['education'];
          _diet = e['diet']?.toString().isEmpty == true ? null : e['diet'];
          if (e['dob'] != null && e['dob'].toString().isNotEmpty) {
            _dob = DateTime.tryParse(e['dob']);
          }
          _languages.clear();
          _languages.addAll((e['languages'] as List? ?? []).cast<String>());
          _drinking = e['drinking'] ?? 'Prefer not to say';
          _smoking = e['smoking'] ?? 'Prefer not to say';
          _drugs = e['drugs'] ?? 'Prefer not to say';

          _showJobTitle = e['show_job_title'] as bool? ?? true;
          _showWork = e['show_work'] as bool? ?? true;
          _showEducation = e['show_education'] as bool? ?? true;
          _showLanguages = e['show_languages'] as bool? ?? true;
          _showEthnicity = e['show_ethnicity'] as bool? ?? true;
          _showDiet = e['show_diet'] as bool? ?? true;
          _showDrinking = e['show_drinking'] as bool? ?? true;
          _showSmoking = e['show_smoking'] as bool? ?? true;
          _showDrugs = e['show_drugs'] as bool? ?? true;
        });
      }
    } catch (_) {}
  }

  Future<void> _loadDp() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() => _dpUrl = prefs.getString('profile_image_url'));
    }
  }

  @override
  void dispose() {
    _firstName.dispose();
    _lastName.dispose();
    _phone.dispose();
    _bio.dispose();
    _interestInput.dispose();
    _jobTitle.dispose();
    _work.dispose();
    _ethnicity.dispose();
    _languageInput.dispose();
    super.dispose();
  }

  /// Live location: read the device GPS, then reverse-geocode a readable
  /// place name for display and discovery.
  Future<void> _useMyLocation() async {
    setState(() => _locating = true);
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _snack('Turn on location services to use your live location.');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _snack('Location permission is needed to find travellers near you.');
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
          locationSettings:
              const LocationSettings(accuracy: LocationAccuracy.high));
      _lat = pos.latitude;
      _lon = pos.longitude;
      String name =
          '${pos.latitude.toStringAsFixed(2)}, ${pos.longitude.toStringAsFixed(2)}';
      try {
        // zoom=10 asks Nominatim for the CITY, not the building. Without it
        // the default (18) returns a full street address, which is shown to
        // other travellers — "Edinburgh", never "22 Gilmerton Dykes Street".
        // The server coarsens this again on save; this keeps the preview
        // honest about what will actually be stored.
        final url = Uri.parse(
            'https://nominatim.openstreetmap.org/reverse?lat=${pos.latitude}'
            '&lon=${pos.longitude}&format=json&zoom=10&addressdetails=1');
        final res =
            await http.get(url, headers: {'User-Agent': 'com.goyonders.goyo'});
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          final addr = (data['address'] as Map<String, dynamic>?) ?? {};
          final city = addr['city'] ??
              addr['town'] ??
              addr['village'] ??
              addr['state'] ??
              addr['county'];
          final country = addr['country'];
          final parts = [city, country]
              .where((p) => p != null && p.toString().trim().isNotEmpty)
              .map((p) => p.toString().trim())
              .toList();
          if (parts.isNotEmpty) {
            name = parts.join(', ');
          } else if (data['display_name'] != null) {
            // Fall back to the broadest parts of the free-text name.
            final bits = (data['display_name'] as String).split(',');
            name = bits.length > 2
                ? bits.sublist(bits.length - 2).join(',').trim()
                : bits.join(',').trim();
          }
        }
      } catch (_) {}
      if (mounted) setState(() => _locationName = name);
    } catch (e) {
      _snack('Could not read your location: $e');
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  /// Type an interest and press space or enter to save it (max 8).
  void _commitInterest(String raw) {
    final t = raw.trim();
    _interestInput.clear();
    if (t.isEmpty) return;
    if (_interests.length >= _maxInterests) {
      _snack('Up to $_maxInterests interests — remove one to add another.');
      return;
    }
    if (_interests.any((i) => i.toLowerCase() == t.toLowerCase())) return;
    setState(() => _interests.add(t));
  }

  void _commitLanguage(String raw) {
    final t = raw.trim().replaceAll(',', '');
    _languageInput.clear();
    setState(() {
      _languageSuggestions = [];
    });
    if (t.isEmpty) return;
    if (_languages.any((l) => l.toLowerCase() == t.toLowerCase())) return;
    setState(() => _languages.add(t));
  }

  Future<void> _save() async {
    final age = _calculatedAge;
    if (_firstName.text.trim().isEmpty || age == null) {
      _snack('Add your first name and select your Date of Birth to continue.');
      return;
    }
    if (age < 18 || age > 100) {
      _snack('You must be 18 or older to use Connect.');
      return;
    }
    if (_lat == null || _lon == null) {
      _snack('Tap "Use my location" so travellers nearby can find you.');
      return;
    }
    setState(() => _saving = true);

    try {
      final res = await http.put(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/profile/${widget.email}'),
        headers: {
          'Content-Type': 'application/json',
          ...await AuthService.authHeaders(),
        },
        body: jsonEncode({
          'first_name': _firstName.text.trim(),
          'last_name': _lastName.text.trim(),
          'phone': _phone.text.trim().isEmpty ? '' : '$_selectedCountryCode${_phone.text.trim()}',
          'age': age,
          'gender': _gender,
          'show_gender': _showGender,
          'bio': _bio.text.trim(),
          'interests': _interests,
          'lat': _lat,
          'lon': _lon,
          'location_name': _locationName,
          'discoverable': _discoverable,
          'job_title': _jobTitle.text.trim(),
          'work': _work.text.trim(),
          'education': _education ?? '',
          'languages': _languages,
          'ethnicity': _ethnicity.text.trim(),
          'diet': _diet ?? '',
          'dob': _dob != null
              ? "${_dob!.year.toString().padLeft(4, '0')}-${_dob!.month.toString().padLeft(2, '0')}-${_dob!.day.toString().padLeft(2, '0')}"
              : '',
          'drinking': _drinking,
          'smoking': _smoking,
          'drugs': _drugs,
          'show_job_title': _showJobTitle,
          'show_work': _showWork,
          'show_education': _showEducation,
          'show_languages': _showLanguages,
          'show_ethnicity': _showEthnicity,
          'show_diet': _showDiet,
          'show_drinking': _showDrinking,
          'show_smoking': _showSmoking,
          'show_drugs': _showDrugs,
        }),
      );
      if (!mounted) return;
      if (res.statusCode == 200) {
        final saved = Map<String, dynamic>.from(jsonDecode(res.body));
        // Keep the self-view fields the edit form needs on re-entry.
        saved['last_name'] = _lastName.text.trim();
        saved['phone'] = _phone.text.trim().isEmpty ? '' : '$_selectedCountryCode${_phone.text.trim()}';
        saved['location_name'] = _locationName;
        saved['lat'] = _lat;
        saved['lon'] = _lon;
        saved['show_job_title'] = _showJobTitle;
        saved['show_work'] = _showWork;
        saved['show_education'] = _showEducation;
        saved['show_languages'] = _showLanguages;
        saved['show_ethnicity'] = _showEthnicity;
        saved['show_diet'] = _showDiet;
        saved['show_drinking'] = _showDrinking;
        saved['show_smoking'] = _showSmoking;
        saved['show_drugs'] = _showDrugs;
        setState(() => _saved = saved);
        widget.onSaved(saved);
        // "Now add your main photo" is only true the first time. Telling
        // someone who already has one to add it made every later edit look
        // like it had failed to save something.
        final hasMainPhoto =
            ((saved['images'] ?? {})['main'] ?? '').toString().isNotEmpty;
        _snack(hasMainPhoto
            ? 'Profile saved.'
            : 'Profile saved. Add your main photo so travellers can see you.');
      } else {
        String detail = res.body;
        try {
          detail = jsonDecode(res.body)['detail'] ?? res.body;
        } catch (_) {}
        _snack(detail);
      }
    } catch (e) {
      _snack('Network error: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickMainImage() async {
    if (_saved == null) {
      _snack('Save your profile first, then add your photo.');
      return;
    }
    final picker = ImagePicker();
    final file = await picker.pickImage(
        source: ImageSource.gallery, maxWidth: 1400, imageQuality: 85);
    if (file == null) return;
    setState(() => _uploadingMain = true);
    try {
      final request = http.MultipartRequest(
        'POST',
        Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/profile/${widget.email}/image?category=main'),
      );
      // Replacing a photo is owner-only and deletes the old file, so the
      // server requires the session token.
      request.headers.addAll(await AuthService.authHeaders());
      final bytes = await file.readAsBytes();
      request.files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: file.name));
      final streamed = await http.pinnedClient.send(request);
      final res = await http.Response.fromStream(streamed);
      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        setState(() {
          final images = Map<String, dynamic>.from(_saved!['images'] ?? {});
          images['main'] = data['url'];
          _saved!['images'] = images;
        });
        widget.onSaved(_saved!);
      } else {
        // Surfaces the face-check rejection message.
        String detail = 'Upload failed (${res.statusCode}).';
        try {
          detail = jsonDecode(res.body)['detail'] ?? detail;
        } catch (_) {}
        _snack(detail);
      }
    } catch (e) {
      _snack('Upload error: $e');
    } finally {
      if (mounted) setState(() => _uploadingMain = false);
    }
  }

  void _snack(String msg) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  InputDecoration _dec(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: GoYo.textMuted, fontSize: 13),
        filled: true,
        fillColor: GoYo.bg,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      );

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6, top: 14),
        child: Text(text,
            style: GoogleFonts.inter(
                fontSize: 13, fontWeight: FontWeight.w800, color: GoYo.ink)),
      );

  Widget _visibleCheckbox(bool value, ValueChanged<bool?> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 20,
            height: 20,
            child: Checkbox(
              value: value,
              onChanged: onChanged,
              activeColor: GoYo.tealDark,
              checkColor: Colors.white,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            'Visible on profile',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: GoYo.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  /// Renders your own card exactly as it appears in someone else's
  /// Discover deck — visibility toggles and gender preference applied.
  void _openPreview() {
    if (_saved == null) return;
    final p = Map<String, dynamic>.from(_saved!);
    p['gender'] = _showGender ? p['gender'] : null;
    if (!_showJobTitle) p['job_title'] = '';
    if (!_showWork) p['work'] = '';
    if (!_showEducation) p['education'] = '';
    if (!_showLanguages) p['languages'] = <String>[];
    if (!_showEthnicity) p['ethnicity'] = '';
    if (!_showDiet) p['diet'] = '';
    if (!_showDrinking) p['drinking'] = 'Prefer not to say';
    if (!_showSmoking) p['smoking'] = 'Prefer not to say';
    if (!_showDrugs) p['drugs'] = 'Prefer not to say';
    p['starred_you'] = false;
    p.remove('distance_km');
    p.remove('shared_interests');

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: GoYo.bg,
          appBar: AppBar(
            backgroundColor: GoYo.bg,
            elevation: 0,
            iconTheme: IconThemeData(color: GoYo.ink),
            title: Text('How others see you',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: GoYo.ink)),
          ),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
              child: ProfileCard(profile: p, onReport: null),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final images = Map<String, dynamic>.from(_saved?['images'] ?? {});
    final mainUrl = images['main'] as String?;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 120),
      children: [
        if (widget.existing == null) ...[
          Text('Create your traveller card',
              style: GoogleFonts.inter(
                  fontSize: 20, fontWeight: FontWeight.w900, color: GoYo.ink)),
          const SizedBox(height: 4),
          Text(
            'This is what other travellers see when you show up in Discover.',
            style: TextStyle(fontSize: 12.5, color: GoYo.textMuted),
          ),
          const SizedBox(height: 12),
        ],
        // Preview: your card exactly as it appears in others' Discover.
        if (_saved != null) ...[
          OutlinedButton.icon(
            onPressed: _openPreview,
            icon: const Icon(Icons.visibility_rounded, size: 17),
            style: OutlinedButton.styleFrom(
              foregroundColor: GoYo.tealDark,
              side: BorderSide(color: GoYo.tealDark.withValues(alpha: 0.5), width: 1.4),
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            label: const Text('See how others see your profile',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
          ),
          const SizedBox(height: 14),
        ],
        // 1. Show me in Discover switch (first widget)
        Row(
          children: [
            Icon(Icons.visibility_rounded, size: 17, color: GoYo.tealDark),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Show me in Discover',
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: GoYo.ink)),
            ),
            Switch(
              value: _discoverable,
              onChanged: (v) => setState(() => _discoverable = v),
              activeTrackColor: GoYo.tealDark,
              activeThumbColor: Colors.white,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // 2. Photos slot and preview (second position)
        _label('Photos'),
        Text(
          _saved == null
              ? 'Save your profile first to unlock the photo upload.'
              : 'Your main photo should show you — a selfie or any photo you\'re in. Your profile picture comes from the Profile page.',
          style: TextStyle(fontSize: 11.5, color: GoYo.textMuted),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: _mainImageSlot(mainUrl)),
            const SizedBox(width: 10),
            Expanded(child: _dpPreviewSlot()),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 3. Name row
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _label('First name'),
                  TextField(
                      controller: _firstName,
                      style: TextStyle(color: GoYo.ink, fontSize: 14),
                      decoration: _dec('Required')),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _label('Last name'),
                  TextField(
                      controller: _lastName,
                      style: TextStyle(color: GoYo.ink, fontSize: 14),
                      decoration: _dec('Optional')),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 4. Phone number
        _label('Phone number'),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 85,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: GoYo.bg,
                borderRadius: BorderRadius.circular(14),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _selectedCountryCode,
                  dropdownColor: GoYo.card,
                  style: TextStyle(color: GoYo.ink, fontSize: 14),
                  onChanged: (v) {
                    if (v != null) {
                      setState(() => _selectedCountryCode = v);
                    }
                  },
                  items: _countryCodes.map((code) => DropdownMenuItem(
                    value: code,
                    child: Text(code),
                  )).toList(),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                style: TextStyle(color: GoYo.ink, fontSize: 14),
                decoration: _dec('Optional'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 5. Location
        _label('Location'),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: GoYo.bg,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              Icon(Icons.my_location_rounded,
                  size: 17,
                  color: _lat != null ? GoYo.tealDark : GoYo.textMuted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _locationName.isNotEmpty
                      ? _locationName
                      : 'No location set yet',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color:
                        _locationName.isNotEmpty ? GoYo.ink : GoYo.textMuted,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _locating ? null : _useMyLocation,
                icon: _locating
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: GoYo.tealDark))
                    : const Icon(Icons.gps_fixed_rounded,
                        size: 15, color: GoYo.tealDark),
                label: Text('Use my location',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: GoYo.tealDark)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 6. DOB & Gender
        _label(_calculatedAge != null
            ? 'Date of Birth (Age: $_calculatedAge)'
            : 'Date of Birth'),
        GestureDetector(
          onTap: () async {
            final date = await showDatePicker(
              context: context,
              initialDate: _dob ??
                  DateTime.now().subtract(const Duration(days: 18 * 365)),
              firstDate: DateTime.now().subtract(const Duration(days: 100 * 365)),
              lastDate: DateTime.now(),
            );
            if (date != null) {
              setState(() => _dob = date);
            }
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: GoYo.bg,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _dob != null
                      ? "${_dob!.year.toString().padLeft(4, '0')}-${_dob!.month.toString().padLeft(2, '0')}-${_dob!.day.toString().padLeft(2, '0')}"
                      : 'Select DOB',
                  style: TextStyle(
                    color: _dob != null ? GoYo.ink : GoYo.textMuted,
                    fontSize: 14,
                  ),
                ),
                Icon(Icons.calendar_today_rounded, size: 17, color: GoYo.textMuted),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        _label('Gender'),
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: GoYo.bg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              for (final g in ['male', 'female', 'other'])
                Expanded(
                  child: GestureDetector(
                    onTap: () => setState(() => _gender = g),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      decoration: BoxDecoration(
                        color: _gender == g
                            ? GoYo.navy
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        g[0].toUpperCase() + g.substring(1),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: _gender == g
                              ? Colors.white
                              : GoYo.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Icon(Icons.wc_rounded, size: 16, color: GoYo.textMuted),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Show my gender in Discover',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: GoYo.ink)),
            ),
            Switch(
              value: _showGender,
              onChanged: (v) => setState(() => _showGender = v),
              activeTrackColor: GoYo.tealDark,
              activeThumbColor: Colors.white,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 7. About you
        _label('About you'),
        TextField(
            controller: _bio,
            maxLines: 3,
            maxLength: 300,
            style: TextStyle(color: GoYo.ink, fontSize: 14),
            decoration: _dec('Where have you been? Where to next?')),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 8. Travel interests
        Row(
          children: [
            _label('Travel interests'),
            const Spacer(),
            Text('${_interests.length}/$_maxInterests',
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: GoYo.textMuted)),
          ],
        ),
        Text('Type an interest and press space or enter to save it.',
            style: TextStyle(fontSize: 11.5, color: GoYo.textMuted)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ..._interests.map((i) => Chip(
                  label: Text(i,
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: GoYo.ink)),
                  backgroundColor: GoYo.teal.withValues(alpha: 0.15),
                  side: BorderSide.none,
                  deleteIcon:
                      Icon(Icons.close_rounded, size: 14, color: GoYo.ink),
                  onDeleted: () => setState(() => _interests.remove(i)),
                )),
            if (_interests.length < _maxInterests)
              SizedBox(
                width: 160,
                child: TextField(
                  controller: _interestInput,
                  style: TextStyle(color: GoYo.ink, fontSize: 13),
                  decoration: _dec('e.g. hiking'),
                  onChanged: (v) {
                    if (v.endsWith(' ')) _commitInterest(v);
                  },
                  onSubmitted: _commitInterest,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // --- NEW FIELDS ---
        
        // 9. Job Title & Company/Work
        _label('Job Title'),
        TextField(
          controller: _jobTitle,
          style: TextStyle(color: GoYo.ink, fontSize: 14),
          decoration: _dec('e.g. Engineer'),
        ),
        _visibleCheckbox(_showJobTitle, (v) => setState(() => _showJobTitle = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        _label('Company / Work'),
        TextField(
          controller: _work,
          style: TextStyle(color: GoYo.ink, fontSize: 14),
          decoration: _dec('e.g. Google'),
        ),
        _visibleCheckbox(_showWork, (v) => setState(() => _showWork = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // 10. Education Level & Ethnicity
        _label('Education'),
        DropdownButtonFormField<String>(
          initialValue: _education,
          decoration: _dec('Select education'),
          dropdownColor: GoYo.card,
          style: TextStyle(color: GoYo.ink, fontSize: 14),
          onChanged: (v) => setState(() => _education = v),
          items: ['High school', 'Undergraduate', 'Postgraduate', 'Doctorate', 'Prefer not to say']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showEducation, (v) => setState(() => _showEducation = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        _label('Ethnicity'),
        DropdownButtonFormField<String>(
          initialValue:
              kEthnicityOptions.contains(_ethnicity.text) ? _ethnicity.text : null,
          decoration: _dec('Select ethnicity'),
          dropdownColor: GoYo.card,
          style: TextStyle(color: GoYo.ink, fontSize: 14),
          isExpanded: true,
          hint: Text('Prefer not to say',
              style: TextStyle(color: GoYo.textMuted, fontSize: 14)),
          onChanged: (v) => setState(() => _ethnicity.text = v ?? ''),
          items: kEthnicityOptions
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showEthnicity, (v) => setState(() => _showEthnicity = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // 11. Diet Preference
        _label('Diet Preference'),
        DropdownButtonFormField<String>(
          initialValue: _diet,
          decoration: _dec('Select diet preference'),
          dropdownColor: GoYo.card,
          style: TextStyle(color: GoYo.ink, fontSize: 14),
          onChanged: (v) => setState(() => _diet = v),
          items: ['Vegan', 'Vegetarian', 'Non-vegetarian', 'Halal', 'Kosher', 'Pescatarian', 'Other', 'Prefer not to say']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showDiet, (v) => setState(() => _showDiet = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // 12. Languages Spoken Search Chip Input
        _label('Languages Spoken'),
        if (_languages.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _languages.map((l) => Chip(
              label: Text(l, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: GoYo.ink)),
              backgroundColor: GoYo.teal.withValues(alpha: 0.15),
              side: BorderSide.none,
              deleteIcon: Icon(Icons.close_rounded, size: 14, color: GoYo.ink),
              onDeleted: () => setState(() => _languages.remove(l)),
            )).toList(),
          ),
          const SizedBox(height: 8),
        ],
        TextField(
          controller: _languageInput,
          style: TextStyle(color: GoYo.ink, fontSize: 14),
          decoration: _dec('Search or type languages...'),
          onChanged: (val) {
            if (val.endsWith(' ') || val.endsWith(',')) {
              _commitLanguage(val);
              return;
            }
            final query = val.trim().toLowerCase();
            setState(() {
              if (query.isEmpty) {
                _languageSuggestions = [];
              } else {
                _languageSuggestions = _allLanguages
                    .where((lang) =>
                        lang.toLowerCase().contains(query) &&
                        !_languages.contains(lang))
                    .toList();
              }
            });
          },
          onSubmitted: _commitLanguage,
        ),
        if (_languageSuggestions.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            constraints: const BoxConstraints(maxHeight: 150),
            decoration: BoxDecoration(
              color: GoYo.bg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: GoYo.line),
            ),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 4),
              children: _languageSuggestions.map((lang) => ListTile(
                dense: true,
                title: Text(lang, style: TextStyle(color: GoYo.ink, fontWeight: FontWeight.w600)),
                onTap: () {
                  setState(() {
                    _languages.add(lang);
                    _languageInput.clear();
                    _languageSuggestions = [];
                  });
                },
              )).toList(),
            ),
          ),
        ],
        _visibleCheckbox(_showLanguages, (v) => setState(() => _showLanguages = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // 13. Habits (Drinking, Smoking, Drugs)
        _label('Drinking'),
        DropdownButtonFormField<String>(
          initialValue: _drinking,
          decoration: _dec('Drinking'),
          dropdownColor: GoYo.card,
          style: TextStyle(color: GoYo.ink, fontSize: 14),
          onChanged: (v) => setState(() => _drinking = v ?? 'Prefer not to say'),
          items: ['Never', 'Socially', 'Regularly', 'Prefer not to say']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showDrinking, (v) => setState(() => _showDrinking = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        _label('Smoking'),
        DropdownButtonFormField<String>(
          initialValue: _smoking,
          decoration: _dec('Smoking'),
          dropdownColor: GoYo.card,
          style: TextStyle(color: GoYo.ink, fontSize: 14),
          onChanged: (v) => setState(() => _smoking = v ?? 'Prefer not to say'),
          items: ['Never', 'Socially', 'Regularly', 'Prefer not to say']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showSmoking, (v) => setState(() => _showSmoking = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        _label('Drugs'),
        DropdownButtonFormField<String>(
          initialValue: _drugs,
          decoration: _dec('Drugs'),
          dropdownColor: GoYo.card,
          style: TextStyle(color: GoYo.ink, fontSize: 14),
          onChanged: (v) => setState(() => _drugs = v ?? 'Prefer not to say'),
          items: ['Never', 'Socially', 'Regularly', 'Prefer not to say']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showDrugs, (v) => setState(() => _showDrugs = v ?? true)),
        
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _saving ? null : _save,
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: GoYo.navy))
              : const Icon(Icons.check_rounded, size: 18),
          style: FilledButton.styleFrom(
            backgroundColor: GoYo.teal,
            foregroundColor: GoYo.navy,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          label: Text(_saved == null ? 'Create profile' : 'Save changes',
              style:
                  const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
        ),
      ],
    );
  }

  Widget _mainImageSlot(String? url) {
    return GestureDetector(
      onTap: _uploadingMain ? null : _pickMainImage,
      child: Column(
        children: [
          Container(
            height: 110,
            decoration: BoxDecoration(
              color: GoYo.bg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: url == null || url.isEmpty ? GoYo.amber : GoYo.line,
                  width: url == null || url.isEmpty ? 1.5 : 1),
              image: url != null && url.isNotEmpty
                  ? DecorationImage(
                      image: NetworkImage('${ApiConfig.baseUrl}$url'),
                      fit: BoxFit.cover)
                  : null,
            ),
            child: _uploadingMain
                ? const Center(
                    child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: GoYo.tealDark)))
                : (url == null || url.isEmpty
                    ? Center(
                        child: Icon(Icons.add_a_photo_rounded,
                            size: 22, color: GoYo.textMuted))
                    : null),
          ),
          const SizedBox(height: 4),
          Text('Main · must show you',
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: GoYo.textMuted)),
        ],
      ),
    );
  }

  /// Read-only: the account picture from the Profile page. Never uploaded
  /// here — "no image" simply stays empty until they set one there.
  Widget _dpPreviewSlot() {
    final resolved = ApiConfig.mediaUrl(_dpUrl);
    return Column(
      children: [
        Container(
          height: 110,
          decoration: BoxDecoration(
            color: GoYo.bg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: GoYo.line),
            image: resolved != null
                ? DecorationImage(
                    image: NetworkImage(resolved), fit: BoxFit.cover)
                : null,
          ),
          child: resolved == null
              ? Center(
                  child: Text('No image',
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: GoYo.textMuted)))
              : null,
        ),
        const SizedBox(height: 4),
        Text('Profile picture',
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: GoYo.textMuted)),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Discover — high-velocity swipe deck with radius/age/gender filters
// ═══════════════════════════════════════════════════════════════════════════
class _DiscoverView extends StatefulWidget {
  final String email;
  final VoidCallback onMatchChat;

  const _DiscoverView({required this.email, required this.onMatchChat});

  @override
  State<_DiscoverView> createState() => _DiscoverViewState();
}

class _DiscoverViewState extends State<_DiscoverView> {
  List<Map<String, dynamic>> _profiles = [];
  int _index = 0;
  bool _loading = true;

  Offset _drag = Offset.zero;
  int _fling = 0; // -1 flying left, 1 flying right
  String _flingAction = ''; // pass | like | star (drives the stamp)
  bool _resolving = false;

  /// Profiles passed this session, newest last — fuels the Undo button.
  final List<Map<String, dynamic>> _passedHistory = [];

  double _radiusKm = 100;
  RangeValues _ageRange = const RangeValues(18, 80);
  String _gender = 'any';
  // My neighbourhood: distance origin. null lat/lon = use my saved home area.
  double? _fromLat;
  double? _fromLon;
  String _fromLabel = 'My home area';
  // Empty = open to all; otherwise the set of allowed ethnicities.
  Set<String> _ethnicities = {};
  String _smokingPref = 'any'; // any | user | non
  String _drinkingPref = 'any';

  static const _swipeVelocity = 900.0; // px/s — the "high-velocity" trigger
  static const _swipeDistance = 130.0;

  @override
  void initState() {
    super.initState();
    _loadFiltersAndFetch();
  }

  Future<void> _loadFiltersAndFetch() async {
    final prefs = await SharedPreferences.getInstance();
    _radiusKm = prefs.getDouble('connect_radius_km') ?? 100;
    _ageRange = RangeValues(
      (prefs.getInt('connect_min_age') ?? 18).toDouble(),
      (prefs.getInt('connect_max_age') ?? 80).toDouble(),
    );
    _gender = prefs.getString('connect_gender') ?? 'any';
    _fromLat = prefs.getDouble('connect_from_lat');
    _fromLon = prefs.getDouble('connect_from_lon');
    _fromLabel = prefs.getString('connect_from_label') ?? 'My home area';
    _ethnicities =
        (prefs.getStringList('connect_ethnicities') ?? const []).toSet();
    _smokingPref = prefs.getString('connect_smoking') ?? 'any';
    _drinkingPref = prefs.getString('connect_drinking') ?? 'any';
    await _fetch();
  }

  Future<void> _fetch({bool recyclePassed = false}) async {
    setState(() => _loading = true);
    try {
      final neighbourhood = (_fromLat != null && _fromLon != null)
          ? '&from_lat=$_fromLat&from_lon=$_fromLon'
          : '';
      final ethn = _ethnicities.isNotEmpty
          ? '&ethnicity=${Uri.encodeComponent(_ethnicities.join(','))}'
          : '';
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/discover?email=${Uri.encodeComponent(widget.email)}'
          '&radius_km=$_radiusKm&min_age=${_ageRange.start.round()}&max_age=${_ageRange.end.round()}'
          '&gender=$_gender&limit=30&recycle_passed=$recyclePassed'
          '$neighbourhood$ethn&smoking=$_smokingPref&drinking=$_drinkingPref'));
      if (res.statusCode == 200 && mounted) {
        final body = jsonDecode(res.body);
        setState(() {
          _profiles = (body['profiles'] as List)
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          _index = 0;
          _drag = Offset.zero;
          _fling = 0;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Map<String, dynamic>? get _top =>
      _index < _profiles.length ? _profiles[_index] : null;

  /// Left = pass (next user), right = connect; star is a priority like that
  /// also surfaces you at the top of their deck.
  /// When the current card came to the top — the basis for dwell_ms.
  ///
  /// Sent with every swipe so the server can tell a considered decision from
  /// one made before the profile could possibly have been read. It is a
  /// duration, not an identity: no timestamp leaves the device.
  DateTime _cardShownAt = DateTime.now();

  int _dwellMs() {
    final ms = DateTime.now().difference(_cardShownAt).inMilliseconds;
    // A card can be rebuilt without the person having looked away; clamp so a
    // stale clock cannot report an absurd think-time.
    return ms.clamp(0, 120000);
  }

  Future<void> _resolve(String action) async {
    final target = _top;
    if (target == null || _resolving) return;
    _resolving = true;
    setState(() {
      _fling = action == 'pass' ? -1 : 1;
      _flingAction = action;
    });

    Map<String, dynamic>? swipeResult;
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/swipe'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'swiper_email': widget.email,
          'target_id': target['id'],
          'action': action,
          'source': 'deck',
          'dwell_ms': _dwellMs(),
        }),
      );
      if (res.statusCode == 200) {
        swipeResult = Map<String, dynamic>.from(jsonDecode(res.body));
      }
    } catch (_) {}

    await Future.delayed(const Duration(milliseconds: 230));
    if (!mounted) return;
    setState(() {
      if (action == 'pass') _passedHistory.add(target);
      _index++;
      _cardShownAt = DateTime.now();
      _drag = Offset.zero;
      _fling = 0;
      _flingAction = '';
    });
    _resolving = false;

    // Mutual opt-in confirmed server-side → celebrate.
    if (action != 'pass' && swipeResult?['matched'] == true) {
      _showLocalMatch(Map<String, dynamic>.from(swipeResult!['other'] ?? {}));
    }
  }

  /// Take back the most recent pass — the profile returns to the deck.
  Future<void> _undoPass() async {
    if (_passedHistory.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Nothing to undo — you haven\'t passed anyone yet.')));
      return;
    }
    final last = _passedHistory.removeLast();
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/swipe/undo'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'swiper_email': widget.email,
          'target_id': last['id'],
        }),
      );
      if (!mounted) return;
      if (res.statusCode == 200) {
        setState(() {
          _profiles.insert(_index.clamp(0, _profiles.length), last);
          _drag = Offset.zero;
        });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text('${last['first_name'] ?? 'Profile'} is back in your deck.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Undo failed: $e')));
      }
    }
  }

  /// One short hello (≤30 words) without connecting.
  void _showIntroSheet() {
    final target = _top;
    if (target == null) return;
    final controller = TextEditingController();
    bool sending = false;

    showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final words = controller.text.trim().isEmpty
              ? 0
              : controller.text.trim().split(RegExp(r'\s+')).length;
          final over = words > 30;
          return Padding(
            padding: EdgeInsets.fromLTRB(
                24, 18, 24, 24 + MediaQuery.of(ctx).viewInsets.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.waving_hand_rounded,
                        size: 18, color: GoYo.amber),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Say hi to ${target['first_name'] ?? 'them'}',
                        style: GoogleFonts.inter(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: GoYo.ink),
                      ),
                    ),
                    Text(
                      '$words/30',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: over ? GoYo.danger : GoYo.textMuted,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'One short message, no connection needed — max 30 words.',
                  style: TextStyle(fontSize: 12, color: GoYo.textMuted),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 4,
                  onChanged: (_) => setSheet(() {}),
                  style: TextStyle(fontSize: 14, color: GoYo.ink),
                  decoration: InputDecoration(
                    hintText: 'e.g. Your Kyoto photos are amazing — any tips?',
                    hintStyle: TextStyle(fontSize: 13, color: GoYo.textMuted),
                    filled: true,
                    fillColor: GoYo.bg,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: words == 0 || over || sending
                        ? null
                        : () async {
                            setSheet(() => sending = true);
                            try {
                              final res = await http.post(
                                Uri.parse(
                                    '${ApiConfig.baseUrl}/api/connect/intro'),
                                headers: {
                                  'Content-Type': 'application/json'
                                },
                                body: jsonEncode({
                                  'sender_email': widget.email,
                                  'target_id': target['id'],
                                  'text': controller.text.trim(),
                                }),
                              );
                              if (!ctx.mounted) return;
                              if (res.statusCode == 200) {
                                Navigator.pop(ctx);
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                          content: Text(
                                              'Message sent to ${target['first_name'] ?? 'them'}!')));
                                }
                              } else {
                                String detail = res.body;
                                try {
                                  detail = jsonDecode(res.body)['detail'] ??
                                      res.body;
                                } catch (_) {}
                                setSheet(() => sending = false);
                                ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(content: Text(detail)));
                              }
                            } catch (e) {
                              if (ctx.mounted) {
                                setSheet(() => sending = false);
                                ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(
                                        content: Text('Send failed: $e')));
                              }
                            }
                          },
                    icon: sending
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: GoYo.navy))
                        : const Icon(Icons.send_rounded, size: 17),
                    style: FilledButton.styleFrom(
                      backgroundColor: GoYo.teal,
                      foregroundColor: GoYo.navy,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    label: const Text('Send message',
                        style: TextStyle(fontWeight: FontWeight.w800)),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showLocalMatch(Map<String, dynamic> other) {
    final img = (other['images'] ?? {})['main'] as String?;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: GoYo.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.celebration_rounded, size: 40, color: GoYo.amber),
            const SizedBox(height: 10),
            Text("It's a match!",
                style: GoogleFonts.inter(
                    fontSize: 20, fontWeight: FontWeight.w900, color: GoYo.ink)),
            const SizedBox(height: 6),
            Text(
              '${other['display_name'] ?? 'They'} liked you back. Start planning together!',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: GoYo.textMuted),
            ),
            const SizedBox(height: 14),
            UserAvatar(
              path: img,
              radius: 42,
              background: GoYo.bg,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child:
                Text('Keep swiping', style: TextStyle(color: GoYo.textMuted)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: GoYo.teal, foregroundColor: GoYo.navy),
            onPressed: () {
              Navigator.pop(ctx);
              widget.onMatchChat();
            },
            child: const Text('Say hi',
                style: TextStyle(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }

  /// Blocks the traveller on top of the deck. Blocking is mutual and takes
  /// effect immediately: neither of you appears to the other in Discover or
  /// Nearby, any existing match disappears from both Chats tabs, and neither
  /// can message the other again.
  Future<void> _blockTop() async {
    final target = _top;
    if (target == null) return;
    final name = (target['display_name'] ?? 'this traveller').toString();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: GoYo.card,
        title: Text('Block $name?',
            style: GoogleFonts.inter(
                fontSize: 17, fontWeight: FontWeight.w800, color: GoYo.ink)),
        content: Text(
          "You won't see each other in Discover, any match between you is "
          'removed, and neither of you can message the other. You can undo '
          'this from Account settings.',
          style: TextStyle(fontSize: 13.5, color: GoYo.textMuted, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: GoYo.textMuted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Block',
                style: TextStyle(
                    color: GoYo.danger, fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/block'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'blocker_email': widget.email,
          'blocked_id': target['id'],
        }),
      );
      if (res.statusCode != 200) {
        _showSnack('Could not block right now — please try again.');
        return;
      }
    } catch (_) {
      _showSnack('Could not reach GoYo — check your connection.');
      return;
    }
    if (!mounted) return;
    _showSnack('$name blocked.');
    // Blocked profiles never come back, so move on without a "pass" swipe.
    setState(() {
      _index++;
      _cardShownAt = DateTime.now();
      _drag = Offset.zero;
    });
  }

  Future<void> _reportTop() async {
    final target = _top;
    if (target == null) return;
    final reason = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: GoYo.card,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Report ${target['display_name']}',
                  style: GoogleFonts.inter(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink)),
            ),
            for (final r in [
              'Scam or fake profile',
              'Inappropriate content',
              'Harassment',
              'Other'
            ])
              ListTile(
                leading: Icon(Icons.flag_rounded, size: 19, color: GoYo.danger),
                title: Text(r,
                    style: TextStyle(fontSize: 14, color: GoYo.ink)),
                onTap: () => Navigator.pop(ctx, r),
              ),
            Divider(height: 1, color: GoYo.line),
            // Reporting is for us; blocking is for them. Someone who wants the
            // person gone shouldn't have to file a report to get it.
            ListTile(
              leading:
                  Icon(Icons.block_rounded, size: 19, color: GoYo.danger),
              title: Text('Block instead',
                  style: TextStyle(
                      fontSize: 14,
                      color: GoYo.ink,
                      fontWeight: FontWeight.w700)),
              subtitle: Text('You both disappear from each other',
                  style: TextStyle(fontSize: 11.5, color: GoYo.textMuted)),
              onTap: () => Navigator.pop(ctx, '__block__'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (reason == null || !mounted) return;
    if (reason == '__block__') {
      await _blockTop();
      return;
    }
    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/report'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'reporter_email': widget.email,
          'reported_id': target['id'],
          'reason': reason,
        }),
      );
    } catch (_) {}
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Report received — thanks for keeping GoYo safe.')));
    // Reported profiles never reappear; skip past without a "pass" swipe.
    setState(() {
      _index++;
      _cardShownAt = DateTime.now();
      _drag = Offset.zero;
    });
  }

  void _showSnack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  /// Like a specific traveller (used by the Nearby list). Returns true if it
  /// produced a mutual match (a celebration is shown in that case).
  Future<bool> _likeProfile(Map<String, dynamic> p,
      {String source = 'deck'}) async {
    // One implementation, shared with the search results — see
    // ConnectService.like, so a like cannot behave differently depending on
    // which screen sent it.
    final r = await ConnectService.like(
        widget.email, (p['id'] ?? '').toString(), source: source);
    if (r != null && r['limited'] == true) {
      _showSnack(r['detail'].toString());
      return false;
    }
    if (r != null && r['matched'] == true) {
      _showLocalMatch(Map<String, dynamic>.from(r['other'] ?? {}));
      return true;
    }
    return false;
  }

  /// "Find nearby people" — uses live GPS to list travellers closest to you
  /// right now, sorted by distance, each likeable in one tap.
  Future<void> _openNearby() async {
    double lat, lon;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _showSnack('Turn on location services to find people near you');
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        _showSnack('Location permission is needed to find nearby travellers');
        return;
      }
      final pos = await Geolocator.getCurrentPosition();
      lat = pos.latitude;
      lon = pos.longitude;
    } catch (_) {
      _showSnack('Could not get your location');
      return;
    }

    List<Map<String, dynamic>> people = [];
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/nearby?email=${Uri.encodeComponent(widget.email)}'
          '&lat=$lat&lon=$lon&radius_km=25&limit=60'));
      if (res.statusCode == 200) {
        people = (jsonDecode(res.body)['profiles'] as List)
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {
      _showSnack("Couldn't load nearby travellers");
      return;
    }
    if (!mounted) return;

    await showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.8),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.near_me_rounded,
                          color: GoYo.tealDark, size: 20),
                      const SizedBox(width: 8),
                      Text('Nearby travellers',
                          style: GoogleFonts.inter(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: GoYo.ink)),
                      const Spacer(),
                      Text('${people.length}',
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: GoYo.textMuted)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text('Within 25 km of where you are now',
                      style: TextStyle(fontSize: 12, color: GoYo.textMuted)),
                  const SizedBox(height: 12),
                  if (people.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 44),
                      child: Center(
                        child: Column(
                          children: [
                            Icon(Icons.explore_off_rounded,
                                size: 40, color: GoYo.textMuted),
                            const SizedBox(height: 10),
                            Text('No travellers within 25 km yet',
                                style: TextStyle(
                                    color: GoYo.textMuted,
                                    fontWeight: FontWeight.w600)),
                            const SizedBox(height: 4),
                            Text('Check back as more people join near you',
                                style: TextStyle(
                                    fontSize: 12, color: GoYo.textMuted)),
                          ],
                        ),
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: people.length,
                        separatorBuilder: (_, _) =>
                            Divider(height: 18, color: GoYo.line),
                        itemBuilder: (_, i) {
                          final p = people[i];
                          final images =
                              Map<String, dynamic>.from(p['images'] ?? {});
                          final img = images['dp'] ?? images['main'];
                          final name = p['first_name'] ??
                              p['display_name'] ??
                              'Traveller';
                          return Row(
                            children: [
                              UserAvatar(
                                path: img,
                                radius: 26,
                                background: GoYo.bg,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '$name${p['age'] != null ? ', ${p['age']}' : ''}',
                                      style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w800,
                                          color: GoYo.ink),
                                    ),
                                    const SizedBox(height: 2),
                                    Row(
                                      children: [
                                        Icon(Icons.near_me_rounded,
                                            size: 12, color: GoYo.tealDark),
                                        const SizedBox(width: 3),
                                        Text('${p['distance_km']} km away',
                                            style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                                color: GoYo.textMuted)),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              GestureDetector(
                                onTap: () async {
                                  final nm = name;
                                  final matched =
                                      await _likeProfile(p, source: 'nearby');
                                  if (!ctx.mounted) return;
                                  setSheet(() => people.removeAt(i));
                                  if (!matched) {
                                    _showSnack(
                                        "Liked $nm — you'll match if they like you back");
                                  }
                                },
                                child: Container(
                                  width: 44,
                                  height: 44,
                                  decoration: const BoxDecoration(
                                      color: GoYo.teal,
                                      shape: BoxShape.circle),
                                  child: const Icon(Icons.favorite_rounded,
                                      color: Colors.white, size: 20),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openFilters() async {
    double radius = _radiusKm;
    RangeValues ages = _ageRange;
    String gender = _gender;
    double? fromLat = _fromLat;
    double? fromLon = _fromLon;
    String fromLabel = _fromLabel;
    final ethnicities = {..._ethnicities};
    String smoking = _smokingPref;
    String drinking = _drinkingPref;
    final searchCtrl = TextEditingController();
    bool searching = false;
    // Which section is expanded. Empty = all collapsed, so the sheet opens as
    // a scannable list of every filter and its current value.
    String openSection = '';

    final applied = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: GoYo.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          // Collapsible filter row: title + the value currently chosen, so the
          // whole sheet reads as a summary until you open something. One
          // section at a time keeps it short on small screens.
          Widget section({
            required String id,
            required IconData icon,
            required String title,
            required String summary,
            required Widget child,
          }) {
            final open = openSection == id;
            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: GoYo.bg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                    color: open ? GoYo.teal : GoYo.line,
                    width: open ? 1.5 : 1.2),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    button: true,
                    expanded: open,
                    label: '$title, $summary',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () =>
                          setSheet(() => openSection = open ? '' : id),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 13, vertical: 13),
                        child: Row(
                          children: [
                            Icon(icon, size: 18, color: GoYo.tealDark),
                            const SizedBox(width: 10),
                            Text(title,
                                style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w800,
                                    color: GoYo.ink)),
                            const Spacer(),
                            Flexible(
                              child: Text(
                                summary,
                                textAlign: TextAlign.right,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: GoYo.textMuted),
                              ),
                            ),
                            const SizedBox(width: 4),
                            AnimatedRotation(
                              turns: open ? 0.5 : 0,
                              duration: const Duration(milliseconds: 180),
                              child: Icon(Icons.expand_more_rounded,
                                  size: 20, color: GoYo.textMuted),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  AnimatedCrossFade(
                    firstChild: const SizedBox(width: double.infinity),
                    secondChild: Padding(
                      padding: const EdgeInsets.fromLTRB(13, 0, 13, 14),
                      child: SizedBox(width: double.infinity, child: child),
                    ),
                    crossFadeState: open
                        ? CrossFadeState.showSecond
                        : CrossFadeState.showFirst,
                    duration: const Duration(milliseconds: 180),
                    sizeCurve: Curves.easeOut,
                  ),
                ],
              ),
            );
          }

          String labelFor(String v, Map<String, String> labels) =>
              labels[v] ?? v;
          const habitLabels = {
            'any': 'Open to all',
            'user': 'Uses',
            'non': "Doesn't",
          };

          // A 3-way "Open to all / Uses / Doesn't" habit selector.
          Widget habit(String current, void Function(String) onPick) => Wrap(
                spacing: 8,
                children: [
                  for (final o in const [
                    ['any', 'Open to all'],
                    ['user', 'Uses'],
                    ['non', "Doesn't"],
                  ])
                    ChoiceChip(
                      label: Text(o[1]),
                      selected: current == o[0],
                      selectedColor: GoYo.navy,
                      backgroundColor: GoYo.bg,
                      labelStyle: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: current == o[0]
                              ? Colors.white
                              : GoYo.textMuted),
                      onSelected: (_) => onPick(o[0]),
                    ),
                ],
              );

          Future<void> useLiveLocation() async {
            try {
              if (!await Geolocator.isLocationServiceEnabled()) {
                _showSnack('Turn on location services first');
                return;
              }
              var perm = await Geolocator.checkPermission();
              if (perm == LocationPermission.denied) {
                perm = await Geolocator.requestPermission();
              }
              if (perm == LocationPermission.denied ||
                  perm == LocationPermission.deniedForever) {
                _showSnack('Location permission is needed for this');
                return;
              }
              final pos = await Geolocator.getCurrentPosition();
              setSheet(() {
                fromLat = pos.latitude;
                fromLon = pos.longitude;
                fromLabel = 'My live location';
              });
            } catch (_) {
              _showSnack('Could not get your location');
            }
          }

          Future<void> searchLocation() async {
            final q = searchCtrl.text.trim();
            if (q.length < 2) return;
            setSheet(() => searching = true);
            try {
              final r = await http.get(Uri.parse(
                  '${ApiConfig.baseUrl}/api/app/geocode?q=${Uri.encodeQueryComponent(q)}'));
              if (r.statusCode == 200) {
                final d = jsonDecode(r.body);
                setSheet(() {
                  fromLat = (d['latitude'] as num).toDouble();
                  fromLon = (d['longitude'] as num).toDouble();
                  fromLabel = (d['name'] as String).split(',').first.trim();
                });
              } else {
                _showSnack('Couldn\'t find "$q"');
              }
            } catch (_) {
              _showSnack('Search failed — check your connection');
            } finally {
              setSheet(() => searching = false);
            }
          }

          final neighbourhoodBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: GoYo.bg,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.place_rounded,
                              size: 17, color: GoYo.tealDark),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(fromLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: GoYo.ink)),
                          ),
                          if (fromLat != null)
                            GestureDetector(
                              onTap: () => setSheet(() {
                                fromLat = null;
                                fromLon = null;
                                fromLabel = 'My home area';
                              }),
                              child: Text('Reset',
                                  style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: GoYo.tealDark)),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: useLiveLocation,
                          icon: const Icon(Icons.my_location_rounded, size: 16),
                          label: const Text('Live location'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: GoYo.tealDark,
                            side: BorderSide(
                                color: GoYo.teal.withValues(alpha: 0.6)),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: searchCtrl,
                      style: TextStyle(fontSize: 13.5, color: GoYo.ink),
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => searchLocation(),
                      decoration: InputDecoration(
                        hintText: 'Search a city or area…',
                        hintStyle:
                            TextStyle(fontSize: 13, color: GoYo.textMuted),
                        filled: true,
                        fillColor: GoYo.bg,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 11),
                        suffixIcon: searching
                            ? const Padding(
                                padding: EdgeInsets.all(12),
                                child: SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: GoYo.tealDark)))
                            : IconButton(
                                icon: Icon(Icons.search_rounded,
                                    color: GoYo.tealDark),
                                onPressed: searchLocation,
                              ),
                      ),
                    ),
            ],
          );

          final distanceBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Slider(
                value: radius,
                min: 5,
                max: 500,
                activeColor: GoYo.tealDark,
                label: '${radius.round()} km',
                divisions: 99,
                onChanged: (v) => setSheet(() => radius = v),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('5 km',
                      style:
                          TextStyle(fontSize: 11.5, color: GoYo.textMuted)),
                  Text('500 km',
                      style:
                          TextStyle(fontSize: 11.5, color: GoYo.textMuted)),
                ],
              ),
            ],
          );

          final ageBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RangeSlider(
                values: ages,
                min: 18,
                max: 100,
                divisions: 82,
                activeColor: GoYo.tealDark,
                labels: RangeLabels(
                    '${ages.start.round()}', '${ages.end.round()}'),
                onChanged: (v) => setSheet(() => ages = v),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('18',
                      style:
                          TextStyle(fontSize: 11.5, color: GoYo.textMuted)),
                  Text('100+',
                      style:
                          TextStyle(fontSize: 11.5, color: GoYo.textMuted)),
                ],
              ),
            ],
          );

          final genderBody = Wrap(
                      spacing: 8,
                      children: [
                        for (final g in ['any', 'male', 'female', 'other'])
                          ChoiceChip(
                            label:
                                Text(g[0].toUpperCase() + g.substring(1)),
                            selected: gender == g,
                            selectedColor: GoYo.navy,
                            backgroundColor: GoYo.bg,
                            labelStyle: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: gender == g
                                    ? Colors.white
                                    : GoYo.textMuted),
                            onSelected: (_) => setSheet(() => gender = g),
                          ),
                      ],
          );

          final ethnicityBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final e in kEthnicityOptions)
                          FilterChip(
                            label: Text(e),
                            selected: ethnicities.contains(e),
                            selectedColor: GoYo.teal.withValues(alpha: 0.22),
                            checkmarkColor: GoYo.tealDark,
                            backgroundColor: GoYo.bg,
                            side: BorderSide(
                                color: ethnicities.contains(e)
                                    ? GoYo.teal
                                    : GoYo.line),
                            labelStyle: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: ethnicities.contains(e)
                                    ? GoYo.tealDark
                                    : GoYo.textMuted),
                            onSelected: (sel) => setSheet(() =>
                                sel ? ethnicities.add(e) : ethnicities.remove(e)),
                          ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        ethnicities.isEmpty
                            ? 'No selection = open to all'
                            : '${ethnicities.length} selected',
                        style: TextStyle(
                            fontSize: 11.5, color: GoYo.textMuted),
                      ),
                    ),
            ],
          );

          final anyFilterSet = fromLat != null ||
              radius != 100 ||
              ages.start != 18 ||
              ages.end != 100 ||
              gender != 'any' ||
              ethnicities.isNotEmpty ||
              smoking != 'any' ||
              drinking != 'any';

          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.85),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Grab handle + title + reset stay put while the list scrolls.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 12, 16, 4),
                    child: Row(
                      children: [
                        Text('Discovery filters',
                            style: GoogleFonts.inter(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                                color: GoYo.ink)),
                        const Spacer(),
                        if (anyFilterSet)
                          TextButton(
                            onPressed: () => setSheet(() {
                              radius = 100;
                              ages = const RangeValues(18, 100);
                              gender = 'any';
                              fromLat = null;
                              fromLon = null;
                              fromLabel = 'My home area';
                              ethnicities.clear();
                              smoking = 'any';
                              drinking = 'any';
                            }),
                            child: Text('Reset all',
                                style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: GoYo.tealDark)),
                          ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          section(
                            id: 'area',
                            icon: Icons.place_rounded,
                            title: 'Neighbourhood',
                            summary: fromLabel,
                            child: neighbourhoodBody,
                          ),
                          section(
                            id: 'distance',
                            icon: Icons.social_distance_rounded,
                            title: 'Distance',
                            summary: 'Within ${radius.round()} km',
                            child: distanceBody,
                          ),
                          section(
                            id: 'age',
                            icon: Icons.cake_rounded,
                            title: 'Age',
                            summary:
                                '${ages.start.round()}–${ages.end.round()}',
                            child: ageBody,
                          ),
                          section(
                            id: 'gender',
                            icon: Icons.wc_rounded,
                            title: 'Show me',
                            summary: gender == 'any'
                                ? 'Everyone'
                                : gender[0].toUpperCase() +
                                    gender.substring(1),
                            child: genderBody,
                          ),
                          section(
                            id: 'ethnicity',
                            icon: Icons.diversity_3_rounded,
                            title: 'Ethnicity',
                            summary: ethnicities.isEmpty
                                ? 'Open to all'
                                : '${ethnicities.length} selected',
                            child: ethnicityBody,
                          ),
                          section(
                            id: 'smoking',
                            icon: Icons.smoking_rooms_rounded,
                            title: 'Smoking',
                            summary: labelFor(smoking, habitLabels),
                            child: habit(
                                smoking, (v) => setSheet(() => smoking = v)),
                          ),
                          section(
                            id: 'drinking',
                            icon: Icons.local_bar_rounded,
                            title: 'Drinking',
                            summary: labelFor(drinking, habitLabels),
                            child: habit(drinking,
                                (v) => setSheet(() => drinking = v)),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Apply is pinned so it's reachable without scrolling back.
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                    decoration: BoxDecoration(
                      color: GoYo.card,
                      border: Border(top: BorderSide(color: GoYo.line)),
                    ),
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: GoYo.teal,
                          foregroundColor: GoYo.navy,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14))),
                      onPressed: () {
                        _radiusKm = radius;
                        _ageRange = ages;
                        _gender = gender;
                        _fromLat = fromLat;
                        _fromLon = fromLon;
                        _fromLabel = fromLabel;
                        _ethnicities = ethnicities;
                        _smokingPref = smoking;
                        _drinkingPref = drinking;
                        Navigator.pop(ctx, true);
                      },
                      child: const Text('Apply filters',
                          style: TextStyle(fontWeight: FontWeight.w800)),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    searchCtrl.dispose();
    if (applied == true) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('connect_radius_km', _radiusKm);
      await prefs.setInt('connect_min_age', _ageRange.start.round());
      await prefs.setInt('connect_max_age', _ageRange.end.round());
      await prefs.setString('connect_gender', _gender);
      if (_fromLat != null && _fromLon != null) {
        await prefs.setDouble('connect_from_lat', _fromLat!);
        await prefs.setDouble('connect_from_lon', _fromLon!);
      } else {
        await prefs.remove('connect_from_lat');
        await prefs.remove('connect_from_lon');
      }
      await prefs.setString('connect_from_label', _fromLabel);
      await prefs.setStringList(
          'connect_ethnicities', _ethnicities.toList());
      await prefs.setString('connect_smoking', _smokingPref);
      await prefs.setString('connect_drinking', _drinkingPref);
      await _fetch();
    }
  }

  /// Info block sits just above the bottom action circles (which sit above
  /// the floating nav bar). Kept low so the photo has room to breathe.
  static const double _cardBottomInset = 104;

  @override
  Widget build(BuildContext context) {
    // How far the card is dragged right (like) or left (pass), 0→1 over the
    // swipe threshold — drives the heart/pass buttons lighting up in step.
    final dx = _drag.dx + _fling * 500.0;
    final likeIntensity = (dx / _swipeDistance).clamp(0.0, 1.0);
    final passIntensity = (-dx / _swipeDistance).clamp(0.0, 1.0);

    return Stack(
      children: [
        // The card owns the whole page, edge to edge and down to the bottom.
        Positioned.fill(
          child: _loading
              ? const Center(
                  child: CircularProgressIndicator(color: GoYo.tealDark))
              : _top == null
                  ? _emptyDeck()
                  : Stack(
                      children: [
                        if (_index + 1 < _profiles.length)
                          Positioned.fill(
                            child: ProfileCard(
                              profile: _profiles[_index + 1],
                              onReport: null,
                              bottomInset: _cardBottomInset,
                              borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(24)),
                            ),
                          ),
                        Positioned.fill(child: _buildTopCard()),
                      ],
                    ),
        ),
        // Slim utility strip stays up top.
        if (_top != null && !_loading)
          Positioned(
            top: 10,
            left: 0,
            right: 0,
            child: _glassUtilityStrip(),
          ),
        // Reference-style action circles along the bottom of the card:
        // undo · pass · star · connect · message. The pass and connect
        // circles "light up" as the card is dragged left/right so the
        // gesture and the buttons read as the same action.
        if (_top != null && !_loading)
          Positioned(
            bottom: 22,
            left: 0,
            right: 0,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _glassAction(Icons.replay_rounded, Colors.white70,
                      _undoPass,
                      tooltip: 'Undo last pass'),
                  _glassAction(Icons.close_rounded, Colors.white,
                      () => _resolve('pass'),
                      big: true, tooltip: 'Pass',
                      highlight: passIntensity,
                      highlightColor: GoYo.danger),
                  _glassAction(Icons.star_rounded, const Color(0xFF8FB8FF),
                      () => _resolve('star'),
                      tooltip: 'Priority star'),
                  _glassAction(Icons.favorite_rounded,
                      const Color(0xFFFF4E5B), () => _resolve('like'),
                      big: true, tooltip: 'Connect',
                      highlight: likeIntensity),
                  _glassAction(Icons.send_rounded, const Color(0xFF7EC8F8),
                      _showIntroSheet,
                      tooltip: 'Send a message (30 words)'),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// Dark frosted circle, straight from the reference design.
  ///
  /// [highlight] (0→1) lights the circle up: the fill and rim take on
  /// [highlightColor] (defaults to [color]), the icon turns white and the
  /// button gains a coloured glow + a slight bump in scale. Used to mirror
  /// the swipe gesture on the pass/connect buttons.
  Widget _glassAction(IconData icon, Color color, VoidCallback onTap,
      {bool big = false,
      String? tooltip,
      double highlight = 0.0,
      Color? highlightColor}) {
    final size = big ? 62.0 : 52.0;
    final hc = highlightColor ?? color;
    final fill = Color.lerp(
        Colors.black.withValues(alpha: 0.45), hc, highlight * 0.9)!;
    final iconColor = Color.lerp(color, Colors.white, highlight)!;
    return Tooltip(
      message: tooltip ?? '',
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedScale(
          scale: 1.0 + 0.14 * highlight,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: ClipOval(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
              child: Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  color: fill,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Color.lerp(
                        Colors.white.withValues(alpha: 0.14), hc, highlight)!,
                    width: 1 + highlight,
                  ),
                  boxShadow: highlight > 0
                      ? [
                          BoxShadow(
                            color: hc.withValues(alpha: 0.55 * highlight),
                            blurRadius: 18 * highlight,
                            spreadRadius: 1.5 * highlight,
                          ),
                        ]
                      : null,
                ),
                child: Icon(icon, size: big ? 30 : 22, color: iconColor),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Deck counter + refresh + filters in a slim frosted strip.
  Widget _glassUtilityStrip() {
    return Center(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            decoration: BoxDecoration(
              color: (GoYo.dark ? const Color(0xFF161B28) : Colors.white)
                  .withValues(alpha: 0.38),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color:
                    Colors.white.withValues(alpha: GoYo.dark ? 0.12 : 0.55),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${_profiles.length - _index} nearby',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink),
                ),
                const SizedBox(width: 4),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: _fetch,
                  icon: Icon(Icons.refresh_rounded,
                      size: 16, color: GoYo.textMuted),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Nearby',
                  onPressed: _openNearby,
                  icon: Icon(Icons.near_me_rounded,
                      size: 16, color: GoYo.tealDark),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: _openFilters,
                  icon: Icon(Icons.tune_rounded,
                      size: 16, color: GoYo.tealDark),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: _reportTop,
                  icon: Icon(Icons.flag_rounded,
                      size: 16, color: GoYo.danger),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopCard() {
    final dx = _drag.dx + _fling * 500.0;
    final likeOpacity = (dx / _swipeDistance).clamp(0.0, 1.0);
    final passOpacity = (-dx / _swipeDistance).clamp(0.0, 1.0);

    return GestureDetector(
      onPanUpdate: (d) {
        if (_fling != 0) return;
        setState(() => _drag += d.delta);
      },
      onPanEnd: (d) {
        if (_fling != 0) return;
        final vx = d.velocity.pixelsPerSecond.dx;
        if (vx > _swipeVelocity || _drag.dx > _swipeDistance) {
          _resolve('like'); // right = connect / friend request
        } else if (vx < -_swipeVelocity || _drag.dx < -_swipeDistance) {
          _resolve('pass'); // left = next user
        } else {
          setState(() => _drag = Offset.zero);
        }
      },
      child: AnimatedContainer(
        duration: _fling != 0
            ? const Duration(milliseconds: 220)
            : Duration.zero,
        curve: Curves.easeOut,
        transform: Matrix4.identity()
          ..translateByDouble(dx, _drag.dy * 0.25, 0, 1)
          ..rotateZ(dx * 0.0009),
        transformAlignment: Alignment.center,
        child: Stack(
          children: [
            Positioned.fill(
              // Report lives in the glass utility strip now.
              child: ProfileCard(
                profile: _top!,
                onReport: null,
                bottomInset: _cardBottomInset,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(24)),
              ),
            ),
            // Swipe stamps (below the slim utility strip)
            Positioned(
              top: 70,
              left: 22,
              child: Opacity(
                opacity: likeOpacity,
                child: _flingAction == 'star'
                    ? _stamp('STAR', GoYo.amber)
                    : _stamp('CONNECT', GoYo.tealDark),
              ),
            ),
            Positioned(
              top: 70,
              right: 22,
              child: Opacity(
                opacity: passOpacity,
                child: _stamp('PASS', GoYo.danger),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stamp(String text, Color color) => Transform.rotate(
        angle: text == 'CONNECT' ? -0.3 : 0.3,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            border: Border.all(color: color, width: 3),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(text,
              style: TextStyle(
                  fontSize: 22, fontWeight: FontWeight.w900, color: color)),
        ),
      );

  Widget _emptyDeck() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.travel_explore_rounded, size: 44, color: GoYo.textMuted),
          const SizedBox(height: 12),
          Text('No more travellers right now',
              style: GoogleFonts.inter(
                  fontSize: 16, fontWeight: FontWeight.w800, color: GoYo.ink)),
          const SizedBox(height: 4),
          Text(
              'Refresh to see profiles you passed on,\nor widen your filters to meet more people.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: GoYo.textMuted)),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: () => _fetch(recyclePassed: true),
            style: FilledButton.styleFrom(
              backgroundColor: GoYo.teal,
              foregroundColor: GoYo.navy,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              padding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
            ),
            icon: const Icon(Icons.replay_rounded, size: 17),
            label: const Text('Refresh — show passed profiles',
                style: TextStyle(fontWeight: FontWeight.w800)),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _openFilters,
            style: OutlinedButton.styleFrom(
              foregroundColor: GoYo.ink,
              side: BorderSide(color: GoYo.line, width: 1.5),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            icon: const Icon(Icons.tune_rounded, size: 17),
            label: const Text('Adjust filters',
                style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}

class ProfileCard extends StatelessWidget {
  final Map<String, dynamic> profile;
  final VoidCallback? onReport;

  /// Space reserved below the info block — the discover deck lifts it above
  /// the bottom action buttons and the floating nav bar.
  final double bottomInset;
  final BorderRadius? borderRadius;

  const ProfileCard({
    super.key,
    required this.profile,
    required this.onReport,
    this.bottomInset = 16,
    this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    final images = Map<String, dynamic>.from(profile['images'] ?? {});
    final main = images['main'] as String?;
    final interests = (profile['interests'] as List? ?? []).cast<String>();

    String? jobWork;
    final jobTitle = profile['job_title']?.toString();
    final work = profile['work']?.toString();
    if (jobTitle != null && jobTitle.isNotEmpty && work != null && work.isNotEmpty) {
      jobWork = "$jobTitle at $work";
    } else if (jobTitle != null && jobTitle.isNotEmpty) {
      jobWork = jobTitle;
    } else if (work != null && work.isNotEmpty) {
      jobWork = work;
    }

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: borderRadius ?? BorderRadius.circular(26),
        border: Border.all(color: GoYo.line),
        boxShadow: GoYo.softShadow,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ApiConfig.mediaUrl(main) != null
              ? Image.network(ApiConfig.mediaUrl(main)!,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => _placeholder())
              : _placeholder(),
          // Legibility gradient
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.center,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.75),
                  ],
                ),
              ),
            ),
          ),
          if (onReport != null)
            Positioned(
              top: 12,
              right: 12,
              child: GestureDetector(
                onTap: onReport,
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.35),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.flag_rounded,
                      size: 17, color: Colors.white),
                ),
              ),
            ),
          Positioned(
            left: 18,
            right: 18,
            bottom: bottomInset,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Priority star: they boosted themselves to the top of
                // your deck — show them you know.
                if (profile['starred_you'] == true)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: GoYo.amber.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.star_rounded,
                            size: 14, color: Colors.white),
                        const SizedBox(width: 4),
                        Text('Starred you',
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w900,
                                color: Colors.white)),
                      ],
                    ),
                  ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // dp comes from the account's Profile page; when never
                    // uploaded there, the avatar simply shows a placeholder.
                    UserAvatar(
                      path: images['dp'] ?? images['main'],
                      radius: 19,
                      background: Colors.white.withValues(alpha: 0.25),
                      iconColor: Colors.white,
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        profile['first_name'] ?? profile['display_name'] ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                            fontSize: 24,
                            fontWeight: FontWeight.w900,
                            color: Colors.white),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('${profile['age'] ?? ''}',
                        style: GoogleFonts.inter(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: Colors.white.withValues(alpha: 0.85))),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    // Only shown when the user opted in via show_gender.
                    if (profile['gender'] != null)
                      _pill(Icons.wc_rounded,
                          '${profile['gender']}'.replaceRange(0, 1,
                              '${profile['gender']}'[0].toUpperCase())),
                    if (profile['distance_km'] != null)
                      _pill(Icons.near_me_rounded,
                          '${profile['distance_km']} km away'),
                    if (profile['home_name'] != null &&
                        (profile['home_name'] as String).isNotEmpty)
                      _pill(Icons.home_rounded, profile['home_name']),
                    if ((profile['shared_interests'] ?? 0) > 0)
                      _pill(Icons.favorite_rounded,
                          '${profile['shared_interests']} shared interests'),
                    if (jobWork != null)
                      _pill(Icons.work_rounded, jobWork),
                    if (profile['education'] != null &&
                        profile['education'].toString().isNotEmpty &&
                        profile['education'].toString() != 'Prefer not to say')
                      _pill(Icons.school_rounded, profile['education']),
                    if (profile['languages'] != null &&
                        (profile['languages'] as List).isNotEmpty)
                      _pill(Icons.translate_rounded, (profile['languages'] as List).join(', ')),
                    if (profile['ethnicity'] != null &&
                        profile['ethnicity'].toString().isNotEmpty &&
                        profile['ethnicity'].toString() != 'Prefer not to say')
                      _pill(Icons.people_rounded, profile['ethnicity']),
                    if (profile['diet'] != null &&
                        profile['diet'].toString().isNotEmpty &&
                        profile['diet'].toString() != 'Prefer not to say')
                      _pill(Icons.restaurant_rounded, profile['diet']),
                    if (profile['drinking'] != null &&
                        profile['drinking'].toString().isNotEmpty &&
                        profile['drinking'].toString() != 'Prefer not to say')
                      _pill(Icons.local_bar_rounded, 'Drinks: ${profile['drinking']}'),
                    if (profile['smoking'] != null &&
                        profile['smoking'].toString().isNotEmpty &&
                        profile['smoking'].toString() != 'Prefer not to say')
                      _pill(Icons.smoking_rooms_rounded, 'Smokes: ${profile['smoking']}'),
                    if (profile['drugs'] != null &&
                        profile['drugs'].toString().isNotEmpty &&
                        profile['drugs'].toString() != 'Prefer not to say')
                      _pill(Icons.warning_rounded, 'Drugs: ${profile['drugs']}'),
                  ],
                ),
                if ((profile['bio'] ?? '').toString().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    profile['bio'],
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.white.withValues(alpha: 0.9),
                        height: 1.3),
                  ),
                ],
                if (interests.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: interests
                        .take(4)
                        .map((i) => Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 9, vertical: 4),
                              decoration: BoxDecoration(
                                color: GoYo.teal.withValues(alpha: 0.25),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(i,
                                  style: const TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white)),
                            ))
                        .toList(),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _placeholder() => Container(
        color: GoYo.bg,
        child: Center(
            child:
                Icon(Icons.person_rounded, size: 64, color: GoYo.textMuted)),
      );

  Widget _pill(IconData icon, String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: GoYo.teal),
            const SizedBox(width: 4),
            Text(text,
                style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white)),
          ],
        ),
      );
}

// ═══════════════════════════════════════════════════════════════════════════
// Chats — matches list + real-time conversation
// ═══════════════════════════════════════════════════════════════════════════
class _ChatsView extends StatefulWidget {
  final String email;

  const _ChatsView({super.key, required this.email});

  @override
  State<_ChatsView> createState() => _ChatsViewState();
}

class _ChatsViewState extends State<_ChatsView> {
  List<Map<String, dynamic>> _matches = [];
  List<Map<String, dynamic>> _intros = [];
  /// Travellers who liked you and are waiting on an answer. Shown as a row of
  /// faces above the conversations so a mutual interest does not depend on the
  /// deck happening to deal the right card.
  List<Map<String, dynamic>> _likedYou = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/matches/${Uri.encodeComponent(widget.email)}'));
      final introRes = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/intros/${Uri.encodeComponent(widget.email)}'));
      final likesRes = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/likes/${Uri.encodeComponent(widget.email)}'));
      if (res.statusCode == 200 && mounted) {
        final body = jsonDecode(res.body);
        final intros = introRes.statusCode == 200
            ? (jsonDecode(introRes.body)['intros'] as List)
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
            : _intros;
        // The last-message preview arrives sealed — the server cannot open it,
        // so the list would otherwise show a slab of base64 where the message
        // should be. Decrypt here, once, before anything is drawn.
        final matchList = (body['matches'] as List)
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        if (matchList.any((m) =>
            m['last_message'] is Map &&
            m['last_message']['encrypted'] == true)) {
          await ConnectCrypto.unlock(reason: 'Unlock your Connect messages');
        }
        for (final m in matchList) {
          final last = m['last_message'];
          if (last is Map && last['encrypted'] == true) {
            final peerKey =
                (m['other']?['identity_key'])?.toString();
            final clear = await ConnectCrypto.decrypt(
                peerKey, (last['text'] ?? '').toString());
            last['text'] = clear ?? 'Encrypted message';
            last['encrypted'] = false;
          }
        }
        final likedYou = likesRes.statusCode == 200
            ? (jsonDecode(likesRes.body)['profiles'] as List)
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
            : _likedYou;
        setState(() {
          _matches = matchList;
          _intros = intros;
          _likedYou = likedYou;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Intro received without a connection: reader can connect back, pass,
  /// or just dismiss it.
  void _openIntro(Map<String, dynamic> intro) {
    final sender = Map<String, dynamic>.from(intro['sender'] ?? {});
    final dp = (sender['images'] ?? {})['dp'] ?? (sender['images'] ?? {})['main'];

    Future<void> act(String action) async {
      try {
        Map<String, dynamic>? result;
        if (action != 'dismiss') {
          final res = await http.post(
            Uri.parse('${ApiConfig.baseUrl}/api/connect/swipe'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'swiper_email': widget.email,
              'target_id': sender['id'],
              'action': action,
            }),
          );
          if (res.statusCode == 200) {
            result = Map<String, dynamic>.from(jsonDecode(res.body));
          }
        }
        await http.post(Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/intros/${intro['id']}/dismiss?email=${Uri.encodeComponent(widget.email)}'));
        if (!mounted) return;
        refresh();
        if (result?['matched'] == true) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(
                  "It's a match with ${sender['first_name'] ?? 'them'}! Say hi from your chats.")));
        }
      } catch (_) {}
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.card,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  UserAvatar(
                    path: dp,
                    radius: 24,
                    background: GoYo.bg,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${sender['first_name'] ?? 'Traveller'}, ${sender['age'] ?? ''}',
                          style: GoogleFonts.inter(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: GoYo.ink),
                        ),
                        Text(
                          'sent you a message without connecting',
                          style: TextStyle(
                              fontSize: 11.5, color: GoYo.textMuted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: GoYo.bg,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  intro['text'] ?? '',
                  style: TextStyle(
                      fontSize: 14, color: GoYo.ink, height: 1.4),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        act('pass');
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: GoYo.danger,
                        side: BorderSide(color: GoYo.line, width: 1.5),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      child: const Text('Pass',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        act('like');
                      },
                      icon: const Icon(Icons.favorite_rounded, size: 17),
                      style: FilledButton.styleFrom(
                        backgroundColor: GoYo.teal,
                        foregroundColor: GoYo.navy,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      label: const Text('Connect back',
                          style: TextStyle(fontWeight: FontWeight.w800)),
                    ),
                  ),
                ],
              ),
              Center(
                child: TextButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    act('dismiss');
                  },
                  child: Text('Just dismiss',
                      style:
                          TextStyle(fontSize: 12, color: GoYo.textMuted)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _introTile(Map<String, dynamic> intro) {
    final sender = Map<String, dynamic>.from(intro['sender'] ?? {});
    final dp = (sender['images'] ?? {})['dp'] ?? (sender['images'] ?? {})['main'];
    return GestureDetector(
      onTap: () => _openIntro(intro),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: GoYo.amber.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: GoYo.amber.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            UserAvatar(
              path: dp,
              radius: 22,
              background: GoYo.bg,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(sender['first_name'] ?? 'Traveller',
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink)),
                  const SizedBox(height: 2),
                  Text(
                    intro['text'] ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: GoYo.textMuted),
                  ),
                ],
              ),
            ),
            const Icon(Icons.waving_hand_rounded,
                size: 17, color: GoYo.amber),
          ],
        ),
      ),
    );
  }

  /// One face in the "Liked you" row.
  ///
  /// Tapping opens the same card Discover shows, with a Connect button — the
  /// whole point is that answering someone who already likes you should be one
  /// tap, not a hunt through the deck.
  Widget _likedYouAvatar(Map<String, dynamic> p) {
    final images = Map<String, dynamic>.from(p['images'] ?? {});
    final img = (images['main'] ?? images['dp'])?.toString();
    final name = (p['display_name'] ?? '').toString();
    final starred = p['starred'] == true;

    return GestureDetector(
      onTap: () => _openLikedYou(p),
      child: SizedBox(
        width: 66,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              children: [
                Container(
                  width: 62,
                  height: 62,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: GoYo.teal, width: 2.5),
                  ),
                  child: ClipOval(
                    child: (img != null && img.isNotEmpty)
                        ? Image.network(
                            img.startsWith('http')
                                ? img
                                : '${ApiConfig.baseUrl}$img',
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => _likedYouInitial(name),
                          )
                        : _likedYouInitial(name),
                  ),
                ),
                if (starred)
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                          color: GoYo.card, shape: BoxShape.circle),
                      child: Icon(Icons.star_rounded,
                          size: 13, color: GoYo.tealDark),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: GoYo.ink),
            ),
          ],
        ),
      ),
    );
  }

  Widget _likedYouInitial(String name) => Container(
        color: GoYo.teal.withValues(alpha: 0.15),
        alignment: Alignment.center,
        child: Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
            style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: GoYo.tealDark)),
      );

  /// Their card, with the one action that matters: connect back.
  void _openLikedYou(Map<String, dynamic> p) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.86,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        builder: (_, controller) => Container(
          decoration: BoxDecoration(
            color: GoYo.bg,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            children: [
              Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                    color: GoYo.line,
                    borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(height: 12),
              Expanded(child: ProfileCard(profile: p, onReport: null)),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await _connectBack(p);
                  },
                  icon: const Icon(Icons.favorite_rounded, size: 18),
                  label: const Text('Connect'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: GoYo.teal,
                    foregroundColor: GoYo.navy,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// They already liked you, so connecting back always matches — unless the
  /// daily budget is spent, which the server decides, not the button.
  Future<void> _connectBack(Map<String, dynamic> p) async {
    final r = await ConnectService.like(
        widget.email, (p['id'] ?? '').toString(), source: 'deck');
    if (!mounted) return;
    final name = (p['display_name'] ?? 'They').toString();
    if (r != null && r['limited'] == true) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(r['detail'].toString())));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(r == null
          ? "Couldn't connect just now. Please try again."
          : "You're connected with $name — say hello below."),
    ));
    await refresh();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(
          child: CircularProgressIndicator(color: GoYo.tealDark));
    }
    if (_matches.isEmpty && _intros.isEmpty && _likedYou.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.chat_bubble_outline_rounded,
                size: 44, color: GoYo.textMuted),
            const SizedBox(height: 12),
            Text('No matches yet',
                style: GoogleFonts.inter(
                    fontSize: 16, fontWeight: FontWeight.w800, color: GoYo.ink)),
            const SizedBox(height: 4),
            Text('When you and another traveller both swipe right,\nyour chat opens here.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: GoYo.textMuted)),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: refresh,
      color: GoYo.tealDark,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 110),
        children: [
          if (_likedYou.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Icon(Icons.favorite_rounded, size: 15, color: GoYo.danger),
                  const SizedBox(width: 6),
                  Text('Liked you',
                      style: GoogleFonts.inter(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink)),
                  const SizedBox(width: 6),
                  Text('${_likedYou.length}',
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: GoYo.textMuted)),
                ],
              ),
            ),
            SizedBox(
              height: 92,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _likedYou.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (_, i) => _likedYouAvatar(_likedYou[i]),
              ),
            ),
            const SizedBox(height: 18),
          ],
          if (_intros.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('Intro messages',
                  style: GoogleFonts.inter(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink)),
            ),
            ..._intros.map(_introTile),
            const SizedBox(height: 8),
          ],
          if (_matches.isNotEmpty && _intros.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('Matches',
                  style: GoogleFonts.inter(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink)),
            ),
          ..._matches.map((m) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _matchTile(m),
              )),
        ],
      ),
    );
  }

  Widget _matchTile(Map<String, dynamic> m) {
    final other = Map<String, dynamic>.from(m['other'] ?? {});
          // 'dp' is the account picture the API returns; a 'profile' key
          // never existed server-side, so this avatar was always empty.
          final img = (other['images'] ?? {})['dp'] ??
              (other['images'] ?? {})['main'];
          final last = m['last_message'];
          final unread = m['unread'] ?? 0;
          return GestureDetector(
            onTap: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => _ChatScreen(
                      email: widget.email,
                      matchId: m['match_id'],
                      other: other),
                ),
              );
              refresh();
            },
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: GoYo.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: GoYo.line),
              ),
              child: Row(
                children: [
                  UserAvatar(
                    path: img,
                    radius: 24,
                    background: GoYo.bg,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(other['display_name'] ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                                color: GoYo.ink)),
                        const SizedBox(height: 2),
                        Text(
                          last != null
                              ? '${last['mine'] == true ? 'You: ' : ''}${last['text']}'
                              : 'You matched — say hi!',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12,
                              color: unread > 0 ? GoYo.ink : GoYo.textMuted,
                              fontWeight: unread > 0
                                  ? FontWeight.w700
                                  : FontWeight.w400),
                        ),
                      ],
                    ),
                  ),
                  if (unread > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: GoYo.teal,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text('$unread',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w900,
                              color: GoYo.navy)),
                    ),
                ],
              ),
            ),
          );
  }
}

class _ChatScreen extends StatefulWidget {
  final String email;
  final int matchId;
  final Map<String, dynamic> other;

  const _ChatScreen(
      {required this.email, required this.matchId, required this.other});

  @override
  State<_ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<_ChatScreen> {
  final List<Map<String, dynamic>> _messages = [];
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  StreamSubscription? _sub;
  bool _loading = true;
  bool _sending = false;

  /// Block the person you're talking to, then leave the conversation — the
  /// server drops the match for both sides, so staying here would only show a
  /// dead screen.
  Future<void> _confirmBlock() async {
    final name = (widget.other['display_name'] ?? 'this traveller').toString();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: GoYo.card,
        title: Text('Block $name?',
            style: GoogleFonts.inter(
                fontSize: 17, fontWeight: FontWeight.w800, color: GoYo.ink)),
        content: Text(
          'This conversation is removed for both of you, you stop appearing '
          'to each other in Discover, and neither can message the other. You '
          'can undo it from Account settings.',
          style: TextStyle(fontSize: 13.5, color: GoYo.textMuted, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: GoYo.textMuted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Block',
                style: TextStyle(
                    color: GoYo.danger, fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/block'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'blocker_email': widget.email,
          'blocked_id': widget.other['id'],
        }),
      );
      if (!mounted) return;
      if (res.statusCode != 200) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not block — please try again.')));
        return;
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Could not reach GoYo — check your connection.')));
      return;
    }
    if (!mounted) return;
    Navigator.pop(context, 'blocked');   // back to Chats, which refetches
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$name blocked.')));
  }

  @override
  void initState() {
    super.initState();
    _fetch();
    // Real-time delivery: append messages for this match as they arrive.
    _sub = ConnectService.instance.events.listen((event) {
      if (event['type'] == 'message' &&
          event['match_id'] == widget.matchId &&
          mounted) {
        setState(() =>
            _messages.add(Map<String, dynamic>.from(event['message'])));
        _scrollToEnd();
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _recordTimer?.cancel();
    _input.dispose();
    _scroll.dispose();
    // Leaving the conversation must not leave decrypted copies of voice notes
    // sitting in the cache, and an abandoned recording must not survive at all.
    VoiceNoteService.cancel();
    VoicePlayer.stop();
    VoiceNoteService.clearPlaybackCache();
    super.dispose();
  }

  /// Turn a stored message into something displayable.
  ///
  /// A blob we cannot open is not an error to hide: it means the sender used a
  /// different device or replaced their key, and saying so is better than a
  /// blank bubble or a wall of base64.
  Future<Map<String, dynamic>> _readable(Map<String, dynamic> m) async {
    final peerKey = widget.other['identity_key']?.toString();
    final out = Map<String, dynamic>.from(m);

    // A quoted message is stored sealed like any other, so the quote has to be
    // opened here too — otherwise replies show a line of base64 above them.
    final quote = out['reply_to'];
    if (quote is Map) {
      final q = Map<String, dynamic>.from(quote);
      if (q['encrypted'] == true) {
        final clear =
            await ConnectCrypto.decrypt(peerKey, (q['text'] ?? '').toString());
        q['text'] = clear ?? 'Message';
        q['encrypted'] = false;
      }
      if (q['voice'] == true) q['text'] = 'Voice note';
      out['reply_to'] = q;
    }

    if (m['encrypted'] != true) return out;
    final clear =
        await ConnectCrypto.decrypt(peerKey, (m['text'] ?? '').toString());
    out['text'] = clear ?? "Message can't be read on this device";
    out['undecryptable'] = clear == null;
    out['encrypted'] = false;
    return out;
  }

  /// Shown once per conversation so the promise is legible, and so the two
  /// people can compare codes if they want certainty rather than trust.
  Future<void> _showEncryptionInfo() async {
    final peerKey = widget.other['identity_key']?.toString();
    final code = await ConnectCrypto.safetyNumber(peerKey);
    if (!mounted) return;
    final name = (widget.other['display_name'] ?? 'they').toString();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: GoYo.card,
        title: Text(code == null ? 'Not encrypted' : 'End-to-end encrypted',
            style: TextStyle(color: GoYo.ink)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              code == null
                  ? "$name's device hasn't set up encryption yet, so these "
                      'messages are stored on our servers in readable form. '
                      'They will be encrypted once they update.'
                  : 'Messages in this chat are sealed on your phone and can '
                      'only be opened on theirs. GoYo stores them but cannot '
                      'read them. Compare this code with $name — if both '
                      'phones show the same one, no one is in the middle.',
              style: TextStyle(fontSize: 13.5, color: GoYo.textMuted),
            ),
            if (code != null) ...[
              const SizedBox(height: 14),
              SelectableText(
                code,
                style: GoogleFonts.robotoMono(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: GoYo.ink,
                    letterSpacing: 1.2),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  Future<void> _fetch() async {
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/chat/${widget.matchId}/messages?email=${Uri.encodeComponent(widget.email)}'));
      if (res.statusCode == 200 && mounted) {
        final body = jsonDecode(res.body);
        final list = body['messages'] as List;
        // If the keystore has lost this account's identity, every sealed
        // message in the list is unopenable. Detect it once here so the screen
        // can say so plainly instead of stamping "can't be read" on each line
        // with no explanation and no way forward.
        final lost = await ConnectCrypto.identityLost();
        // Two different ways to end up unable to read: the key was lost in
        // place (keystore failure), or this is a different install than the
        // one that wrote the messages. Both leave the same wall of
        // undecryptable bubbles, so both get the same explanation.
        final stale = lost || await ConnectCrypto.historyUnreadable();
        if (mounted && (lost != _keyLost || stale != _historyStale)) {
          setState(() {
            _keyLost = lost;
            _historyStale = stale;
          });
        }
        // Ask for the fingerprint only when there is actually something sealed
        // to open — an all-plaintext thread should not raise a prompt.
        if (list.any((m) => m is Map && m['encrypted'] == true)) {
          await ConnectCrypto.unlock(reason: 'Unlock your Connect messages');
        }
        final decoded = <Map<String, dynamic>>[];
        for (final raw in list) {
          decoded.add(await _readable(Map<String, dynamic>.from(raw)));
        }
        if (!mounted) return;
        setState(() {
          _messages
            ..clear()
            ..addAll(decoded);
          _loading = false;
        });
        _scrollToEnd();
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  /// The message being answered, or null. Set by swiping a bubble or by the
  /// Reply entry in its long-press menu; cleared once the reply is sent.
  Map<String, dynamic>? _replyingTo;

  /// Toggle a heart. The count moves immediately and is corrected by the
  /// server's answer, so a double-tap never feels like it did nothing.
  Future<void> _toggleLike(Map<String, dynamic> m) async {
    final id = m['id'];
    if (id is! int) return;
    final wasLiked = m['liked_by_me'] == true;

    void applyLocal(bool liked) {
      m['liked_by_me'] = liked;
      m['likes'] = ((m['likes'] as int?) ?? 0) + (liked ? 1 : -1);
    }

    setState(() => applyLocal(!wasLiked));
    HapticFeedback.selectionClick();
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/chat/'
            '${widget.matchId}/messages/$id/like'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'email': widget.email}),
      );
      if (!mounted) return;
      if (res.statusCode == 200) {
        final body = jsonDecode(res.body);
        setState(() {
          m['liked_by_me'] = body['liked'] == true;
          m['likes'] = body['likes'] ?? m['likes'];
        });
      } else {
        setState(() => applyLocal(wasLiked));   // put it back
      }
    } catch (_) {
      if (mounted) setState(() => applyLocal(wasLiked));
    }
  }

  /// True when older messages were sealed with a key this install lacks —
  /// covers both a lost key and a reinstall.
  bool _historyStale = false;

  /// True when this account's encryption identity is gone from the keystore.
  bool _keyLost = false;

  /// How long after sending a message can still be changed. Mirrors the
  /// server's EDIT_WINDOW — the server is what enforces it; this only decides
  /// whether the option is worth offering.
  static const _editWindow = Duration(minutes: 10);

  /// Whether [m] is still the sender's to change.
  ///
  /// Parsed from the server's timestamp rather than a local clock, so a phone
  /// with the wrong time does not get a longer or shorter window than anyone
  /// else — and an unparseable one is treated as too old rather than forever.
  bool _stillEditable(Map<String, dynamic> m) {
    if (m['mine'] != true || m['deleted'] == true) return false;
    final sent = DateTime.tryParse((m['created_at'] ?? '').toString());
    if (sent == null) return false;
    return DateTime.now().difference(sent) <= _editWindow;
  }

  Future<void> _editMessage(Map<String, dynamic> m) async {
    final controller =
        TextEditingController(text: (m['text'] ?? '').toString());
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit message'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 1,
          maxLines: 5,
          maxLength: 2000,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    if (updated == null || updated.isEmpty || !mounted) return;
    if (updated == (m['text'] ?? '').toString()) return;
    if (MessageFilter.isInappropriate(updated)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('That message breaks the community guidelines.')));
      return;
    }

    // Re-sealed before it goes, exactly like sending: an edit must not be the
    // hole through which plaintext reaches the server.
    final peerKey = widget.other['identity_key']?.toString();
    String? sealed;
    try {
      if (peerKey != null && peerKey.isNotEmpty) {
        if (!await ConnectCrypto.unlock(reason: 'Confirm it is you to edit')) {
          return;
        }
      }
      sealed = await ConnectCrypto.encrypt(peerKey, updated);
    } on ConnectLockedException {
      return;
    }

    try {
      final res = await http.patch(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/chat/'
            '${widget.matchId}/messages/${m['id']}'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': widget.email,
          'text': sealed ?? updated,
          'encrypted': sealed != null,
        }),
      );
      if (!mounted) return;
      if (res.statusCode == 200) {
        setState(() {
          m['text'] = updated;
          m['edited'] = true;
        });
      } else {
        String detail = 'Could not edit.';
        try {
          detail = (jsonDecode(res.body)['detail'] ?? detail).toString();
        } catch (_) {}
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(detail)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Edit failed: $e')));
      }
    }
  }

  Future<void> _deleteMessage(Map<String, dynamic> m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this message?'),
        content: const Text(
            'It will be removed for both of you. They will see that a '
            'message was deleted.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Delete', style: TextStyle(color: GoYo.danger))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final res = await http.delete(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/chat/'
            '${widget.matchId}/messages/${m['id']}'
            '?email=${Uri.encodeComponent(widget.email)}'),
      );
      if (!mounted) return;
      if (res.statusCode == 200) {
        setState(() {
          m['deleted'] = true;
          m['text'] = '';
          m['audio_url'] = null;
          m['likes'] = 0;
          m['liked_by_me'] = false;
        });
      } else {
        String detail = 'Could not delete.';
        try {
          detail = (jsonDecode(res.body)['detail'] ?? detail).toString();
        } catch (_) {}
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(detail)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Delete failed: $e')));
      }
    }
  }

  /// Explains why nothing decrypts, and offers the only way out.
  ///
  /// Shown instead of leaving a column of "Message can't be read" with no
  /// account of itself. The reset is deliberately a decision the person makes:
  /// it fixes the chat going forward and cannot bring the old messages back,
  /// and doing that silently is exactly what caused this.
  Widget _keyLostBanner() => Container(
        width: double.infinity,
        color: GoYo.amber.withValues(alpha: 0.14),
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: [
            Icon(Icons.key_off_rounded, size: 18, color: GoYo.amber),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                      _keyLost
                          ? 'This phone lost its encryption key'
                          : 'Older messages were sent to a different phone',
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink)),
                  const SizedBox(height: 2),
                  Text(
                      _keyLost
                          ? 'Earlier messages were sealed with it and cannot '
                              'be opened by anyone. Start a new key to keep '
                              'chatting.'
                          : 'Reinstalling creates a new key, and the old one '
                              'stayed on the previous install. New messages '
                              'are fine; the earlier ones cannot be opened '
                              'here.',
                      style:
                          TextStyle(fontSize: 11.5, color: GoYo.textMuted)),
                ],
              ),
            ),
            TextButton(
              // A reinstall does not need a new key — it already has a working
              // one. Offering "New key" there would imply the situation is
              // fixable when the only honest answer is that it is not.
              onPressed: _keyLost
                  ? _resetEncryptionKey
                  : () async {
                      await ConnectCrypto.clearHistoryNotice();
                      if (mounted) setState(() => _historyStale = false);
                    },
              style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 10)),
              child: Text(_keyLost ? 'New key' : 'Got it',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: GoYo.tealDark)),
            ),
          ],
        ),
      );

  Future<void> _resetEncryptionKey() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Start a new encryption key?'),
        content: const Text(
            'New messages will be secure again. Messages already in this '
            'conversation stay unreadable — the key that opened them is gone, '
            'and nobody can recover it.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Start a new key')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ConnectCrypto.resetIdentity();
      // Publish immediately: until the other side has the new public half,
      // nothing they send can be opened either.
      final key = await ConnectCrypto.publicKey();
      await http.put(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/identity-key'),
        headers: {
          'Content-Type': 'application/json',
          ...await AuthService.authHeaders(),
        },
        body: jsonEncode({'email': widget.email, 'identity_key': key}),
      );
      await ConnectCrypto.clearHistoryNotice();
      if (!mounted) return;
      setState(() {
        _keyLost = false;
        _historyStale = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('New encryption key created.')));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not reset: $e')));
      }
    }
  }

  /// Sits above the composer while a reply is being written, so what you are
  /// answering stays visible as you type it.
  Widget _replyBar() {
    final r = _replyingTo!;
    final isVoice = (r['audio_url'] ?? '').toString().isNotEmpty;
    return Container(
      width: double.infinity,
      color: GoYo.card,
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
        decoration: BoxDecoration(
          color: GoYo.bg,
          borderRadius: BorderRadius.circular(10),
          border: Border(left: BorderSide(color: GoYo.teal, width: 3)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    r['mine'] == true
                        ? 'Replying to yourself'
                        : 'Replying to ${widget.other['display_name'] ?? 'them'}',
                    style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: GoYo.tealDark),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (isVoice)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Icon(Icons.mic_rounded,
                              size: 12, color: GoYo.textMuted),
                        ),
                      Expanded(
                        child: Text(
                          isVoice
                              ? 'Voice note'
                              : (r['text'] ?? '').toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              TextStyle(fontSize: 12, color: GoYo.textMuted),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              icon: Icon(Icons.close_rounded, size: 18, color: GoYo.textMuted),
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() => _replyingTo = null),
            ),
          ],
        ),
      ),
    );
  }

  // ── Voice notes ────────────────────────────────────────────────────────
  bool _recording = false;
  int _recordSecs = 0;
  Timer? _recordTimer;

  Future<void> _startRecording() async {
    if (_recording || _sending) return;
    final peerKey = widget.other['identity_key']?.toString();
    // No key, no voice note. A text message falls back to plaintext when the
    // other side has no key yet; a recording of someone's voice does not get
    // that fallback, so refuse rather than send it in the clear.
    if (peerKey == null || peerKey.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Voice notes need both of you on the latest app version.')));
      return;
    }
    if (!await ConnectCrypto.unlock(reason: 'Confirm it is you to record')) {
      return;
    }
    if (!await VoiceNoteService.start()) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Microphone permission is needed to record.')));
      return;
    }
    HapticFeedback.mediumImpact();
    if (!mounted) return;
    setState(() {
      _recording = true;
      _recordSecs = 0;
    });
    _recordTimer?.cancel();
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _recordSecs++);
      // Stop at the cap ourselves rather than letting the server reject an
      // upload the user already waited through.
      if (_recordSecs >= VoiceNoteService.maxSeconds) {
        _finishRecording(send: true);
      }
    });
  }

  Future<void> _finishRecording({required bool send}) async {
    if (!_recording) return;
    _recordTimer?.cancel();
    final secs = _recordSecs;
    setState(() {
      _recording = false;
      _recordSecs = 0;
    });

    // Under a second is almost always a mis-press, and sending it would just
    // put a blip in the conversation neither person wanted.
    if (!send || secs < 1) {
      await VoiceNoteService.cancel();
      return;
    }

    setState(() => _sending = true);
    try {
      final upload = await VoiceNoteService.stopAndUpload(
        peerPublicKey: widget.other['identity_key'].toString(),
        senderEmail: widget.email,
        matchId: widget.matchId,
        seconds: secs,
      );
      if (upload == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text("Voice note couldn't be sent.")));
        }
        return;
      }
      final res = await http.post(
        Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/chat/${widget.matchId}/messages'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'sender_email': widget.email,
          'text': '',
          'encrypted': false,
          'audio_url': upload.url,
          'audio_secs': upload.seconds,
          'reply_to_id': _replyingTo?['id'],
        }),
      );
      if (res.statusCode == 200 && mounted) {
        final sent = Map<String, dynamic>.from(jsonDecode(res.body));
        sent['audio_url'] = upload.url;
        sent['audio_secs'] = upload.seconds;
        setState(() {
          _messages.add(sent);
          _replyingTo = null;
        });
        _scrollToEnd();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Send failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// What a long-press on a message offers.
  ///
  /// There is no blunt "Copy message" any more. Copying goes through Select
  /// text, which turns the bubble into real selectable text with the
  /// platform's own handles and toolbar — so an address, a time or half a
  /// sentence can be taken instead of the whole thing.
  ///
  /// Report is not offered on your own messages, because reporting yourself
  /// means nothing, nor on a voice note, because there is no text to quote as
  /// evidence; the profile-level report covers that.
  Future<void> _messageActions(Map<String, dynamic> m) async {
    final text = (m['text'] ?? '').toString();
    final isVoice = (m['audio_url'] ?? '').toString().isNotEmpty;
    final mine = m['mine'] == true;
    final liked = m['liked_by_me'] == true;

    HapticFeedback.mediumImpact();
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: GoYo.card,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            ListTile(
              dense: true,
              leading: Icon(
                  liked
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  size: 20,
                  color: liked ? GoYo.danger : null),
              title: Text(liked ? 'Remove like' : 'Like',
                  style: const TextStyle(fontSize: 14)),
              onTap: () => Navigator.pop(ctx, 'like'),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.reply_rounded, size: 20),
              title: const Text('Reply', style: TextStyle(fontSize: 14)),
              onTap: () => Navigator.pop(ctx, 'reply'),
            ),
            if (!mine && !isVoice)
              ListTile(
                dense: true,
                leading: Icon(Icons.flag_rounded, size: 20, color: GoYo.danger),
                title: Text('Report message',
                    style: TextStyle(fontSize: 14, color: GoYo.danger)),
                onTap: () => Navigator.pop(ctx, 'report'),
              ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'like':
        await _toggleLike(m);
        break;
      case 'reply':
        setState(() => _replyingTo = m);
        break;
      case 'report':
        await _reportMessage(text);
        break;
    }
  }

  /// Report one message. [text] is the plaintext as it was displayed —
  /// on an encrypted chat this device holds the only readable copy, so it
  /// travels with the report or moderators have nothing to judge.
  Future<void> _reportMessage(String text) async {
    final reason = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: GoYo.card,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(18, 18, 18, 4),
              child: Text('Report this message',
                  style: TextStyle(
                      fontSize: 15.5, fontWeight: FontWeight.w700)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
              child: Text(
                text.length > 90 ? '${text.substring(0, 90)}…' : text,
                style: TextStyle(fontSize: 12.5, color: GoYo.textMuted),
              ),
            ),
            for (final r in const [
              'Harassment or abuse',
              'Sexual or explicit content',
              'Scam, spam or solicitation',
              'Threat or violence',
              'Something else',
            ])
              ListTile(
                dense: true,
                title: Text(r, style: const TextStyle(fontSize: 13.5)),
                onTap: () => Navigator.pop(ctx, r),
              ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
    if (reason == null || !mounted) return;
    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/report-message'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'reporter_email': widget.email,
          'match_id': widget.matchId,
          'reason': reason,
          'message_text': text,
        }),
      );
    } catch (_) {
      // Swallowed on purpose: telling someone their report failed to send
      // invites them to give up on reporting. It is queued in their mind as
      // done, and the block below is the part that protects them now.
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Reported. Our team will review this conversation.')));
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    // Once a message is sealed the server cannot read it, so its own filter
    // never gets a look. Check here instead, before encrypting.
    if (MessageFilter.isInappropriate(text)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('That message breaks the community guidelines.')));
      return;
    }
    setState(() => _sending = true);
    try {
      // Sealed to their key before it leaves the phone. If they have not
      // published one yet — an older build, or a profile made before this
      // existed — the message goes in the clear rather than not at all, and
      // the banner above the conversation says which is happening.
      final peerKey = widget.other['identity_key']?.toString();
      String? sealed;
      try {
        if (peerKey != null && peerKey.isNotEmpty) {
          if (!await ConnectCrypto.unlock(
              reason: 'Confirm it is you before sending')) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Not sent — unlock to use this chat.')));
            }
            return;
          }
        }
        sealed = await ConnectCrypto.encrypt(peerKey, text);
      } on ConnectLockedException {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Not sent — unlock to use this chat.')));
        }
        return;
      }
      final res = await http.post(
        Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/chat/${widget.matchId}/messages'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'sender_email': widget.email,
          'text': sealed ?? text,
          'encrypted': sealed != null,
          'reply_to_id': _replyingTo?['id'],
        }),
      );
      if (res.statusCode == 200 && mounted) {
        _input.clear();
        final sent = Map<String, dynamic>.from(jsonDecode(res.body));
        // Show what was typed, not the blob we just sent.
        sent['text'] = text;
        sent['encrypted'] = false;
        // The server does not echo the quote back, and re-fetching the whole
        // conversation just to draw it would be a round trip for something
        // already on screen.
        if (_replyingTo != null) {
          sent['reply_to'] = {
            'id': _replyingTo!['id'],
            'mine': _replyingTo!['mine'],
            'text': (_replyingTo!['audio_url'] ?? '').toString().isNotEmpty
                ? 'Voice note'
                : (_replyingTo!['text'] ?? '').toString(),
            'voice': (_replyingTo!['audio_url'] ?? '').toString().isNotEmpty,
            'encrypted': false,
          };
        }
        setState(() {
          _messages.add(sent);
          _replyingTo = null;
        });
        _scrollToEnd();
      } else if (mounted) {
        String detail = 'Message not sent.';
        try {
          detail = (jsonDecode(res.body)['detail'] ?? detail).toString();
        } catch (_) {}
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(detail)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Send failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 'dp' is the account picture the API returns; a 'profile' key never
    // existed server-side, so this chat header showed no avatar at all.
    final img = (widget.other['images'] ?? {})['dp'] ??
        (widget.other['images'] ?? {})['main'];
    return Scaffold(
      backgroundColor: GoYo.bg,
      appBar: AppBar(
        backgroundColor: GoYo.card,
        elevation: 0,
        iconTheme: IconThemeData(color: GoYo.ink),
        title: Row(
          children: [
            UserAvatar(
              path: img,
              radius: 17,
              background: GoYo.bg,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(widget.other['display_name'] ?? 'Chat',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink)),
            ),
          ],
        ),
        actions: [
          // The lock is the only visible sign that anything changed, so it has
          // to be tappable — a padlock nobody can interrogate is decoration.
          IconButton(
            tooltip: 'Encryption',
            onPressed: _showEncryptionInfo,
            icon: Icon(
              (widget.other['identity_key']?.toString().isNotEmpty ?? false)
                  ? Icons.lock_rounded
                  : Icons.lock_open_rounded,
              size: 20,
              color: GoYo.tealDark,
            ),
          ),
          // Matched users can open each other's full profile.
          IconButton(
            tooltip: 'View profile',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => _MatchProfilePage(
                      viewerEmail: widget.email,
                      otherEmail: widget.other['id']),
                ),
              );
            },
            icon: Icon(Icons.account_circle_rounded,
                size: 24, color: GoYo.tealDark),
          ),
          // Harassment usually happens mid-conversation, so blocking has to be
          // reachable from here — not only from the Discover deck.
          PopupMenuButton<String>(
            tooltip: 'More',
            iconColor: GoYo.ink,
            color: GoYo.card,
            onSelected: (v) {
              if (v == 'block') _confirmBlock();
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'block',
                child: Row(
                  children: [
                    Icon(Icons.block_rounded, size: 18, color: GoYo.danger),
                    const SizedBox(width: 10),
                    Text('Block',
                        style: TextStyle(
                            color: GoYo.danger, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(color: GoYo.tealDark))
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    itemCount: _messages.length,
                    itemBuilder: (_, i) {
                      final m = _messages[i];
                      // The server marks each message as ours or theirs; it no longer sends
                      // the other person's address with every line.
                      final mine = m['mine'] == true;
                      final isVoice =
                          (m['audio_url'] ?? '').toString().isNotEmpty;
                      return MessageBubble(
                        key: ValueKey(m['id'] ?? i),
                        message: m,
                        peerKey: widget.other['identity_key']?.toString(),
                        onReply: () => setState(() => _replyingTo = m),
                        onLike: () => _toggleLike(m),
                        onMenu: () => _messageActions(m),
                        // Reporting yourself means nothing, and a voice note
                        // has no text to quote as evidence — the
                        // profile-level report covers that.
                        onReport: (mine || isVoice)
                            ? null
                            : () => _reportMessage(
                                (m['text'] ?? '').toString()),
                        // Offered only while the window is open, so the menu
                        // never shows an action the server will refuse.
                        onEdit: _stillEditable(m) && !isVoice
                            ? () => _editMessage(m)
                            : null,
                        onDelete:
                            _stillEditable(m) ? () => _deleteMessage(m) : null,
                      );
                    },
                  ),
          ),
          if (_historyStale) _keyLostBanner(),
          if (_replyingTo != null) _replyBar(),
          if (_recording)
            Container(
              width: double.infinity,
              color: GoYo.danger.withValues(alpha: 0.12),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.fiber_manual_record_rounded,
                      size: 12, color: GoYo.danger),
                  const SizedBox(width: 8),
                  Text('Recording  ${_recordSecs}s',
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: GoYo.danger)),
                  const Spacer(),
                  Text('release to send · slide away to cancel',
                      style: TextStyle(fontSize: 10.5, color: GoYo.textMuted)),
                ],
              ),
            ),
          SafeArea(
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 8, 12, 12),
              color: GoYo.card,
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      style: TextStyle(color: GoYo.ink, fontSize: 14),
                      minLines: 1,
                      maxLines: 4,
                      decoration: InputDecoration(
                        hintText: 'Message…',
                        hintStyle:
                            TextStyle(color: GoYo.textMuted, fontSize: 13.5),
                        filled: true,
                        fillColor: GoYo.bg,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 10),
                      ),
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Mic while there is nothing typed, send once there is. Two
                  // permanent buttons in a row this narrow leaves the text
                  // field too cramped to read what you are writing.
                  if (_input.text.trim().isEmpty && !_sending)
                    GestureDetector(
                      onLongPressStart: (_) => _startRecording(),
                      onLongPressEnd: (_) => _finishRecording(send: true),
                      onLongPressCancel: () => _finishRecording(send: false),
                      onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                              content: Text('Hold to record a voice note'),
                              duration: Duration(seconds: 2))),
                      child: Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: _recording ? GoYo.danger : GoYo.teal,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                            _recording
                                ? Icons.mic_rounded
                                : Icons.mic_none_rounded,
                            size: 20,
                            color: _recording ? Colors.white : GoYo.navy),
                      ),
                    )
                  else
                    GestureDetector(
                      onTap: _send,
                      child: Container(
                        width: 42,
                        height: 42,
                        decoration: const BoxDecoration(
                          color: GoYo.teal,
                          shape: BoxShape.circle,
                        ),
                        child: _sending
                            ? const Padding(
                                padding: EdgeInsets.all(11),
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: GoYo.navy))
                            : Icon(Icons.send_rounded,
                                size: 20, color: GoYo.navy),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Match profile — basic details + contributions + traveled places
// ═══════════════════════════════════════════════════════════════════════════
class _MatchProfilePage extends StatefulWidget {
  final String viewerEmail;
  final String otherEmail;

  const _MatchProfilePage(
      {required this.viewerEmail, required this.otherEmail});

  @override
  State<_MatchProfilePage> createState() => _MatchProfilePageState();
}

class _MatchProfilePageState extends State<_MatchProfilePage> {
  Map<String, dynamic>? _details;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/profile/${Uri.encodeComponent(widget.otherEmail)}/details'
          '?viewer=${Uri.encodeComponent(widget.viewerEmail)}'));
      if (!mounted) return;
      if (res.statusCode == 200) {
        setState(() {
          _details = Map<String, dynamic>.from(jsonDecode(res.body));
          _loading = false;
        });
      } else {
        String detail = 'Could not load profile (${res.statusCode}).';
        try {
          detail = jsonDecode(res.body)['detail'] ?? detail;
        } catch (_) {}
        setState(() {
          _error = detail;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Network error: $e';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.bg,
      appBar: AppBar(
        backgroundColor: GoYo.bg,
        elevation: 0,
        iconTheme: IconThemeData(color: GoYo.ink),
        title: Text('Traveller profile',
            style: TextStyle(
                fontSize: 16, fontWeight: FontWeight.w800, color: GoYo.ink)),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: GoYo.tealDark))
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(_error!,
                        textAlign: TextAlign.center,
                        style:
                            TextStyle(fontSize: 13, color: GoYo.textMuted)),
                  ),
                )
              : _body(),
    );
  }

  Widget _body() {
    final d = _details!;
    final images = Map<String, dynamic>.from(d['images'] ?? {});
    final main = images['main'] as String?;
    final dp = images['dp'] as String?;
    final interests = (d['interests'] as List? ?? []).cast<String>();
    final contributions = (d['contributions'] as List? ?? [])
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final traveled = (d['traveled_places'] as List? ?? []).cast<String>();

    return ListView(
      padding: const EdgeInsets.only(bottom: 40),
      children: [
        if (ApiConfig.mediaUrl(main) != null)
          ClipRRect(
            borderRadius:
                const BorderRadius.vertical(bottom: Radius.circular(24)),
            child: Image.network(ApiConfig.mediaUrl(main)!,
                height: 260,
                width: double.infinity,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => const SizedBox.shrink()),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          child: Row(
            children: [
              UserAvatar(
                path: dp,
                radius: 26,
                background: GoYo.bg,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${d['first_name'] ?? ''}, ${d['age'] ?? ''}',
                      style: GoogleFonts.inter(
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                          color: GoYo.ink),
                    ),
                    Text(
                      [
                        if (d['gender'] != null)
                          '${d['gender']}'.replaceRange(0, 1,
                              '${d['gender']}'[0].toUpperCase()),
                        if ((d['home_name'] ?? '').toString().isNotEmpty)
                          d['home_name'],
                      ].join(' · '),
                      style:
                          TextStyle(fontSize: 12.5, color: GoYo.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if ((d['bio'] ?? '').toString().isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: Text(d['bio'],
                style:
                    TextStyle(fontSize: 13.5, color: GoYo.ink, height: 1.4)),
          ),
        _buildAboutMeDetails(d),
        if (interests.isNotEmpty) ...[
          _sectionTitle('Interests'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: interests
                  .map((i) => Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 11, vertical: 6),
                        decoration: BoxDecoration(
                          color: GoYo.teal.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(i,
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: GoYo.ink)),
                      ))
                  .toList(),
            ),
          ),
        ],
        // Contributions: only shown when they actually added images/places.
        if (contributions.isNotEmpty) ...[
          _sectionTitle(
              'Contributions · ${d['contribution_count'] ?? contributions.length}'),
          SizedBox(
            height: 130,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: contributions.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (_, i) {
                final c = contributions[i];
                final img = c['image_url'] as String?;
                return SizedBox(
                  width: 120,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: ApiConfig.mediaUrl(img) != null
                              ? Image.network(ApiConfig.mediaUrl(img)!,
                                  width: 120,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => Container(
                                      color: GoYo.bg,
                                      child: Icon(Icons.landscape_rounded,
                                          color: GoYo.textMuted)))
                              : Container(
                                  color: GoYo.bg,
                                  child: Center(
                                      child: Icon(Icons.landscape_rounded,
                                          color: GoYo.textMuted))),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(c['place_name'] ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: GoYo.ink)),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
        if (traveled.isNotEmpty) ...[
          _sectionTitle('Places travelled'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: traveled
                  .map((t) => Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 11, vertical: 6),
                        decoration: BoxDecoration(
                          color: GoYo.card,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: GoYo.line),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.where_to_vote_rounded,
                                size: 13, color: GoYo.tealDark),
                            const SizedBox(width: 5),
                            Text(t,
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: GoYo.ink)),
                          ],
                        ),
                      ))
                  .toList(),
            ),
          ),
        ],
        if ((d['member_since'] ?? '').toString().isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Text('GoYo member since ${d['member_since']}',
                style: TextStyle(fontSize: 11, color: GoYo.textMuted)),
          ),
      ],
    );
  }

  Widget _buildAboutMeDetails(Map<String, dynamic> d) {
    final jobTitle = d['job_title']?.toString();
    final work = d['work']?.toString();
    String? jobWork;
    if (jobTitle != null && jobTitle.isNotEmpty && work != null && work.isNotEmpty) {
      jobWork = "$jobTitle at $work";
    } else if (jobTitle != null && jobTitle.isNotEmpty) {
      jobWork = jobTitle;
    } else if (work != null && work.isNotEmpty) {
      jobWork = work;
    }

    final education = d['education']?.toString();
    final ethnicity = d['ethnicity']?.toString();
    final diet = d['diet']?.toString();
    final languages = d['languages'] as List?;
    final drinking = d['drinking']?.toString();
    final smoking = d['smoking']?.toString();
    final drugs = d['drugs']?.toString();

    final List<Widget> details = [];

    void addDetail(IconData icon, String label, String value) {
      if (value.isNotEmpty && value != 'Prefer not to say') {
        details.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Icon(icon, size: 16, color: GoYo.tealDark),
                const SizedBox(width: 10),
                Text(
                  "$label: ",
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: GoYo.textMuted,
                  ),
                ),
                Expanded(
                  child: Text(
                    value,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: GoYo.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }
    }

    if (jobWork != null && jobWork.isNotEmpty) {
      addDetail(Icons.work_rounded, 'Work', jobWork);
    }
    if (education != null && education.isNotEmpty) {
      addDetail(Icons.school_rounded, 'Education', education);
    }
    if (ethnicity != null && ethnicity.isNotEmpty) {
      addDetail(Icons.people_rounded, 'Ethnicity', ethnicity);
    }
    if (diet != null && diet.isNotEmpty) {
      addDetail(Icons.restaurant_rounded, 'Diet', diet);
    }
    if (languages != null && languages.isNotEmpty) {
      addDetail(Icons.translate_rounded, 'Languages', languages.join(', '));
    }
    if (drinking != null && drinking.isNotEmpty) {
      addDetail(Icons.local_bar_rounded, 'Drinking', drinking);
    }
    if (smoking != null && smoking.isNotEmpty) {
      addDetail(Icons.smoking_rooms_rounded, 'Smoking', smoking);
    }
    if (drugs != null && drugs.isNotEmpty) {
      addDetail(Icons.warning_rounded, 'Drugs', drugs);
    }

    if (details.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle('About me'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: GoYo.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: GoYo.line),
            ),
            child: Column(
              children: details,
            ),
          ),
        ),
      ],
    );
  }

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
        child: Text(text,
            style: GoogleFonts.inter(
                fontSize: 14.5, fontWeight: FontWeight.w800, color: GoYo.ink)),
      );
}
