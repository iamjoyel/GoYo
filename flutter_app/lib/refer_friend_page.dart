import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'widgets/soft.dart';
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
        if (mounted) setState(() => _loading = false);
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
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(GoYoSpace.xl),
          children: [
            const SoftPageHeader(title: 'Refer a friend'),
            const SizedBox(height: GoYoSpace.xxl),
            if (_loading)
              Padding(
                padding: const EdgeInsets.all(40),
                child: Center(
                    child: CircularProgressIndicator(color: GoYo.accent)),
              )
            else if (_code.isEmpty)
              const SoftNotice.info(
                icon: Icons.card_giftcard_rounded,
                message: 'Sign in to get your referral code.',
              )
            else ...[
              // Hero: the promise (messaging only — no balances anywhere).
              SoftSurface(
                padding: const EdgeInsets.all(22),
                child: Column(
                  children: [
                    const SoftIconTile(
                      icon: Icons.card_giftcard_rounded,
                      size: 64,
                      iconSize: GoYoIconSize.display,
                    ),
                    const SizedBox(height: GoYoSpace.md),
                    Text(
                      'Invite friends, earn rewards',
                      style: GoYoType.heading,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Earn $_rewardCoins GoYo coins for every friend who '
                      'creates an account with your code or link.',
                      textAlign: TextAlign.center,
                      style: GoYoType.subtle.copyWith(height: 1.4),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: GoYoSpace.lg),
              // The code itself.
              SoftSurface(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('YOUR CODE', style: GoYoType.label),
                    const SizedBox(height: GoYoSpace.sm),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _code,
                            style: GoYoType.display.copyWith(color: GoYo.accent),
                          ),
                        ),
                        SoftButton.primary(
                          label: 'Copy',
                          icon: Icons.copy_rounded,
                          compact: true,
                          onPressed: () => _copy(_code, 'Code'),
                        ),
                      ],
                    ),
                    const SizedBox(height: GoYoSpace.md),
                    Container(
                        height: 1,
                        color: GoYo.lineStrong.withValues(alpha: 0.22)),
                    const SizedBox(height: GoYoSpace.sm),
                    Row(
                      children: [
                        Icon(Icons.link_rounded,
                            size: GoYoIconSize.small, color: GoYo.textMuted),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _shareLink,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoYoType.caption,
                          ),
                        ),
                        SoftButton.tertiary(
                          label: 'Copy invite',
                          compact: true,
                          onPressed: () => _copy(_shareText, 'Invite'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: GoYoSpace.lg),
              // Social proof + how it works.
              SoftSurface(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.people_alt_rounded,
                            size: GoYoIconSize.regular, color: GoYo.accent),
                        const SizedBox(width: GoYoSpace.sm),
                        Expanded(
                          child: Text(
                            _friendsJoined == 0
                                ? 'No friends joined yet — be the first to share!'
                                : '$_friendsJoined friend${_friendsJoined == 1 ? '' : 's'} joined with your code',
                            style: GoYoType.strongSmall,
                          ),
                        ),
                      ],
                    ),
                    // Who actually joined. Usernames only — inviting someone
                    // does not entitle you to their email address.
                    if (_friends.isNotEmpty) ...[
                      const SizedBox(height: GoYoSpace.md),
                      Container(
                          height: 1,
                          color: GoYo.lineStrong.withValues(alpha: 0.22)),
                      const SizedBox(height: GoYoSpace.sm),
                      for (final f in _friends) _friendRow(f),
                    ],
                    const SizedBox(height: GoYoSpace.md),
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
      padding: const EdgeInsets.only(bottom: GoYoSpace.sm),
      child: Row(
        children: [
          CircleAvatar(
            radius: 15,
            backgroundColor: GoYo.surfaceInset,
            child: Text(
              name.isNotEmpty ? name[0].toUpperCase() : '?',
              style: GoYoType.strongSmall.copyWith(color: GoYo.accent),
            ),
          ),
          const SizedBox(width: GoYoSpace.md),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoYoType.strongSmall.copyWith(
                // A friend who has since left is greyed rather than removed,
                // so the list still matches the count above it.
                color: active ? GoYo.ink : GoYo.textMuted,
              ),
            ),
          ),
          Text(joined, style: GoYoType.caption),
        ],
      ),
    );
  }

  Widget _step(String n, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: GoYoSpace.sm),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            height: 24,
            child: SoftSurface(
              depth: GoYoDepth.inset,
              lite: true,
              radius: GoYoRadius.pill,
              child: Center(
                child: Text(n,
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                        color: GoYo.accent)),
              ),
            ),
          ),
          const SizedBox(width: GoYoSpace.md),
          Expanded(
            child: Text(text, style: GoYoType.subtle),
          ),
        ],
      ),
    );
  }
}
