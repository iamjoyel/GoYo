import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'services/mesh_service.dart';
import 'services/nearby_contacts.dart';
import 'services/nearby_rules.dart';
import 'services/nearby_safety.dart';
import 'widgets/mesh_moderation_sheet.dart';
import 'widgets/nearby_widgets.dart';
import 'widgets/soft.dart';

/// A 1:1 offline Nearby chat with one person, keyed by the person so a reply
/// never lands on a different screen from the one that is open.
///
/// The composer opens only for a connection — someone who accepted, or whose
/// request you accepted. Anyone else gets the request step in its place:
/// accept or decline theirs, wait for yours, or send one.
class NearbyChatPage extends StatefulWidget {
  final MeshConversation chat;

  /// The service the chat belongs to; the app's own unless one is passed.
  final MeshService? service;

  const NearbyChatPage({super.key, required this.chat, this.service});

  @override
  State<NearbyChatPage> createState() => _NearbyChatPageState();
}

class _NearbyChatPageState extends State<NearbyChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  late final MeshService _mesh = widget.service ?? MeshService.instance;
  NearbyContacts get _contacts => _mesh.contacts;
  MeshConversation get chat => widget.chat;
  String get _node => chat.nodeId;

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _send() async {
    final t = _input.text.trim();
    // Nothing left once cleaned (only invisible characters): not a message.
    if (cleanText(t).isEmpty) return;
    final ok = await _mesh.sendTo(_node, t);
    if (!ok) {
      _snack('You can message ${chat.name.value} once you’re connected.');
      return;
    }
    _input.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: GoYoMotion.quick, curve: Curves.easeOut);
      }
    });
  }

  /// Report them, with [messageText] (or the last thing they sent) as the
  /// evidence. Blocking from the report closes the chat: it no longer exists.
  Future<void> _report({String? messageText}) => showMeshModerationSheet(
        context,
        nodeId: _node,
        name: chat.name.value,
        surface: 'chat',
        messageText: messageText ?? _lastReceivedText(),
        onBlocked: () {
          if (mounted) Navigator.of(context).pop();
        },
      );

  Future<void> _block() async {
    final navigator = Navigator.of(context);
    final blocked = await confirmBlockMeshPerson(context,
        nodeId: _node, name: chat.name.value);
    if (blocked && mounted) navigator.pop();
  }


  String? _lastReceivedText() {
    for (final m in chat.messages.value.reversed) {
      if (!m.mine) return m.text;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: Column(
          children: [
            _header(),
            Expanded(child: _messages()),
            _composer(),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          GoYoSpace.lg, GoYoSpace.md, GoYoSpace.sm, GoYoSpace.sm),
      child: Row(
        children: [
          const SoftIconButton.back(),
          const SizedBox(width: GoYoSpace.md),
          ValueListenableBuilder<String>(
            valueListenable: chat.name,
            builder: (_, name, _) => NearbyAvatar(name: name),
          ),
          const SizedBox(width: GoYoSpace.md),
          Expanded(
            child: ListenableBuilder(
              listenable:
                  Listenable.merge([chat.name, chat.reach, _contacts.muted]),
              builder: (_, _) {
                final where = switch (chat.reach.value) {
                  MeshReach.direct => 'In range · encrypted',
                  MeshReach.relayed => 'Via another phone · encrypted',
                  MeshReach.away => 'Not in range · messages wait',
                };
                return Semantics(
                  header: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(chat.name.value,
                          style: GoYoType.heading,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      Text(
                          _contacts.isMuted(_node) ? '$where · Muted' : where,
                          style: GoYoType.caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ],
                  ),
                );
              },
            ),
          ),
          NearbyMoreButton(
            actions: () => nearbyPersonActions(
              muted: _contacts.isMuted(_node),
              hidden: _contacts.isHidden(_node),
              onMute: () =>
                  toggleNearbyMute(context, _contacts, _node, chat.name.value),
              onHide: () =>
                  toggleNearbyHide(context, _contacts, _node, chat.name.value),
              onReport: _report,
              onBlock: _block,
            ),
          ),
        ],
      ),
    );
  }

  Widget _messages() {
    return ValueListenableBuilder<List<ChatMessage>>(
      valueListenable: chat.messages,
      builder: (_, msgs, _) {
        if (msgs.isEmpty) {
          return Center(
            child: SoftEmptyState(
              icon: Icons.bluetooth_connected_rounded,
              title: 'No messages yet',
              message: 'Over Bluetooth, no signal needed.',
            ),
          );
        }
        final maxBubble = MediaQuery.sizeOf(context).width * 0.75;
        return ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(
              GoYoSpace.lg, GoYoSpace.sm, GoYoSpace.lg, GoYoSpace.sm),
          itemCount: msgs.length,
          itemBuilder: (_, i) {
            final m = msgs[i];
            final bubble = Align(
              alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
              // Long-press something they sent to report that exact message:
              // the server never saw it, so the report carries it as evidence.
              child: GestureDetector(
                onLongPress: m.mine ? null : () => _report(messageText: m.text),
                child: Container(
                  margin: const EdgeInsets.only(bottom: GoYoSpace.sm),
                  padding: const EdgeInsets.symmetric(
                      horizontal: GoYoSpace.md + 2, vertical: GoYoSpace.sm + 2),
                  constraints: BoxConstraints(maxWidth: maxBubble),
                  decoration: BoxDecoration(
                    // Flat, like every conversation: sent in the call to
                    // action's colours, received on the floating surface so
                    // it parts from the page in both themes.
                    color: m.mine ? GoYo.ctaFill : GoYo.floatSurface,
                    borderRadius: BorderRadius.circular(GoYoRadius.control),
                    border: m.mine ? null : Border.all(color: GoYo.line),
                  ),
                  child: SafeMessageText(
                    m.text,
                    warn: !m.mine,
                    style: GoYoType.body
                        .copyWith(color: m.mine ? GoYo.onCta : GoYo.ink),
                  ),
                ),
              ),
            );
            // Status, not an error: it goes as soon as they are in reach.
            if (!m.pending) return bubble;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                bubble,
                Padding(
                  padding: const EdgeInsets.only(bottom: GoYoSpace.sm),
                  child: Text('Waiting to send', style: GoYoType.caption),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// The message box for a connection; for anyone else, the request step
  /// that stands in its place.
  Widget _composer() {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _contacts.connections,
        _contacts.incoming,
        _contacts.outgoing,
        _contacts.mode,
        chat.reach,
        chat.name,
      ]),
      builder: (_, _) {
        final name = chat.name.value;
        if (_contacts.isConnection(_node)) return _messageBox();
        final theirs = _contacts.requestFrom(_node);
        if (theirs != null) {
          return _lockedBar(
            icon: Icons.mark_email_unread_rounded,
            text: '$name wants to connect. Accept to reply.',
            actions: [
              SoftButton.primary(
                label: 'Accept',
                compact: true,
                onPressed: () => _mesh.acceptRequest(_node),
              ),
              SoftButton.tertiary(
                label: 'Decline',
                compact: true,
                onPressed: () async {
                  final navigator = Navigator.of(context);
                  await _mesh.declineRequest(_node);
                  navigator.maybePop();
                },
              ),
            ],
          );
        }
        final sent = _contacts.outgoing.value[_node];
        if (sent != null && !sent.isExpired(DateTime.now())) {
          return _lockedBar(
            icon: Icons.schedule_rounded,
            text: 'Waiting for $name to accept your request.',
          );
        }
        // A request goes over a direct link and carries this phone's name,
        // which only Discoverable shares; and only a Discoverable phone takes
        // one. Anywhere else the button would send something nobody gets.
        final inRange = chat.reach.value == MeshReach.direct;
        final canAsk =
            inRange && _contacts.mode.value == NearbyMode.discoverable;
        return _lockedBar(
          icon: Icons.lock_outline_rounded,
          text: canAsk
              ? 'You can chat once $name accepts a message request.'
              : inRange
                  ? 'You can chat once you’re connected. Switch to '
                      'Discoverable to send $name a request.'
                  : 'You can chat once you’re connected. Send $name a request '
                      'when you’re nearby.',
          actions: [
            if (canAsk)
              SoftButton.primary(
                label: 'Send a request',
                compact: true,
                onPressed: () => sendNearbyRequest(context, _mesh,
                    nodeId: _node, name: name),
              ),
          ],
        );
      },
    );
  }

  Widget _lockedBar({
    required IconData icon,
    required String text,
    List<Widget> actions = const [],
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          GoYoSpace.lg, GoYoSpace.xs, GoYoSpace.lg, GoYoSpace.md),
      child: SoftSurface(
        radius: GoYoRadius.card,
        padding: const EdgeInsets.all(GoYoSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: GoYoIconSize.regular, color: GoYo.textMuted),
                const SizedBox(width: GoYoSpace.md),
                Expanded(child: Text(text, style: GoYoType.subtle)),
              ],
            ),
            if (actions.isNotEmpty) ...[
              const SizedBox(height: GoYoSpace.md),
              Wrap(
                spacing: GoYoSpace.sm,
                runSpacing: GoYoSpace.sm,
                children: actions,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _messageBox() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          GoYoSpace.md, GoYoSpace.xs, GoYoSpace.md, GoYoSpace.md),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _input,
              style: GoYoType.body,
              cursorColor: GoYo.accent,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              decoration: softInputDecoration(
                hint: 'Message…',
                radius: GoYoRadius.card,
                contentPadding: const EdgeInsets.symmetric(
                    horizontal: GoYoSpace.lg, vertical: GoYoSpace.md),
              ),
            ),
          ),
          const SizedBox(width: GoYoSpace.sm),
          SoftIconButton(
            icon: Icons.send_rounded,
            tooltip: 'Send',
            filled: true,
            circle: true,
            onPressed: _send,
          ),
        ],
      ),
    );
  }
}
