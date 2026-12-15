import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'services/photo_crop.dart';
import 'services/server_time.dart';
import 'services/foreground_poller.dart';
import 'services/support_service.dart';
import 'services/visit_photos.dart';
import 'widgets/action_popover.dart';
import 'widgets/appeal_popover.dart';
import 'widgets/case_image.dart';
import 'widgets/place_image.dart';
import 'widgets/soft.dart';
import 'widgets/support_identity.dart';

/// The most one message may carry, matching `SUPPORT_MAX_LEN`
/// (backend/main.py:7636). The field stops here so the traveller meets the
/// limit while they are still writing: the server does not trim what is over
/// it, it answers 400 and the end of a long message would be lost to it.
const int kSupportMaxLen = 2000;

/// How many pictures one message may carry, matching
/// `SUPPORT_FILES_PER_MESSAGE` (backend/main.py:7808). The fourth is refused
/// while picking rather than silently dropped when the message is posted.
const int kSupportFilesPerMessage = 3;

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
  const SupportChatPage({super.key, required this.ref, this.draft});

  /// `general` for the thread every account has, else the conversation's
  /// opaque name. Passed through untouched: it is the server's string, not
  /// something to parse.
  final String ref;

  /// What the composer starts with, for a traveller who arrived with the
  /// message already written -- today the date-of-birth correction Get help
  /// hands over (help_page.dart's `_load`). It is a starting text and nothing
  /// more: it is theirs to edit or clear, and nothing here sends it.
  final String? draft;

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

  /// What is being written, read on every keystroke by the composer's own
  /// [ValueListenableBuilder]: whether Send is offered at all turns on it.
  final _draft = TextEditingController();

  /// The control the gallery-or-camera choice comes out of, so the choice
  /// appears to grow from the thing it changes.
  final _attachKey = GlobalKey();

  /// The pictures picked for the message being written, each with the token
  /// it has already won, if any. Held as bytes for the same reason
  /// photo_report_page.dart holds them: the strip is drawn from these, and
  /// [XFile.path] is empty on some pickers and in widget tests.
  final List<_Picked> _picked = [];

  /// A post is out. Send takes no taps while it is, and neither does the
  /// attach control: the tokens going up belong to the message in flight.
  bool _sending = false;

  /// The Appeal row, so the card the appeal is written in grows out of the
  /// control that opened it rather than out of the middle of the screen.
  final _appealKey = GlobalKey();

  /// An appeal is on its way. The row stays on screen at half strength and
  /// says so, rather than vanishing: a control that disappears under the
  /// finger reads as a tap that went somewhere unknown.
  bool _appealing = false;

  /// Re-reads the conversation while it is on screen, so a reply written by
  /// support while the traveller sits here arrives without them leaving and
  /// coming back. Ten seconds is a chat's own tempo: the thread is the one
  /// screen in the app where the other half of what is on it is being typed
  /// by somebody right now.
  ///
  /// Through [ForegroundPoller] and never a `Timer.periodic` of its own, for
  /// the reason its doc gives (QA A-09): a bare timer runs with the app in
  /// the background. This page is pushed, so it IS disposed and the timer
  /// goes with it -- which is exactly what the tab pages the poller was
  /// written for could not promise, and what the suite pins here.
  late final ForegroundPoller _poller;

  /// A poll is out. One at a time: the period is ten seconds and a request
  /// may take sixty, so without this a dead zone would stack six readings of
  /// the same thread on a connection that is already not answering.
  bool _polling = false;

  /// Which reading of the thread the page is showing. [_load] moves it on,
  /// so a poll can tell whether the thread it is about to merge into is
  /// still the one it left.
  ///
  /// Not starting a poll is not the same as none landing, and the difference
  /// matters for the card rather than the messages: [_merged] keeps a
  /// message this page holds, but takes the conversation whole, because the
  /// case's status and the appeal's standing are the server's to state. So a
  /// poll that left before an appeal was filed answers with the header as it
  /// was BEFORE it, and installing that would put Appeal back under an
  /// appeal already with us -- the very thing `_poll`'s guard is there to
  /// stop, which it cannot do for a request already in the air.
  int _reading = 0;

  @override
  void initState() {
    super.initState();
    // Before anything is read, so the words are in the box while the thread
    // is still loading: a traveller handed here with a request already
    // composed should see it, not watch a spinner and wonder whether it
    // survived the hand-over. Assigned rather than given to the constructor
    // because the controller is the page's for its whole life and the draft
    // is only its first value -- after this the field is theirs.
    final draft = widget.draft;
    if (draft != null) _draft.text = draft;
    _poller = ForegroundPoller(
      period: _pollPeriod,
      onTick: () {
        if (!mounted) return;
        _poll();
      },
    );
    _load();
  }

  @override
  void dispose() {
    // Before the field it holds: the poller carries a live timer AND a
    // WidgetsBinding observer, and an observer left on the binding is a dead
    // page woken by every lifecycle change the app ever sees again.
    _poller.dispose();
    _draft.dispose();
    super.dispose();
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
        _reading++;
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

  /// The same read as [_load], made quietly: nobody asked for it, so nothing
  /// on screen may move except the thread itself growing a message.
  ///
  /// Deliberately NOT [_load]. That one raises `_loading`, which swaps the
  /// conversation for a spinner, and records `_failure`, which replaces it
  /// with "Try again" -- so polling through it would blink the page every ten
  /// seconds and, the first time one request timed out, throw away a thread
  /// the traveller was reading in a lift. A poll that fails is no news, not
  /// news: it is the house's "network failure as fact" shape, and the fact we
  /// would be asserting is that this conversation cannot be opened, which the
  /// page on screen already disproves. So the failure is swallowed whole and
  /// the next tick asks again.
  ///
  /// Only while the loaded thread is what is on screen, which is the same
  /// test [_composer] applies. The two states it skips are both deliberate.
  /// A failure already offers Try again -- the one control that CAN change
  /// the answer -- and a settled refusal offers nothing, because a 404 for a
  /// conversation that is no longer theirs can only ever 404 again: six
  /// requests a minute for an answer we have already been given. And while
  /// `_loading` is up a read of this very conversation is already out, and
  /// its answer is the newer of the two.
  ///
  /// Only two of those three can be told apart by a test today, and the
  /// suite says so beside the same admission [_composer] makes about its
  /// own: a null thread with nothing loading and nothing failed is not a
  /// state this page can reach, because [_load] is the only thing that fills
  /// it and it raises `_loading` on the way in and records `_failure` on the
  /// way out. It is written out because it is the clause that says what the
  /// other two only imply -- there has to be a thread for a refresh to be a
  /// refresh of anything -- and because the day either of them stops holding,
  /// this is what keeps a poll from inventing a conversation under a
  /// spinner.
  ///
  /// A send or an appeal in flight stops it too, and that is a stronger
  /// reason than tidiness: [_appeal] ends in [_load], so a poll running
  /// beside it is two readings of the card racing, and the poll's -- which
  /// left before the appeal was filed -- would win half the time and put
  /// Appeal back under an appeal that is already with us. A send is the same
  /// shape with pictures on the wire, which on the weak connection that makes
  /// a send slow is the one request worth the bandwidth. Not starting one is
  /// not the same as none landing: a poll that left BEFORE the send still
  /// answers during it, which is what [_merged] is for.
  Future<void> _poll() async {
    if (_polling || _sending || _appealing) return;
    if (_loading || _failure != null || _thread == null) return;
    _polling = true;
    final reading = _reading;
    try {
      final thread = await const SupportService().messages(widget.ref);
      // A read that finished while this one was out has said something newer
      // than this answer can: see [_reading]. Dropped rather than merged,
      // because what it would overwrite is the card.
      if (!mounted || reading != _reading) return;
      setState(() => _thread = _merged(thread));
    } on SupportFailure {
      // No news. See this method's own doc: the page is already proof that
      // the conversation opens, and one request that did not come back is
      // not evidence against it.
    } finally {
      _polling = false;
    }
  }

  /// [fresh] as the server sent it, with anything this page holds that the
  /// server did not mention kept on the end.
  ///
  /// Not a wholesale replacement, because of exactly one shape: [_send]
  /// appends the server's own stored message the moment the post answers, and
  /// a poll whose request LEFT before that post landed answers without it. A
  /// replacement would make the traveller's own message vanish and reappear
  /// ten seconds later, which reads as a message that failed to send.
  ///
  /// Matched on [SupportMessageItem.key], the field whose own doc names it as
  /// what a re-fetch dedupes against. A key that arrives twice keeps the
  /// server's copy and drops ours: the server is the record, and the one way
  /// the two differ in practice is that it has since edited or redacted the
  /// message, which is a change that has to reach the screen. Ours is never
  /// the newer of the two -- every message here came from the server to begin
  /// with.
  ///
  /// The order is the server's list, untouched, and the leftovers after it.
  /// [_body] reads the list back to front into a reversed sliver, so the end
  /// of it is the bottom of the screen -- and a leftover can only be a
  /// message posted since the poll's request left, which is the newest thing
  /// in the conversation. Sorting by `createdAt` instead is the thing the
  /// suite's clock-skew test refuses: two writers have two clocks, and the
  /// order on screen is the one the server holds them in.
  ///
  /// A message with no key at all cannot be deduped -- that is what having no
  /// key means -- so an empty key matching another empty key drops ours. It
  /// is the right way round of the two: the message is in the server's list
  /// on the next poll either way, and a duplicate bubble is a thread that
  /// looks wrong for good.
  SupportThread _merged(SupportThread fresh) {
    final held = _thread;
    if (held == null) return fresh;
    final sent = {for (final m in fresh.messages) m.key};
    return (
      // The conversation itself comes from the answer whole: the case card's
      // status, the action and the appeal's own standing are what support is
      // changing while this page is open, and they are the server's to state.
      conversation: fresh.conversation,
      messages: [
        ...fresh.messages,
        for (final m in held.messages)
          if (!sent.contains(m.key)) m,
      ],
    );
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
            ?_composer(),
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
    // Only an owner's header carries one at all -- `_case_header`
    // (backend/main.py:7975) adds the key only when `conv.party == "owner"`
    // -- so a reporter's card is built exactly as it was before any of this.
    final action = header.action;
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
          if (action != null) ..._actionRows(action),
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

  /// What was done to the photo's owner, and their way to answer it.
  ///
  /// Rows of the same card rather than a notice of their own, and in the same
  /// quiet ink as the rest of it: this is the most serious thing the page
  /// says, and a red panel with a warning triangle over it would read as an
  /// alarm going off rather than as the account's standing being stated. The
  /// shield is the house's "account safety" glyph and the tile is neutral --
  /// the tone carries no verdict, because the words already do.
  ///
  /// Exactly one of Appeal and the appeal's status is ever built.
  /// `can_appeal` is literally "no appeal row exists yet" (`_owner_action`,
  /// backend/main.py:7956: `"can_appeal": appeal is None`) and
  /// `appeal_status` is set once one does, so they are two readings of one
  /// fact; offering Appeal beside a filed appeal would invite a tap the
  /// server can only answer 409.
  List<Widget> _actionRows(OwnerCaseAction action) => [
        SoftListRow(
          icon: Icons.shield_outlined,
          tone: SoftTone.neutral,
          title: _actionLabel(action.kind),
          subtitle: _actionSubtitle(action),
          chevron: false,
        ),
        if (action.canAppeal)
          SoftListRow(
            key: _appealKey,
            icon: Icons.rate_review_outlined,
            tone: SoftTone.neutral,
            title: 'Appeal',
            // A grey row with nothing beside it is a dead end, so the line
            // under it changes rather than the row going quiet -- the same
            // rule [_note] follows under the composer.
            subtitle: _appealing
                ? 'Sending your appeal…'
                : 'Tell us why you think this is wrong.',
            chevron: false,
            enabled: !_appealing,
            onTap: _appeal,
          )
        else
          SoftListRow(
            // The same glyph as the control it replaces: this is one thing
            // before and after, not two, and a second icon for the second
            // half would read as a second subject.
            icon: Icons.rate_review_outlined,
            tone: SoftTone.neutral,
            title: 'Your appeal',
            subtitle: 'We will reply in this conversation.',
            chevron: false,
            // Shown exactly as it arrived and coloured by nothing, for the
            // reason the case's own status row gives above: there is no
            // `solved` for an appeal, so painting "Rejected" in brass or
            // success would be this page reading a verdict it was not sent.
            // Null status with no appeal to appeal is not a shape today's
            // server sends -- the two keys move together -- and the row
            // still says the appeal is with us rather than printing a gap.
            trailing: action.appealStatus == null
                ? null
                : SoftPill(label: action.appealStatus!),
          ),
      ];

  /// The five kinds `ACTION_KINDS` holds (backend/main.py:20226), in words
  /// written to be read by the person they were applied to -- the admin
  /// panel's own KIND_LABEL (admin_dashboard/src/pages/Safety.tsx:55) is the
  /// same five in the admins'.
  ///
  /// `suspended` is here for completeness and should almost never be seen: a
  /// suspended account cannot sign in to reach this screen.
  static const Map<String, String> _actionLabels = {
    'warning': 'A warning on your account',
    'nearby_restricted': 'Nearby is restricted',
    'connect_restricted': 'Connect is restricted',
    'suspended': 'Your account is suspended',
    'photos_restricted': 'Photo uploads are restricted',
  };

  /// What the action is called, or an honest generic for a kind a newer
  /// server adds.
  ///
  /// Neither of the two easy answers will do here, and the admin panel has
  /// already made one of them: it listed four of the five and rendered
  /// `undefined` for `photos_restricted`. Printing the key instead would put
  /// `photos_restricted` in front of a traveller, which is our word and not
  /// theirs, and a blank would quietly drop the most serious line on the
  /// page. A generic heading leaves them informed, because [reason] under it
  /// is written for them and carries what actually happened.
  static String _actionLabel(String kind) =>
      _actionLabels[kind] ?? 'Action on your account';

  /// The reason as it was written for them, and when the action ends.
  ///
  /// A null `expires_at` is an action with NO end, never one already over:
  /// `_live_actions_of` (backend/main.py) selects
  /// `expires_at IS NULL OR expires_at > now`, so a live action's stamp is
  /// always still ahead and a null is simply open-ended. Nothing is said
  /// about the ending in that case -- "expired" would be the unmeasured read
  /// as zero, and "forever" would overclaim, since an admin may lift it at
  /// any time. A stamp that IS sent goes through [ServerTime] like every
  /// other one: the backend writes UTC with no zone marker, and reading it
  /// locally shifts the day.
  static String? _actionSubtitle(OwnerCaseAction action) {
    final until = ServerTime.day(action.expiresAt);
    final lines = [
      ?action.reason,
      if (until.isNotEmpty) 'Until $until',
    ];
    return lines.isEmpty ? null : lines.join('\n');
  }

  /// Appeal what was done: written first, then posted.
  ///
  /// The route requires the words -- `app_support_appeal`
  /// (backend/main.py:8088) takes a `text` and answers 422 without one -- so
  /// the control opens somewhere to write them rather than posting on the
  /// tap.
  ///
  /// What the screen then shows is re-read from the server rather than
  /// assumed. [SupportService.appeal] answers nothing the screen needs and
  /// the card's filed state comes off `case.action`, which only a fetch
  /// changes; writing `'Open'` in here would happen to match today's route
  /// (it always inserts `status="Open"`) and would be a lie the first time an
  /// appeal is triaged into anything else.
  ///
  /// A 404 and a 409 are not failures to report either: "Nothing to appeal"
  /// and "You've already appealed this." both mean this card is out of date,
  /// and the honest answer to both is the same fetch. Their words are still
  /// shown, but in the server's own voice and with no claim that the appeal
  /// was lost -- 409 in particular means it is already with us. A 422 is the
  /// opposite: the page is fine and the text is not, so it is said as a
  /// refusal and nothing is re-read.
  Future<void> _appeal() async {
    if (_appealing) return;
    final words = await AppealPopover.show(
        context: context, anchorKey: _appealKey);
    // Closed without writing, which is a change of mind and stays silent.
    if (words == null || !mounted) return;
    // Read before the await, as the pickers and [_send] do.
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _appealing = true);
    try {
      await const SupportService().appeal(widget.ref, words);
    } on SupportFailure catch (e) {
      if (!mounted) return;
      setState(() => _appealing = false);
      if (e.status == 404 || e.status == 409) {
        messenger.showSnackBar(SnackBar(content: Text(e.message)));
        await _load();
        return;
      }
      messenger.showSnackBar(SnackBar(
          content: Text(_worthAnotherAsk(e)
              ? "Your appeal wasn't sent. ${e.message}"
              : "Your appeal can't be sent. ${e.message}")));
      return;
    }
    if (!mounted) return;
    setState(() => _appealing = false);
    await _load();
  }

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
          // Neither half of the old line held: a reporter has already told
          // us what went wrong, and nothing the server sends supports a day.
          // It does not invite them to write either -- the composer sitting
          // under this empty state is the invitation, and in its own words.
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
      // The gap under the newest message was a page's worth of bottom margin
      // when nothing followed the thread. The composer follows it now, and
      // 24px of ground between the last word and the box you answer it in
      // reads as a gap in the conversation rather than as breathing room.
      padding: const EdgeInsets.fromLTRB(
          GoYoSpace.xl, GoYoSpace.sm, GoYoSpace.xl, GoYoSpace.sm),
      itemCount: messages.length,
      // The server sends them oldest first; read back to front into a sliver
      // that grows upwards, that is still oldest at the top and the last word
      // said at the bottom.
      itemBuilder: (_, i) => _message(messages[messages.length - 1 - i]),
    );
  }

  /// Where a message is written, under the thread.
  ///
  /// Null in every state but the loaded one, and that is the whole decision:
  /// while [_loading] we do not yet know whether this conversation is the
  /// traveller's to write in, and after a failure there is nothing here to
  /// write into. A settled refusal is the case that makes it plain -- a 404
  /// draws the quiet empty state, and a composer under it would be a box that
  /// can only ever answer 404 again, with whatever was typed in it lost. A
  /// failure worth another ask already offers Try again, which is the one
  /// control that can change the answer. An empty but loaded conversation
  /// DOES get one: the general thread starts empty, and starting it is what
  /// the composer is for.
  ///
  /// Only the third of those three clauses can be told apart by a test today,
  /// and the suite says so: both of the others are implied by `_thread ==
  /// null`, because [_load] is the only thing that fills it and a failure
  /// leaves it as it found it. They are written out anyway because [_load] is
  /// re-entrant -- it raises `_loading` without dropping the thread it already
  /// has -- so the day anything calls it a second time, those clauses are what
  /// keeps a composer from sitting over a half-loaded conversation.
  ///
  /// Fixed chrome below the list rather than a row of it, for the same reason
  /// as [_caseCard] above it: [_body]'s sliver is reversed, so a composer
  /// built into it would scroll away with the thread.
  ///
  /// The keyboard is left to the [Scaffold], whose `resizeToAvoidBottomInset`
  /// is on by default and shrinks the body by the inset -- the [Expanded]
  /// thread gives up the height and this row rides up on top of the keys. A
  /// `viewInsets` padding of our own here would add that height a second time.
  Widget? _composer() {
    if (_loading || _failure != null || _thread == null) return null;
    final slots = kSupportFilesPerMessage - _picked.length;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: GoYo.ground,
        // A hairline, so the thread ends where the composer begins even when
        // the last bubble is pale: both sit on the same ground.
        border: Border(top: BorderSide(color: GoYo.line)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            GoYoSpace.lg, GoYoSpace.sm, GoYoSpace.lg, GoYoSpace.sm),
        // Rebuilt on every keystroke, because what is typed is what decides
        // whether Send is offered. Listening to the controller rather than
        // calling setState from onChanged keeps the rebuild to this row
        // instead of to the whole thread above it.
        child: ValueListenableBuilder<TextEditingValue>(
          valueListenable: _draft,
          builder: (context, value, _) {
            // Trimmed, exactly as the server trims it before judging whether
            // there is anything to send: `sanitize_text(...).strip()` and then
            // 400 "Message is empty" (backend/main.py:8060). A draft of
            // nothing but spaces has to read as empty here too, or Send
            // lights up and earns that 400.
            final canSend = !_sending &&
                (value.text.trim().isNotEmpty || _picked.isNotEmpty);
            final note = _note(value.text);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_picked.isNotEmpty) _strip(),
                Row(
                  // Bottom, so both controls stay beside the last line as the
                  // field grows upwards under a long message.
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    SoftIconButton(
                      key: _attachKey,
                      icon: Icons.add_photo_alternate_outlined,
                      tooltip: 'Add a picture',
                      // A full strip takes no taps, and the note below says
                      // why: a control that quietly does nothing when pressed
                      // reads as a broken app.
                      onPressed: _sending || slots == 0 ? null : _attach,
                    ),
                    const SizedBox(width: GoYoSpace.sm),
                    Expanded(
                      child: SoftField(
                        controller: _draft,
                        hint: 'Write a message',
                        // The field's own counter is the live count, so the
                        // number shown and the number enforced are one thing.
                        // It counts grapheme clusters and the server counts
                        // code points, which agree on everything but long runs
                        // of flags and other multi-code-point characters; the
                        // server stays the judge and says so in its own words
                        // if it ever disagrees.
                        maxLength: kSupportMaxLen,
                        // Grows to four lines and then scrolls: a paragraph is
                        // readable while it is written, without the composer
                        // eating the conversation it is about.
                        maxLines: 4,
                        enabled: !_sending,
                        textCapitalization: TextCapitalization.sentences,
                      ),
                    ),
                    const SizedBox(width: GoYoSpace.sm),
                    SoftIconButton(
                      icon: Icons.send_rounded,
                      tooltip: 'Send',
                      filled: canSend,
                      busy: _sending,
                      onPressed: canSend ? _send : null,
                    ),
                  ],
                ),
                if (note != null) ...[
                  const SizedBox(height: GoYoSpace.xs),
                  Text(note, style: GoYoType.caption),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  /// Why Send cannot be pressed, in the traveller's terms, or what the strip
  /// is refusing and why -- the pattern photo_report_page.dart's own `_note`
  /// sets. A grey control with nothing beside it is a dead end.
  ///
  /// The three cases cannot collide: a full strip is always something to
  /// send, so it is never also the empty draft.
  String? _note(String text) {
    if (_sending) return 'Sending your message…';
    if (text.trim().isEmpty && _picked.isEmpty) {
      return 'Write a message, or add a picture, to send it.';
    }
    if (_picked.length >= kSupportFilesPerMessage) {
      return '$kSupportFilesPerMessage pictures is all one message carries.';
    }
    return null;
  }

  /// Where a picture comes from. Two choices and nothing to read, so a
  /// popover out of the control rather than a sheet.
  ///
  /// Nothing picked here goes through `PhotoSafety` or `PhotoCheckPopover`,
  /// and that is deliberate -- the same decision photo_report_page.dart makes
  /// and for the same reason. This is evidence in a support conversation,
  /// often of the very thing being reported, so an on-device check would
  /// refuse exactly the messages that matter most. The server agrees:
  /// `_store_case_file` (backend/main.py:700) is the one upload path that
  /// does not run the safety check.
  Future<void> _attach() => ActionPopover.show(
        context: context,
        anchorKey: _attachKey,
        actions: [
          PopoverAction(
            icon: Icons.photo_library_rounded,
            label: 'Choose from gallery',
            onSelected: _fromGallery,
          ),
          PopoverAction(
            icon: Icons.photo_camera_rounded,
            label: 'Take a photo',
            onSelected: _fromCamera,
          ),
        ],
      );

  /// Several at once from the gallery, up to what is left. The shipped pick,
  /// shared with a spot's own photos and with a report's evidence rather than
  /// copied: 1600 px at quality 85 is what keeps a HEIC shot under the
  /// server's cap, and a second copy of those numbers is a second place to
  /// forget when the cap moves.
  Future<void> _fromGallery() async {
    final slots = kSupportFilesPerMessage - _picked.length;
    // Read before the first await: a pick takes as long as the traveller
    // takes, and Back works throughout. The messenger is the app's, so it
    // outlives the page.
    final messenger = ScaffoldMessenger.of(context);
    final List<XFile> picked;
    try {
      picked = await multiPickSeam(limit: slots);
    } catch (e) {
      messenger
          .showSnackBar(SnackBar(content: Text(PhotoCrop.failureMessage(e))));
      return;
    }
    // Nothing picked is a change of mind, and must stay silent.
    if (picked.isEmpty) return;
    // Some pickers ignore the limit; a message still carries only so many.
    if (picked.length > slots) {
      messenger.showSnackBar(SnackBar(
          content: Text(
              'A message carries $kSupportFilesPerMessage pictures, so the '
              'first $slots ${slots == 1 ? 'was' : 'were'} kept.')));
    }
    final added = <_Picked>[];
    var skipped = 0;
    for (final file in picked.take(slots)) {
      final bytes = await file.readAsBytes();
      if (bytes.length > kCaseFileMaxBytes) {
        skipped++;
        continue;
      }
      added.add(_Picked(bytes));
    }
    if (skipped > 0) {
      messenger.showSnackBar(SnackBar(content: Text(_tooBigMessage(skipped))));
    }
    if (!mounted) return;
    setState(() => _picked.addAll(added));
  }

  /// One from the camera. [PhotoShape.visit] is 1600 px at quality 85 with
  /// the frame unlocked -- the same output as the gallery's pick, so both
  /// paths hand over comparable JPEG bytes.
  Future<void> _fromCamera() async {
    final messenger = ScaffoldMessenger.of(context);
    final Uint8List? bytes;
    try {
      bytes = await PhotoCrop.pick(
          source: ImageSource.camera, shape: PhotoShape.visit);
    } catch (e) {
      messenger
          .showSnackBar(SnackBar(content: Text(PhotoCrop.failureMessage(e))));
      return;
    }
    if (bytes == null) return;
    if (bytes.length > kCaseFileMaxBytes) {
      messenger.showSnackBar(SnackBar(content: Text(_tooBigMessage(1))));
      return;
    }
    if (!mounted) return;
    setState(() => _picked.add(_Picked(bytes!)));
  }

  /// What was left out, and why: the others still went in, so this says how
  /// many did not rather than that it failed. The 10 MB is
  /// [kCaseFileMaxBytes] said in the traveller's units.
  static String _tooBigMessage(int count) => count == 1
      ? 'One picture was over 10 MB, so it was left out.'
      : '$count pictures were over 10 MB, so they were left out.';

  /// Post what has been written. The button is nulled without something to
  /// send, so neither the text nor the files can be empty here -- and the
  /// service refuses an empty send of its own accord anyway.
  Future<void> _send() async {
    if (_sending) return;
    // Read before the await, as in the pickers above.
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sending = true);
    // Every picture first, then one message naming them: `_claim_support_file`
    // can only claim a token that already exists (backend/main.py:8060), so a
    // message posted first would arrive with its evidence missing and there
    // would be no second message to put the pictures in.
    for (var index = 0; index < _picked.length; index++) {
      final file = _picked[index];
      // A token already won is kept rather than won again. The server sweeps
      // one nothing claims after a day, so a second press after a picture or
      // two had landed re-sends only what is still missing -- on the weak
      // connection that caused the first failure, that is the traveller's
      // data and their wait.
      if (file.token == null) {
        try {
          final upload = await const SupportService().uploadFile(file.bytes);
          file.token = upload.token;
        } on SupportFailure catch (e) {
          // Which one, as the traveller sees them on the strip, and no
          // message at all: posting now would send words that claim a picture
          // the server never got.
          messenger.showSnackBar(SnackBar(
              content:
                  Text("Picture ${index + 1} didn't go up. ${e.message}")));
          if (!mounted) return;
          setState(() => _sending = false);
          return;
        }
      }
      if (!mounted) return;
    }
    // Only what an upload actually won; `send` leaves an empty list out of
    // the body rather than claiming nothing.
    final tokens = [
      for (final file in _picked)
        if (file.token != null) file.token!,
    ];
    final SupportMessageItem posted;
    try {
      posted = await const SupportService()
          .send(widget.ref, text: _draft.text, fileTokens: tokens);
    } on SupportFailure catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      // The words stay in the field and the pictures on the strip either way:
      // they are the traveller's, and nothing here may throw them away to
      // make room for an error. What changes is the tense, off the same
      // reasoning as [_worthAnotherAsk] -- the shared rate limit (15 in ten
      // minutes, 60 a day) and a dead zone both lift, so pressing Send again
      // is honest advice; a 403 or a 404 would refuse this message for ever,
      // and inviting another press would be sending them in a circle.
      messenger.showSnackBar(SnackBar(
          content: Text(_worthAnotherAsk(e)
              ? "Your message wasn't sent. ${e.message}"
              : "Your message can't be sent. ${e.message}")));
      return;
    }
    if (!mounted) return;
    setState(() {
      _sending = false;
      _draft.clear();
      _picked.clear();
      final thread = _thread;
      // The server's own message object, never a bubble built from the draft:
      // [SupportMessageItem.key] is what this list is keyed by and what a
      // re-fetch dedupes against, and `created_at` is the server's stamp. A
      // locally built bubble would carry a key nothing dedupes and a clock
      // that is whatever the phone thinks the time is.
      if (thread != null) {
        _thread = (
          conversation: thread.conversation,
          messages: [...thread.messages, posted],
        );
      }
    });
  }

  /// The pictures picked for the message being written, each with a round x
  /// to take it off again.
  ///
  /// Every one is built rather than laid out lazily: three is the most there
  /// can ever be, three 64 px tiles fit the narrowest phone, and a strip that
  /// dropped the last tile off the end would be hiding a picture that IS
  /// going up with the message.
  Widget _strip() => Padding(
        padding: const EdgeInsets.only(bottom: GoYoSpace.sm),
        child: Row(
          children: [
            for (var index = 0; index < _picked.length; index++) ...[
              if (index > 0) const SizedBox(width: GoYoSpace.sm),
              _pickedThumb(index),
            ],
          ],
        ),
      );

  /// One picked picture, drawn from the bytes in hand.
  Widget _pickedThumb(int index) => SizedBox(
        width: _pickedSize,
        height: _pickedSize,
        child: Stack(
          children: [
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(GoYoRadius.chip),
                child: Image(
                    image: MemoryImage(_picked[index].bytes),
                    fit: BoxFit.cover),
              ),
            ),
            // Inside the corner, not over it: an overhanging control would be
            // clipped by the row's own edge.
            Positioned(
              top: 2,
              right: 2,
              child: SoftIconButton(
                icon: Icons.close_rounded,
                tooltip: 'Remove this picture',
                circle: true,
                size: 26,
                // Not while the post is out: the tokens going up belong to
                // this list, and taking a picture off under them is how a
                // message ends up naming a token for a picture that was
                // removed.
                onPressed: _sending
                    ? null
                    : () => setState(() => _picked.removeAt(index)),
              ),
            ),
          ],
        ),
      );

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

/// One picked picture: the bytes the strip draws, and the token the upload
/// won for them, once it has.
///
/// The two travel as one object rather than as two lists side by side
/// precisely so that taking a picture off the strip takes its token with it
/// -- parallel lists would let the indexes slip, and the message would then
/// name a token belonging to a picture the traveller had removed. The same
/// shape photo_report_page.dart's own `_Picked` has, and private to each
/// page for the same reason the pages are separate: what a report carries is
/// the server's business per route, and this one's cap is three.
class _Picked {
  _Picked(this.bytes);

  final Uint8List bytes;

  /// What `/api/app/support/files` handed back, or null while it has not been
  /// sent (or an attempt failed before reaching it).
  String? token;
}

/// One picked picture's tile under the composer, the same 64 px square the
/// report page puts its evidence on: the two readings of "pictures I am
/// sending GoYo" look like one thing.
const double _pickedSize = 64;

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

/// How often the conversation is re-read while it is on screen and the app
/// is in front. Ten seconds against Home's thirty and Explore's five
/// minutes: a support thread is a conversation somebody is answering now, so
/// a reply that took half a minute to appear would have the traveller
/// reaching for Back to see whether anything had come. Six requests a minute
/// is affordable because this is a pushed route nobody sits on for long, and
/// because the poll stops dead the moment the page is popped or the app goes
/// behind something else.
const Duration _pollPeriod = Duration(seconds: 10);

/// Where [SoftPageHeader] starts its title: past the back control and the gap
/// it leaves after it. Read off the control rather than written down, so the
/// mark under the title cannot fall out of line with it.
final double _titleInset = const SoftIconButton.back().size + GoYoSpace.md;
