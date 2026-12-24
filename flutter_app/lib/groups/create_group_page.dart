/// Making a group: a name, a photo if they like, and whom to invite.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Uint8List;

import '../app_theme.dart';
import '../widgets/soft.dart';
import 'friend_picker.dart';
import 'group_api.dart';
import 'group_models.dart';
import 'group_photo.dart';

/// Pops with the [GroupSummary] of the group it made.
class CreateGroupPage extends StatefulWidget {
  const CreateGroupPage({super.key, required this.email});

  final String email;

  @override
  State<CreateGroupPage> createState() => _CreateGroupPageState();
}

class _CreateGroupPageState extends State<CreateGroupPage> {
  static const _api = GroupApi();

  final _name = TextEditingController();
  final _photoKey = GlobalKey();
  Uint8List? _photo;
  Set<String> _invited = {};
  bool _creating = false;
  String? _failure;

  /// One for the whole page, so that however often they try, the server makes
  /// one group.
  final String _clientId = newClientId();

  /// A try failed in a way that does not say whether the group was made. If it
  /// was, the next one is answered with that group, and what they changed since
  /// is missing.
  bool _unsure = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _ready => _name.text.trim().isNotEmpty && _invited.isNotEmpty;

  Future<void> _create() async {
    FocusScope.of(context).unfocus();
    final sent = (name: _name.text.trim(), invited: {..._invited});
    setState(() {
      _creating = true;
      _failure = null;
    });
    GroupSummary group;
    try {
      group = await _api.create(
          name: sent.name,
          inviteIds: sent.invited.toList(),
          clientId: _clientId);
    } on GroupFailure catch (e) {
      // Only a refusal says that nothing was made. A gateway that gave up
      // waiting, or an answer that could not be read, does not.
      final status = e.status;
      if (status == null || status < 400 || status >= 500) _unsure = true;
      if (mounted) {
        setState(() {
          _creating = false;
          _failure = e.message;
        });
      }
      return;
    }
    final missed = <String>[];
    if (_unsure) {
      try {
        // Harmless when it was this try that made it.
        final details = await _api.details(group.ref);
        final asked = {for (final p in details.invited) p.id};
        final there = {...asked, for (final m in details.members) m.person.id};
        for (final id in asked.difference(sent.invited)) {
          await _api.cancelInvite(group.ref, id);
        }
        final others = sent.invited.difference(there);
        if (others.isNotEmpty) {
          await _api.invite(group.ref, others.toList());
        }
        if (details.group.name != sent.name) {
          group = await _api.rename(group.ref, sent.name);
        }
      } on GroupFailure {
        missed.add('your last changes');
      }
    }
    final photo = _photo;
    if (photo != null) {
      try {
        group = await _api.setPhoto(group.ref, photo);
      } on GroupFailure catch (e) {
        missed.add('the photo (${e.message})');
      }
    }
    if (!mounted) return;
    if (missed.isNotEmpty) {
      // The group is there, so this is no reason to stay on this page.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Group created, but not everything was saved: '
              '${missed.join(' and ')}. Try again from the group details.')));
    }
    Navigator.pop(context, group);
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final gutter =
        GoYoLayout.sideGutterOf(context, maxWidth: GoYoLayout.formMaxWidth);
    return PopScope(
      // The answer would come back to a page that is gone, and nobody would
      // know that there is a group now.
      canPop: !_creating,
      child: Scaffold(
        backgroundColor: GoYo.ground,
        body: SafeArea(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: Column(
              children: [
                const SizedBox(height: GoYoSpace.md),
                SoftPageHeader(
                  title: 'New group',
                  onBack: () => Navigator.maybePop(context),
                ),
                const SizedBox(height: GoYoSpace.sm),
                Expanded(
                  child: FriendPicker(
                    email: widget.email,
                    selected: _invited,
                    room: maxGroupPeople - 1,
                    enabled: !_creating,
                    onChanged: (ids) => setState(() => _invited = ids),
                    header: _header(),
                  ),
                ),
                if (_failure != null) ...[
                  const SizedBox(height: GoYoSpace.sm),
                  SoftNotice.error(message: _failure!),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: GoYoSpace.md),
                  child: SoftButton.primary(
                    label: 'Create group',
                    icon: Icons.group_add_rounded,
                    expand: true,
                    loading: _creating,
                    onPressed: _ready ? _create : null,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: GoYoSpace.md),
          Center(
            child: SoftPressable(
              key: _photoKey,
              semanticLabel: _photo == null
                  ? 'Add a group photo'
                  : 'Change the group photo',
              onTap: _creating
                  ? null
                  : () => chooseGroupPhoto(
                        context,
                        anchorKey: _photoKey,
                        onPicked: (bytes) {
                          if (mounted) setState(() => _photo = bytes);
                        },
                        onRemove: _photo == null
                            ? null
                            : () => setState(() => _photo = null),
                      ),
              builder: (context, s) => SoftSurface(
                radius: GoYoRadius.pill,
                pressed: s.pressed,
                ring: s.focused ? GoYo.accent : null,
                ringWidth: 2,
                child: SizedBox.square(
                  dimension: 88,
                  child: _photo == null
                      ? Icon(Icons.add_a_photo_rounded,
                          size: GoYoIconSize.display, color: GoYo.accent)
                      : ClipOval(
                          child: Image.memory(_photo!, fit: BoxFit.cover)),
                ),
              ),
            ),
          ),
          const SizedBox(height: GoYoSpace.lg),
          SoftField(
            controller: _name,
            label: 'Group name',
            hint: 'Weekend in Skye',
            enabled: !_creating,
            maxLength: maxGroupName,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: GoYoSpace.lg),
          Padding(
            padding: const EdgeInsets.only(
                left: GoYoSpace.xs, bottom: GoYoSpace.sm),
            // You are one of them.
            child: Text(
              'Invite friends · ${_invited.length + 1} of $maxGroupPeople',
              style: GoYoType.strongSmall,
            ),
          ),
        ],
      );
}
