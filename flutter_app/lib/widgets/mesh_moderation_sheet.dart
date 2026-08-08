import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../services/mesh_report_queue.dart';
import '../services/mesh_service.dart';

/// The one Report / Block sheet for Offline Nearby, shared by the people list,
/// the 1:1 chat and the broadcast feed — so the action is in reach wherever a
/// message can be seen.
///
/// Reporting works offline: the report is written to disk and delivered when
/// the network returns ([MeshReportQueue]). Blocking is always immediate,
/// because it is enforced on this device.
Future<void> showMeshModerationSheet(
  BuildContext context, {
  required String nodeId,
  required String name,
  required String surface, // 'chat' | 'broadcast' | 'people'
  String? messageText,
  VoidCallback? onBlocked,
}) async {
  if (nodeId.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text(
          "This person's device hasn't identified itself yet — try again in a moment."),
    ));
    return;
  }

  final action = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: GoYo.card,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text('Report $name',
                style: GoogleFonts.inter(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: GoYo.ink)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              'Reports are sent to GoYo moderation. If you have no signal, '
              'the report is saved and sent as soon as you are back online.',
              style: TextStyle(fontSize: 11.5, color: GoYo.textMuted),
            ),
          ),
          for (final r in MeshReportQueue.reasons)
            ListTile(
              leading: Icon(Icons.flag_rounded, size: 19, color: GoYo.danger),
              title: Text(r, style: TextStyle(fontSize: 14, color: GoYo.ink)),
              onTap: () => Navigator.pop(ctx, r),
            ),
          Divider(height: 1, color: GoYo.line),
          ListTile(
            leading: Icon(Icons.block_rounded, size: 19, color: GoYo.danger),
            title: Text('Block instead',
                style: TextStyle(
                    fontSize: 14,
                    color: GoYo.ink,
                    fontWeight: FontWeight.w700)),
            subtitle: Text(
                'They disappear from Offline Nearby and can no longer message you',
                style: TextStyle(fontSize: 11.5, color: GoYo.textMuted)),
            onTap: () => Navigator.pop(ctx, '__block__'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );

  if (action == null || !context.mounted) return;

  if (action == '__block__') {
    await _blockWithConfirm(context, nodeId: nodeId, name: name);
    if (context.mounted) onBlocked?.call();
    return;
  }

  final prefs = await SharedPreferences.getInstance();
  final email = prefs.getString('user_email') ?? '';
  await MeshReportQueue.instance.fileReport(
    reporterEmail: email,
    nodeId: nodeId,
    peerName: name,
    reason: action,
    context: surface,
    messageText: messageText,
  );

  if (!context.mounted) return;
  // Reporting someone you then keep seeing is a poor outcome, so offer the
  // block right here rather than making them find it again.
  final alsoBlock = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: GoYo.card,
      title: Text('Report filed', style: TextStyle(color: GoYo.ink)),
      content: Text(
        'Thanks — this has been sent to moderation. Would you also like to '
        'block $name so you stop seeing them nearby?',
        style: TextStyle(color: GoYo.textMuted),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Not now')),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text('Block', style: TextStyle(color: GoYo.danger)),
        ),
      ],
    ),
  );
  if (alsoBlock == true && context.mounted) {
    await MeshService.instance.blockPerson(nodeId, name);
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$name blocked')));
      onBlocked?.call();
    }
  }
}

/// Confirm-then-block, used by the sheet and by a direct "Block" tap.
Future<bool> _blockWithConfirm(BuildContext context,
    {required String nodeId, required String name}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: GoYo.card,
      title: Text('Block $name?', style: TextStyle(color: GoYo.ink)),
      content: Text(
        "They'll disappear from Offline Nearby, their broadcasts stop showing, "
        'and neither of you can message the other. You can undo this in '
        'Blocked travellers.',
        style: TextStyle(color: GoYo.textMuted),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel')),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text('Block',
              style: TextStyle(
                  color: GoYo.danger, fontWeight: FontWeight.w700)),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  await MeshService.instance.blockPerson(nodeId, name);
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$name blocked')));
  }
  return true;
}

/// Public entry point for a straight "Block" tap (no report step).
Future<bool> confirmBlockMeshPerson(BuildContext context,
        {required String nodeId, required String name}) =>
    _blockWithConfirm(context, nodeId: nodeId, name: name);
