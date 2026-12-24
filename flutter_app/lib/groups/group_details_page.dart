/// Who is in a group, and what can be done with it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../services/connect_service.dart';
import '../services/server_time.dart';
import '../widgets/action_popover.dart';
import '../widgets/soft.dart';
import '../widgets/user_avatar.dart';
import 'close_page.dart';
import 'friend_picker.dart';
import 'group_api.dart';
import 'group_models.dart';
import 'group_photo.dart';
import 'group_report.dart';
import 'group_tiles.dart';

/// What the chat hears of them leaving the group, or closing it.
enum Leaving {
  /// It is on its way. The chat hears of the group ending as everybody does,
  /// and must not say so to them.
  started,

  /// It did not work, and they are still in it.
  failed,

  /// They are out, and had closed the details page already.
  left,
}

/// Opened from the group's chat, which stays under it. Pops with true when they
/// left the group or closed it.
class GroupDetailsPage extends StatefulWidget {
  const GroupDetailsPage({super.key, required this.ref, this.onLeaving});

  final String ref;
  final ValueChanged<Leaving>? onLeaving;

  @override
  State<GroupDetailsPage> createState() => _GroupDetailsPageState();
}

class _GroupDetailsPageState extends State<GroupDetailsPage> {
  static const _api = GroupApi();

  final _photoKey = GlobalKey();
  final _muteKey = GlobalKey();
  final _reportKey = GlobalKey();

  GroupDetails? _details;
  String? _failure;

  /// Something they asked for is on its way. One thing at a time, so that no
  /// answer to an older one is shown over a newer.
  bool _busy = false;
  int _reload = 0;
  Timer? _soon;
  StreamSubscription<Map<String, dynamic>>? _events;

  @override
  void initState() {
    super.initState();
    _events = ConnectService.instance.events.listen((event) {
      if (event['type'] == ConnectService.ready ||
          (event['type'] == 'group_changed' && event['ref'] == widget.ref)) {
        _soon?.cancel();
        _soon = Timer(ConnectService.burst, _load);
      }
    });
    _load();
  }

  @override
  void dispose() {
    _events?.cancel();
    _soon?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final reload = ++_reload;
    try {
      final details = await _api.details(widget.ref);
      if (!mounted || reload != _reload) return;
      setState(() {
        _details = details;
        _failure = null;
      });
    } on GroupFailure catch (e) {
      if (!mounted || reload != _reload) return;
      if (e.gone && !_busy) {
        // The chat underneath finds the same, and says it.
        closePage(context);
        return;
      }
      setState(() => _failure = e.message);
    }
  }

  /// Do one thing, say in the server's words why it did not work, and read the
  /// group again either way. True when it worked.
  Future<bool> _do(Future<void> Function() what) async {
    if (_busy) return false;
    // Read now: the app's own, so it outlives the page.
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await what();
      return true;
    } on GroupFailure catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(e.message)));
      return false;
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        unawaited(_load());
      }
    }
  }

  Future<bool> _confirm(String title, String text, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            SoftButton.tertiary(
              label: 'Cancel',
              compact: true,
              onPressed: () => Navigator.pop(ctx, false),
            ),
            SoftButton.destructive(
              label: action,
              compact: true,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      ) ??
      false;

  // ── The group ─────────────────────────────────────────────────────────────

  Future<void> _rename(GroupSummary group) async {
    final name = await showDialog<String>(
        context: context, builder: (_) => _RenameDialog(group.name));
    if (name == null || name == group.name || !mounted) return;
    await _do(() => _api.rename(widget.ref, name));
  }

  void _photo(GroupSummary group) => chooseGroupPhoto(
        context,
        anchorKey: _photoKey,
        onPicked: (bytes) {
          if (mounted) _do(() => _api.setPhoto(widget.ref, bytes));
        },
        onRemove: group.photoUrl == null
            ? null
            : () => _do(() => _api.removePhoto(widget.ref)),
      );

  void _mute(GroupSummary group) {
    if (group.muted) {
      _do(() => _api.unmute(widget.ref));
      return;
    }
    ActionPopover.show(
      context: context,
      anchorKey: _muteKey,
      actions: [
        for (final (label, hours) in const [
          ('For 8 hours', 8.0),
          ('For a week', 168.0),
          ('Until I turn it back on', null),
        ])
          PopoverAction(
            icon: Icons.notifications_off_rounded,
            label: label,
            onSelected: () => _do(() => _api.mute(widget.ref, hours: hours)),
          ),
      ],
    );
  }

  // ── People ────────────────────────────────────────────────────────────────

  Future<void> _invite(GroupDetails details) => Navigator.push(
        context,
        MaterialPageRoute<void>(
            builder: (_) => _InvitePage(ref: widget.ref, details: details)),
      ).then((_) {
        if (mounted) _load();
      });

  void _onMember(BuildContext row, GroupMember member) {
    final name = member.person.name;
    final id = member.person.id;
    ActionPopover.show(
      context: context,
      anchorPoint: _middleOf(row),
      header: Text(name, style: GoYoType.heading),
      actions: [
        PopoverAction(
          icon: member.isAdmin
              ? Icons.remove_moderator_rounded
              : Icons.add_moderator_rounded,
          label: member.isAdmin ? 'Remove as admin' : 'Make admin',
          onSelected: () => _do(
              () => _api.setAdmin(widget.ref, id, admin: !member.isAdmin)),
        ),
        PopoverAction(
          icon: Icons.person_remove_rounded,
          label: 'Remove from group',
          destructive: true,
          onSelected: () async {
            if (await _confirm(
                    'Remove $name?',
                    'They will no longer see this group or its messages.',
                    'Remove') &&
                mounted) {
              await _do(() => _api.removeMember(widget.ref, id));
            }
          },
        ),
      ],
    );
  }

  void _onInvited(BuildContext row, GroupPerson person) => ActionPopover.show(
        context: context,
        anchorPoint: _middleOf(row),
        header: Text(person.name, style: GoYoType.heading),
        actions: [
          PopoverAction(
            icon: Icons.cancel_schedule_send_rounded,
            label: 'Cancel invitation',
            destructive: true,
            onSelected: () =>
                _do(() => _api.cancelInvite(widget.ref, person.id)),
          ),
        ],
      );

  static Offset? _middleOf(BuildContext row) {
    final box = row.findRenderObject();
    return box is RenderBox && box.hasSize
        ? box.localToGlobal(box.size.center(Offset.zero))
        : null;
  }

  // ── Going ─────────────────────────────────────────────────────────────────

  Future<void> _leave(GroupDetails details) async {
    final others = [
      for (final m in details.members)
        if (!m.me) m,
    ];
    String? successor;
    if (others.isEmpty) {
      if (!await _confirm(
          'Leave "${details.group.name}"?',
          'You are the only one here, so the group and its messages are '
              'deleted.',
          'Leave')) {
        return;
      }
    } else if (details.group.isAdmin && !others.any((m) => m.isAdmin)) {
      successor = await showDialog<String>(
          context: context, builder: (_) => _SuccessorDialog(others));
      if (successor == null) return;
    } else if (!await _confirm(
        'Leave "${details.group.name}"?',
        'You will no longer see its messages. To come back, somebody has to '
            'invite you. Trips you shared here stay open to the group, unless '
            'you stop sharing them first.',
        'Leave')) {
      return;
    }
    if (mounted) {
      await _go(() => _api.leave(widget.ref, successorId: successor));
    }
  }

  Future<void> _close(GroupSummary group) async {
    if (await _confirm(
            'Close "${group.name}" for everybody?',
            'Nobody will be able to open it or read its messages again. This '
                "can't be undone.",
            'Close group') &&
        mounted) {
      await _go(() => _api.close(widget.ref));
    }
  }

  Future<void> _go(Future<void> Function() how) async {
    if (_busy) return;
    final page = ModalRoute.of(context);
    widget.onLeaving?.call(Leaving.started);
    final gone = await _do(() async {
      try {
        await how();
      } on GroupFailure catch (e) {
        // Then they are out of it, which is what they wanted. It is also what a
        // second try finds when the answer to the first was lost.
        if (!e.gone) rethrow;
      }
    });
    if (!gone) {
      widget.onLeaving?.call(Leaving.failed);
    } else if (mounted && (page?.isActive ?? false)) {
      closePage(context, true);
    } else {
      widget.onLeaving?.call(Leaving.left);
    }
  }

  // ── Drawing ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final details = _details;
    return Scaffold(
      backgroundColor: GoYo.ground,
      appBar: AppBar(
        backgroundColor: GoYo.ground,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        leadingWidth: 60,
        leading: const Padding(
          padding: EdgeInsets.only(left: GoYoSpace.lg),
          child: Center(child: SoftIconButton.back()),
        ),
        title: Text('Group details', style: GoYoType.heading),
      ),
      body: details == null
          ? Center(
              child: _failure == null
                  ? CircularProgressIndicator(color: GoYo.accent)
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(GoYoSpace.xl),
                      child: SoftNotice.error(
                        title: "Couldn't load this group",
                        message: _failure!,
                        action: SoftButton.secondary(
                            label: 'Try again',
                            compact: true,
                            onPressed: () {
                              setState(() => _failure = null);
                              _load();
                            }),
                      ),
                    ),
            )
          : _content(details),
    );
  }

  Widget _content(GroupDetails details) {
    final group = details.group;
    final admin = group.isAdmin;
    final gutter =
        GoYoLayout.sideGutterOf(context, maxWidth: GoYoLayout.formMaxWidth);
    final until = ServerTime.parse(details.mutedUntil);
    return ListView(
      padding: EdgeInsets.fromLTRB(
          gutter, GoYoSpace.md, gutter, GoYoSpace.xxl * 2),
      children: [
        Center(
          child: SoftPressable(
            key: _photoKey,
            semanticLabel: admin ? 'Change the group photo' : null,
            onTap: admin && !_busy ? () => _photo(group) : null,
            builder: (context, s) =>
                GroupAvatar(photoUrl: group.photoUrl, radius: 44),
          ),
        ),
        const SizedBox(height: GoYoSpace.md),
        Text(group.name, textAlign: TextAlign.center, style: GoYoType.title),
        const SizedBox(height: 2),
        Text(peopleLine(group.people),
            textAlign: TextAlign.center, style: GoYoType.subtle),
        const SizedBox(height: GoYoSpace.xl),
        SoftGroup(
          children: [
            if (admin)
              SoftListRow(
                icon: Icons.edit_rounded,
                title: 'Change the name',
                enabled: !_busy,
                chevron: false,
                onTap: () => _rename(group),
              ),
            SoftListRow(
              key: _muteKey,
              icon: group.muted
                  ? Icons.notifications_active_rounded
                  : Icons.notifications_off_rounded,
              title: group.muted
                  ? 'Turn notifications back on'
                  : 'Mute notifications',
              subtitle: !group.muted
                  ? null
                  : until == null
                      ? 'Muted until you turn them back on'
                      : 'Muted until ${ServerTime.day(details.mutedUntil)}, '
                          '${ServerTime.clock(details.mutedUntil)}',
              enabled: !_busy,
              chevron: false,
              onTap: () => _mute(group),
            ),
          ],
        ),
        const SizedBox(height: GoYoSpace.xl),
        _heading('People'),
        SoftGroup(
          children: [
            if (admin)
              SoftListRow(
                icon: Icons.person_add_alt_1_rounded,
                title: 'Invite friends',
                enabled: !_busy,
                onTap: () => _invite(details),
              ),
            for (final member in details.members)
              Builder(
                key: ValueKey(member.person.id),
                builder: (row) => _person(
                  member.person,
                  title:
                      member.me ? '${member.person.name} (you)' : null,
                  subtitle: [
                    if (member.isAdmin) 'Admin',
                    if (member.blocked) 'You blocked them',
                  ].join(' · '),
                  onTap: admin && !member.me
                      ? () => _onMember(row, member)
                      : null,
                ),
              ),
          ],
        ),
        if (details.invited.isNotEmpty) ...[
          const SizedBox(height: GoYoSpace.xl),
          _heading('Invited'),
          SoftGroup(
            children: [
              for (final person in details.invited)
                Builder(
                  key: ValueKey(person.id),
                  builder: (row) => _person(
                    person,
                    subtitle: 'Has not answered yet',
                    onTap: () => _onInvited(row, person),
                  ),
                ),
            ],
          ),
        ],
        const SizedBox(height: GoYoSpace.xl),
        SoftGroup(
          children: [
            SoftListRow(
              key: _reportKey,
              icon: Icons.flag_rounded,
              title: 'Report group',
              chevron: false,
              destructive: true,
              onTap: () => reportGroup(context,
                  anchorKey: _reportKey,
                  ref: widget.ref,
                  name: group.name,
                  photoUrl: group.photoUrl),
            ),
            SoftListRow(
              icon: Icons.logout_rounded,
              title: 'Leave group',
              chevron: false,
              destructive: true,
              enabled: !_busy,
              onTap: () => _leave(details),
            ),
            if (admin)
              SoftListRow(
                icon: Icons.delete_forever_rounded,
                title: 'Close group for everybody',
                chevron: false,
                destructive: true,
                enabled: !_busy,
                onTap: () => _close(group),
              ),
          ],
        ),
      ],
    );
  }

  Widget _heading(String text) => Padding(
        padding:
            const EdgeInsets.only(left: GoYoSpace.xs, bottom: GoYoSpace.sm),
        child: Text(text, style: GoYoType.strongSmall),
      );

  Widget _person(GroupPerson person,
          {String? title, String subtitle = '', VoidCallback? onTap}) =>
      SoftListRow(
        leading: UserAvatar(path: person.photoUrl, radius: 20),
        title: title ?? person.name,
        subtitle: subtitle.isEmpty ? null : subtitle,
        enabled: !_busy,
        chevron: false,
        trailing: onTap == null
            ? null
            : Icon(Icons.more_horiz_rounded,
                size: GoYoIconSize.regular, color: GoYo.textMuted),
        onTap: onTap,
      );
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog(this.name);
  final String name;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _name = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        scrollable: true,
        title: const Text('Change the name'),
        content: SoftField(
          controller: _name,
          label: 'Group name',
          autofocus: true,
          maxLength: maxGroupName,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _save(),
        ),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(context),
          ),
          SoftButton.primary(
            label: 'Save',
            compact: true,
            onPressed: _name.text.trim().isEmpty ? null : _save,
          ),
        ],
      );
}

/// Whom the only admin leaves in charge. Pops with their id.
class _SuccessorDialog extends StatefulWidget {
  const _SuccessorDialog(this.members);
  final List<GroupMember> members;

  @override
  State<_SuccessorDialog> createState() => _SuccessorDialogState();
}

class _SuccessorDialogState extends State<_SuccessorDialog> {
  String? _chosen;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Who takes over?'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              Text(
                  'You are the only admin. Choose who looks after the group '
                  'when you leave. Trips you shared here stay open to the '
                  'group, unless you stop sharing them first.',
                  style: GoYoType.subtle),
              const SizedBox(height: GoYoSpace.sm),
              for (final member in widget.members)
                SoftListRow(
                  key: ValueKey(member.person.id),
                  leading:
                      UserAvatar(path: member.person.photoUrl, radius: 18),
                  title: member.person.name,
                  chevron: false,
                  trailing: Icon(
                    _chosen == member.person.id
                        ? Icons.check_circle_rounded
                        : Icons.circle_outlined,
                    color: _chosen == member.person.id
                        ? GoYo.accent
                        : GoYo.textMuted,
                  ),
                  onTap: () => setState(() => _chosen = member.person.id),
                ),
            ],
          ),
        ),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(context),
          ),
          SoftButton.destructive(
            label: 'Leave',
            compact: true,
            onPressed: _chosen == null
                ? null
                : () => Navigator.pop(context, _chosen),
          ),
        ],
      );
}

class _InvitePage extends StatefulWidget {
  const _InvitePage({required this.ref, required this.details});

  final String ref;
  final GroupDetails details;

  @override
  State<_InvitePage> createState() => _InvitePageState();
}

class _InvitePageState extends State<_InvitePage> {
  Set<String> _chosen = {};
  bool _sending = false;
  String? _failure;
  String? _email;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      if (mounted) setState(() => _email = prefs.getString('user_email') ?? '');
    });
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _failure = null;
    });
    try {
      await const GroupApi().invite(widget.ref, _chosen.toList());
      if (mounted) closePage(context);
    } on GroupFailure catch (e) {
      if (mounted) setState(() => _failure = e.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final details = widget.details;
    final already = {
      for (final m in details.members) m.person.id,
      for (final p in details.invited) p.id,
    };
    final room = maxGroupPeople - already.length;
    final gutter =
        GoYoLayout.sideGutterOf(context, maxWidth: GoYoLayout.formMaxWidth);
    return Scaffold(
      backgroundColor: GoYo.ground,
      appBar: AppBar(
        backgroundColor: GoYo.ground,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        leadingWidth: 60,
        leading: const Padding(
          padding: EdgeInsets.only(left: GoYoSpace.lg),
          child: Center(child: SoftIconButton.back()),
        ),
        title: Text('Invite friends', style: GoYoType.heading),
      ),
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _email == null
                    ? const SizedBox.shrink()
                    : FriendPicker(
                        email: _email!,
                        selected: _chosen,
                        onChanged: (chosen) =>
                            setState(() => _chosen = chosen),
                        room: room < 0 ? 0 : room,
                        already: already,
                        enabled: !_sending,
                      ),
              ),
              if (_failure != null) ...[
                const SizedBox(height: GoYoSpace.sm),
                SoftNotice.error(message: _failure!),
              ],
              Padding(
                padding: const EdgeInsets.symmetric(vertical: GoYoSpace.md),
                child: SoftButton.primary(
                  label: _chosen.length > 1
                      ? 'Invite ${_chosen.length} friends'
                      : 'Invite',
                  expand: true,
                  loading: _sending,
                  onPressed: _chosen.isEmpty ? null : _send,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
