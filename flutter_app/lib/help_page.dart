import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'services/auth_service.dart';
import 'services/secure_http.dart' as http;

/// Answers first, a person second.
///
/// Most questions this app will get are the same handful, and an answer the
/// traveller can read immediately beats one they wait a day for. So the FAQ
/// leads and the conversation sits underneath it — reached by anyone the
/// answers did not help, rather than being the only route.
class HelpPage extends StatefulWidget {
  const HelpPage({super.key});

  @override
  State<HelpPage> createState() => _HelpPageState();
}

class _Faq {
  final String q;
  final String a;
  const _Faq(this.q, this.a);
}

/// Written from how the app actually behaves — the 150 m ring, the 18+ gate,
/// the 30-day restore window — so the answers stay true rather than generic.
const List<_Faq> _faqs = [
  _Faq(
    'How do I check in to a place?',
    'Open the spot from the map or your trip, then slide to complete. You '
        'need to be within about 150 metres of it (200 m for large places '
        'like beaches and mountains), and GoYo checks your location to '
        'confirm you are really there.',
  ),
  _Faq(
    'It says I am too far away, but I am standing there',
    'Your phone may still be settling on a position, especially indoors or '
        'among tall buildings. Step outside if you can, wait a few seconds '
        'and try again. GoYo will not accept a weak location fix, because '
        'that is what stops people checking in from their sofa.',
  ),
  _Faq(
    'Can I use GoYo without signal?',
    'Yes. Download an area first from the map controls and the map, the '
        'spots and route-finding all keep working offline. Check-ins you make '
        'out of range are saved on your phone and sent the moment you are '
        'back online — you do not have to do anything.',
  ),
  _Faq(
    'What are XP, levels and GoYo Coins?',
    'They are in-app rewards for actually visiting places. They have no cash '
        'value and cannot be bought, sold or exchanged for money.',
  ),
  _Faq(
    'Why can I only sign in with Google or Apple?',
    'So there is no GoYo password to be guessed, reused or leaked. Your '
        'provider handles the sign-in and we never see your password.',
  ),
  _Faq(
    'Who can see my Connect profile?',
    'Only other travellers using Connect, and only while "Show me in '
        'Discover" is on — turn it off in your Connect profile and you stop '
        'appearing straight away. Your location is shown as a town or city, '
        'never a precise position. Connect is for adults only, 18 and over.',
  ),
  _Faq(
    'How do I report or block someone?',
    'On a traveller card or in a chat, use the flag icon to report and the '
        'block option to stop seeing each other entirely. Blocking works both '
        'ways, so they cannot see or message you either. In Offline Nearby, '
        'long-press a message or a person to do the same.',
  ),
  _Faq(
    'A place is wrong, or missing',
    'Add a missing spot from the map — it appears for everyone once we have '
        'checked it. If something is wrong with an existing place, message us '
        'below and say which one.',
  ),
  _Faq(
    'How do I delete my account?',
    'Profile → Account settings → Login and security → Delete account. You '
        'can undo it by signing back in within 30 days; after that your '
        'personal data is permanently erased.',
  ),
  _Faq(
    'Why does GoYo want my location?',
    'To confirm check-ins, to show what is near you, and to place you on the '
        'map. You can refuse it and still browse, plan trips and use most of '
        'the app.',
  ),
];

class _Msg {
  final String sender; // "user" | "support"
  final String text;
  final String at;
  const _Msg(this.sender, this.text, this.at);
}

class _HelpPageState extends State<HelpPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  String _email = '';
  List<_Msg> _messages = [];
  bool _loading = true;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email') ?? '';
    if (email.isEmpty) {
      // Signed out: the FAQ still works, the conversation cannot.
      if (mounted) setState(() { _loading = false; _email = ''; });
      return;
    }
    try {
      final res = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/support/messages/'
            '${Uri.encodeComponent(email)}'),
        headers: await AuthService.authHeaders(),
      ).timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (res.statusCode == 200) {
        final list = (jsonDecode(res.body)['messages'] as List)
            .map((m) => _Msg((m['sender'] ?? '').toString(),
                (m['text'] ?? '').toString(), (m['created_at'] ?? '').toString()))
            .toList();
        setState(() { _email = email; _messages = list; _loading = false; });
      } else {
        setState(() { _email = email; _loading = false; });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _email = email;
          _loading = false;
          _error = "Couldn't load your messages. Check your connection.";
        });
      }
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() { _sending = true; _error = null; });
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/support/messages'),
        headers: {
          'Content-Type': 'application/json',
          ...await AuthService.authHeaders(),
        },
        body: jsonEncode({'email': _email, 'text': text}),
      ).timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (res.statusCode == 200) {
        _input.clear();
        setState(() {
          _messages = [
            ..._messages,
            _Msg('user', text, DateTime.now().toIso8601String()),
          ];
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scroll.hasClients) {
            _scroll.animateTo(_scroll.position.maxScrollExtent,
                duration: GoYoMotion.quick,
                curve: Curves.easeOut);
          }
        });
      } else {
        setState(() => _error = "Couldn't send that. Please try again.");
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'No connection. Please try again.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.bg,
      appBar: AppBar(
        backgroundColor: GoYo.card,
        title: Text('Get help',
            style: GoogleFonts.inter(
                fontWeight: FontWeight.w800, color: GoYo.ink)),
        iconTheme: IconThemeData(color: GoYo.ink),
      ),
      body: ListView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Text('Common questions',
              style: GoogleFonts.inter(
                  fontSize: 15, fontWeight: FontWeight.w800, color: GoYo.ink)),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: GoYo.card,
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              border: Border.all(color: GoYo.line),
            ),
            child: Theme(
              data: Theme.of(context)
                  .copyWith(dividerColor: Colors.transparent),
              child: Column(
                children: [
                  for (var i = 0; i < _faqs.length; i++) ...[
                    if (i > 0) Divider(height: 1, color: GoYo.line),
                    ExpansionTile(
                      title: Text(_faqs[i].q,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: GoYo.ink)),
                      childrenPadding:
                          const EdgeInsets.fromLTRB(16, 0, 16, 14),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_faqs[i].a,
                            style: TextStyle(
                                fontSize: 13.5,
                                height: 1.5,
                                color: GoYo.textMuted)),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          Text('Still stuck? Ask us',
              style: GoogleFonts.inter(
                  fontSize: 15, fontWeight: FontWeight.w800, color: GoYo.ink)),
          const SizedBox(height: 4),
          Text(
            _email.isEmpty
                ? 'Sign in to send us a message, or email $kSupportEmail.'
                : "We usually reply within a day. Your replies appear here.",
            style: TextStyle(fontSize: 12.5, color: GoYo.textMuted),
          ),
          const SizedBox(height: 10),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(
                  child: CircularProgressIndicator(color: GoYo.tealDark)),
            )
          else ...[
            if (_messages.isEmpty && _email.isNotEmpty)
              _bubbleShell(
                child: Text(
                  'No messages yet. Tell us what went wrong and include the '
                  'spot or screen it happened on — it helps us answer '
                  'properly first time.',
                  style: TextStyle(fontSize: 13, color: GoYo.textMuted),
                ),
              ),
            for (final m in _messages) _bubble(m),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!,
                  style: TextStyle(fontSize: 12.5, color: GoYo.danger)),
            ],
            const SizedBox(height: 12),
            if (_email.isNotEmpty) _composer(),
          ],
        ],
      ),
    );
  }

  Widget _bubbleShell({required Widget child}) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          border: Border.all(color: GoYo.line),
        ),
        child: child,
      );

  Widget _bubble(_Msg m) {
    final mine = m.sender == 'user';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints:
            BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
        decoration: BoxDecoration(
          color: mine ? GoYo.teal : GoYo.card,
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          border: mine ? null : Border.all(color: GoYo.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!mine)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text('GoYo support',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: GoYo.tealDark)),
              ),
            Text(m.text,
                style: TextStyle(
                    fontSize: 14, color: mine ? GoYo.navy : GoYo.ink)),
          ],
        ),
      ),
    );
  }

  Widget _composer() => Row(
        children: [
          Expanded(
            child: TextField(
              controller: _input,
              style: TextStyle(color: GoYo.ink),
              minLines: 1,
              maxLines: 5,
              maxLength: 2000,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                hintText: 'Describe the problem…',
                hintStyle: TextStyle(color: GoYo.textMuted),
                counterText: '',
                filled: true,
                fillColor: GoYo.card,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(GoYoRadius.card),
                  borderSide: BorderSide.none,
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              ),
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: _sending ? null : _send,
            child: Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: _sending ? GoYo.line : GoYo.teal,
                shape: BoxShape.circle,
              ),
              child: _sending
                  ? const Padding(
                      padding: EdgeInsets.all(13),
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: GoYo.navy))
                  : const Icon(Icons.send_rounded, color: GoYo.navy, size: 20),
            ),
          ),
        ],
      );
}

const String kSupportEmail = 'support@goyonders.com';
