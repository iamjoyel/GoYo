import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_theme.dart';
import 'nearby_broadcast_page.dart';
import 'nearby_chat_page.dart';
import 'services/mesh_blocks.dart';
import 'services/mesh_service.dart';
import 'widgets/mesh_moderation_sheet.dart';

/// Offline Nearby Chat (Phase 1a): a toggle that requests Bluetooth permission,
/// then makes this phone discoverable to — and discovers — other GoYo phones in
/// range, with no internet. Messaging lands in the next phase.
class NearbyMeshPage extends StatefulWidget {
  const NearbyMeshPage({super.key});

  @override
  State<NearbyMeshPage> createState() => _NearbyMeshPageState();
}

class _NearbyMeshPageState extends State<NearbyMeshPage> {
  final _mesh = MeshService.instance;
  final _nickCtrl = TextEditingController(text: 'GoYo traveller');
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _mesh.loadThreads(); // durable history — even before Bluetooth is on
    MeshBlocks.instance.load(); // so the Blocked section is right on first paint
    SharedPreferences.getInstance().then((p) {
      final n = p.getString('mesh_nickname');
      if (n != null && n.isNotEmpty && mounted) _nickCtrl.text = n;
    });
  }

  void _openThread(MeshThread t) {
    final chat = _mesh.startRoutedChat(t.nodeId);
    if (chat.name == 'Traveller') chat.name = t.name;
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => NearbyChatPage(chat: chat)));
  }

  @override
  void dispose() {
    _nickCtrl.dispose();
    super.dispose();
  }

  Future<void> _toggle(bool on) async {
    setState(() => _busy = true);
    if (on) {
      final nick = _nickCtrl.text.trim();
      (await SharedPreferences.getInstance()).setString('mesh_nickname', nick);
      await _mesh.enable(nick);
    } else {
      await _mesh.disable();
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _openChat(NearbyPeer peer) async {
    final chat = await _mesh.startChat(peer);
    if (chat != null && mounted) {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => NearbyChatPage(chat: chat)));
    }
  }

  void _openExistingChat(MeshChat chat) {
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => NearbyChatPage(chat: chat)));
  }

  void _openRouted(MeshPerson person) {
    final chat = _mesh.startRoutedChat(person.nodeId);
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => NearbyChatPage(chat: chat)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.bg,
      appBar: AppBar(
        backgroundColor: GoYo.card,
        title: const Text('Offline nearby'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // What this is.
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: GoYo.verdigris.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              border: Border.all(color: GoYo.verdigris.withValues(alpha: 0.3)),
            ),
            child: Row(
              children: [
                Icon(Icons.bluetooth_searching_rounded,
                    color: GoYo.verdigrisDeep, size: 26),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Find and (soon) message travellers physically near you over '
                    'Bluetooth — even with no internet or signal.',
                    style: TextStyle(fontSize: 13, color: GoYo.ink, height: 1.4),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Nickname others will see.
          Text('Nickname nearby people see',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: GoYo.ink)),
          const SizedBox(height: 6),
          TextField(
            controller: _nickCtrl,
            style: TextStyle(color: GoYo.ink, fontSize: 14),
            decoration: InputDecoration(
              filled: true,
              fillColor: GoYo.card,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(GoYoRadius.chip),
                borderSide: BorderSide.none,
              ),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
          ),
          const SizedBox(height: 16),

          // The toggle + status.
          ValueListenableBuilder<bool>(
            valueListenable: _mesh.enabled,
            builder: (_, enabled, _) => Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: GoYo.card,
                borderRadius: BorderRadius.circular(GoYoRadius.control),
                border: Border.all(color: GoYo.line),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Offline Nearby Chat',
                                style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                    color: GoYo.ink)),
                            const SizedBox(height: 2),
                            Text('Uses Bluetooth — asks permission when on',
                                style: TextStyle(
                                    fontSize: 12, color: GoYo.textMuted)),
                          ],
                        ),
                      ),
                      if (_busy)
                        const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: GoYo.verdigrisDeep))
                      else
                        Switch(
                          value: enabled,
                          activeThumbColor: GoYo.verdigris,
                          onChanged: _toggle,
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ValueListenableBuilder<String>(
                    valueListenable: _mesh.status,
                    builder: (_, status, _) => Align(
                      alignment: Alignment.centerLeft,
                      child: Row(
                        children: [
                          Icon(
                            enabled
                                ? Icons.check_circle_rounded
                                : Icons.circle_outlined,
                            size: 14,
                            color: enabled ? GoYo.verdigrisDeep : GoYo.textMuted,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(status,
                                style: TextStyle(
                                    fontSize: 12.5,
                                    color: GoYo.textMuted,
                                    fontWeight: FontWeight.w600)),
                          ),
                          if (status.contains('Settings'))
                            TextButton(
                              onPressed: _mesh.openSettings,
                              child: const Text('Open settings'),
                            ),
                        ],
                      ),
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: _mesh.powerSaver,
                    builder: (_, saver, _) {
                      if (!saver) return const SizedBox.shrink();
                      return Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.only(top: 8),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: GoYo.brass.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(GoYoRadius.card),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.battery_saver_rounded,
                                  size: 14, color: GoYo.brass),
                              const SizedBox(width: 6),
                              Text('Battery saver — scanning less to save power',
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      color: GoYo.brass,
                                      fontWeight: FontWeight.w700)),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Nearby Broadcast — flood a message to everyone in the mesh.
          GestureDetector(
            onTap: () => Navigator.push(
              context,
              // Not const: a const page is never rebuilt, so it keeps the
              // palette it was built with (see test/route_rebuild_test.dart).
              MaterialPageRoute(builder: (_) => NearbyBroadcastPage()),
            ),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: GoYo.card,
                borderRadius: BorderRadius.circular(GoYoRadius.control),
                border: Border.all(color: GoYo.line),
              ),
              child: Row(
                children: [
                  Icon(Icons.campaign_rounded, color: GoYo.verdigrisDeep),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Nearby Broadcast',
                            style: TextStyle(
                                fontWeight: FontWeight.w800, color: GoYo.ink)),
                        const SizedBox(height: 2),
                        Text('Message everyone nearby — relayed beyond direct range',
                            style: TextStyle(
                                fontSize: 12, color: GoYo.textMuted)),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: GoYo.textMuted),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // Recent conversations — durable, reopen anytime (even offline).
          ValueListenableBuilder<List<MeshThread>>(
            valueListenable: _mesh.recentThreads,
            builder: (_, threads, _) {
              if (threads.isEmpty) return const SizedBox.shrink();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Recent conversations',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink)),
                  const SizedBox(height: 8),
                  for (final t in threads)
                    GestureDetector(
                      onTap: () => _openThread(t),
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: GoYo.card,
                          borderRadius: BorderRadius.circular(GoYoRadius.control),
                          border: Border.all(color: GoYo.line),
                        ),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 20,
                              backgroundColor:
                                  GoYo.verdigris.withValues(alpha: 0.12),
                              child: Icon(Icons.history_rounded,
                                  size: 18, color: GoYo.verdigrisDeep),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(t.name,
                                      style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          color: GoYo.ink)),
                                  const SizedBox(height: 2),
                                  Text(t.lastText,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: GoYo.textMuted)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 20),
                ],
              );
            },
          ),

          // Active chats (includes ones started by people who messaged you).
          ValueListenableBuilder<List<MeshChat>>(
            valueListenable: _mesh.chats,
            builder: (_, chats, _) {
              if (chats.isEmpty) return const SizedBox.shrink();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Chats',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink)),
                  const SizedBox(height: 8),
                  for (final c in chats)
                    GestureDetector(
                      onTap: () => _openExistingChat(c),
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: GoYo.card,
                          borderRadius: BorderRadius.circular(GoYoRadius.control),
                          border: Border.all(
                              color: GoYo.verdigris.withValues(alpha: 0.4)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.chat_rounded, color: GoYo.verdigrisDeep),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(c.name,
                                  style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      color: GoYo.ink)),
                            ),
                            Icon(Icons.lock_rounded,
                                size: 14, color: GoYo.verdigrisDeep),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                ],
              );
            },
          ),

          Text('Nearby GoYo travellers',
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w800, color: GoYo.ink)),
          const SizedBox(height: 8),
          ValueListenableBuilder<List<NearbyPeer>>(
            valueListenable: _mesh.peers,
            builder: (_, peers, _) {
              if (peers.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: Column(
                      children: [
                        Icon(Icons.radar_rounded,
                            size: 38, color: GoYo.textMuted),
                        const SizedBox(height: 10),
                        Text(
                            _mesh.enabled.value
                                ? 'Scanning… no GoYo devices in range yet'
                                : 'Turn it on to scan for people nearby',
                            style: TextStyle(
                                color: GoYo.textMuted,
                                fontWeight: FontWeight.w600),
                            textAlign: TextAlign.center),
                      ],
                    ),
                  ),
                );
              }
              return Column(
                children: [
                  for (final p in peers)
                    GestureDetector(
                      onTap: () => _openChat(p),
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: GoYo.card,
                          borderRadius: BorderRadius.circular(GoYoRadius.control),
                          border: Border.all(color: GoYo.line),
                        ),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 22,
                              backgroundColor:
                                  GoYo.verdigris.withValues(alpha: 0.15),
                              child: Icon(Icons.person_rounded,
                                  color: GoYo.verdigrisDeep),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(p.name,
                                      style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          color: GoYo.ink)),
                                  const SizedBox(height: 2),
                                  Text('${p.proximity} · tap to chat',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: GoYo.textMuted)),
                                ],
                              ),
                            ),
                            Icon(Icons.chat_bubble_outline_rounded,
                                color: GoYo.verdigrisDeep, size: 18),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 20),

          // People known across the mesh (adjacent or multi-hop) — routed chat.
          ValueListenableBuilder<List<MeshPerson>>(
            valueListenable: _mesh.people,
            builder: (_, mesh, _) {
              if (mesh.isEmpty) return const SizedBox.shrink();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('People on the mesh',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink)),
                  const SizedBox(height: 8),
                  for (final p in mesh)
                    GestureDetector(
                      onTap: () => _openRouted(p),
                      // Long-press anyone on the mesh to report or block them,
                      // without having to open a conversation first.
                      onLongPress: () => showMeshModerationSheet(
                        context,
                        nodeId: p.nodeId,
                        name: p.name,
                        surface: 'people',
                      ),
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: GoYo.card,
                          borderRadius: BorderRadius.circular(GoYoRadius.control),
                          border: Border.all(color: GoYo.line),
                        ),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 20,
                              backgroundColor:
                                  GoYo.verdigris.withValues(alpha: 0.12),
                              child: Icon(Icons.hub_rounded,
                                  size: 18, color: GoYo.verdigrisDeep),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(p.name,
                                      style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          color: GoYo.ink)),
                                  const SizedBox(height: 2),
                                  Text(
                                      p.direct
                                          ? 'Direct · tap to message'
                                          : 'Via relay · tap to message',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: GoYo.textMuted)),
                                ],
                              ),
                            ),
                            Icon(Icons.chat_bubble_outline_rounded,
                                color: GoYo.verdigrisDeep, size: 18),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                ],
              );
            },
          ),

          // Blocked people — the undo for a block, kept on this screen because
          // a mesh block is local to this device and has no server copy.
          ValueListenableBuilder<List<MeshBlockedPerson>>(
            valueListenable: MeshBlocks.instance.blocked,
            builder: (_, list, _) {
              if (list.isEmpty) return const SizedBox.shrink();
              return Theme(
                data: Theme.of(context)
                    .copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  leading: Icon(Icons.block_rounded,
                      size: 18, color: GoYo.textMuted),
                  title: Text('Blocked (${list.length})',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink)),
                  children: [
                    for (final b in list)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(b.name,
                            style:
                                TextStyle(fontSize: 13.5, color: GoYo.ink)),
                        subtitle: Text('Blocked on this device',
                            style: TextStyle(
                                fontSize: 11.5, color: GoYo.textMuted)),
                        trailing: TextButton(
                          onPressed: () =>
                              _mesh.unblockPerson(b.nodeId),
                          child: Text('Unblock',
                              style: TextStyle(color: GoYo.verdigrisDeep)),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),

          // Diagnostics log — makes a real two/three-phone field test observable.
          ValueListenableBuilder<List<String>>(
            valueListenable: _mesh.log,
            builder: (_, lines, _) {
              if (lines.isEmpty) return const SizedBox.shrink();
              return Theme(
                data: Theme.of(context)
                    .copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text('Diagnostics (${lines.length})',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink)),
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: GoYo.card,
                        borderRadius: BorderRadius.circular(GoYoRadius.chip),
                        border: Border.all(color: GoYo.line),
                      ),
                      child: Text(lines.reversed.take(40).join('\n'),
                          style: TextStyle(
                              fontSize: 11,
                              color: GoYo.textMuted,
                              fontFamily: 'monospace',
                              height: 1.5)),
                    ),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
