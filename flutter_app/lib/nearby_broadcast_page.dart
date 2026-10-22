import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'services/mesh_service.dart';
import 'widgets/mesh_moderation_sheet.dart';
import 'widgets/soft.dart';

/// Nearby Broadcast (Phase 2): a message here floods the whole nearby mesh —
/// relayed phone-to-phone beyond direct Bluetooth range, no internet.
class NearbyBroadcastPage extends StatefulWidget {
  const NearbyBroadcastPage({super.key});

  @override
  State<NearbyBroadcastPage> createState() => _NearbyBroadcastPageState();
}

class _NearbyBroadcastPageState extends State<NearbyBroadcastPage> {
  final _mesh = MeshService.instance;
  final _input = TextEditingController();
  final _scroll = ScrollController();

  void _send() {
    final t = _input.text.trim();
    if (t.isEmpty) return;
    if (!_mesh.enabled.value) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Turn on Offline Nearby first to broadcast')));
      return;
    }
    _mesh.broadcast(t);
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
        title: Text('Nearby Broadcast', style: GoYoType.heading),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            color: GoYo.surfaceInset,
            child: Row(
              children: [
                Icon(Icons.campaign_rounded, size: GoYoIconSize.regular, color: GoYo.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Reaches everyone nearby, relayed phone-to-phone beyond '
                    'direct range — no internet. Long-press a message to '
                    'report or block the sender.',
                    style: GoYoType.caption.copyWith(color: GoYo.textMuted),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ValueListenableBuilder<List<BroadcastMsg>>(
              valueListenable: _mesh.broadcasts,
              builder: (_, msgs, _) {
                if (msgs.isEmpty) {
                  return const Center(
                    child: SoftEmptyState(
                      icon: Icons.campaign_outlined,
                      title: 'No broadcasts yet',
                      message: 'Say something to everyone nearby.',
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
                      child: GestureDetector(
                        onLongPress: m.mine
                            ? null
                            : () => showMeshModerationSheet(
                                  context,
                                  nodeId: m.fromNode ?? '',
                                  name: m.from,
                                  surface: 'broadcast',
                                  messageText: m.text,
                                ),
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          constraints: BoxConstraints(
                              maxWidth:
                                  MediaQuery.of(context).size.width * 0.75),
                          decoration: BoxDecoration(
                            // Flat, like every conversation: sent in the call
                            // to action's colours, received on the floating
                            // surface so it parts from the page in both themes.
                            color: m.mine ? GoYo.ctaFill : GoYo.floatSurface,
                            borderRadius: BorderRadius.circular(GoYoRadius.control),
                            border: m.mine ? null : Border.all(color: GoYo.line),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (!m.mine)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 2),
                                  child: Text(m.from,
                                      style: GoYoType.caption.copyWith(
                                          fontWeight: FontWeight.w800,
                                          color: GoYo.accent)),
                                ),
                              Text(m.text,
                                  style: GoYoType.body.copyWith(color: m.mine ? GoYo.onCta : GoYo.ink)),
                            ],
                          ),
                        ),
                      ),
                    );
                    // Ours, and no phone was in range to take it: say so
                    // rather than let it look delivered.
                    if (m.mine && m.reached == 0) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          bubble,
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text('No one in range',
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
                        hint: 'Broadcast to everyone nearby…',
                        radius: GoYoRadius.card,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SoftIconButton(
                    icon: Icons.campaign_rounded,
                    tooltip: 'Broadcast',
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
