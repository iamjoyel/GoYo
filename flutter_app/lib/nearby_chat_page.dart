import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'services/mesh_service.dart';
import 'widgets/action_popover.dart';
import 'widgets/mesh_moderation_sheet.dart';

/// A 1:1 offline nearby chat (end-to-end encrypted) — works for both a direct
/// Bluetooth link and a routed, multi-hop conversation.
class NearbyChatPage extends StatefulWidget {
  final ChatTarget chat;
  const NearbyChatPage({super.key, required this.chat});

  @override
  State<NearbyChatPage> createState() => _NearbyChatPageState();
}

class _NearbyChatPageState extends State<NearbyChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  /// Anchors the overflow menu to its button, so the card unfolds out of the
  /// control that summoned it.
  final GlobalKey _moreKey = GlobalKey();

  ChatTarget get chat => widget.chat;

  void _send() {
    final t = _input.text.trim();
    if (t.isEmpty) return;
    chat.send(t);
    _input.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: GoYoMotion.quick, curve: Curves.easeOut);
      }
    });
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// The node id of the person on the other end. A routed chat is keyed by it;
  /// a direct BLE chat learns it from the encrypted handshake.
  String get _peerNodeId => chat is RoutedChat
      ? (chat as RoutedChat).nodeId
      : ((chat as MeshChat).peerNodeId ?? '');

  /// Report or block them. Blocking pops the chat — it no longer exists.
  Future<void> _openModeration({String? messageText}) async {
    await showMeshModerationSheet(
      context,
      nodeId: _peerNodeId,
      name: chat.name,
      surface: 'chat',
      messageText: messageText ?? _lastReceivedText(),
      onBlocked: () {
        if (mounted) Navigator.of(context).pop();
      },
    );
  }

  /// Block them and leave the chat — once blocked the conversation is gone.
  Future<void> _blockAndClose() async {
    final navigator = Navigator.of(context);
    final blocked = await confirmBlockMeshPerson(context,
        nodeId: _peerNodeId, name: chat.name);
    if (blocked && mounted) navigator.pop();
  }

  /// Default evidence for a report with no specific message picked: the most
  /// recent thing they sent.
  String? _lastReceivedText() {
    for (final m in chat.messages.value.reversed) {
      if (!m.mine) return m.text;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.bg,
      appBar: AppBar(
        backgroundColor: GoYo.card,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(chat.name, style: const TextStyle(fontSize: 16)),
            Row(
              children: [
                Icon(Icons.lock_rounded, size: 11, color: GoYo.verdigrisDeep),
                const SizedBox(width: 3),
                Text(
                    chat.routed
                        ? 'Offline · encrypted · via mesh relay'
                        : 'Offline · end-to-end encrypted',
                    style: TextStyle(fontSize: 11, color: GoYo.textMuted)),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            key: _moreKey,
            tooltip: 'More',
            icon: Icon(Icons.more_vert_rounded, color: GoYo.ink),
            onPressed: () => ActionPopover.show(
              context: context,
              anchorKey: _moreKey,
              actions: [
                // Reporting is recoverable and Blocking is not, so only the
                // second is coloured — marking both would make neither read
                // as the dangerous one.
                PopoverAction(
                  icon: Icons.flag_rounded,
                  label: 'Report',
                  onSelected: _openModeration,
                ),
                PopoverAction(
                  icon: Icons.block_rounded,
                  label: 'Block',
                  destructive: true,
                  onSelected: _blockAndClose,
                ),
              ],
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ValueListenableBuilder<List<ChatMessage>>(
              valueListenable: chat.messages,
              builder: (_, msgs, _) {
                if (msgs.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.bluetooth_connected_rounded,
                              size: 40, color: GoYo.textMuted),
                          const SizedBox(height: 10),
                          Text('Say hi to ${chat.name} — over Bluetooth, no signal needed.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: GoYo.textMuted,
                                  fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  );
                }
                return ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.all(14),
                  itemCount: msgs.length,
                  itemBuilder: (_, i) {
                    final m = msgs[i];
                    return Align(
                      alignment:
                          m.mine ? Alignment.centerRight : Alignment.centerLeft,
                      // Long-press a message they sent to report that exact
                      // message — the server never saw it, so the report has
                      // to carry the text as evidence.
                      child: GestureDetector(
                        onLongPress: m.mine
                            ? null
                            : () => _openModeration(messageText: m.text),
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          constraints: BoxConstraints(
                              maxWidth:
                                  MediaQuery.of(context).size.width * 0.72),
                          decoration: BoxDecoration(
                            color: m.mine ? GoYo.verdigris : GoYo.card,
                            borderRadius: BorderRadius.circular(GoYoRadius.control),
                            border: m.mine ? null : Border.all(color: GoYo.line),
                          ),
                          child: Text(
                            m.text,
                            style: TextStyle(
                                color: m.mine ? GoYo.abyss : GoYo.ink,
                                fontSize: 14),
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      style: TextStyle(color: GoYo.ink),
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        hintText: 'Message…',
                        hintStyle: TextStyle(color: GoYo.textMuted),
                        filled: true,
                        fillColor: GoYo.card,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(GoYoRadius.card),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 10),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: _send,
                    child: Container(
                      width: 46,
                      height: 46,
                      decoration: const BoxDecoration(
                          color: GoYo.verdigris, shape: BoxShape.circle),
                      child: const Icon(Icons.send_rounded,
                          color: GoYo.abyss, size: 20),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
