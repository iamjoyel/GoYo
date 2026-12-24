/// How groups look in the chat list.
library;

import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../services/server_time.dart';
import '../widgets/soft.dart';
import '../widgets/user_avatar.dart';
import 'group_lines.dart';
import 'group_models.dart';
import 'group_report.dart';

/// Chats, groups and [kept] ones as one list, the latest first. [matches] are
/// the maps `/api/connect/matches` sends.
///
/// With no group the chats keep the order the server gave them.
List<Object> latestFirst(
    List<Map<String, dynamic>> matches, List<GroupSummary> groups,
    [List<KeptGroup> kept = const []]) {
  if (groups.isEmpty && kept.isEmpty) return matches;
  final never = DateTime.fromMillisecondsSinceEpoch(0);
  final rows = <(DateTime, Object)>[
    for (final m in matches)
      (
        ServerTime.parse(m['last_message'] is Map
                ? m['last_message']['created_at']
                : m['matched_at']) ??
            never,
        m,
      ),
    for (final g in groups)
      (ServerTime.parse(g.lastMessage?.createdAt) ?? never, g),
    for (final k in kept) (ServerTime.parse(k.leftAt) ?? never, k),
  ];
  // A sort may swap two of the same second, and the list would jump.
  final order = List.generate(rows.length, (i) => i)
    ..sort((a, b) {
      final later = rows[b].$1.compareTo(rows[a].$1);
      return later != 0 ? later : a - b;
    });
  return [for (final i in order) rows[i].$2];
}

/// "1 person", "4 people".
String peopleLine(int people) => people == 1 ? '1 person' : '$people people';

/// A group's photo, or the glyph every group without one has.
class GroupAvatar extends StatelessWidget {
  const GroupAvatar({super.key, required this.photoUrl, this.radius = 24});

  final String? photoUrl;
  final double radius;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return UserAvatar(
      path: photoUrl,
      radius: radius,
      placeholder:
          Icon(Icons.groups_rounded, size: radius * 1.1, color: GoYo.accent),
    );
  }
}

/// One chat in the list, with a friend or with a group.
class ChatListRow extends StatelessWidget {
  const ChatListRow({
    super.key,
    required this.leading,
    required this.title,
    required this.preview,
    required this.unread,
    required this.onTap,
    this.muted = false,
    this.over = false,
    this.onLongPress,
  });

  final Widget leading;
  final String title;
  final String preview;
  final int unread;

  /// Says so, and counts what is unread in a quiet colour.
  final bool muted;

  /// Nothing more will come of it, so it stands back from the others.
  final bool over;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return SoftPressable(
      onTap: onTap,
      onLongPress: onLongPress,
      scale: false,
      // A flat row inside the Chats group: the group is the one raised
      // surface, and a press tints the row rather than lifting it.
      builder: (context, s) => AnimatedContainer(
        duration: GoYoMotion.press,
        color:
            s.pressed ? GoYo.ink.withValues(alpha: 0.05) : Colors.transparent,
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.lg, vertical: GoYoSpace.md),
        child: Row(
          children: [
            leading,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: over
                          ? GoYoType.strong.copyWith(color: GoYo.textMuted)
                          : GoYoType.strong),
                  const SizedBox(height: 2),
                  Text(
                    preview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoYoType.caption.copyWith(
                        color: unread > 0 ? GoYo.ink : GoYo.textMuted),
                  ),
                ],
              ),
            ),
            if (muted) ...[
              const SizedBox(width: GoYoSpace.sm),
              Icon(Icons.notifications_off_rounded,
                  semanticLabel: 'Muted',
                  size: GoYoIconSize.small,
                  color: GoYo.textMuted),
            ],
            if (unread > 0) ...[
              const SizedBox(width: GoYoSpace.sm),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: muted ? GoYo.surfaceInset : GoYo.ctaFill,
                  borderRadius: BorderRadius.circular(GoYoRadius.pill),
                ),
                child: Text('$unread',
                    semanticsLabel: '$unread unread',
                    style: GoYoType.caption.copyWith(
                        fontWeight: FontWeight.w800,
                        color: muted ? GoYo.ink : GoYo.onCta)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A group they are invited to, waiting for an answer.
class GroupInvitationCard extends StatefulWidget {
  const GroupInvitationCard({
    super.key,
    required this.invitation,
    required this.onJoin,
    required this.onDecline,
    this.answering = false,
    this.hasOldChat = false,
  });

  final GroupInvitation invitation;
  final VoidCallback onJoin;
  final VoidCallback onDecline;

  /// Their answer is on its way, so neither button takes another.
  final bool answering;

  /// They were in it before and still have that chat, which joining replaces.
  final bool hasOldChat;

  @override
  State<GroupInvitationCard> createState() => _GroupInvitationCardState();
}

class _GroupInvitationCardState extends State<GroupInvitationCard> {
  final _moreKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final GroupInvitationCard(
      :invitation,
      :answering,
      :hasOldChat,
      :onJoin,
      :onDecline
    ) = widget;
    final by = invitation.invitedBy?.name ?? '';
    return SoftSurface(
      radius: GoYoRadius.card,
      padding: const EdgeInsets.all(GoYoSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              GroupAvatar(photoUrl: invitation.photoUrl),
              const SizedBox(width: GoYoSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(invitation.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GoYoType.strong),
                    const SizedBox(height: 2),
                    Text(
                      '${by.isEmpty ? 'You are invited' : '$by invited you'}'
                      ' · ${peopleLine(invitation.people)}',
                      style: GoYoType.caption,
                    ),
                  ],
                ),
              ),
              IconButton(
                key: _moreKey,
                tooltip: 'Report this group',
                icon: Icon(Icons.flag_outlined,
                    size: GoYoIconSize.regular, color: GoYo.textMuted),
                onPressed: () => reportGroup(context,
                    anchorKey: _moreKey,
                    ref: invitation.ref,
                    name: invitation.name,
                    photoUrl: invitation.photoUrl),
              ),
            ],
          ),
          if (invitation.hasBlocked) ...[
            const SizedBox(height: GoYoSpace.md),
            const SoftNotice.warning(
              message: 'Someone you blocked is in this group. They would see '
                  'you and what you write.',
            ),
          ],
          if (hasOldChat) ...[
            const SizedBox(height: GoYoSpace.md),
            const SoftNotice.info(
              message: 'You were in this group before. If you join, the chat '
                  'starts again and your old one goes.',
            ),
          ],
          const SizedBox(height: GoYoSpace.md),
          Row(
            children: [
              Expanded(
                child: SoftButton.secondary(
                  label: 'Decline',
                  compact: true,
                  expand: true,
                  onPressed: answering ? null : onDecline,
                ),
              ),
              const SizedBox(width: GoYoSpace.md),
              Expanded(
                child: SoftButton.primary(
                  label: 'Join',
                  compact: true,
                  expand: true,
                  onPressed: answering ? null : onJoin,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The row a group has in the list.
class GroupTile extends StatelessWidget {
  const GroupTile({
    super.key,
    required this.group,
    required this.preview,
    required this.onTap,
  });

  final GroupSummary group;

  /// From [groupPreviews].
  final String? preview;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ChatListRow(
        leading: GroupAvatar(photoUrl: group.photoUrl),
        title: group.name,
        preview: preview ?? '',
        unread: group.unread,
        muted: group.muted,
        onTap: onTap,
      );
}
