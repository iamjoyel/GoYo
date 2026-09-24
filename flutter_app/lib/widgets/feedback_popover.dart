import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../services/feedback_service.dart';
import 'soft.dart';

/// "Send feedback", for the closed test.
///
/// Presented the way `TripNotesPopover` presents the trip's notes, because
/// that is the house pattern: blurred scrim, translucent card, dismissed by
/// the scrim, the close button, or Back. The differences come from the text
/// field: the card sits centred in whatever room the keyboard leaves, so what
/// the tester is typing is never under the keyboard, and while there is a
/// draft the scrim only puts the keyboard away -- a stray tap beside the card
/// must not throw away a paragraph someone just wrote.
class FeedbackPopover {
  FeedbackPopover._();

  /// [send] is the network call; tests pass a fake. [screen] names where the
  /// popover was opened from, so a report arrives with its context.
  static Future<void> show({
    required BuildContext context,
    String screen = '',
    Future<FeedbackOutcome> Function(FeedbackKind kind, String text)? send,
  }) async {
    HapticFeedback.mediumImpact();
    final deliver = send ??
        (FeedbackKind k, String t) =>
            FeedbackService.send(kind: k, text: t, screen: screen);

    final card = GlobalKey<_CardState>();
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      // Painted in the builder so the scrim blurs on the same animation; a
      // plain barrierColor cannot blur.
      barrierColor: Colors.transparent,
      transitionDuration: GoYoMotion.quick,
      pageBuilder: (ctx, _, _) => const SizedBox.shrink(),
      transitionBuilder: (ctx, anim, _, _) =>
          _FeedbackLayer(anim: anim, send: deliver, card: card),
    );
  }
}

class _FeedbackLayer extends StatelessWidget {
  final Animation<double> anim;
  final Future<FeedbackOutcome> Function(FeedbackKind kind, String text) send;
  final GlobalKey<_CardState> card;

  const _FeedbackLayer(
      {required this.anim, required this.send, required this.card});

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // Reduced motion is not "no feedback" -- it is the same change delivered
    // without movement.
    final calm = media.disableAnimations;
    final curved = CurvedAnimation(
      parent: anim,
      curve: calm ? Curves.easeOut : Curves.easeOutBack,
      reverseCurve: Curves.easeInCubic,
    );

    final screen = media.size;
    final cardWidth = (screen.width - 40).clamp(260.0, 420.0);
    // The room above the keyboard, or above the system bar when there is no
    // keyboard. The card is centred in it and never taller than it: with the
    // keyboard up on a short phone the card scrolls inside itself instead of
    // letting the keyboard cover the field.
    final top = media.padding.top + 12;
    final bottom =
        math.max(media.viewInsets.bottom, media.padding.bottom) + 12;

    return Material(
      // Without a Material ancestor every Text renders with Flutter's debug
      // double underline, and the TextField will not build at all.
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: () {
                if (card.currentState?.holdsDraft ?? false) {
                  FocusManager.instance.primaryFocus?.unfocus();
                } else {
                  Navigator.of(context).maybePop();
                }
              },
              behavior: HitTestBehavior.opaque,
              child: AnimatedBuilder(
                animation: anim,
                builder: (_, _) => BackdropFilter(
                  filter: ImageFilter.blur(
                    sigmaX: 18 * anim.value,
                    sigmaY: 18 * anim.value,
                  ),
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.28 * anim.value),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: (screen.width - cardWidth) / 2,
            width: cardWidth,
            top: top,
            bottom: bottom,
            child: Center(
              child: FadeTransition(
                opacity: anim,
                child: ScaleTransition(
                  scale: calm ? const AlwaysStoppedAnimation(1.0) : curved,
                  child: _Card(key: card, width: cardWidth, send: send),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatefulWidget {
  final double width;
  final Future<FeedbackOutcome> Function(FeedbackKind kind, String text) send;

  const _Card({super.key, required this.width, required this.send});

  @override
  State<_Card> createState() => _CardState();
}

class _CardState extends State<_Card> {
  final _text = TextEditingController();
  FeedbackKind _kind = FeedbackKind.bug;
  bool _sending = false;
  FeedbackOutcome? _problem;
  bool _sent = false;

  bool get holdsDraft => !_sent && _text.text.trim().isNotEmpty;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _sending = true;
      _problem = null;
    });
    final outcome = await widget.send(_kind, _text.text.trim());
    if (!mounted) return;
    final ok = outcome == FeedbackOutcome.sent;
    if (ok) HapticFeedback.lightImpact();
    setState(() {
      _sending = false;
      _sent = ok;
      // The text stays in the field either way; on a failure it is there to
      // send again.
      _problem = ok ? null : outcome;
    });
  }

  @override
  Widget build(BuildContext context) {
    final translucent = !MediaQuery.of(context).highContrast;
    final calm = GoYoMotion.calm(context);
    return SizedBox(
      width: widget.width,
      child: DecoratedBox(
        // Outside the clip, where a shadow can be seen.
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          boxShadow: GoYo.floatShadow,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              decoration: BoxDecoration(
                color: GoYo.floatSurface
                    .withValues(alpha: translucent ? 0.9 : 1.0),
                borderRadius: BorderRadius.circular(GoYoRadius.control),
                border: Border.all(
                  color: (GoYo.dark ? Colors.white : Colors.black)
                      .withValues(alpha: 0.08),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Send feedback',
                            style: GoYoType.strong.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.1,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close_rounded,
                              size: GoYoIconSize.regular),
                          color: GoYo.textMuted,
                          tooltip: 'Close',
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                      ],
                    ),
                  ),
                  _hairline(),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(GoYoSpace.lg),
                      child: AnimatedSize(
                        duration: calm ? Duration.zero : GoYoMotion.quick,
                        curve: GoYoMotion.settleCurve,
                        alignment: Alignment.topCenter,
                        child: AnimatedSwitcher(
                          // A cross-fade under reduced motion too: it is a
                          // change of state, not movement.
                          duration: GoYoMotion.quick,
                          child: _sent ? _thanks(context) : _form(),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _form() {
    final empty = _text.text.trim().isEmpty;
    return Column(
      key: const ValueKey('form'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SoftSegmented<FeedbackKind>(
          segments: const [
            (FeedbackKind.bug, 'Problem'),
            (FeedbackKind.idea, 'Idea'),
            // "Something I liked" ellipsises at the 260 card's 73dp segment.
            (FeedbackKind.praise, 'Liked it'),
          ],
          selected: _kind,
          onChanged: _sending ? null : (k) => setState(() => _kind = k),
        ),
        const SizedBox(height: GoYoSpace.md),
        SoftField(
          controller: _text,
          maxLines: 5,
          maxLength: 2000,
          hint: 'What happened, and on which screen?',
          textCapitalization: TextCapitalization.sentences,
          autofocus: true,
          onChanged: (_) => setState(() => _problem = null),
        ),
        if (_problem != null) ...[
          const SizedBox(height: GoYoSpace.md),
          SoftNotice.error(
            message: _problem == FeedbackOutcome.tooMany
                ? "That's a lot at once — thank you! Try again in a few "
                    'minutes.'
                : "Couldn't send that. Check your connection and try again.",
          ),
        ],
        const SizedBox(height: GoYoSpace.lg),
        SoftButton.primary(
          label: 'Send',
          expand: true,
          loading: _sending,
          onPressed: empty || _sending ? null : _submit,
        ),
      ],
    );
  }

  Widget _thanks(BuildContext context) {
    return Column(
      key: const ValueKey('thanks'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: GoYoSpace.sm),
        Icon(Icons.check_circle_rounded,
            size: GoYoIconSize.display, color: GoYo.success),
        const SizedBox(height: GoYoSpace.md),
        Text(
          'Thanks — we read every one.',
          textAlign: TextAlign.center,
          style: GoYoType.heading,
        ),
        const SizedBox(height: GoYoSpace.xs),
        Text(
          "Fixes show up in the next update's notes.",
          textAlign: TextAlign.center,
          style: GoYoType.subtle,
        ),
        const SizedBox(height: GoYoSpace.xl),
        SoftButton.secondary(
          label: 'Done',
          expand: true,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ],
    );
  }

  Widget _hairline() => Container(
        height: 0.5,
        color:
            (GoYo.dark ? Colors.white : Colors.black).withValues(alpha: 0.09),
      );
}
