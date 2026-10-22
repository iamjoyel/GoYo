import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'services/mesh_service.dart';
import 'widgets/action_popover.dart';
import 'widgets/mesh_moderation_sheet.dart';
import 'widgets/soft.dart';

/// A 1:1 offline nearby chat (end-to-end encrypted) with one person, whichever
/// way each message travels: a direct Bluetooth link either way round, or
/// routed through other phones. It is keyed by the person, so a reply never
/// lands on a different screen from the one that is open.
class NearbyChatPage extends StatefulWidget {
  final MeshConversation chat;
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

  MeshConversation get chat => widget.chat;

  void _send() {
    final t = _input.text.trim();
    if (t.isEmpty) return;
    MeshService.instance.sendTo(chat.nodeId, t);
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

  /// Report or block them. Blocking pops the chat — it no longer exists.
  Future<void> _openModeration({String? messageText}) async {
    await showMeshModerationSheet(
      context,
      nodeId: chat.nodeId,
      name: chat.name.value,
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
        nodeId: chat.nodeId, name: chat.name.value);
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
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ValueListenableBuilder<String>(
              valueListenable: chat.name,
              builder: (_, name, _) => Text(name, style: GoYoType.heading),
            ),
            ValueListenableBuilder<MeshReach>(
              valueListenable: chat.reach,
              builder: (_, reach, _) => Row(
                children: [
                  Icon(Icons.lock_rounded, size: GoYoIconSize.small, color: GoYo.accent),
                  const SizedBox(width: 3),
                  Text(
                      switch (reach) {
                        MeshReach.direct => 'Offline · end-to-end encrypted',
                        MeshReach.relayed => 'Offline · encrypted · via mesh relay',
                        MeshReach.away => 'Not in range · messages send when they are',
                      },
                      style: TextStyle(fontSize: 11, color: GoYo.textMuted)),
                ],
              ),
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
                    child: SoftEmptyState(
                      icon: Icons.bluetooth_connected_rounded,
                      title: 'Say hi to ${chat.name.value}',
                      message: 'Over Bluetooth — no signal needed.',
                    ),
                  );
                }
                return ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.all(14),
                  itemCount: msgs.length,
                  itemBuilder: (_, i) {
                    final m = msgs[i];
                    final bubble = Align(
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
                            // Flat, like every conversation: sent in the call
                            // to action's colours, received on the floating
                            // surface so it parts from the page in both themes.
                            color: m.mine ? GoYo.ctaFill : GoYo.floatSurface,
                            borderRadius: BorderRadius.circular(GoYoRadius.control),
                            border: m.mine ? null : Border.all(color: GoYo.line),
                          ),
                          child: Text(
                            m.text,
                            style: GoYoType.body.copyWith(color: m.mine ? GoYo.onCta : GoYo.ink),
                          ),
                        ),
                      ),
                    );
                    // Status, not an error: it goes as soon as they are in
                    // reach, directly or through another phone.
                    if (m.pending) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          bubble,
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text('Waiting to send',
                                style: GoYoType.caption.copyWith(color: GoYo.textMuted)),
                          ),
                        ],
                      );
                    }
                    return bubble;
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
                            horizontal: 16, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SoftIconButton(
                    icon: Icons.send_rounded,
                    tooltip: 'Send',
                    filled: true,
                    circle: true,
                    onPressed: _send,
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
