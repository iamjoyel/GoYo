import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'services/mesh_service.dart';
import 'widgets/mesh_moderation_sheet.dart';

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
      backgroundColor: GoYo.bg,
      appBar: AppBar(
        backgroundColor: GoYo.card,
        title: const Text('Nearby Broadcast'),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            color: GoYo.verdigris.withValues(alpha: 0.08),
            child: Row(
              children: [
                Icon(Icons.campaign_rounded, size: 18, color: GoYo.verdigrisDeep),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Reaches everyone nearby, relayed phone-to-phone beyond '
                    'direct range — no internet. Long-press a message to '
                    'report or block the sender.',
                    style: TextStyle(fontSize: 12, color: GoYo.textMuted),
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
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.campaign_outlined,
                              size: 40, color: GoYo.textMuted),
                          const SizedBox(height: 10),
                          Text('No broadcasts yet — say something to everyone nearby.',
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
                            color: m.mine ? GoYo.verdigris : GoYo.card,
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
                                      style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                          color: GoYo.verdigrisDeep)),
                                ),
                              Text(m.text,
                                  style: TextStyle(
                                      color: m.mine ? GoYo.abyss : GoYo.ink,
                                      fontSize: 14)),
                            ],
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
                        hintText: 'Broadcast to everyone nearby…',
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
                      child: const Icon(Icons.campaign_rounded,
                          color: GoYo.abyss, size: 22),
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
