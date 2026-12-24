import 'package:flutter/material.dart';

import '../app_theme.dart';
import 'action_popover.dart';

/// Ask why something in a chat is being reported. Null when they think better
/// of it.
///
/// [quoted] is the thing itself, so that it is plain WHICH message, name or
/// photo this is about: the reasons alone could belong to any of them.
Future<String?> askReportReason(
  BuildContext context, {
  required String title,
  String? quoted,
}) async {
  String? reason;
  await ActionPopover.show(
    context: context,
    header: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: GoYoType.heading),
        if (quoted != null) ...[
          const SizedBox(height: 4),
          Text(quoted.length > 80 ? '${quoted.substring(0, 80)}…' : quoted,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GoYoType.subtle),
        ],
      ],
    ),
    actions: [
      for (final (icon, label) in const [
        (Icons.report_gmailerrorred_rounded, 'Harassment or abuse'),
        (Icons.no_adult_content_rounded, 'Sexual or explicit content'),
        (Icons.link_off_rounded, 'Scam, spam or solicitation'),
        (Icons.warning_amber_rounded, 'Threat or violence'),
        (Icons.more_horiz_rounded, 'Something else'),
      ])
        PopoverAction(
          icon: icon,
          label: label,
          // Reporting is consequential and has no undo, so every reason
          // carries the destructive treatment rather than only the last.
          destructive: true,
          onSelected: () => reason = label,
        ),
    ],
  );
  return reason;
}
