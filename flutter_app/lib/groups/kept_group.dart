/// The chat of a group they are out of, which they still have to read.
library;

import 'package:flutter/material.dart';

import '../widgets/soft.dart';
import 'group_api.dart';
import 'group_models.dart';
import 'group_tiles.dart';

/// Its row in the chat list. Never the group's photo, which may be another by
/// now.
class KeptGroupTile extends StatelessWidget {
  const KeptGroupTile({
    super.key,
    required this.kept,
    required this.onTap,
    required this.onHeld,
  });

  final KeptGroup kept;
  final VoidCallback onTap;

  /// With the middle of the row, for a menu to grow from.
  final ValueChanged<Offset> onHeld;

  @override
  Widget build(BuildContext context) => ChatListRow(
        leading: const GroupAvatar(photoUrl: null),
        title: kept.name,
        preview: kept.how,
        unread: 0,
        over: true,
        onTap: onTap,
        onLongPress: () {
          final box = context.findRenderObject();
          if (box is RenderBox && box.hasSize) {
            onHeld(box.localToGlobal(box.size.center(Offset.zero)));
          }
        },
      );
}

/// Ask, and delete it for this traveller alone. True when it is gone; when it
/// did not work, that is said here.
Future<bool> deleteKeptChat(BuildContext context, KeptGroup kept) async {
  final messenger = ScaffoldMessenger.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Delete this chat?'),
      content: const Text("It is deleted for you, and you can't get it back. "
          'The others keep theirs.'),
      actions: [
        SoftButton.tertiary(
          label: 'Cancel',
          compact: true,
          onPressed: () => Navigator.pop(ctx, false),
        ),
        SoftButton.destructive(
          label: 'Delete',
          compact: true,
          onPressed: () => Navigator.pop(ctx, true),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  try {
    await const GroupApi().deleteKept(kept.ref);
    return true;
  } on GroupFailure catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Not deleted. ${e.message}')));
    return false;
  }
}
