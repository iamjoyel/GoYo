import 'package:flutter/material.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'services/support_service.dart';
import 'widgets/case_image.dart';
import 'widgets/place_image.dart';
import 'widgets/soft.dart';
import 'widgets/support_identity.dart';

/// One support conversation, read from the top: the general thread every
/// account has, or a case's own.
///
/// The thing a reader would otherwise get wrong is the header. "GoYo Chat
/// Support", the verified mark and "Official Support" are page chrome, drawn
/// above the thread and never from a message — a message's text is the one
/// part of this screen somebody else writes, and the whole point of the mark
/// is to say which words are ours. So nothing below the header may paint a
/// badge, and nothing in the header may come from the wire.
///
/// Loading is also what marks support's messages read: the server does that
/// when it answers [SupportService.messages], so there is no second call and
/// no state here to keep in step with it.
class SupportChatPage extends StatefulWidget {
  const SupportChatPage({super.key, required this.ref});

  /// `general` for the thread every account has, else the conversation's
  /// opaque name. Passed through untouched: it is the server's string, not
  /// something to parse.
  final String ref;

  /// What a screen reader is told the verified mark means, in words no
  /// message can be mistaken for. Named rather than inline because the test
  /// that proves a bubble cannot imitate the mark asserts on this exact
  /// string, and wording that drifts out of step with it is the protection
  /// itself going quiet.
  static const String officialMarkLabel = 'Verified official GoYo support';

  @override
  State<SupportChatPage> createState() => _SupportChatPageState();
}

class _SupportChatPageState extends State<SupportChatPage> {
  SupportThread? _thread;

  /// The last failure, kept whole rather than as a string: its own `message`
  /// is what the traveller is shown, in the words the server chose.
  SupportFailure? _failure;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failure = null;
    });
    try {
      final thread = await const SupportService().messages(widget.ref);
      if (!mounted) return;
      setState(() {
        _thread = thread;
        _loading = false;
      });
    } on SupportFailure catch (e) {
      if (!mounted) return;
      // Deliberately not an empty thread: "you have no messages" is a claim
      // about the traveller, and all we actually know is that we could not
      // look. The failure's own words say so, with a way to ask again
      // wherever asking again could answer differently.
      setState(() {
        _failure = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  GoYoSpace.xl, GoYoSpace.md, GoYoSpace.xl, GoYoSpace.md),
              child: _header(),
            ),
            ?_caseCard(),
            Expanded(child: _body()),
          ],
        ),
      ),
    );
  }

  /// Who they are talking to. The name is the title and the mark sits with
  /// "Official Support" directly under it, in a recessed pill — a shape no
  /// message bubble on this page has, so the two cannot be confused at a
  /// glance.
  ///
  /// A screen reader is given none of that shape, so the pill carries the
  /// whole claim in one node instead: the words of
  /// [SupportChatPage.officialMarkLabel] in a header role. A bubble below is
  /// only ever a `Text`, which announces no role at all, so a message that
  /// quotes those words — or every one of them — still cannot announce itself
  /// as the chrome that vouches for us.
  Widget _header() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SoftPageHeader(title: 'GoYo Chat Support'),
          const SizedBox(height: GoYoSpace.sm),
          Padding(
            // Lines up under the title rather than the back button, measured
            // off the back control itself: a literal here was already two
            // pixels out, and would drift again the day the house back button
            // changes size.
            padding: EdgeInsets.only(left: _titleInset),
            child: Semantics(
              header: true,
              label: SupportChatPage.officialMarkLabel,
              // The pill's own "Official Support" is dropped rather than read
              // out after the label: of the two, the half a message can copy
              // is the half a listener would remember.
              // The mark itself comes from support_identity.dart, which the
              // inbox row and the pinned Connect row draw too: a second copy
              // of a badge is a badge that can disagree with itself.
              child: const ExcludeSemantics(
                child: SupportVerifiedBadge(label: 'Official Support'),
              ),
            ),
          ),
        ],
      );

  /// What the case is about, above the thread: the spot, the reported
  /// reason, where the case has got to and the GY- number to quote back at
  /// us.
  ///
  /// Fixed chrome, like [_header], rather than a row of the list: [_body]'s
  /// sliver grows upwards, so a card built into it would sit under the newest
  /// message and ride away on the first scroll.
  ///
  /// Null on the general thread, which is about nothing at all: the server
  /// sends no `case` there and [SupportConversationSummary.caseHeader] is
  /// null with it.
  Widget? _caseCard() {
    final header = _thread?.conversation.caseHeader;
    if (header == null) return null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          GoYoSpace.xl, 0, GoYoSpace.xl, GoYoSpace.md),
      child: SoftGroup(
        children: [
          _caseSpot(header),
          SoftListRow(
            icon: Icons.confirmation_number_outlined,
            title: header.caseRef,
            subtitle: 'Case reference',
            chevron: false,
            // The label is shown exactly as it arrived, and only the colour
            // is read off `solved` -- the server's own verdict. Deciding
            // "settled" from the wording would be this page second-guessing a
            // string the admins edit, which is the one thing
            // [SupportCaseHeader.statusLabel] exists to stop.
            trailing: SoftPill(
              label: header.statusLabel,
              tone: header.solved ? SoftTone.success : SoftTone.brass,
            ),
          ),
        ],
      ),
    );
  }

  /// The spot the case is about, with the reported photo beside it where
  /// there is one to paint.
  ///
  /// Through [PlaceImage], because `image` is the same public `/uploads/...`
  /// value the spot wall paints: it wants the stored thumbnail and the disk
  /// cache every other spot photo gets. `CaseImage` is for the sealed
  /// `/api/app/support/files` refs and would send a session token and skip
  /// the cache for a file that needs neither.
  Widget _caseSpot(SupportCaseHeader header) {
    final note = _imageNote(header.imageState);
    final path = header.image;
    // Whether there is a picture decides what is painted; [_imageNote]
    // decides what is said. They are two questions, and an owner is the case
    // where the answers differ.
    final shown = path != null && path.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: GoYoSpace.lg, vertical: GoYoSpace.md),
      child: Row(
        children: [
          if (shown)
            PlaceImage(
              path: path,
              size: ImageVariant.thumb,
              width: _casePhotoSize,
              height: _casePhotoSize,
              borderRadius: BorderRadius.circular(GoYoRadius.chip),
            )
          // Not a PlaceImage with nothing to fetch: that is a request we know
          // cannot be answered, and a grey tile where the recess already says
          // the picture is not here.
          else if (note != null)
            const SoftIconTile(
              icon: Icons.hide_image_outlined,
              tone: SoftTone.neutral,
              size: _casePhotoSize,
            ),
          if (shown || note != null) const SizedBox(width: GoYoSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(header.placeName,
                    style: GoYoType.strong,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text(header.categoryLabel, style: GoYoType.caption),
                if (note != null) ...[
                  const SizedBox(height: 2),
                  Text(note, style: GoYoType.caption),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// What to say about a photo this screen is not simply showing, or null
  /// when there is nothing to say about it.
  ///
  /// Deliberately not also the test for whether to paint one. `_case_image`
  /// (backend/main.py:7931) answers the photo's own owner with their URL
  /// *and* `hidden` together -- "its owner sees their own photo until it is
  /// deleted" -- so for them the state is a true line to add beside a picture
  /// they may still see, not a reason to take it away. Only the reporter's
  /// `hidden` comes with no URL, and that is the absence, not the state, that
  /// leaves nothing to draw.
  static String? _imageNote(String? state) => switch (state) {
        'hidden' => 'Hidden while we review it',
        'removed' => 'Photo removed',
        // A state a newer server adds says nothing rather than the wrong
        // thing; null is the ordinary case, where the photo is simply shown.
        _ => null,
      };

  /// Whether asking the same thing again could be answered differently.
  ///
  /// A null status is no answer at all, which [SupportFailure]'s own doc names
  /// as the one case where retrying this very request is the sensible offer.
  /// Past that: the server's own trouble (5xx, and the 200 whose body nothing
  /// could be read from, which is how a gateway's HTML error page arrives) is
  /// not the traveller's to fix and may well have passed by the next tap, and
  /// a 429 lifts with time. Every other 4xx is the server's settled answer to
  /// this exact request — a 404 for a conversation that is no longer theirs,
  /// a 403, a 401 — so the same tap would fail the same way for ever and no
  /// button is offered for it.
  static bool _worthAnotherAsk(SupportFailure failure) {
    final status = failure.status;
    return status == null || status < 400 || status >= 500 || status == 429;
  }

  Widget _body() {
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: GoYo.accent));
    }
    final failure = _failure;
    if (failure != null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(GoYoSpace.xl),
        child: _worthAnotherAsk(failure)
            ? SoftNotice.error(
                title: "We couldn't open this conversation",
                message: failure.message,
                action: SoftButton.secondary(
                  label: 'Try again',
                  icon: Icons.refresh_rounded,
                  compact: true,
                  onPressed: _load,
                ),
              )
            // A settled refusal ends the screen instead: the server's own
            // words for why, and the header's Back as the way out. No red
            // card and no button, because there is nothing here to retry.
            : SoftEmptyState(
                icon: Icons.speaker_notes_off_outlined,
                title: "This conversation isn't available",
                message: failure.message,
              ),
      );
    }
    final messages = _thread?.messages ?? const <SupportMessageItem>[];
    if (messages.isEmpty) {
      return const SingleChildScrollView(
        child: SoftEmptyState(
          icon: Icons.forum_outlined,
          title: 'No messages yet',
          // Neither half of the old line held: there is nothing to write in
          // until the composer lands, a reporter has already told us what
          // went wrong, and nothing the server sends supports a day.
          message: 'Messages between you and support will show up here.',
        ),
      );
    }
    return ListView.builder(
      // Reversed, so the newest message rests against the bottom of the
      // viewport the moment the sliver is laid out and no scroll call is made
      // at all. Jumping to `maxScrollExtent` could only ever land on an
      // estimate — a lazy list extrapolates it from the children laid out so
      // far — and a thread of one-liners ending in wrapped paragraphs
      // measures short, which left the page resting above the last word with
      // nothing to correct it.
      reverse: true,
      padding: const EdgeInsets.fromLTRB(
          GoYoSpace.xl, GoYoSpace.sm, GoYoSpace.xl, GoYoSpace.xxl),
      itemCount: messages.length,
      // The server sends them oldest first; read back to front into a sliver
      // that grows upwards, that is still oldest at the top and the last word
      // said at the bottom.
      itemBuilder: (_, i) => _message(messages[messages.length - 1 - i]),
    );
  }

  /// A message is a bubble unless the server called it a status.
  ///
  /// Matched on `status` by name rather than on "anything that is not text":
  /// [SupportMessageItem.kind]'s own doc promises that a kind this build does
  /// not recognise is kept as sent and read as plain text, so that a newer
  /// server can add one without this build hiding the message. Negating
  /// `text` would break that promise the other way round -- the new kind would
  /// be drawn as a quiet grey line instead of the message it is.
  Widget _message(SupportMessageItem m) =>
      m.kind == 'status' ? _status(m) : _bubble(m);

  /// What happened to the case, not something anybody said: centred, quiet,
  /// and deliberately without a bubble, because a bubble is the shape that
  /// says a person wrote this.
  ///
  /// A status the server sent files with is not a shape today's backend
  /// produces -- `_app_message` fills `files` from the message's own rows and
  /// only a reply carries any -- but the files are drawn under the line
  /// anyway rather than dropped. Of the two ways to be wrong about evidence a
  /// newer server attaches to a note, showing it where it may not belong is
  /// recoverable and losing it silently is not: a traveller who sent a photo
  /// has no way to tell that this build swallowed it. Drawn centred, with the
  /// line, because a status has no side of the conversation to sit on.
  Widget _status(SupportMessageItem m) => Padding(
        key: ValueKey(m.key),
        padding: const EdgeInsets.symmetric(vertical: GoYoSpace.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          // Stretched, so the line keeps the full width of the thread it had
          // when it was the padding's only child: centred text in a box that
          // shrink-wraps it is centred on nothing, and the width is what the
          // test above this one pins.
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              m.text,
              textAlign: TextAlign.center,
              style: GoYoType.caption,
            ),
            ?_files(m, center: true),
          ],
        ),
      );

  /// The house treatment for a support message, as help_page.dart has drawn
  /// it since the first version: the traveller's words in the call-to-action
  /// fill, ours on the floating surface with a hairline, neither wider than
  /// most of the screen.
  ///
  /// Support's half is credited with `sender_name` exactly as the server sent
  /// it -- "GoYo Chat Support" for the general thread, "GoYo Team" for a case
  /// -- and with nothing at all when it sent none. A default here would be
  /// this page inventing which part of GoYo is talking, which is the one thing
  /// the name is there to settle.
  Widget _bubble(SupportMessageItem m) {
    final name = m.senderName;
    final words = Text(
      m.text,
      style: GoYoType.body.copyWith(color: m.fromMe ? GoYo.onCta : GoYo.ink),
    );
    // Inside the bubble rather than under it, which is the choice that reads
    // the same on both sides: the bubble is already the one box that says
    // which of the two of us sent this, and its fill and hairline then frame
    // the pictures the same way they frame the words. Files laid under the
    // container would be a left-aligned row hanging off a right-aligned
    // bubble on the traveller's own messages -- the only way to line that up
    // would be a second rule for whose message it is, for no gain. It also
    // means the 78% cap below sizes the thumbnails' row for free.
    final files = _files(m);
    return Align(
      key: ValueKey(m.key),
      alignment: m.fromMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Never above the traveller's own words, whatever the server sent
          // with them: a credit line over what you wrote yourself reads as
          // somebody else having written it.
          if (!m.fromMe && name != null && name.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(
                  left: GoYoSpace.xs, bottom: GoYoSpace.xs),
              child: Text(
                name,
                style: GoYoType.caption.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          Container(
            margin: const EdgeInsets.only(bottom: GoYoSpace.sm),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.78),
            decoration: BoxDecoration(
              color: m.fromMe ? GoYo.ctaFill : GoYo.floatSurface,
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              border: m.fromMe ? null : Border.all(color: GoYo.line),
            ),
            child: files == null
                ? words
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [words, files],
                  ),
          ),
        ],
      ),
    );
  }

  /// The evidence sent with a message, or null when it carried none -- so a
  /// message without files is built exactly as it was before any of this,
  /// with no empty box between the words and the bubble's edge.
  ///
  /// A [Wrap] rather than a [Row]: three files is the server's limit per
  /// message, which fits one line of a bubble on a phone, but a narrow screen
  /// or large text shrinks that width and a `Row` would answer by overflowing
  /// rather than by taking a second line.
  Widget? _files(SupportMessageItem m, {bool center = false}) {
    if (m.files.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.only(top: GoYoSpace.sm),
      child: Wrap(
        spacing: GoYoSpace.sm,
        runSpacing: GoYoSpace.sm,
        alignment: center ? WrapAlignment.center : WrapAlignment.start,
        children: [for (final file in m.files) _thumb(file)],
      ),
    );
  }

  /// One file as a tile in the thread, which opens it full screen.
  ///
  /// [CaseImage] is handed [SupportFileRef.deleted] untouched: it is that
  /// widget that promises a deleted ref is never requested, and a second
  /// branch here would be a second place for the promise to be broken. A
  /// deleted file is not tappable either -- a full screen of the same grey
  /// placeholder only says the picture is gone again, larger.
  ///
  /// `width`/`height` are not read off [SupportFileRef]: the server leaves
  /// them null when it could not measure the file, and the tile is a fixed
  /// square in a row of squares whatever the picture inside it turns out to
  /// be.
  Widget _thumb(SupportFileRef file) {
    final tile = CaseImage(
      ref: file.ref,
      deleted: file.deleted,
      width: _filePreviewSize,
      height: _filePreviewSize,
      borderRadius: BorderRadius.circular(GoYoRadius.chip),
    );
    if (file.deleted) return tile;
    return SoftPressable(
      onTap: () => _openFile(file),
      semanticLabel: 'Open photo full screen',
      builder: (context, _) => tile,
    );
  }

  /// Opens one file over the whole screen, on the root navigator so Back
  /// returns to the thread.
  void _openFile(SupportFileRef file) {
    Navigator.of(context, rootNavigator: true)
        .push(MaterialPageRoute<void>(builder: (_) => _CaseFileView(file)));
  }
}

/// One piece of evidence, as large as the screen will paint it.
///
/// Deliberately not `PhotoViewer`, which is the right answer for a spot's
/// photos and the wrong one here twice over. It is built around
/// `ViewerPhoto` and public `/uploads/...` paths, where a case file is bytes
/// behind a session token; and it offers the photo's owner Replace, Delete
/// and Report, none of which mean anything on evidence already sent to us --
/// a traveller cannot edit what they have reported, and reporting our own
/// case thread to ourselves is not a thing to offer. Adapting it would also
/// mean touching its `_Fly`, whose tree shape is pinned (iamjoyel/GoYo#124).
///
/// So the same [CaseImage] is painted again at `BoxFit.contain`, which is
/// what keeps the sealed-object, `no-store` and Bearer-token rules in the one
/// widget that states them. Because [CaseFileCache] is a memory cache, the
/// bytes the thumbnail already fetched are taken in the first frame: opening
/// a file full screen costs no request at all.
class _CaseFileView extends StatelessWidget {
  const _CaseFileView(this.file);

  final SupportFileRef file;

  @override
  Widget build(BuildContext context) => Scaffold(
        // The dark goes on a layer of its own rather than on the Scaffold.
        // The brand dark is constant across themes, so design_tokens_test
        // refuses it as a component fill -- GoYo.inverseSurface, which it
        // offers instead, is LIGHT on a dark ground and would be a white
        // page behind a photograph. photo_viewer.dart answers the same
        // question the same way (:621, :930): abyss is a scrim over a
        // picture, which is not a fill.
        backgroundColor: Colors.transparent,
        body: ColoredBox(
          color: GoYo.abyss,
          child: Stack(
          children: [
            Positioned.fill(
              child: Center(
                child: CaseImage(
                  ref: file.ref,
                  deleted: file.deleted,
                  fit: BoxFit.contain,
                ),
              ),
            ),
            // Back works too, but a route that answers only the system
            // gesture is a dead end on any phone where that gesture is off,
            // and the whole screen is a picture with nothing else to press.
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(GoYoSpace.sm),
                child: SoftIconButton(
                  icon: Icons.close_rounded,
                  tooltip: 'Close',
                  floating: true,
                  circle: true,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ),
            ),
          ],
          ),
        ),
      );
}

/// The reported photo's side in the case card, the same square
/// photo_report_page.dart draws the very same photo at when the report is
/// written, so the two readings of one case look like one thing.
const double _casePhotoSize = 64;

/// One file's tile in the thread. Above `CaseImage`'s own 72 px floor, under
/// which the placeholder has room for its icon and only a clipped half-line
/// of its caption -- which reads as a broken tile rather than as the words
/// "No longer available". The three a message may carry still sit on one line
/// of a bubble on a phone: 3 x 84 and two 8 px gaps is 268, inside the 276 a
/// 390 px screen leaves between the bubble's padding.
const double _filePreviewSize = 84;

/// Where [SoftPageHeader] starts its title: past the back control and the gap
/// it leaves after it. Read off the control rather than written down, so the
/// mark under the title cannot fall out of line with it.
final double _titleInset = const SoftIconButton.back().size + GoYoSpace.md;
