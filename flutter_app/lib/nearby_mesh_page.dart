import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_theme.dart';
import 'nearby_chat_page.dart';
import 'services/mesh_blocks.dart';
import 'services/mesh_report_queue.dart';
import 'services/mesh_service.dart';
import 'services/nearby_contacts.dart';
import 'services/nearby_rules.dart';
import 'widgets/action_popover.dart';
import 'widgets/mesh_moderation_sheet.dart';
import 'widgets/nearby_widgets.dart';
import 'widgets/soft.dart';

/// Offline Nearby: talk to GoYo travellers in Bluetooth range with no signal.
///
/// One page, top to bottom in the order a traveller needs it: the Bluetooth
/// switch, who can find you, a message to every connection in range, the
/// requests waiting on you, who is nearby, your chats, and the privacy
/// controls. Everything Nearby wants you to know sits behind the (i) button
/// instead of across the page.
///
/// Every new conversation starts as a request the other person accepts;
/// Invisible is found by nobody, Trusted only by people you accepted.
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
  NearbyContacts get _contacts => _mesh.contacts;

  static const _nickKey = 'mesh_nickname';
  static const _nickMaxChars = 24;
  String _nick = 'GoYo traveller';

  /// The saved nickname, loaded once. Switching on waits for it, so a quick
  /// tap never goes out under the placeholder.
  late final Future<void> _nickReady;

  bool _busy = false;
  final GlobalKey _infoKey = GlobalKey();

  /// Redraws the Discoverable countdown, and ends the hour when it runs out
  /// with Bluetooth off -- the service only does that while running. A pushed
  /// page, so it is disposed with the page.
  Timer? _tick;

  /// The saved contacts and mode. A mode picked before they load would be
  /// overwritten by them, so picking waits for it.
  late final Future<void> _contactsReady;

  @override
  void initState() {
    super.initState();
    _mesh.loadThreads(); // durable history, even before Bluetooth is on
    MeshBlocks.instance.load();
    _contactsReady = _contacts.load();
    _nickReady = SharedPreferences.getInstance().then((p) {
      final n = p.getString(_nickKey);
      if (n != null && n.trim().isNotEmpty && mounted) {
        setState(() => _nick = n.trim());
      }
    }).catchError((_) {});
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && _contacts.mode.value == NearbyMode.discoverable) {
        _contacts.tickDiscoverable(DateTime.now());
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  // ── Actions ─────────────────────────────────────────────────────────────────
  Future<void> _toggle(bool on) async {
    setState(() => _busy = true);
    if (on) {
      await _nickReady;
      await _mesh.enable(_nick);
    } else {
      await _mesh.disable();
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _editNick() async {
    await _nickReady;
    if (!mounted) return;
    final n = await showNearbyComposer(
      context,
      title: 'Your nearby name',
      explainer: 'Shown only while you are Discoverable, and to people who '
          'accept your request. Use a nickname, not your full name.',
      actionLabel: 'Save',
      maxChars: _nickMaxChars,
      initial: _nick,
      singleLine: true,
    );
    if (n == null || n == _nick) return;
    setState(() => _nick = n);
    try {
      (await SharedPreferences.getInstance()).setString(_nickKey, n);
    } catch (_) {}
    // The name goes out in the handshake, so a running radio restarts with it.
    if (_mesh.enabled.value) {
      setState(() => _busy = true);
      await _mesh.disable();
      await _mesh.enable(n);
      if (mounted) setState(() => _busy = false);
    }
  }

  void _push(MeshConversation chat) => Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => NearbyChatPage(chat: chat, service: _mesh)));

  void _openChat(String nodeId, String name) =>
      _push(_mesh.conversationFor(nodeId, nameHint: name));

  Future<void> _request(String nodeId, String name) =>
      sendNearbyRequest(context, _mesh, nodeId: nodeId, name: name);

  Future<void> _accept(NearbyRequest r) async {
    final chat = await _mesh.acceptRequest(r.nodeId);
    if (chat == null || !mounted) return;
    _push(chat);
  }

  Future<void> _decline(NearbyRequest r) async {
    await _mesh.declineRequest(r.nodeId);
    _snack('Declined. ${r.name} isn’t told.');
  }

  Future<void> _broadcast(int inRange) async {
    final text = await showNearbyComposer(
      context,
      title: 'Broadcast to connections',
      explainer: 'One message to each of your connections in range right now '
          '($inRange). Nobody else receives it.',
      actionLabel: 'Send',
      maxChars: 500,
    );
    if (text == null) return;
    final sent = await _mesh.broadcastToConnections(text);
    _snack(sent == 0
        ? 'None of your connections are in range now.'
        : 'Sent to $sent ${sent == 1 ? 'connection' : 'connections'}.');
  }

  /// Report [node]; [text] is what they sent, carried as the evidence (the
  /// server never saw it).
  void _report(String node, String name, {String? text}) =>
      showMeshModerationSheet(
        context,
        nodeId: node,
        name: name,
        surface: 'people',
        messageText: text,
      );

  void _block(String node, String name) =>
      confirmBlockMeshPerson(context, nodeId: node, name: name);

  List<PopoverAction> _menu(String node, String name,
          {List<PopoverAction> lead = const []}) =>
      nearbyPersonActions(
        lead: lead,
        muted: _contacts.isMuted(node),
        hidden: _contacts.isHidden(node),
        onMute: () => toggleNearbyMute(context, _contacts, node, name),
        onHide: () => toggleNearbyHide(context, _contacts, node, name),
        onReport: () => _report(node, name),
        onBlock: () => _block(node, name),
      );

  /// A name for a node id, from wherever this phone has heard it.
  String _nameOf(String node) {
    final c = _contacts.connections.value[node];
    if (c != null) return c.name;
    for (final t in _mesh.recentThreads.value) {
      if (t.nodeId == node) return t.name;
    }
    for (final p in _mesh.nearby.value) {
      if (p.nodeId == node) return p.name;
    }
    return 'Traveller';
  }

  // ── Build ───────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
              GoYoSpace.xl, GoYoSpace.lg, GoYoSpace.xl, GoYoSpace.section),
          children: [
            SoftPageHeader(
              title: 'Offline Nearby',
              actions: [
                SoftIconButton(
                  key: _infoKey,
                  icon: Icons.info_outline_rounded,
                  tooltip: 'About Offline Nearby',
                  onPressed: () => showNearbyInfo(context, anchorKey: _infoKey),
                ),
              ],
            ),
            const SizedBox(height: GoYoSpace.xl),
            _bluetoothCard(),
            const SizedBox(height: GoYoSpace.lg),
            _modes(),
            const SizedBox(height: GoYoSpace.lg),
            _broadcastButton(),
            const SizedBox(height: GoYoSpace.xxl),
            _requests(),
            _people(),
            const SizedBox(height: GoYoSpace.xxl),
            _chats(),
            _privacy(),
            _diagnostics(),
          ],
        ),
      ),
    );
  }

  Widget _bluetoothCard() {
    return ListenableBuilder(
      listenable: Listenable.merge(
          [_mesh.enabled, _mesh.active, _mesh.status, _mesh.powerSaver]),
      builder: (_, _) {
        final enabled = _mesh.enabled.value;
        final on = enabled && _mesh.active.value;
        final status = _mesh.status.value;
        final line = on
            ? (_mesh.powerSaver.value
                ? 'On · Battery saver, shorter range'
                : 'On · Keep GoYo open to stay reachable')
            : status;
        return SoftSurface(
          radius: GoYoRadius.card,
          padding: const EdgeInsets.fromLTRB(
              GoYoSpace.lg, GoYoSpace.md, GoYoSpace.md, GoYoSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SoftIconTile(
                    icon: on
                        ? Icons.bluetooth_connected_rounded
                        : enabled
                            ? Icons.bluetooth_disabled_rounded
                            : Icons.bluetooth_rounded,
                    tone: on ? SoftTone.accent : SoftTone.neutral,
                  ),
                  const SizedBox(width: GoYoSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Bluetooth', style: GoYoType.strong),
                        Text(line, style: GoYoType.caption),
                      ],
                    ),
                  ),
                  if (_busy)
                    // The switch's own footprint, so the card does not jump
                    // while it works.
                    SizedBox(
                      width: 60,
                      height: 48,
                      child: Center(
                        child: SizedBox.square(
                          dimension: GoYoIconSize.regular,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: GoYo.accent),
                        ),
                      ),
                    )
                  else
                    Switch(value: enabled, onChanged: _toggle),
                ],
              ),
              if (!on && status.contains('Settings'))
                Padding(
                  padding: const EdgeInsets.only(top: GoYoSpace.sm),
                  child: SoftButton.tertiary(
                    label: 'Open settings',
                    compact: true,
                    onPressed: _mesh.openSettings,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _modes() {
    return ValueListenableBuilder<NearbyMode>(
      valueListenable: _contacts.mode,
      builder: (_, mode, _) {
        final since = _contacts.discoverableSince;
        final left = since == null
            ? Duration.zero
            : discoverableLeft(since, DateTime.now());
        final line = switch (mode) {
          NearbyMode.invisible => 'Nobody can find or message you.',
          NearbyMode.trusted =>
            'Only people you’ve accepted see you. Your name isn’t shared.',
          NearbyMode.discoverable =>
            'Anyone nearby sees “$_nick” · ${(left.inMinutes + 1).clamp(1, 60)} min left',
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: GoYoSpace.xs),
              child: Text('Who can find you', style: GoYoType.label),
            ),
            const SizedBox(height: GoYoSpace.sm),
            SoftSegmented<NearbyMode>(
              segments: const [
                (NearbyMode.invisible, 'Invisible'),
                (NearbyMode.discoverable, 'Discoverable'),
                (NearbyMode.trusted, 'Trusted'),
              ],
              selected: mode,
              onChanged: (m) async {
                await _contactsReady;
                await _contacts.setMode(m);
              },
            ),
            const SizedBox(height: GoYoSpace.sm),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.xs),
              child: Text(line, style: GoYoType.caption),
            ),
          ],
        );
      },
    );
  }

  /// Connections in direct range right now: who a broadcast would reach.
  int _connectionsInRange() => _mesh.nearby.value
      .where((p) =>
          p.reach == MeshReach.direct && _contacts.isConnection(p.nodeId))
      .length;

  Widget _broadcastButton() {
    return ListenableBuilder(
      listenable: Listenable.merge(
          [_mesh.nearby, _mesh.active, _contacts.connections]),
      builder: (_, _) {
        final n = _mesh.active.value ? _connectionsInRange() : 0;
        return SoftButton.secondary(
          label: n == 0
              ? 'Broadcast · no connections in range'
              : 'Broadcast to $n ${n == 1 ? 'connection' : 'connections'}',
          icon: Icons.campaign_rounded,
          expand: true,
          onPressed: n == 0 ? null : () => _broadcast(n),
        );
      },
    );
  }

  Widget _requests() {
    return ValueListenableBuilder<List<NearbyRequest>>(
      valueListenable: _contacts.incoming,
      builder: (_, list, _) {
        if (list.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: GoYoSpace.xxl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SoftSectionHeader(title: 'Message requests · ${list.length}'),
              SoftGroup(
                children: [
                  for (final r in list)
                    NearbyRequestRow(
                      key: ValueKey('req-${r.nodeId}'),
                      name: r.name,
                      when: nearbyAgo(r.at),
                      text: r.text,
                      onAccept: () => _accept(r),
                      onDecline: () => _decline(r),
                      actions: () => [
                        PopoverAction(
                          icon: Icons.flag_rounded,
                          label: 'Report',
                          onSelected: () =>
                              _report(r.nodeId, r.name, text: r.text),
                        ),
                        PopoverAction(
                          icon: Icons.block_rounded,
                          label: 'Block',
                          destructive: true,
                          onSelected: () => _block(r.nodeId, r.name),
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  /// The one quiet line a section shows when it has nothing to list.
  Widget _quiet(IconData icon, String title, [String? subtitle]) => SoftGroup(
        children: [
          SoftListRow(
            icon: icon,
            tone: SoftTone.neutral,
            title: title,
            subtitle: subtitle,
            chevron: false,
          ),
        ],
      );

  Widget _people() {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _mesh.nearby,
        _mesh.enabled,
        _mesh.active,
        _contacts.mode,
        _contacts.connections,
        _contacts.outgoing,
        _contacts.hidden,
        _contacts.muted,
      ]),
      builder: (_, _) {
        final mode = _contacts.mode.value;
        final people = [
          for (final p in _mesh.nearby.value)
            if (p.nodeId != null && !_contacts.isHidden(p.nodeId!)) p,
        ];
        final hiddenHere = _mesh.nearby.value.length - people.length;
        final Widget body;
        if (!_mesh.enabled.value) {
          body = _quiet(Icons.bluetooth_rounded, 'Bluetooth is off',
              'Turn it on to see who’s nearby.');
        } else if (mode == NearbyMode.invisible) {
          body = _quiet(Icons.visibility_off_rounded, 'You’re invisible',
              'Choose Trusted or Discoverable to see people.');
        } else if (!_mesh.active.value) {
          body = _quiet(Icons.bluetooth_disabled_rounded,
              'Waiting for Bluetooth', _mesh.status.value);
        } else if (people.isEmpty) {
          body = _quiet(
            Icons.radar_rounded,
            mode == NearbyMode.trusted
                ? 'None of your connections are in range'
                : 'Looking for GoYo travellers…',
            hiddenHere > 0
                ? '$hiddenHere hidden by you'
                : 'They need GoYo open with Nearby on.',
          );
        } else {
          final now = DateTime.now();
          body = SoftGroup(
            children: [
              for (final p in people)
                _personRow(p, now),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SoftSectionHeader(title: 'Nearby'),
            body,
          ],
        );
      },
    );
  }

  Widget _personRow(NearbyPerson p, DateTime now) {
    final node = p.nodeId!;
    final connection = _contacts.isConnection(node);
    final sent = _contacts.outgoing.value[node];
    final requested = sent != null && !sent.isExpired(now);
    final where =
        p.reach == MeshReach.relayed ? 'Via another phone' : p.proximity;
    final status = connection ? 'Connection · $where' : where;
    final action = connection
        ? NearbyRowAction.chat
        : requested
            ? NearbyRowAction.requested
            : NearbyRowAction.request;
    // A request needs a direct link; someone heard through another phone
    // cannot be asked until they are in range.
    final askable = p.reach == MeshReach.direct;
    void next() => connection ? _openChat(node, p.name) : _request(node, p.name);
    return NearbyPersonRow(
      key: ValueKey('p-$node'),
      name: p.name,
      status: status,
      action: action,
      muted: _contacts.isMuted(node),
      onAction: action == NearbyRowAction.requested ||
              (action == NearbyRowAction.request && !askable)
          ? null
          : next,
      actions: () => _menu(node, p.name),
      onProfile: () => showNearbyProfile(
        context,
        name: p.name,
        status: where,
        relation: connection
            ? 'Connection — you accepted each other'
            : requested
                ? 'Request sent · waiting for them'
                : 'Not connected · their nickname isn’t verified',
        actions: _menu(node, p.name, lead: [
          if (connection)
            PopoverAction(
              icon: Icons.chat_bubble_rounded,
              label: 'Chat',
              onSelected: () => _openChat(node, p.name),
            )
          else if (!requested && askable)
            PopoverAction(
              icon: Icons.waving_hand_rounded,
              label: 'Send a message request',
              onSelected: () => _request(node, p.name),
            ),
        ]),
      ),
    );
  }

  Widget _chats() {
    return ListenableBuilder(
      listenable: Listenable.merge([_mesh.recentThreads, _contacts.muted]),
      builder: (_, _) {
        final threads = _mesh.recentThreads.value;
        if (threads.isEmpty) return const SizedBox.shrink();
        // Muted chats keep their messages and go to the bottom.
        final ordered = [
          ...threads.where((t) => !_contacts.isMuted(t.nodeId)),
          ...threads.where((t) => _contacts.isMuted(t.nodeId)),
        ];
        return Padding(
          padding: const EdgeInsets.only(bottom: GoYoSpace.xxl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SoftSectionHeader(title: 'Chats'),
              SoftGroup(
                children: [
                  for (final t in ordered)
                    _ChatRow(
                      key: ValueKey('t-${t.nodeId}'),
                      thread: t,
                      muted: _contacts.isMuted(t.nodeId),
                      onTap: () => _openChat(t.nodeId, t.name),
                      actions: () => _menu(t.nodeId, t.name),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _privacy() {
    return ListenableBuilder(
      listenable: Listenable.merge([
        MeshBlocks.instance.blocked,
        _contacts.hidden,
        _contacts.muted,
        MeshReportQueue.instance.pending,
      ]),
      builder: (_, _) {
        final blocked = MeshBlocks.instance.blocked.value;
        final hidden = _contacts.hidden.value;
        final muted = _contacts.muted.value;
        final reports = MeshReportQueue.instance.pending.value;
        String count(int n) => n == 0 ? 'None' : '$n';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SoftSectionHeader(title: 'Privacy & safety'),
            SoftGroup(
              children: [
                SoftListRow(
                  icon: Icons.badge_rounded,
                  title: 'Your nearby name',
                  subtitle: _nick,
                  onTap: _editNick,
                ),
                SoftListRow(
                  icon: Icons.block_rounded,
                  title: 'Blocked',
                  subtitle: count(blocked.length),
                  onTap: blocked.isEmpty
                      ? null
                      : () => _peopleSheet(
                            title: 'Blocked',
                            explainer: 'They can’t find or message you on '
                                'Nearby. Unblocking doesn’t tell them.',
                            people: [
                              for (final b in blocked) (b.nodeId, b.name)
                            ],
                            undoLabel: 'Unblock',
                            onUndo: _mesh.unblockPerson,
                          ),
                ),
                SoftListRow(
                  icon: Icons.visibility_off_rounded,
                  title: 'Hidden from Nearby',
                  subtitle: count(hidden.length),
                  onTap: hidden.isEmpty
                      ? null
                      : () => _peopleSheet(
                            title: 'Hidden from Nearby',
                            explainer: 'Left out of your Nearby list. They '
                                'can still send you a request.',
                            people: [for (final n in hidden) (n, _nameOf(n))],
                            undoLabel: 'Show',
                            onUndo: (n) => _contacts.setHidden(n, false),
                          ),
                ),
                SoftListRow(
                  icon: Icons.notifications_off_rounded,
                  title: 'Muted',
                  subtitle: count(muted.length),
                  onTap: muted.isEmpty
                      ? null
                      : () => _peopleSheet(
                            title: 'Muted',
                            explainer: 'Their messages still arrive; their '
                                'chats sit at the bottom.',
                            people: [for (final n in muted) (n, _nameOf(n))],
                            undoLabel: 'Unmute',
                            onUndo: (n) => _contacts.setMuted(n, false),
                          ),
                ),
                if (reports > 0)
                  SoftListRow(
                    icon: Icons.outbox_rounded,
                    tone: SoftTone.brass,
                    title: 'Reports waiting to send',
                    subtitle: '$reports · they go when you’re online',
                    chevron: false,
                  ),
                SoftListRow(
                  icon: Icons.health_and_safety_rounded,
                  title: 'How Nearby keeps you safe',
                  onTap: () => showNearbyInfo(context),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  /// Blocked, hidden or muted people, each with its undo.
  Future<void> _peopleSheet({
    required String title,
    required String explainer,
    required List<(String, String)> people,
    required String undoLabel,
    required Future<void> Function(String node) onUndo,
  }) =>
      showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (ctx) => SoftSheet(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: GoYoType.title),
              const SizedBox(height: GoYoSpace.xs),
              Text(explainer, style: GoYoType.caption),
              const SizedBox(height: GoYoSpace.lg),
              Flexible(
                child: SingleChildScrollView(
                  child: SoftGroup(
                    children: [
                      for (final (node, name) in people)
                        SoftListRow(
                          leading: NearbyAvatar(name: name),
                          title: name,
                          trailing: SoftButton.tertiary(
                            label: undoLabel,
                            compact: true,
                            onPressed: () async {
                              Navigator.of(ctx).pop();
                              await onUndo(node);
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );

  /// The raw mesh log, so a field test with real phones is observable.
  Widget _diagnostics() {
    return ValueListenableBuilder<List<String>>(
      valueListenable: _mesh.log,
      builder: (_, lines, _) {
        if (lines.isEmpty || !NearbyMeshPage.debugShowDiagnostics) {
          return const SizedBox.shrink();
        }
        return Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: GoYoSpace.xs),
            title: Text('Diagnostics (${lines.length})', style: GoYoType.label),
            children: [
              SoftSurface(
                depth: GoYoDepth.inset,
                radius: GoYoRadius.chip,
                padding: const EdgeInsets.all(GoYoSpace.md),
                child: SizedBox(
                  width: double.infinity,
                  child: Text(lines.reversed.take(40).join('\n'),
                      style: GoYoType.mono),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// One saved conversation: who, the last thing said, when, and the ⋯ menu.
class _ChatRow extends StatelessWidget {
  const _ChatRow({
    super.key,
    required this.thread,
    required this.muted,
    required this.onTap,
    required this.actions,
  });

  final MeshThread thread;
  final bool muted;
  final VoidCallback onTap;
  final List<PopoverAction> Function() actions;

  @override
  Widget build(BuildContext context) {
    final at = DateTime.tryParse(thread.lastAt);
    return SoftPressable(
      onTap: onTap,
      scale: false,
      semanticLabel: 'Chat with ${thread.name}',
      builder: (context, s) => AnimatedContainer(
        duration: GoYoMotion.press,
        color: s.pressed ? GoYo.ink.withValues(alpha: 0.05) : Colors.transparent,
        padding: const EdgeInsets.fromLTRB(
            GoYoSpace.lg, GoYoSpace.sm, GoYoSpace.sm, GoYoSpace.sm),
        child: Row(
          children: [
            NearbyAvatar(name: thread.name, dim: muted),
            const SizedBox(width: GoYoSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(thread.name,
                            style: GoYoType.strong,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                      ),
                      if (muted) ...[
                        const SizedBox(width: GoYoSpace.xs),
                        Icon(Icons.notifications_off_rounded,
                            size: GoYoIconSize.small, color: GoYo.textMuted),
                      ],
                    ],
                  ),
                  Text(thread.lastText.replaceAll('\n', ' '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoYoType.caption),
                ],
              ),
            ),
            if (at != null) ...[
              const SizedBox(width: GoYoSpace.sm),
              Text(nearbyAgo(at), style: GoYoType.caption),
            ],
            NearbyMoreButton(actions: actions),
          ],
        ),
      ),
    );
  }
}
