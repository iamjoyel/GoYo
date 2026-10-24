import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../services/mesh_report_queue.dart';
import '../services/mesh_service.dart';
import 'action_popover.dart';
import 'soft.dart';

/// The one Report / Block sheet for Offline Nearby, shared by the Nearby list,
/// the requests and the 1:1 chat — so the action is in reach wherever a
/// message can be seen.
///
/// Reporting works offline: the report is written to disk and delivered when
/// the network returns ([MeshReportQueue]). Blocking is always immediate,
/// because it is enforced on this device.
Future<void> showMeshModerationSheet(
  BuildContext context, {
  required String nodeId,
  required String name,
  required String surface, // 'chat' | 'people'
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

  String? action;
  await ActionPopover.show(
    context: context,
    header: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Report $name', style: GoYoType.heading),
        const SizedBox(height: 4),
        Text(
          'Reports go to GoYo moderation. With no signal the report is saved '
          'and sent once you are back online.',
          style: GoYoType.caption,
        ),
      ],
    ),
    actions: [
      for (final r in MeshReportQueue.reasons)
        PopoverAction(
          icon: Icons.flag_rounded,
          label: r,
          destructive: true,
          onSelected: () => action = r,
        ),
      PopoverAction(
        icon: Icons.block_rounded,
        label: 'Block instead',
        destructive: true,
        onSelected: () => action = '__block__',
      ),
    ],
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
    reason: action!,
    context: surface,
    messageText: messageText,
  );

  if (!context.mounted) return;
  // Reporting someone you then keep seeing is a poor outcome, so offer the
  // block right here rather than making them find it again.
  final alsoBlock = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: GoYo.floatSurface,
      title: Text('Report filed', style: TextStyle(color: GoYo.ink)),
      content: Text(
        'Thanks. It goes to GoYo moderation now, or as soon as you are back '
        'online. Block $name too, so they can no longer find or message you?',
        style: TextStyle(color: GoYo.textMuted),
      ),
      actions: [
        SoftButton.tertiary(
          label: 'Not now',
          compact: true,
          onPressed: () => Navigator.pop(ctx, false),
        ),
        SoftButton.destructive(
          label: 'Block',
          compact: true,
          onPressed: () => Navigator.pop(ctx, true),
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
      backgroundColor: GoYo.floatSurface,
      title: Text('Block $name?', style: TextStyle(color: GoYo.ink)),
      content: Text(
        "They won't be able to find or message you on Offline Connect, and "
        "their requests are deleted. They aren't told. You can undo this in "
        'Offline Connect › Privacy & safety.',
        style: TextStyle(color: GoYo.textMuted),
      ),
      actions: [
        SoftButton.tertiary(
          label: 'Cancel',
          compact: true,
          onPressed: () => Navigator.pop(ctx, false),
        ),
        SoftButton.destructive(
          label: 'Block',
          compact: true,
          onPressed: () => Navigator.pop(ctx, true),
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
