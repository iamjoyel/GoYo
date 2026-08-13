import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'services/secure_http.dart' as http;

/// Refer a friend: shows the user's shareable GOYO- code and invite link.
/// Rewards are handled entirely server-side (coins stay hidden in-app);
/// this page only ever shows the marketing promise, never a balance.
class ReferFriendPage extends StatefulWidget {
  const ReferFriendPage({super.key});

  @override
  State<ReferFriendPage> createState() => _ReferFriendPageState();
}

class _ReferFriendPageState extends State<ReferFriendPage> {
  bool _loading = true;
  String _code = '';
  String _shareText = '';
  String _shareLink = '';
  int _friendsJoined = 0;
  int _rewardCoins = 20;
  /// {user_name, joined, active} for everyone who signed up on this code.
  List<Map<String, dynamic>> _friends = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email') ?? '';
      if (email.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/app/users/${Uri.encodeComponent(email)}/referral'));
      if (res.statusCode == 200 && mounted) {
        final data = jsonDecode(res.body);
        setState(() {
          _code = (data['code'] ?? '').toString();
          _shareText = (data['share_text'] ?? '').toString();
          _shareLink = (data['share_link'] ?? '').toString();
          _friendsJoined = (data['friends_joined'] ?? 0) as int;
          _friends = ((data['friends'] ?? []) as List)
              .cast<Map<String, dynamic>>();
          _rewardCoins = (data['reward_coins'] ?? 20) as int;
          _loading = false;
        });
      } else if (mounted) {
        setState(() => _loading = false);
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _copy(String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$label copied — share it anywhere!')));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.bg,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              children: [
                GestureDetector(
                  onTap: () => Navigator.pop(context),
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: GoYo.card,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: GoYo.line),
                    ),
                    child:
                        Icon(Icons.arrow_back_rounded, color: GoYo.ink, size: 20),
                  ),
                ),
                const SizedBox(width: 14),
                Text(
                  'Refer a friend',
                  style: GoogleFonts.inter(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: GoYo.ink,
                    letterSpacing: -0.4,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(40),
                child: Center(
                    child: CircularProgressIndicator(color: GoYo.tealDark)),
              )
            else if (_code.isEmpty)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: GoYo.card,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: GoYo.line),
                ),
                child: Text(
                  'Sign in to get your referral code.',
                  style: TextStyle(color: GoYo.textMuted),
                ),
              )
            else ...[
              // Hero: the promise (messaging only — no balances anywhere).
              Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      GoYo.teal.withValues(alpha: 0.22),
                      GoYo.tealDark.withValues(alpha: 0.10),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: GoYo.teal.withValues(alpha: 0.4)),
                ),
                child: Column(
                  children: [
                    const Icon(Icons.card_giftcard_rounded,
                        size: 40, color: GoYo.tealDark),
                    const SizedBox(height: 10),
                    Text(
                      'Invite friends, earn rewards',
                      style: GoogleFonts.inter(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: GoYo.ink,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Earn $_rewardCoins GoYo coins for every friend who '
                      'creates an account with your code or link.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 13, color: GoYo.textMuted, height: 1.4),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              // The code itself.
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: GoYo.card,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: GoYo.line),
                  boxShadow: GoYo.softShadow,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('YOUR CODE',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.2,
                            color: GoYo.textMuted)),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _code,
                            style: GoogleFonts.inter(
                              fontSize: 26,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 2,
                              color: GoYo.tealDark,
                            ),
                          ),
                        ),
                        FilledButton.icon(
                          onPressed: () => _copy(_code, 'Code'),
                          style: FilledButton.styleFrom(
                            backgroundColor: GoYo.dark ? GoYo.teal : GoYo.navy,
                            foregroundColor:
                                GoYo.dark ? GoYo.navy : Colors.white,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 10),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          icon: const Icon(Icons.copy_rounded, size: 16),
                          label: const Text('Copy',
                              style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Container(height: 1, color: GoYo.line),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(Icons.link_rounded,
                            size: 16, color: GoYo.textMuted),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _shareLink,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                TextStyle(fontSize: 12.5, color: GoYo.textMuted),
                          ),
                        ),
                        TextButton(
                          onPressed: () => _copy(_shareText, 'Invite'),
                          child: const Text('Copy invite',
                              style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              // Social proof + how it works.
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: GoYo.card,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: GoYo.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.people_alt_rounded,
                            size: 18, color: GoYo.tealDark),
                        const SizedBox(width: 8),
                        Text(
                          _friendsJoined == 0
                              ? 'No friends joined yet — be the first to share!'
                              : '$_friendsJoined friend${_friendsJoined == 1 ? '' : 's'} joined with your code',
                          style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: GoYo.ink),
                        ),
                      ],
                    ),
                    // Who actually joined. Usernames only — inviting someone
                    // does not entitle you to their email address.
                    if (_friends.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Divider(height: 1, color: GoYo.line),
                      const SizedBox(height: 10),
                      for (final f in _friends) _friendRow(f),
                    ],
                    const SizedBox(height: 14),
                    _step('1', 'Share your code or invite link'),
                    _step('2', 'Your friend creates a GoYo account with it'),
                    _step('3', 'Your reward lands automatically'),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// One person who joined on this code.
  Widget _friendRow(Map<String, dynamic> f) {
    final name = (f['user_name'] ?? '').toString();
    final joined = (f['joined'] ?? '').toString();
    final active = f['active'] == true;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          CircleAvatar(
            radius: 15,
            backgroundColor: GoYo.teal.withValues(alpha: 0.15),
            child: Text(
              name.isNotEmpty ? name[0].toUpperCase() : '?',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: GoYo.tealDark),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                // A friend who has since left is greyed rather than removed,
                // so the list still matches the count above it.
                color: active ? GoYo.ink : GoYo.textMuted,
              ),
            ),
          ),
          Text(joined,
              style: TextStyle(fontSize: 11.5, color: GoYo.textMuted)),
        ],
      ),
    );
  }

  Widget _step(String n, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: GoYo.teal.withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(n,
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      color: GoYo.tealDark)),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: TextStyle(fontSize: 13, color: GoYo.textMuted)),
          ),
        ],
      ),
    );
  }
}
