import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../services/mesh_service.dart';
import '../services/nearby_contacts.dart';
import '../services/nearby_rules.dart';
import '../services/nearby_safety.dart';
import 'action_popover.dart';
import 'soft.dart';
import 'trip_notes_popover.dart';

/// The pieces Offline Nearby is built from, shared by the Nearby page and the
/// chat: a person's initial, the rows for people and requests, the ⋯ menu,
/// the profile card, the composer sheet, and message text that carries its
/// own warning.

/// A Nearby name's initial in a soft circle. Never a photo: someone heard
/// over Bluetooth shares a nickname and nothing else.
class NearbyAvatar extends StatelessWidget {
  const NearbyAvatar({super.key, required this.name, this.size = 40, this.dim = false});

  final String name;
  final double size;

  /// Muted or not in range: the same circle, quieter.
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final t = name.trim();
    final letter = t.isEmpty ? '?' : t.characters.first.toUpperCase();
    return ExcludeSemantics(
      child: SoftSurface(
        depth: GoYoDepth.inset,
        radius: size / 2,
        child: SizedBox.square(
          dimension: size,
          child: Center(
            child: Text(letter,
                style: GoYoType.strong
                    .copyWith(color: dim ? GoYo.textMuted : GoYo.accent)),
          ),
        ),
      ),
    );
  }
}

/// A ⋯ button that opens [actions] as a popover growing out of itself.
class NearbyMoreButton extends StatefulWidget {
  const NearbyMoreButton({
    super.key,
    required this.actions,
    this.header,
    this.tooltip = 'More',
  });

  /// Built when the button is pressed, so the labels (Mute or Unmute) are
  /// current.
  final List<PopoverAction> Function() actions;
  final Widget? header;
  final String tooltip;

  @override
  State<NearbyMoreButton> createState() => _NearbyMoreButtonState();
}

class _NearbyMoreButtonState extends State<NearbyMoreButton> {
  final GlobalKey _key = GlobalKey();

  @override
  Widget build(BuildContext context) => SoftIconButton(
        key: _key,
        icon: Icons.more_horiz_rounded,
        tooltip: widget.tooltip,
        size: 40,
        onPressed: () => ActionPopover.show(
          context: context,
          anchorKey: _key,
          header: widget.header,
          actions: widget.actions(),
        ),
      );
}

/// The menu every person gets, wherever they appear. Block is last and the
/// only one in red: it is the one with consequences for the conversation.
List<PopoverAction> nearbyPersonActions({
  required bool muted,
  required bool hidden,
  required VoidCallback onMute,
  required VoidCallback onHide,
  required VoidCallback onReport,
  required VoidCallback onBlock,
  List<PopoverAction> lead = const [],
}) =>
    [
      ...lead,
      PopoverAction(
        icon: muted ? Icons.notifications_active_rounded : Icons.notifications_off_rounded,
        label: muted ? 'Unmute' : 'Mute',
        onSelected: onMute,
      ),
      PopoverAction(
        icon: hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded,
        label: hidden ? 'Show in Nearby' : 'Hide from Nearby',
        onSelected: onHide,
      ),
      PopoverAction(icon: Icons.flag_rounded, label: 'Report', onSelected: onReport),
      PopoverAction(
        icon: Icons.block_rounded,
        label: 'Block',
        destructive: true,
        onSelected: onBlock,
      ),
    ];

/// What a person row offers on its right: the one next step with them.
enum NearbyRowAction { chat, request, requested }

/// One person in the Nearby list: initial, name, how close, the next step,
/// and the ⋯ menu. Tapping the row opens their profile card.
class NearbyPersonRow extends StatelessWidget {
  const NearbyPersonRow({
    super.key,
    required this.name,
    required this.status,
    required this.action,
    required this.onAction,
    required this.onProfile,
    required this.actions,
    this.muted = false,
  });

  final String name;
  final String status;
  final NearbyRowAction action;
  final VoidCallback? onAction;
  final VoidCallback onProfile;
  final List<PopoverAction> Function() actions;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    return SoftListRow(
      leading: NearbyAvatar(name: name, dim: muted),
      title: name,
      subtitle: muted ? '$status · Muted' : status,
      onTap: onProfile,
      semanticLabel: '$name, $status',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          switch (action) {
            NearbyRowAction.chat => SoftButton.secondary(
                label: 'Chat', compact: true, onPressed: onAction),
            NearbyRowAction.request => SoftButton.secondary(
                label: 'Request', compact: true, onPressed: onAction),
            NearbyRowAction.requested =>
              const SoftPill(label: 'Requested', icon: Icons.schedule_rounded),
          },
          const SizedBox(width: GoYoSpace.xs),
          NearbyMoreButton(actions: actions),
        ],
      ),
    );
  }
}

/// A message request: who, when, their intro, and Accept / Decline. The intro
/// is the only thing a stranger can send until it is accepted.
class NearbyRequestRow extends StatelessWidget {
  const NearbyRequestRow({
    super.key,
    required this.name,
    required this.when,
    required this.text,
    required this.onAccept,
    required this.onDecline,
    required this.actions,
  });

  final String name;
  final String when;
  final String text;
  final VoidCallback onAccept;
  final VoidCallback onDecline;
  final List<PopoverAction> Function() actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          GoYoSpace.lg, GoYoSpace.md, GoYoSpace.sm, GoYoSpace.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          NearbyAvatar(name: name),
          const SizedBox(width: GoYoSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: GoYoType.strong),
                Text('Wants to connect · $when', style: GoYoType.caption),
                const SizedBox(height: GoYoSpace.sm),
                SafeMessageText(text, style: GoYoType.body),
                const SizedBox(height: GoYoSpace.md),
                Row(
                  children: [
                    SoftButton.primary(
                        label: 'Accept', compact: true, onPressed: onAccept),
                    const SizedBox(width: GoYoSpace.sm),
                    SoftButton.tertiary(
                        label: 'Decline', compact: true, onPressed: onDecline),
                  ],
                ),
              ],
            ),
          ),
          NearbyMoreButton(actions: actions),
        ],
      ),
    );
  }
}

/// Message text exactly as sent, as plain text — no link is ever made
/// tappable — with a one-line warning under it when it asks for a code,
/// mentions money or carries a link. The warning never hides the message.
class SafeMessageText extends StatelessWidget {
  const SafeMessageText(this.text, {super.key, this.style, this.warn = true, this.warningColor});

  final String text;
  final TextStyle? style;

  /// False for your own messages: nobody needs warning about what they wrote.
  final bool warn;

  /// The warning's colour, for a bubble whose fill is not the page.
  final Color? warningColor;

  @override
  Widget build(BuildContext context) {
    final copy = warn ? warningCopy(warningsFor(text)) : null;
    final body = Text(text, style: style ?? GoYoType.body);
    if (copy == null) return body;
    final c = warningColor ?? GoYo.danger;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        body,
        const SizedBox(height: GoYoSpace.xs),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: GoYoIconSize.small, color: c),
            const SizedBox(width: GoYoSpace.xs),
            Flexible(
              child: Text(copy, style: GoYoType.caption.copyWith(color: c)),
            ),
          ],
        ),
      ],
    );
  }
}

/// Everything Nearby wants you to know, behind the (i) button rather than
/// spread over the page. Each line is true of this build.
Future<void> showNearbyInfo(BuildContext context, {GlobalKey? anchorKey}) =>
    TripNotesPopover.show(
      context: context,
      anchorKey: anchorKey,
      title: 'About Offline Connect',
      notes: [
        TripNote(
          icon: Icons.visibility_rounded,
          tint: GoYo.accent,
          title: 'Who can find you',
          lines: const [
            'Invisible: Bluetooth stays quiet. Nobody can find or message you.',
            'Trusted: only people you have accepted see you in their list. '
                'Your nickname is not shared.',
            'Discoverable: anyone nearby sees your nickname, for up to an hour, '
                'then it goes back to Trusted.',
          ],
        ),
        TripNote(
          icon: Icons.mark_email_unread_rounded,
          tint: GoYo.accent,
          title: 'Every new chat starts as a request',
          lines: const [
            'A request is one short message, up to 140 characters. Nothing else '
                'gets through until it is accepted.',
            'Declining is silent, and they cannot ask again for 30 days. '
                'Requests expire after 3 days.',
          ],
        ),
        TripNote(
          icon: Icons.health_and_safety_rounded,
          tint: GoYo.danger,
          title: 'Stay safe',
          lines: const [
            'Being nearby does not prove who someone is. Nicknames are not checked.',
            'Never send money, passwords or codes. GoYo will never ask for them.',
            'Links are shown as text and never opened for you.',
            'Meet new people somewhere public.',
          ],
        ),
        TripNote(
          icon: Icons.lock_rounded,
          tint: GoYo.accent,
          title: 'Privacy',
          lines: const [
            'Messages are encrypted between the two phones and stay on them. '
                'GoYo never sees them unless you report one.',
            'Block, mute and hide work on this phone straight away. The other '
                'person is not told.',
          ],
        ),
        TripNote(
          icon: Icons.bluetooth_rounded,
          tint: GoYo.textMuted,
          title: 'How it works',
          lines: const [
            'Both phones need GoYo open with Bluetooth on.',
            'A message waits and sends when you are next in range.',
            'History lives on this phone. A lost phone means lost Offline '
                'Connect chats.',
          ],
        ),
      ],
    );

/// A person's card: who, how close, what you can do. A popover out of the
/// row, not a page: there is nothing more to know about a nickname.
Future<void> showNearbyProfile(
  BuildContext context, {
  required String name,
  required String status,
  required String relation,
  required List<PopoverAction> actions,
}) =>
    ActionPopover.show(
      context: context,
      header: Row(
        children: [
          NearbyAvatar(name: name, size: 48),
          const SizedBox(width: GoYoSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(name,
                    style: GoYoType.heading,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                Text(status, style: GoYoType.caption),
                Text(relation, style: GoYoType.caption),
              ],
            ),
          ),
        ],
      ),
      actions: actions,
    );

/// A short composer in a sheet — a request's intro, a broadcast, a nickname.
/// Returns the trimmed text, or null if it was dismissed.
Future<String?> showNearbyComposer(
  BuildContext context, {
  required String title,
  required String explainer,
  required String actionLabel,
  required int maxChars,
  String hint = '',
  String initial = '',
  bool singleLine = false,
}) =>
    showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _NearbyComposer(
        title: title,
        explainer: explainer,
        actionLabel: actionLabel,
        maxChars: maxChars,
        hint: hint,
        initial: initial,
        singleLine: singleLine,
      ),
    );

class _NearbyComposer extends StatefulWidget {
  const _NearbyComposer({
    required this.title,
    required this.explainer,
    required this.actionLabel,
    required this.maxChars,
    required this.hint,
    required this.initial,
    required this.singleLine,
  });

  final String title;
  final String explainer;
  final String actionLabel;
  final int maxChars;
  final String hint;
  final String initial;
  final bool singleLine;

  @override
  State<_NearbyComposer> createState() => _NearbyComposerState();
}

class _NearbyComposerState extends State<_NearbyComposer> {
  late final TextEditingController _text =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final t = _text.text.trim();
    if (t.isEmpty || t.runes.length > widget.maxChars) return;
    Navigator.of(context).pop(t);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      // Above the keyboard, which a sheet does not avoid on its own.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SoftSheet(
        child: ValueListenableBuilder<TextEditingValue>(
          valueListenable: _text,
          builder: (_, v, _) {
            final used = v.text.trim().runes.length;
            final over = used > widget.maxChars;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(widget.title, style: GoYoType.title),
                const SizedBox(height: GoYoSpace.xs),
                Text(widget.explainer, style: GoYoType.caption),
                const SizedBox(height: GoYoSpace.lg),
                TextField(
                  controller: _text,
                  autofocus: true,
                  style: GoYoType.body,
                  cursorColor: GoYo.accent,
                  minLines: widget.singleLine ? 1 : 2,
                  maxLines: widget.singleLine ? 1 : 5,
                  textInputAction: widget.singleLine
                      ? TextInputAction.done
                      : TextInputAction.newline,
                  onSubmitted: widget.singleLine ? (_) => _submit() : null,
                  decoration: softInputDecoration(hint: widget.hint),
                ),
                const SizedBox(height: GoYoSpace.sm),
                Text(
                  '$used / ${widget.maxChars}',
                  textAlign: TextAlign.end,
                  style: GoYoType.caption
                      .copyWith(color: over ? GoYo.danger : GoYo.textMuted),
                ),
                const SizedBox(height: GoYoSpace.md),
                SoftButton.primary(
                  label: widget.actionLabel,
                  expand: true,
                  onPressed: used == 0 || over ? null : _submit,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Write and send a message request to [name]: the one way to start talking
/// to someone new. Says plainly what happened, including when it could not go.
Future<void> sendNearbyRequest(
  BuildContext context,
  MeshService mesh, {
  required String nodeId,
  required String name,
}) async {
  var nick = 'GoYo traveller';
  try {
    final saved = (await SharedPreferences.getInstance()).getString('mesh_nickname');
    if (saved != null && saved.trim().isNotEmpty) nick = saved.trim();
  } catch (_) {}
  if (!context.mounted) return;
  final text = await showNearbyComposer(
    context,
    title: 'Message request',
    explainer: 'One short hello to $name. You can chat once they accept. '
        'They will see your nearby name, “$nick”.',
    actionLabel: 'Send request',
    maxChars: requestMaxChars,
    hint: 'Hi! Are you heading to the falls too?',
  );
  if (text == null) return;
  final r = await mesh.requestTo(nodeId, name, text);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
        content: Text(switch (r) {
      RequestSend.sent => 'Request sent. You can chat once $name accepts.',
      RequestSend.tooSoon => 'You can’t send $name another request yet.',
      RequestSend.notInRange => '$name is out of range. Try again closer by.',
      RequestSend.tooLong => 'Keep it to $requestMaxChars characters.',
      RequestSend.empty => 'Write a short hello first.',
      RequestSend.notAllowed => 'You blocked $name.',
    })));
}

/// Mute or unmute [node], and say what that means. Shared by the Nearby page
/// and the chat, so the two never describe it differently.
Future<void> toggleNearbyMute(
    BuildContext context, NearbyContacts contacts, String node, String name) async {
  final on = !contacts.isMuted(node);
  await contacts.setMuted(node, on);
  if (!context.mounted) return;
  _nearbySnack(context,
      on ? 'Muted $name. Their chat moves to the bottom; they aren’t told.' : 'Unmuted $name.');
}

/// Hide [node] from the Nearby list, or show them again. Not a block.
Future<void> toggleNearbyHide(
    BuildContext context, NearbyContacts contacts, String node, String name) async {
  final on = !contacts.isHidden(node);
  await contacts.setHidden(node, on);
  if (!context.mounted) return;
  _nearbySnack(context,
      on ? '$name is hidden from your Nearby list. This isn’t a block.' : '$name shows in Nearby again.');
}

void _nearbySnack(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));

/// "now", "5m", "3h", "2d" since [at].
String nearbyAgo(DateTime at, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(at);
  if (d.inMinutes < 1) return 'now';
  if (d.inHours < 1) return '${d.inMinutes}m';
  if (d.inDays < 1) return '${d.inHours}h';
  return '${d.inDays}d';
}
