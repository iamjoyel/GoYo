import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_theme.dart';
import 'nearby_broadcast_page.dart';
import 'nearby_chat_page.dart';
import 'services/mesh_blocks.dart';
import 'services/mesh_service.dart';
import 'widgets/mesh_moderation_sheet.dart';
import 'widgets/soft.dart';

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
      backgroundColor: GoYo.ground,
      appBar: AppBar(
        backgroundColor: GoYo.ground,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        leadingWidth: 60,
        leading: const Padding(
          padding: EdgeInsets.only(left: GoYoSpace.lg),
          child: Center(child: SoftIconButton.back()),
        ),
        title: Text('Offline nearby', style: GoYoType.heading),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // What this is.
          const SoftNotice.info(
            icon: Icons.bluetooth_searching_rounded,
            message:
                'Find and (soon) message travellers physically near you over '
                'Bluetooth — even with no internet or signal.',
          ),
          const SizedBox(height: 16),

          // Nickname others will see.
          Text('Nickname nearby people see',
              style: GoYoType.strongSmall.copyWith(color: GoYo.ink, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          TextField(
            controller: _nickCtrl,
            style: GoYoType.body,
            cursorColor: GoYo.accent,
            decoration: softInputDecoration(),
          ),
          const SizedBox(height: 16),

          // The toggle + status.
          ValueListenableBuilder<bool>(
            valueListenable: _mesh.enabled,
            builder: (_, enabled, _) => SoftSurface(
              radius: GoYoRadius.card,
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Offline Nearby Chat',
                                style: GoYoType.strong.copyWith(color: GoYo.ink, fontWeight: FontWeight.w800)),
                            const SizedBox(height: 2),
                            Text('Uses Bluetooth — asks permission when on',
                                style: GoYoType.caption.copyWith(color: GoYo.textMuted)),
                          ],
                        ),
                      ),
                      if (_busy)
                        SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: GoYo.accent))
                      else
                        Switch(
                          value: enabled,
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
                            size: GoYoIconSize.small,
                            color: enabled ? GoYo.accent : GoYo.textMuted,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(status,
                                style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted, fontWeight: FontWeight.w600)),
                          ),
                          if (status.contains('Settings'))
                            SoftButton.tertiary(
                              label: 'Open settings',
                              compact: true,
                              onPressed: _mesh.openSettings,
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
                        child: const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: SoftPill(
                            icon: Icons.battery_saver_rounded,
                            tone: SoftTone.brass,
                            label: 'Battery saver — scanning less to save power',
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
          SoftPressable(
            onTap: () => Navigator.push(
              context,
              // Not const: a const page is never rebuilt, so it keeps the
              // palette it was built with (see test/route_rebuild_test.dart).
              MaterialPageRoute(builder: (_) => NearbyBroadcastPage()),
            ),
            builder: (context, s) => SoftSurface(
              radius: GoYoRadius.control,
              pressed: s.pressed,
              ring: s.focused ? GoYo.accent : null,
              ringWidth: 2,
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Icon(Icons.campaign_rounded, color: GoYo.accent),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Nearby Broadcast', style: GoYoType.strong),
                        const SizedBox(height: 2),
                        Text('Message everyone nearby — relayed beyond direct range',
                            style: GoYoType.caption.copyWith(color: GoYo.textMuted)),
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
                      style: GoYoType.strongSmall.copyWith(color: GoYo.ink, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  for (final t in threads)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: SoftPressable(
                        onTap: () => _openThread(t),
                        builder: (context, s) => SoftSurface(
                          radius: GoYoRadius.control,
                          pressed: s.pressed,
                          ring: s.focused ? GoYo.accent : null,
                          ringWidth: 2,
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 20,
                                backgroundColor:
                                    GoYo.verdigris.withValues(alpha: 0.12),
                                child: Icon(Icons.history_rounded,
                                    size: GoYoIconSize.regular, color: GoYo.accent),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(t.name,
                                        style: GoYoType.strong),
                                    const SizedBox(height: 2),
                                    Text(t.lastText,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: GoYoType.caption.copyWith(color: GoYo.textMuted)),
                                  ],
                                ),
                              ),
                            ],
                          ),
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
                      style: GoYoType.strongSmall.copyWith(color: GoYo.ink, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  for (final c in chats)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: SoftPressable(
                        onTap: () => _openExistingChat(c),
                        builder: (context, s) => SoftSurface(
                          radius: GoYoRadius.control,
                          pressed: s.pressed,
                          ring: s.focused ? GoYo.accent : null,
                          ringWidth: 2,
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Icon(Icons.chat_rounded, color: GoYo.accent),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(c.name,
                                    style: GoYoType.strong),
                              ),
                              Icon(Icons.lock_rounded,
                                  size: GoYoIconSize.small, color: GoYo.accent),
                            ],
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                ],
              );
            },
          ),

          Text('Nearby GoYo travellers',
              style: GoYoType.strongSmall.copyWith(color: GoYo.ink, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          ValueListenableBuilder<List<NearbyPeer>>(
            valueListenable: _mesh.peers,
            builder: (_, peers, _) {
              if (peers.isEmpty) {
                return Center(
                  child: SoftEmptyState(
                    icon: Icons.radar_rounded,
                    title: _mesh.enabled.value
                        ? 'Scanning… no GoYo devices in range yet'
                        : 'Turn it on to scan for people nearby',
                  ),
                );
              }
              return Column(
                children: [
                  for (final p in peers)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: SoftPressable(
                        onTap: () => _openChat(p),
                        builder: (context, s) => SoftSurface(
                          radius: GoYoRadius.control,
                          pressed: s.pressed,
                          ring: s.focused ? GoYo.accent : null,
                          ringWidth: 2,
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 22,
                                backgroundColor:
                                    GoYo.verdigris.withValues(alpha: 0.15),
                                child: Icon(Icons.person_rounded,
                                    color: GoYo.accent),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(p.name,
                                        style: GoYoType.strong),
                                    const SizedBox(height: 2),
                                    Text('${p.proximity} · tap to chat',
                                        style: GoYoType.caption.copyWith(color: GoYo.textMuted)),
                                  ],
                                ),
                              ),
                              Icon(Icons.chat_bubble_outline_rounded,
                                  color: GoYo.accent, size: GoYoIconSize.regular),
                            ],
                          ),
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
                      style: GoYoType.strongSmall.copyWith(color: GoYo.ink, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  for (final p in mesh)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: SoftPressable(
                        onTap: () => _openRouted(p),
                        // Long-press anyone on the mesh to report or block
                        // them, without having to open a conversation first.
                        onLongPress: () => showMeshModerationSheet(
                          context,
                          nodeId: p.nodeId,
                          name: p.name,
                          surface: 'people',
                        ),
                        builder: (context, s) => SoftSurface(
                          radius: GoYoRadius.control,
                          pressed: s.pressed,
                          ring: s.focused ? GoYo.accent : null,
                          ringWidth: 2,
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 20,
                                backgroundColor:
                                    GoYo.verdigris.withValues(alpha: 0.12),
                                child: Icon(Icons.hub_rounded,
                                    size: GoYoIconSize.regular, color: GoYo.accent),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(p.name,
                                        style: GoYoType.strong),
                                    const SizedBox(height: 2),
                                    Text(
                                        p.direct
                                            ? 'Direct · tap to message'
                                            : 'Via relay · tap to message',
                                        style: GoYoType.caption.copyWith(color: GoYo.textMuted)),
                                  ],
                                ),
                              ),
                              Icon(Icons.chat_bubble_outline_rounded,
                                  color: GoYo.accent, size: GoYoIconSize.regular),
                            ],
                          ),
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
                      size: GoYoIconSize.regular, color: GoYo.textMuted),
                  title: Text('Blocked (${list.length})',
                      style: GoYoType.strongSmall.copyWith(color: GoYo.ink, fontWeight: FontWeight.w800)),
                  children: [
                    for (final b in list)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(b.name,
                            style:
                                GoYoType.subtle.copyWith(color: GoYo.ink)),
                        subtitle: Text('Blocked on this device',
                            style: GoYoType.caption),
                        trailing: SoftButton.tertiary(
                          label: 'Unblock',
                          compact: true,
                          onPressed: () =>
                              _mesh.unblockPerson(b.nodeId),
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
                      style: GoYoType.strongSmall.copyWith(color: GoYo.ink, fontWeight: FontWeight.w800)),
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: GoYo.surfaceInset,
                        borderRadius: BorderRadius.circular(GoYoRadius.chip),
                        border: Border.all(color: GoYo.lineStrong),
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
