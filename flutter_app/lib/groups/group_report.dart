/// Reporting a group's name or photo.
library;

import 'package:flutter/material.dart';

import '../widgets/action_popover.dart';
import '../widgets/report_reasons.dart';
import 'group_api.dart';

/// Ask what about the group is wrong, then why, and tell the server. For
/// somebody in the group, or invited to it.
Future<void> reportGroup(
  BuildContext context, {
  required GlobalKey anchorKey,
  required String ref,
  required String name,
  required String? photoUrl,
}) async {
  // Read now: the app's own, so it outlives the page.
  final messenger = ScaffoldMessenger.of(context);
  final photo = photoUrl;

  Future<void> report(String title, String? quoted,
      Future<void> Function(String reason) send) async {
    final reason = await askReportReason(context, title: title, quoted: quoted);
    if (reason == null) return;
    String line;
    try {
      await send(reason);
      line = 'Reported. Our team will review this group.';
    } on GroupFailure catch (e) {
      // Said, so that nobody waits for an answer to a report we never got.
      line = 'Not reported. ${e.message}';
    }
    messenger.showSnackBar(SnackBar(content: Text(line)));
  }

  await ActionPopover.show(
    context: context,
    anchorKey: anchorKey,
    actions: [
      PopoverAction(
        icon: Icons.flag_rounded,
        label: 'Report the name',
        destructive: true,
        onSelected: () => report('Report this group name', name,
            (why) => const GroupApi().reportName(ref, name, reason: why)),
      ),
      if (photo != null)
        PopoverAction(
          icon: Icons.flag_rounded,
          label: 'Report the photo',
          destructive: true,
          onSelected: () => report('Report this group photo', null,
              (why) => const GroupApi().reportPhoto(ref, photo, reason: why)),
        ),
    ],
  );
}
