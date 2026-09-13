import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'services/secure_http.dart' as http;

/// The people this traveller has blocked, with a way to undo it.
///
/// Blocking is deliberately easy to do and slightly harder to reverse, but it
/// must be reversible — a block you can never lift is a trap, and the confirm
/// dialogs promise this screen exists.
///
/// Only shows blocks YOU made. Who has blocked you is never revealed: telling
/// someone they've been blocked invites exactly the retaliation the block was
/// meant to end.
class BlockedTravellersPage extends StatefulWidget {
  const BlockedTravellersPage({super.key});

  @override
  State<BlockedTravellersPage> createState() => _BlockedTravellersPageState();
}

class _BlockedTravellersPageState extends State<BlockedTravellersPage> {
  List<Map<String, dynamic>> _blocked = [];
  bool _loading = true;
  /// The list being empty and the list being unknown look identical on
  /// screen unless something separates them. This does.
  bool _loadFailed = false;
  String _email = '';
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _email = prefs.getString('user_email') ?? '';
    if (_email.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/blocks/${Uri.encodeComponent(_email)}'));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final list = (data['blocked'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        if (mounted) {
          setState(() {
            _blocked = list;
            _loadFailed = false;
          });
        }
      } else if (mounted) {
        setState(() => _loadFailed = true);
      }
    } catch (_) {
      // The comment here used to say "leave the list empty rather than
      // inventing state" -- but an empty list IS invented state on this
      // screen. It renders "You haven't blocked anyone", which is a false
      // all-clear about the people a traveller blocked for their own safety.
      if (mounted) setState(() => _loadFailed = true);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _unblock(Map<String, dynamic> person) async {
    // Unblock by the privacy-safe handle the list carries, NOT an email: the
    // blocked-list endpoint returns `id` and no address, so the old
    // `blocked_email` was always empty and the server rejected it with 400.
    final id = (person['id'] ?? '').toString();
    final name = (person['display_name'] ?? id).toString();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: GoYo.card,
        title: Text('Unblock $name?',
            style: GoYoType.heading),
        content: Text(
          'You may start seeing each other in Discover again. Your old '
          'conversation is not restored.',
          style: TextStyle(fontSize: 13.5, color: GoYo.textMuted, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: GoYo.textMuted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Unblock',
                style: TextStyle(
                    color: GoYo.accent, fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _busy.add(id));
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/unblock'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'blocker_email': _email, 'blocked_id': id}),
      );
      if (!mounted) return;
      if (res.statusCode == 200) {
        setState(() => _blocked.removeWhere((b) => b['id'] == id));
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$name unblocked.')));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not unblock — try again.')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not reach GoYo — check your connection.')));
      }
    } finally {
      if (mounted) setState(() => _busy.remove(id));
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
        title: Text('Blocked travellers',
            style: GoYoType.heading),
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: GoYo.accent))
          : _blocked.isEmpty
              ? (_loadFailed ? _failed() : _empty())
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  itemCount: _blocked.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (_, i) => _row(_blocked[i]),
                ),
    );
  }

  /// Never an empty state: on a safety screen, "you blocked nobody" has to be
  /// something the server said, not something we failed to ask.
  Widget _failed() => Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.cloud_off_rounded, size: 44, color: GoYo.textMuted),
              const SizedBox(height: 14),
              Text("Couldn't load your block list", style: GoYoType.strong),
              const SizedBox(height: 6),
              Text(
                'This is not a sign that it is empty — GoYo simply could not '
                'reach the server. Check your connection and try again.',
                textAlign: TextAlign.center,
                style: GoYoType.subtle,
              ),
              const SizedBox(height: 18),
              FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: GoYo.ctaFill, foregroundColor: GoYo.onCta),
                onPressed: () {
                  setState(() => _loading = true);
                  _load();
                },
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      );

  Widget _empty() => Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.block_rounded, size: 44, color: GoYo.line),
              const SizedBox(height: 14),
              Text("You haven't blocked anyone",
                  style: GoYoType.strong),
              const SizedBox(height: 6),
              Text(
                'Blocking someone in Connect removes them from your Discover '
                'deck and your chats, for both of you.',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 13, color: GoYo.textMuted, height: 1.45),
              ),
            ],
          ),
        ),
      );

  Widget _row(Map<String, dynamic> p) {
    final id = (p['id'] ?? '').toString();
    final name = (p['display_name'] ?? id).toString();
    final img = (p['image'] ?? '').toString();
    final busy = _busy.contains(id);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(GoYoRadius.control),
        border: Border.all(color: GoYo.line),
        boxShadow: GoYo.softShadow,
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 21,
            backgroundColor: GoYo.bg,
            backgroundImage: img.isNotEmpty
                ? NetworkImage(
                    img.startsWith('http') ? img : '${ApiConfig.baseUrl}$img')
                : null,
            child: img.isEmpty
                ? Icon(Icons.person_rounded, size: 20, color: GoYo.textMuted)
                : null,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoYoType.strong),
          ),
          busy
              ? SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: GoYo.accent))
              : TextButton(
                  onPressed: () => _unblock(p),
                  child: Text('Unblock',
                      style: GoYoType.strongSmall.copyWith(color: GoYo.accent)),
                ),
        ],
      ),
    );
  }
}
