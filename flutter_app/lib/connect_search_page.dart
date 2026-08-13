import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'services/auth_service.dart';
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
                  borderRadius: BorderRadius.circular(22),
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

  Widget _resultTile(Map<String, dynamic> p) {
    final username = (p['user_name'] ?? '').toString();
    final display = (p['display_name'] ?? '').toString();
    final img = ((p['images'] ?? {})['main'] ?? (p['images'] ?? {})['dp'])
        ?.toString();
    final age = p['age'];
    final home = (p['home_name'] ?? '').toString();
    final already = p['already_swiped'] == true;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(14),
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
          if (already)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text('Already\nswiped',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 10.5, color: GoYo.textMuted)),
            ),
        ],
      ),
    );
  }
}
