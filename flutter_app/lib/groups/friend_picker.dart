/// Choosing friends for a group.
library;

import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../widgets/soft.dart';
import '../widgets/user_avatar.dart';
import 'group_api.dart';
import 'group_models.dart';

/// Everybody they are connected with, to tick, under whatever [header] the page
/// needs above them. The whole of it scrolls as one.
class FriendPicker extends StatefulWidget {
  const FriendPicker({
    super.key,
    required this.email,
    required this.selected,
    required this.onChanged,
    required this.room,
    this.header,
    this.already = const {},
    this.enabled = true,
  });

  final String email;

  /// The ids ticked so far. The page holds them, so that they outlive a list
  /// that has to be loaded again.
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;

  /// How many may be ticked at most.
  final int room;
  final Widget? header;

  /// Who is in the group or invited: shown, and not to be ticked.
  final Set<String> already;
  final bool enabled;

  @override
  State<FriendPicker> createState() => _FriendPickerState();
}

class _FriendPickerState extends State<FriendPicker> {
  final _search = TextEditingController();
  List<GroupPerson>? _friends;
  String? _failure;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_failure != null) setState(() => _failure = null);
    try {
      final friends = await const GroupApi().friends(widget.email);
      if (mounted) setState(() => _friends = friends);
    } on GroupFailure catch (e) {
      if (mounted) setState(() => _failure = e.message);
    }
  }

  void _toggle(GroupPerson friend) {
    final next = {...widget.selected};
    if (!next.remove(friend.id)) {
      if (next.length >= widget.room) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(
              content: Text('A group can have up to $maxGroupPeople people, '
                  'open invitations included.')));
        return;
      }
      next.add(friend.id);
    }
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final friends = _friends;
    final wanted = _search.text.trim().toLowerCase();
    final shown = [
      for (final f in friends ?? const <GroupPerson>[])
        if (f.name.toLowerCase().contains(wanted)) f,
    ];
    return CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        if (widget.header != null) SliverToBoxAdapter(child: widget.header),
        if (_failure != null)
          SliverToBoxAdapter(
            child: SoftNotice.error(
              title: "Couldn't load your friends",
              message: _failure!,
              action: SoftButton.secondary(
                  label: 'Try again', compact: true, onPressed: _load),
            ),
          )
        else if (friends == null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(GoYoSpace.xxl),
              child: Center(
                  child: CircularProgressIndicator(color: GoYo.accent)),
            ),
          )
        else if (friends.isEmpty)
          const SliverToBoxAdapter(
            child: SoftEmptyState(
              icon: Icons.person_add_alt_rounded,
              title: 'No friends to invite yet',
              message: 'You can invite travellers you are connected with. '
                  'Find some in Discover.',
            ),
          )
        else ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: GoYoSpace.sm),
              child: SoftField(
                controller: _search,
                hint: 'Search your friends',
                prefixIcon: Icons.search_rounded,
                textInputAction: TextInputAction.search,
                onChanged: (_) => setState(() {}),
              ),
            ),
          ),
          if (shown.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(GoYoSpace.xl),
                child: Text('No friend by that name.',
                    textAlign: TextAlign.center, style: GoYoType.subtle),
              ),
            ),
          SliverList.builder(
            itemCount: shown.length,
            itemBuilder: (context, i) => _row(shown[i]),
          ),
        ],
      ],
    );
  }

  Widget _row(GroupPerson friend) {
    final already = widget.already.contains(friend.id);
    final ticked = already || widget.selected.contains(friend.id);
    return SoftPressable(
      key: ValueKey(friend.id),
      onTap: already || !widget.enabled ? null : () => _toggle(friend),
      selected: ticked,
      scale: false,
      builder: (context, s) => AnimatedContainer(
        duration: GoYoMotion.press,
        decoration: BoxDecoration(
          color:
              s.pressed ? GoYo.ink.withValues(alpha: 0.05) : Colors.transparent,
          borderRadius: BorderRadius.circular(GoYoRadius.control),
        ),
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.sm, vertical: GoYoSpace.sm + 2),
        child: Row(
          children: [
            UserAvatar(path: friend.photoUrl, radius: 22),
            const SizedBox(width: GoYoSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(friend.name, style: GoYoType.strong),
                  if (already)
                    Text('Already in the group or invited',
                        style: GoYoType.caption),
                ],
              ),
            ),
            const SizedBox(width: GoYoSpace.sm),
            Icon(
              ticked ? Icons.check_circle_rounded : Icons.circle_outlined,
              size: GoYoIconSize.large,
              color: ticked && !already ? GoYo.accent : GoYo.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}
