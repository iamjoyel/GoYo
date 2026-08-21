import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'connect_page.dart' show ProfileCard;
import 'services/auth_service.dart';
import 'services/connect_service.dart';
import 'services/secure_http.dart' as http;

/// Find a traveller by username.
///
/// Search only reaches people who are already discoverable, so it cannot be
/// used to look up someone who has switched themselves off — and blocks apply
/// in both directions, exactly as they do in Discover. Without those two
/// rules, search would quietly undo every privacy control in Connect.
class ConnectSearchPage extends StatefulWidget {
  final String email;
  const ConnectSearchPage({super.key, required this.email});

  @override
  State<ConnectSearchPage> createState() => _ConnectSearchPageState();
}

class _ConnectSearchPageState extends State<ConnectSearchPage> {
  final _controller = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>> _results = const [];
  bool _searching = false;
  String? _message;
  /// Emails with a like in flight, and ones already sent this session.
  final Set<String> _connecting = {};
  final Set<String> _connected = {};

  /// When the current results were rendered — the basis for dwell_ms.
  ///
  /// For search the meaningful measure is how long the person looked before
  /// connecting, so the clock restarts with each new result set and again
  /// whenever a profile is opened.
  DateTime _shownAt = DateTime.now();

  int _dwellMs() =>
      DateTime.now().difference(_shownAt).inMilliseconds.clamp(0, 120000);

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    // Typing a name fires a request per keystroke otherwise; the server does a
    // full scan per search, so it is worth waiting for a pause.
    _debounce?.cancel();
    final term = value.trim();
    if (term.length < 2) {
      setState(() {
        _results = const [];
        _message = term.isEmpty ? null : 'Keep typing…';
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(term));
  }

  Future<void> _search(String term) async {
    setState(() {
      _searching = true;
      _message = null;
    });
    try {
      final res = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/search'
            '?email=${Uri.encodeComponent(widget.email)}'
            '&q=${Uri.encodeComponent(term)}'),
        headers: await AuthService.authHeaders(),
      ).timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final list =
            (data['profiles'] as List).cast<Map<String, dynamic>>();
        setState(() {
          _shownAt = DateTime.now();
          _results = list;
          _message = list.isEmpty
              ? 'No traveller found with that username.'
              : null;
        });
      } else {
        setState(() {
          _results = const [];
          _message = "Couldn't search just now. Please try again.";
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _results = const [];
          _message = 'No connection. Please try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.bg,
      appBar: AppBar(
        backgroundColor: GoYo.card,
        iconTheme: IconThemeData(color: GoYo.ink),
        title: Text('Find travellers',
            style: GoogleFonts.inter(
                fontWeight: FontWeight.w800, color: GoYo.ink)),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _controller,
              autofocus: true,
              onChanged: _onChanged,
              textInputAction: TextInputAction.search,
              onSubmitted: (v) {
                final t = v.trim();
                if (t.length >= 2) _search(t);
              },
              style: TextStyle(color: GoYo.ink),
              decoration: InputDecoration(
                hintText: 'Search by username',
                hintStyle: TextStyle(color: GoYo.textMuted),
                prefixIcon: Icon(Icons.search_rounded, color: GoYo.textMuted),
                suffixIcon: _searching
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: GoYo.tealDark),
                        ),
                      )
                    : (_controller.text.isEmpty
                        ? null
                        : IconButton(
                            icon: Icon(Icons.close_rounded,
                                color: GoYo.textMuted),
                            onPressed: () {
                              _controller.clear();
                              _onChanged('');
                            },
                          )),
                filled: true,
                fillColor: GoYo.card,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(GoYoRadius.card),
                  borderSide: BorderSide.none,
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'You can only find travellers who are visible in Discover.',
                style: TextStyle(fontSize: 11.5, color: GoYo.textMuted),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _message != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Text(_message!,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: GoYo.textMuted,
                              fontWeight: FontWeight.w600)),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    itemCount: _results.length,
                    itemBuilder: (_, i) => _resultTile(_results[i]),
                  ),
          ),
        ],
      ),
    );
  }

  /// Send a like without leaving the results.
  ///
  /// The button is optimistic about the *request* but never about the
  /// outcome: it says "Request sent" for a one-way like and only claims a
  /// match when the server says it was mutual.
  Future<void> _connect(Map<String, dynamic> p) async {
    final target = (p['id'] ?? '').toString();
    if (target.isEmpty || _connecting.contains(target)) return;
    setState(() => _connecting.add(target));
    final result = await ConnectService.like(widget.email, target,
        source: 'search', dwellMs: _dwellMs());
    if (!mounted) return;
    final limited = result != null && result['limited'] == true;
    setState(() {
      _connecting.remove(target);
      // A refused request was never sent, so it must not look sent.
      if (result != null && !limited) _connected.add(target);
    });
    final name = (p['display_name'] ?? 'They').toString();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
        result == null
            ? "Couldn't send that. Please try again."
            : limited
                ? result['detail'].toString()
                : result['matched'] == true
                    ? "You're connected with $name — say hello from Chats."
                    : 'Request sent. You will match if $name connects back.',
      ),
    ));
  }

  /// The same card Discover shows. Deliberately not the matched-profile view:
  /// that one needs a match and returns 403 for a stranger, which is exactly
  /// who a search result is.
  void _openProfile(Map<String, dynamic> p) {
    _shownAt = DateTime.now();
    final target = (p['id'] ?? '').toString();
    final connected = _connected.contains(target) || p['already_swiped'] == true;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: GoYo.bg,
          appBar: AppBar(
            backgroundColor: GoYo.card,
            iconTheme: IconThemeData(color: GoYo.ink),
            title: Text((p['display_name'] ?? 'Traveller').toString(),
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.w800, color: GoYo.ink)),
          ),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                children: [
                  Expanded(child: ProfileCard(profile: p, onReport: null)),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: connected
                          ? null
                          : () {
                              Navigator.pop(context);
                              _connect(p);
                            },
                      icon: const Icon(Icons.favorite_rounded, size: 18),
                      label: Text(connected ? 'Request sent' : 'Connect'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: GoYo.teal,
                        foregroundColor: GoYo.navy,
                        disabledBackgroundColor: GoYo.line,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(GoYoRadius.control)),
                      ),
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

  Widget _resultTile(Map<String, dynamic> p) {
    final username = (p['user_name'] ?? '').toString();
    final display = (p['display_name'] ?? '').toString();
    final img = ((p['images'] ?? {})['main'] ?? (p['images'] ?? {})['dp'])
        ?.toString();
    final age = p['age'];
    final home = (p['home_name'] ?? '').toString();
    final target = (p['id'] ?? '').toString();
    final busy = _connecting.contains(target);
    // "already_swiped" covers a like sent in a previous session; _connected
    // covers one sent in this one.
    final done = _connected.contains(target) || p['already_swiped'] == true;

    return GestureDetector(
      onTap: () => _openProfile(p),
      child: Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(GoYoRadius.control),
        border: Border.all(color: GoYo.line),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 24,
            backgroundColor: GoYo.teal.withValues(alpha: 0.15),
            backgroundImage: (img != null && img.isNotEmpty)
                ? NetworkImage(img.startsWith('http')
                    ? img
                    : '${ApiConfig.baseUrl}$img')
                : null,
            child: (img == null || img.isEmpty)
                ? Text(
                    display.isNotEmpty ? display[0].toUpperCase() : '?',
                    style: TextStyle(
                        fontWeight: FontWeight.w800, color: GoYo.tealDark),
                  )
                : null,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(display.isNotEmpty ? display : username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: GoYo.ink)),
                if (username.isNotEmpty)
                  Text('@$username',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5, color: GoYo.tealDark)),
                const SizedBox(height: 2),
                Text(
                  [
                    if (age != null) '$age',
                    if (home.isNotEmpty) home,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: GoYo.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // Connect without opening the profile first — the point of search is
          // that you already know who you are looking for.
          SizedBox(
            height: 34,
            child: ElevatedButton(
              onPressed: (busy || done) ? null : () => _connect(p),
              style: ElevatedButton.styleFrom(
                backgroundColor: GoYo.teal,
                foregroundColor: GoYo.navy,
                disabledBackgroundColor: GoYo.line,
                disabledForegroundColor: GoYo.textMuted,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(GoYoRadius.chip)),
                textStyle: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w800),
              ),
              child: busy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: GoYo.navy))
                  : Text(done ? 'Sent' : 'Connect'),
            ),
          ),
        ],
      ),
      ),
    );
  }
}
