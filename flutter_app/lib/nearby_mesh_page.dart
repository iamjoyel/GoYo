import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_theme.dart';
import 'nearby_broadcast_page.dart';
import 'nearby_chat_page.dart';
import 'services/mesh_blocks.dart';
import 'services/mesh_service.dart';
import 'widgets/mesh_moderation_sheet.dart';
import 'widgets/soft.dart';

/// Offline Nearby: a toggle that requests Bluetooth permission, then finds
/// other GoYo phones in range and talks to them with no internet — one
/// conversation per person, and a broadcast to everyone nearby.
///
/// Two lists, each with one row per person (keyed by node id, never by a
/// Bluetooth id): the people you have talked to, and the people you can reach
/// right now. The page once listed every Bluetooth link, scan result and
/// announce separately, so one traveller appeared in up to four places.
class NearbyMeshPage extends StatefulWidget {
  const NearbyMeshPage({super.key, this.service});

  /// The service to show; the app's own unless a test supplies one.
  @visibleForTesting
  final MeshService? service;

  /// The raw mesh log, for field-testing with real phones. Debug builds only:
  /// it holds node and link ids that mean nothing to a traveller.
  @visibleForTesting
  static bool debugShowDiagnostics = kDebugMode;

  @override
  State<NearbyMeshPage> createState() => _NearbyMeshPageState();
}

class _NearbyMeshPageState extends State<NearbyMeshPage> {
  late final MeshService _mesh = widget.service ?? MeshService.instance;
  final _nickCtrl = TextEditingController(text: 'GoYo traveller');
  bool _busy = false;
  String? _opening; // the scan id being linked from a tap

  /// The saved nickname, loaded once. Switching on waits for it: a quick tap
  /// used to save the 'GoYo traveller' placeholder over the real name, and
  /// every broadcast then went out under someone else's name.
  late final Future<void> _nickReady;

  @override
  void initState() {
    super.initState();
    _mesh.loadThreads(); // durable history — even before Bluetooth is on
    MeshBlocks.instance.load(); // so the Blocked section is right on first paint
    final placeholder = _nickCtrl.text;
    _nickReady = SharedPreferences.getInstance().then((p) {
      final n = p.getString('mesh_nickname');
      // Never over something the traveller has already typed.
      if (n != null && n.isNotEmpty && mounted && _nickCtrl.text == placeholder) {
        _nickCtrl.text = n;
      }
    });
  }

  void _openConversation(MeshConversation chat) {
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => NearbyChatPage(chat: chat)));
  }

  void _openThread(MeshThread t) =>
      _openConversation(_mesh.conversationFor(t.nodeId, nameHint: t.name));

  /// Open the person behind a "Nearby now" row. A phone that has not
  /// identified itself yet is linked first, which can take a few seconds.
  Future<void> _openPerson(NearbyPerson p) async {
    if (_opening != null) return;
    setState(() => _opening = p.scanId ?? p.nodeId);
    final chat = await _mesh.openNearby(p);
    if (!mounted) return;
    setState(() => _opening = null);
    if (chat != null) {
      _openConversation(chat);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text("Couldn't reach ${p.name} — try again in a moment")));
    }
  }

  @override
  void dispose() {
    _nickCtrl.dispose();
    super.dispose();
  }

  Future<void> _toggle(bool on) async {
    setState(() => _busy = true);
    if (on) {
      await _nickReady;
      final nick = _nickCtrl.text.trim();
      (await SharedPreferences.getInstance()).setString('mesh_nickname', nick);
      await _mesh.enable(nick);
    } else {
      await _mesh.disable();
    }
    if (mounted) setState(() => _busy = false);
  }

  /// "5m", "3h", "2d" since a saved message's timestamp; empty if unreadable.
  static String _ago(String iso) {
    final at = DateTime.tryParse(iso);
    if (at == null) return '';
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return 'now';
    if (d.inHours < 1) return '${d.inMinutes}m';
    if (d.inDays < 1) return '${d.inHours}h';
    return '${d.inDays}d';
  }

  /// The second line of a "Nearby now" row.
  static String _reachLine(NearbyPerson p) {
    if (p.reach == MeshReach.relayed) return 'Via another phone · tap to message';
    return p.nodeId == null
        ? '${p.proximity} · tap to connect'
        : '${p.proximity} · tap to message';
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
                'Message GoYo travellers near you over Bluetooth — even with '
                'no internet or signal.',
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
                          // On but with Bluetooth off is not "on": nobody can
                          // see this phone until it comes back.
                          Icon(
                            !enabled
                                ? Icons.circle_outlined
                                : _mesh.active.value
                                    ? Icons.check_circle_rounded
                                    : Icons.bluetooth_disabled_rounded,
                            size: GoYoIconSize.small,
                            color: enabled && _mesh.active.value
                                ? GoYo.accent
                                : GoYo.textMuted,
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

          // Conversations — one per person, durable, reopen anytime (even
          // offline). Whichever way a message travelled, it is in here once.
          ValueListenableBuilder<List<MeshThread>>(
            valueListenable: _mesh.recentThreads,
            builder: (_, threads, _) {
              if (threads.isEmpty) return const SizedBox.shrink();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Conversations',
                      style: GoYoType.strongSmall.copyWith(color: GoYo.ink, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  for (final t in threads)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: SoftPressable(
                        onTap: () => _openThread(t),
                        // Report or block from the list, without opening the
                        // conversation first.
                        onLongPress: () => showMeshModerationSheet(
                          context,
                          nodeId: t.nodeId,
                          name: t.name,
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
                                child: Icon(Icons.chat_rounded,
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
                              const SizedBox(width: 8),
                              Text(_ago(t.lastAt),
                                  style: GoYoType.caption.copyWith(color: GoYo.textMuted)),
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

          // Nearby now — everyone reachable this moment, once each: directly,
          // through another phone, or seen but not yet identified.
          Text('Nearby now',
              style: GoYoType.strongSmall.copyWith(color: GoYo.ink, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          // Also rebuilt by the switch and the radio: the empty state says
          // which of off, Bluetooth off or still looking it is.
          ListenableBuilder(
            listenable:
                Listenable.merge([_mesh.nearby, _mesh.enabled, _mesh.active]),
            builder: (_, _) {
              final people = _mesh.nearby.value;
              if (people.isEmpty) {
                return Center(
                  child: SoftEmptyState(
                    icon: Icons.radar_rounded,
                    title: !_mesh.enabled.value
                        ? 'Turn it on to see who is nearby'
                        : _mesh.active.value
                            ? 'Looking… no GoYo travellers in range yet'
                            : 'Bluetooth is off',
                  ),
                );
              }
              return Column(
                children: [
                  for (final p in people)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: SoftPressable(
                        onTap: () => _openPerson(p),
                        onLongPress: p.nodeId == null
                            ? null
                            : () => showMeshModerationSheet(
                                  context,
                                  nodeId: p.nodeId!,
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
                                radius: 22,
                                backgroundColor:
                                    GoYo.verdigris.withValues(alpha: 0.15),
                                child: Icon(
                                    p.reach == MeshReach.relayed
                                        ? Icons.hub_rounded
                                        : Icons.person_rounded,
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
                                    Text(_reachLine(p),
                                        style: GoYoType.caption.copyWith(color: GoYo.textMuted)),
                                  ],
                                ),
                              ),
                              if (_opening != null &&
                                  _opening == (p.scanId ?? p.nodeId))
                                SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: GoYo.accent))
                              else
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
          // Debug builds only: raw node and link ids mean nothing to a traveller.
          ValueListenableBuilder<List<String>>(
            valueListenable: _mesh.log,
            builder: (_, lines, _) {
              if (lines.isEmpty || !NearbyMeshPage.debugShowDiagnostics) {
                return const SizedBox.shrink();
              }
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
