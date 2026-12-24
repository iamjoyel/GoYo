import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart' show PlayerState;

import '../app_theme.dart';
import '../services/connect_crypto.dart';
import '../services/server_time.dart';
import '../services/voice_note_service.dart';
import '../trips/shared_trip.dart';
import '../trips/trip_card.dart';
import 'user_avatar.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Voice note bubble — fetch, decrypt, play
// ═══════════════════════════════════════════════════════════════════════════

/// A single voice note inside a chat bubble.
///
/// The clip is not fetched until it is played. Downloading every note on
/// entering a conversation would burn mobile data on messages nobody opened,
/// and decrypting them all would put readable audio on disk for no reason.
class VoiceBubble extends StatefulWidget {
  final String audioUrl;
  final int seconds;
  final int matchId;
  final bool mine;

  const VoiceBubble({
    super.key,
    required this.audioUrl,
    required this.seconds,
    required this.matchId,
    required this.mine,
  });

  @override
  State<VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends State<VoiceBubble> {
  /// True only while the clip is being fetched and decrypted — never while it
  /// is playing. Conflating the two is what made a playing note show a
  /// spinner and refuse to pause.
  bool _loading = false;
  bool _failed = false;
  File? _file;
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _posSub;

  @override
  void initState() {
    super.initState();
    _stateSub = VoicePlayer.stateStream.listen((_) {
      if (mounted) setState(() {});
    });
    // Only the bubble that owns the current clip needs to repaint on every
    // position tick; the rest would be redrawing for nothing.
    _posSub = VoicePlayer.positionStream.listen((_) {
      if (mounted && _isCurrent) setState(() {});
    });
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _posSub?.cancel();
    super.dispose();
  }

  bool get _isCurrent => VoicePlayer.currentUrl == widget.audioUrl;
  bool get _playing => _isCurrent && VoicePlayer.player.playing;

  /// How far through, 0..1 — drives the progress fill under the waveform.
  double get _progress {
    if (!_isCurrent) return 0;
    final total = VoicePlayer.player.duration?.inMilliseconds ?? 0;
    if (total <= 0) return 0;
    final at = VoicePlayer.player.position.inMilliseconds;
    return (at / total).clamp(0.0, 1.0);
  }

  Future<void> _toggle() async {
    // Pausing must work at any time, including while a fetch is in flight.
    if (_playing) {
      await VoicePlayer.pause();
      if (mounted) setState(() {});
      return;
    }
    if (_loading) return;

    // Already fetched once this session: resume without going back to the
    // network, so a pause/play tap is instant.
    //
    // The gate is still checked. This shortcut used to skip it entirely, so
    // the FIRST play asked for a fingerprint and every one after it did not
    // -- including after the day's grace had run out and the keys had been
    // dropped. A decrypted clip on disk is the same secret as the message.
    if (_file != null && await _file!.exists()) {
      if (!ConnectCrypto.isUnlocked) {
        if (!await ConnectCrypto.unlock(
            reason: 'Unlock to play this note')) {
          if (mounted) setState(() => _failed = true);
          return;
        }
      }
      await VoicePlayer.play(widget.audioUrl, _file!);
      if (mounted) setState(() {});
      return;
    }

    setState(() {
      _loading = true;
      _failed = false;
    });
    // Unlock first: the clip is sealed with the same key as the text, so
    // playing one is the same private-key operation as reading a message.
    final ok = await ConnectCrypto.unlock(reason: 'Unlock to play this note');
    final file = ok
        ? await VoiceNoteService.fetchDecrypted(
            audioUrl: widget.audioUrl, matchId: widget.matchId)
        : null;
    if (!mounted) return;
    if (file == null) {
      setState(() {
        _loading = false;
        _failed = true;
      });
      return;
    }
    _file = file;
    // play() returns once playback has STARTED — see VoicePlayer.play, which
    // deliberately does not await the underlying future.
    await VoicePlayer.play(widget.audioUrl, file);
    if (mounted) setState(() => _loading = false);
  }

  static String _mmss(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  /// Counts down while playing, like every other voice-note UI, so you can see
  /// how much is left rather than how much has gone.
  String get _label {
    if (widget.seconds <= 0) return 'Voice note';
    if (_isCurrent) {
      final total = VoicePlayer.player.duration;
      final at = VoicePlayer.player.position;
      if (total != null && total.inMilliseconds > 0) {
        final left = total - at;
        if (!left.isNegative) return _mmss(left.inSeconds);
      }
    }
    return _mmss(widget.seconds);
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.mine ? GoYo.onCta : GoYo.ink;
    // 0.55 is the LIGHT figure; see GoYo.dimOnCta for why dark needs its own.
    // At 0.55 on dark's verdigris fill the duration read 2.76:1.
    final dim = widget.mine
        ? GoYo.onCta.withValues(alpha: GoYo.dimOnCta(0.55))
        : GoYo.textMuted;
    return SizedBox(
      width: 168,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onTap: _toggle,
            child: Semantics(
              button: true,
              label: _playing ? 'Pause voice note' : 'Play voice note',
              child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: widget.mine
                    ? GoYo.onCta.withValues(alpha: 0.18)
                    : GoYo.verdigris.withValues(alpha: 0.22),
                shape: BoxShape.circle,
              ),
              child: _loading
                  ? Padding(
                      padding: const EdgeInsets.all(8),
                      child:
                          CircularProgressIndicator(strokeWidth: 2, color: fg))
                  : Icon(
                      _failed
                          ? Icons.lock_rounded
                          : _playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                      size: GoYoIconSize.regular,
                      color: fg),
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // The bar heights are decoration — a real waveform would mean
                // decoding audio we have not downloaded yet. What is honest is
                // the FILL: bars left of the playhead take the foreground
                // colour, so the row doubles as a progress bar.
                Row(
                  children: List.generate(18, (i) {
                    final h = 5.0 + ((i * 7) % 13);
                    final played = _isCurrent && (i / 18) < _progress;
                    return Container(
                      width: 2.5,
                      height: h,
                      margin: const EdgeInsets.only(right: 2.5),
                      decoration: BoxDecoration(
                        color: played ? fg : dim,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    );
                  }),
                ),
                const SizedBox(height: 3),
                Text(_failed ? "Can't be played here" : _label,
                    style: TextStyle(fontSize: 10.5, color: dim)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Message bubble — swipe to reply, double-tap to like, long-press for the menu
// ═══════════════════════════════════════════════════════════════════════════

/// One message, with the gestures a chat is expected to have.
///
///  * **Horizontal drag** slides the bubble toward a reply arrow and fires
///    once past a threshold. A drag, not a fling, so a slow deliberate swipe
///    works as well as a flick.
///  * **Double-tap** likes.
///  * **Long-press on the text** selects the word under the finger AND raises
///    the menu, in one gesture — the selection handles and the actions arrive
///    together, so copying part of a message costs nothing extra. This
///    replaced a two-step "long-press, then tap Select text": the extra tap
///    bought nothing, because the platform's own toolbar already had room for
///    Reply and Report alongside Copy.
///  * **Long-press on a voice note** raises the same actions as a sheet,
///    since there is no text there to select.
class MessageBubble extends StatefulWidget {
  final Map<String, dynamic> message;
  final int matchId;

  /// Null in a chat that is over, where neither can be done.
  final VoidCallback? onReply;
  final VoidCallback? onLike;

  /// Raises the context menu. Which actions it offers is decided by the chat
  /// from the message itself; what the bubble contributes is where it sits on
  /// screen and a copy of itself to lift out of the blur.
  final void Function(Rect rect, Widget lifted) onMenu;

  /// In a group, who wrote it: null in a chat of two, where it is plain, and on
  /// one's own.
  final MessageAuthor? author;

  /// The trip it carries, shown instead of its words, and the way into it.
  final SharedTripCard? trip;
  final VoidCallback? onOpenTrip;

  const MessageBubble({
    super.key,
    required this.message,
    required this.matchId,
    required this.onReply,
    required this.onLike,
    required this.onMenu,
    this.author,
    this.trip,
    this.onOpenTrip,
  });

  @override
  State<MessageBubble> createState() => _MessageBubbleState();
}

/// Whose message it is, where that has to be said.
class MessageAuthor {
  final String name;
  final String? photoUrl;

  /// The first of several in a row by them, which alone shows both.
  final bool starts;

  const MessageAuthor(
      {required this.name, required this.starts, this.photoUrl});
}

/// A line in a chat that nobody wrote: who joined, or the day.
class ChatLine extends StatelessWidget {
  final String text;
  const ChatLine(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: GoYoSpace.xl, vertical: GoYoSpace.sm),
      child:
          Text(text, textAlign: TextAlign.center, style: GoYoType.caption),
    );
  }
}

class _MessageBubbleState extends State<MessageBubble>
    with SingleTickerProviderStateMixin {
  /// How far the bubble has been dragged, in logical pixels.
  double _dragX = 0;

  /// Past this, releasing attaches the quote to the composer.
  static const _replyThreshold = 56.0;
  static const _maxDrag = 78.0;

  bool _passedThreshold = false;

  /// Measures where the bubble sits, so the context menu can lift it out of
  /// the blur at exactly the place it already occupies.
  final GlobalKey _bodyKey = GlobalKey();

  /// Built in initState, NOT as `late final`.
  ///
  /// A lazy field is only created when first read — and on a bubble nobody
  /// has liked, the ScaleTransition never builds, so the first read is
  /// dispose(). Constructing an AnimationController there looks up TickerMode
  /// on an element that has already been deactivated and throws. Most bubbles
  /// have no likes, so that is most of the conversation.
  late final AnimationController _heart;

  @override
  void initState() {
    super.initState();
    _heart = AnimationController(
        vsync: this, duration: GoYoMotion.momentum);
  }

  @override
  void dispose() {
    _heart.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(MessageBubble old) {
    super.didUpdateWidget(old);
    // Pulse when the message becomes liked — including when the like arrives
    // from the other person on a refresh rather than from this device.
    final was = old.message['liked_by_me'] == true;
    final now = widget.message['liked_by_me'] == true;
    if (now && !was) _heart.forward(from: 0);
  }

  void _onDragUpdate(DragUpdateDetails d) {
    setState(() => _dragX = (_dragX + d.delta.dx).clamp(-_maxDrag, _maxDrag));
    // A tick the moment it would count, so you can feel the threshold rather
    // than having to guess how far is far enough.
    final past = _dragX.abs() >= _replyThreshold;
    if (past && !_passedThreshold) HapticFeedback.selectionClick();
    _passedThreshold = past;
  }

  void _onDragEnd(DragEndDetails _) {
    if (_dragX.abs() >= _replyThreshold) widget.onReply?.call();
    setState(() {
      _dragX = 0;
      _passedThreshold = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final mine = widget.message['mine'] == true;
    final author = widget.author;
    final bubble = _body(context, key: _bodyKey);
    final body = author == null ? bubble : _withFace(author, bubble);
    return GestureDetector(
      onLongPress: () {
        final box =
            _bodyKey.currentContext?.findRenderObject() as RenderBox?;
        if (box == null || !box.hasSize) return;
        final rect = box.localToGlobal(Offset.zero) & box.size;
        // A live widget, not a screenshot — so the lifted copy's text can be
        // selected and part of a message copied rather than all of it.
        widget.onMenu(rect, _lifted(context, rect));
      },
      onDoubleTap: widget.onLike,
      onHorizontalDragUpdate: widget.onReply == null ? null : _onDragUpdate,
      onHorizontalDragEnd: widget.onReply == null ? null : _onDragEnd,
      behavior: HitTestBehavior.opaque,
      child: Stack(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        children: [
          // The arrow sits behind the bubble and fades in as it moves, so the
          // gesture explains itself the first time it is half-done.
          Positioned(
            left: mine ? null : 4,
            right: mine ? 4 : null,
            child: Opacity(
              opacity: (_dragX.abs() / _replyThreshold).clamp(0.0, 1.0),
              child: Icon(Icons.reply_rounded,
                  size: GoYoIconSize.regular,
                  color: _passedThreshold ? GoYo.accent : GoYo.textMuted),
            ),
          ),
          Align(
            alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
            child:
                Transform.translate(offset: Offset(_dragX, 0), child: body),
          ),
        ],
      ),
    );
  }


  /// The bubble with the writer's face beside it and name over it, or with the
  /// face's room kept free.
  static Widget _withFace(MessageAuthor author, Widget bubble) => Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 36,
            child: author.starts
                ? Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: ExcludeSemantics(
                          child: UserAvatar(path: author.photoUrl, radius: 14)),
                    ),
                  )
                : null,
          ),
          Flexible(
            child: !author.starts
                ? bubble
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(left: GoYoSpace.xs),
                        child: Text(author.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoYoType.caption.copyWith(
                                fontWeight: FontWeight.w700,
                                color: GoYo.accent)),
                      ),
                      bubble,
                    ],
                  ),
          ),
        ],
      );

  /// The bubble itself, without any of the gestures wrapped around it.
  ///
  /// Built twice: once in place, and once more as the copy the context menu
  /// lifts clear of the blur. The lifted one renders its text selectable so a
  /// phrase can be copied out of a message rather than the whole thing.
  Widget _body(BuildContext context, {Key? key, bool selectable = false}) {
    final m = widget.message;
    final mine = m['mine'] == true;
    final isVoice = (m['audio_url'] ?? '').toString().isNotEmpty;
    final likes = (m['likes'] as int?) ?? 0;
    final quote =
        m['reply_to'] is Map ? Map<String, dynamic>.from(m['reply_to']) : null;
    final fg = mine ? GoYo.onCta : GoYo.ink;
    final dim = mine
        ? GoYo.onCta.withValues(alpha: GoYo.dimOnCta(0.6))
        : GoYo.textMuted;
    return Container(
      key: key,
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
      constraints:
          BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.72),
      decoration: BoxDecoration(
        // Bubbles stay flat: a conversation of raised cards reads as a pile
        // of buttons. A received one takes the floating surface so it still
        // parts from the page in the dark theme, where card nearly matched it.
        color: mine ? GoYo.ctaFill : GoYo.floatSurface,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(mine ? 16 : 4),
          bottomRight: Radius.circular(mine ? 4 : 16),
        ),
        border: mine ? null : Border.all(color: GoYo.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (quote != null) _quoteStrip(quote, mine, fg),
          if (isVoice)
            VoiceBubble(
              audioUrl: m['audio_url'].toString(),
              seconds: (m['audio_secs'] as int?) ?? 0,
              matchId: widget.matchId,
              mine: mine,
            )
          else if (m['deleted'] == true)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.block_rounded,
                    size: GoYoIconSize.small,
                    color: fg.withValues(
                        alpha: mine ? GoYo.dimOnCta(0.55) : 0.55)),
                const SizedBox(width: 5),
                Text(mine ? 'You deleted this' : 'Message deleted',
                    style: GoYoType.subtle.copyWith(
                        fontStyle: FontStyle.italic,
                        color: fg.withValues(
                            alpha: mine ? GoYo.dimOnCta(0.6) : 0.6))),
              ],
            )
          else if (widget.trip case final trip?)
            // The lifted copy is there to be looked at.
            IgnorePointer(
              ignoring: selectable,
              child: TripCard(trip: trip, onOpen: widget.onOpenTrip),
            )
          else
            // In the conversation this is plain Text, because SelectableText
            // would claim the long-press the context menu needs. The LIFTED
            // copy is selectable: once the menu is open the gesture is free,
            // which is how a phrase gets copied instead of a whole message.
            selectable
                ? SelectableText((m['text'] ?? '').toString(),
                    style: GoYoType.subtle.copyWith(color: fg, height: 1.3))
                : Text((m['text'] ?? '').toString(),
                    style: GoYoType.subtle.copyWith(color: fg, height: 1.3)),
          const SizedBox(height: 2),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (likes > 0) ...[
                ScaleTransition(
                  scale: Tween<double>(begin: 1, end: 1.45).animate(
                      CurvedAnimation(
                          parent: _heart, curve: Curves.elasticOut)),
                  child: Icon(Icons.favorite_rounded,
                      size: GoYoIconSize.small, color: GoYo.danger),
                ),
                if (likes > 1)
                  Padding(
                    padding: const EdgeInsets.only(left: 2),
                    child: Text('$likes',
                        style: TextStyle(fontSize: 9.5, color: dim)),
                  ),
                const SizedBox(width: 5),
              ],
              if (m['edited'] == true && m['deleted'] != true) ...[
                Text('edited',
                    style: TextStyle(
                        fontSize: 9.5,
                        fontStyle: FontStyle.italic,
                        color: dim)),
                const SizedBox(width: 4),
              ],
              Text(ServerTime.clock(m['created_at']),
                  style: TextStyle(fontSize: 9.5, color: dim)),
            ],
          ),
        ],
      ),
    );
  }

  /// A standing copy of this bubble for the context menu to raise.
  Widget _lifted(BuildContext context, Rect at) {
    final mine = widget.message['mine'] == true;
    // As far from the edge of the screen as it stands in the conversation.
    final edge =
        mine ? MediaQuery.sizeOf(context).width - at.right : at.left;
    return Padding(
      padding: EdgeInsets.only(
          left: mine ? 0 : math.max(0, edge),
          right: mine ? math.max(0, edge) : 0),
      child: Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: _body(context, selectable: true),
      ),
    );
  }

  /// The quoted message, shown above the reply that answers it.
  Widget _quoteStrip(Map<String, dynamic> quote, bool mine, Color fg) {
    final isVoice = quote['voice'] == true;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
      decoration: BoxDecoration(
        color: (mine ? GoYo.onCta : GoYo.ink).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(GoYoRadius.chip),
        border: Border(
            left: BorderSide(
                color: mine
                    ? GoYo.onCta.withValues(alpha: 0.7)
                    : GoYo.verdigris,
                width: 2.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
              quote['mine'] == true
                  ? 'You'
                  : (quote['name'] ?? 'Them').toString(),
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: fg.withValues(
                      alpha: mine ? GoYo.dimOnCta(0.75) : 0.75))),
          const SizedBox(height: 1),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isVoice)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(Icons.mic_rounded,
                      size: GoYoIconSize.small,
                      color: fg.withValues(
                          alpha: mine ? GoYo.dimOnCta(0.7) : 0.7)),
                ),
              Flexible(
                child: Text(
                  (quote['text'] ?? '').toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11.5,
                      color: fg.withValues(
                          alpha: mine ? GoYo.dimOnCta(0.72) : 0.72)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
