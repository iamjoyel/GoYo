import 'package:flutter/material.dart';

import 'action_popover.dart';

/// Ask how long a chat or a group is to be silent, in a card that grows out of
/// [anchorKey]. [onChosen] gets the hours, or null for until they turn it back
/// on. Nothing is called when they choose nothing.
void askHowLongToMute(
  BuildContext context, {
  required GlobalKey anchorKey,
  required ValueChanged<double?> onChosen,
}) =>
    ActionPopover.show(
      context: context,
      anchorKey: anchorKey,
      actions: [
        for (final (label, hours) in const [
          ('For 8 hours', 8.0),
          ('For a week', 168.0),
          ('Until I turn it back on', null),
        ])
          PopoverAction(
            icon: Icons.notifications_off_rounded,
            label: label,
            onSelected: () => onChosen(hours),
          ),
      ],
    );
