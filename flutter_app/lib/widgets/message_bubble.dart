import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart' show PlayerState;

import '../app_theme.dart';
import '../services/connect_crypto.dart';
import '../services/voice_note_service.dart';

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
  final String? peerKey;
  final bool mine;

  const VoiceBubble({
    super.key,
    required this.audioUrl,
    required this.seconds,
    required this.peerKey,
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
    if (_file != null && await _file!.exists()) {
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
            audioUrl: widget.audioUrl, peerPublicKey: widget.peerKey)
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
    final fg = widget.mine ? Colors.white : GoYo.ink;
    final dim =
        widget.mine ? Colors.white.withValues(alpha: 0.55) : GoYo.textMuted;
    return SizedBox(
      width: 168,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onTap: _toggle,
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: widget.mine
                    ? Colors.white.withValues(alpha: 0.18)
                    : GoYo.teal.withValues(alpha: 0.22),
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
                      size: 19,
                      color: fg),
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
  final String? peerKey;
  final VoidCallback onReply;
  final VoidCallback onLike;

  /// Raised for a voice note, which has no text to hang a toolbar off.
  final VoidCallback onMenu;

  /// Reporting is offered inside the selection toolbar; null hides it, which
  /// is how "you cannot report your own message" is expressed.
  final VoidCallback? onReport;

  /// Editing and retracting are the sender's own, and only for a short while
  /// after sending. Null hides the action — the window having closed and the
  /// message not being yours look the same from here on purpose.
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  const MessageBubble({
    super.key,
    required this.message,
    required this.peerKey,
    required this.onReply,
    required this.onLike,
    required this.onMenu,
    this.onReport,
    this.onEdit,
    this.onDelete,
  });

  @override
  State<MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<MessageBubble>
    with SingleTickerProviderStateMixin {
  /// How far the bubble has been dragged, in logical pixels.
  double _dragX = 0;

  /// Past this, releasing attaches the quote to the composer.
  static const _replyThreshold = 56.0;
  static const _maxDrag = 78.0;

  bool _passedThreshold = false;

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
        vsync: this, duration: const Duration(milliseconds: 420));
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
    if (_dragX.abs() >= _replyThreshold) widget.onReply();
    setState(() {
      _dragX = 0;
      _passedThreshold = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final mine = m['mine'] == true;
    final isVoice = (m['audio_url'] ?? '').toString().isNotEmpty;
    final likes = (m['likes'] as int?) ?? 0;
    final quote =
        m['reply_to'] is Map ? Map<String, dynamic>.from(m['reply_to']) : null;
    final fg = mine ? Colors.white : GoYo.ink;
    final dim = mine ? Colors.white.withValues(alpha: 0.6) : GoYo.textMuted;

    final body = Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
      constraints:
          BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.72),
      decoration: BoxDecoration(
        color: mine ? GoYo.navy : GoYo.card,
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
              peerKey: widget.peerKey,
              mine: mine,
            )
          else if (m['deleted'] == true)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.block_rounded,
                    size: 13, color: fg.withValues(alpha: 0.55)),
                const SizedBox(width: 5),
                Text(mine ? 'You deleted this' : 'Message deleted',
                    style: TextStyle(
                        fontSize: 13,
                        fontStyle: FontStyle.italic,
                        color: fg.withValues(alpha: 0.6))),
              ],
            )
          else
            // Always selectable. Long-pressing selects the word under the
            // finger and raises the toolbar in the same gesture, and
            // contextMenuBuilder puts this app's actions in that toolbar
            // beside Copy — so there is no separate menu to open first.
            SelectableText(
              (m['text'] ?? '').toString(),
              style: TextStyle(fontSize: 13.5, height: 1.3, color: fg),
              contextMenuBuilder: _toolbar,
            ),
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
                      size: 11.5, color: GoYo.danger),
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
              Text(_clockOf(m['created_at']),
                  style: TextStyle(fontSize: 9.5, color: dim)),
            ],
          ),
        ],
      ),
    );

    return GestureDetector(
      // Only a voice note needs a long-press here. On a text message the
      // SelectableText inside owns that gesture — taking it at this level
      // would stop selection ever starting.
      onLongPress: isVoice ? widget.onMenu : null,
      onDoubleTap: widget.onLike,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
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
                  size: 18,
                  color: _passedThreshold ? GoYo.tealDark : GoYo.textMuted),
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

  /// The selection toolbar: the platform's own buttons, plus this app's.
  ///
  /// Reusing the real toolbar rather than drawing a bespoke sheet is what
  /// makes one long-press do both jobs. Copy, Select all and Share arrive
  /// already wired to the selection, positioned by the platform and worded in
  /// the device's language; Reply and Report are appended to them.
  Widget _toolbar(BuildContext context, EditableTextState state) {
    ContextMenuButtonItem act(String label, VoidCallback run) =>
        ContextMenuButtonItem(
          label: label,
          onPressed: () {
            // Drop the selection first, or the handles stay up over a bubble
            // the user has finished with.
            state.hideToolbar();
            run();
          },
        );

    // Android pads this list with every PROCESS_TEXT handler the phone has
    // installed — "Share", "Ask ChatGPT", "Read aloud" — so appending the
    // app's own actions at the end put them behind the overflow menu, where
    // nobody found them. Copy comes first because it is the one thing people
    // reach for, then the actions that belong to a chat; the platform's
    // extras keep whatever room is left.
    final platform = state.contextMenuButtonItems;
    final copy = platform
        .where((b) => b.type == ContextMenuButtonType.copy)
        .toList();
    final rest = platform
        .where((b) => b.type != ContextMenuButtonType.copy)
        .toList();

    final mine = widget.message['mine'] == true;
    final isVoice = (widget.message['audio_url'] ?? '').toString().isNotEmpty;

    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        ...copy,
        act('Reply', widget.onReply),
        if (mine && !isVoice && widget.onEdit != null)
          act('Edit', widget.onEdit!),
        if (mine && widget.onDelete != null) act('Delete', widget.onDelete!),
        act(widget.message['liked_by_me'] == true ? 'Unlike' : 'Like',
            widget.onLike),
        if (widget.onReport != null) act('Report', widget.onReport!),
        ...rest,
      ],
    );
  }

  /// "14:32" from a stored timestamp, without assuming one is there.
  ///
  /// A locally-appended message can carry a shape the server never sent, and
  /// substring on a short string throws — in a ListView.builder that paints
  /// the whole conversation red.
  static String _clockOf(dynamic raw) {
    final parts = (raw ?? '').toString().split(' ');
    if (parts.length < 2 || parts.last.length < 5) return '';
    return parts.last.substring(0, 5);
  }

  /// The quoted message, shown above the reply that answers it.
  Widget _quoteStrip(Map<String, dynamic> quote, bool mine, Color fg) {
    final isVoice = quote['voice'] == true;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
      decoration: BoxDecoration(
        color: (mine ? Colors.white : GoYo.ink).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border(
            left: BorderSide(
                color: mine ? Colors.white70 : GoYo.teal, width: 2.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(quote['mine'] == true ? 'You' : 'Them',
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: fg.withValues(alpha: 0.75))),
          const SizedBox(height: 1),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isVoice)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(Icons.mic_rounded,
                      size: 11, color: fg.withValues(alpha: 0.7)),
                ),
              Flexible(
                child: Text(
                  (quote['text'] ?? '').toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11.5, color: fg.withValues(alpha: 0.72)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
