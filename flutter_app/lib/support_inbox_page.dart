import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'services/server_time.dart';
import 'services/support_service.dart';
import 'support_chat_page.dart';
import 'widgets/soft.dart';
import 'widgets/support_identity.dart';

/// Every conversation the traveller has with GoYo Chat Support: the thread
/// every account has, then the reports they have filed.
///
/// The thing a reader would otherwise get wrong here is the heading of a case
/// row. `_conversation_items` (backend/main.py:7996) sends
/// `"title": "GoYo Chat Support"` on EVERY row, the cases included, so a list
/// built from [SupportConversationSummary.title] says our own name five times
/// over and the traveller cannot tell their own reports apart. A case is
/// headed by its spot instead -- [SupportCaseHeader.placeName] is the human
/// answer to "which report is this?" -- with the reported reason and the GY-
/// number beneath it as the detail that tells two reports of one spot apart.
///
/// Nothing on this page is derived: the status is the server's own word for
/// the conversation, the preview is the preview it truncated, and the order
/// is the order it sent. The one judgement made here is which of two shapes a
/// row takes, because that is a question about this screen rather than about
/// the conversation.
///
/// With nothing but the general thread there is no list worth showing and the
/// page hands straight over to the chat, leaving the stack behind it; [_load]
/// says why that has to happen before anything is drawn.
class SupportInboxPage extends StatefulWidget {
  const SupportInboxPage({super.key});

  /// What a case row is headed when the server sent no case object with it.
  ///
  /// `_case_header` (backend/main.py:7960) answers `None` the moment the
  /// report row behind the conversation is missing, so a row whose
  /// `kind` is `case` can still arrive with no spot, no reason and no GY-
  /// number. It is still the traveller's own report conversation and still
  /// opens, so it keeps a row: a blank heading would read as a broken list
  /// and dropping the row would hide a conversation support may have written
  /// in. The words are deliberately the only true thing left to say about it,
  /// and named here because the suite asserts on them -- a heading that
  /// drifted to "GoYo Chat Support" is the trap above walking back in through
  /// the one row that cannot contradict it.
  static const String untitledCase = 'Your report';

  @override
  State<SupportInboxPage> createState() => _SupportInboxPageState();
}

class _SupportInboxPageState extends State<SupportInboxPage> {
  /// The conversations as the server listed them. Null until the first
  /// answer: an empty list and "not asked yet" are different states, and only
  /// one of them is worth drawing.
  List<SupportConversationSummary>? _rows;

  /// The last failure, kept whole rather than as a string, for the reason
  /// support_chat_page.dart keeps its own: the words shown are the server's,
  /// and the status decides whether a button is offered at all.
  SupportFailure? _failure;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Read the list, and hand over to the chat when the list would hold only
  /// the one conversation every account has.
  ///
  /// The redirect replaces this route rather than pushing over it, so Back
  /// from the chat lands on whatever opened the inbox -- the Get help row, or
  /// Connect -- and never on a list with a single row on it that the
  /// traveller has just come out of.
  ///
  /// It happens BEFORE the rows are written into state, which is what keeps
  /// the list from flashing on the way through: `_loading` is still up when
  /// `pushReplacement` is called, so the only thing this route ever painted
  /// is the spinner it started on, and the frame that would have held a
  /// one-row list is never built. Setting the rows first and redirecting
  /// afterwards would paint that list for a frame and then yank it, which
  /// reads as the app changing its mind.
  ///
  /// Only on an answer. A failure takes the branch below and offers the ask
  /// again where asking again could help: an outage redirected into a chat
  /// would be this page deciding, from a request that never arrived, that the
  /// traveller has filed no reports -- the house's "network failure as fact"
  /// shape, and the claim is about them rather than about us.
  ///
  /// `mounted` is checked after every await for the reason the whole codebase
  /// checks it: this page is pushed, so a traveller who presses Back while
  /// the request is out leaves a dead State holding a Navigator.
  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failure = null;
    });
    try {
      final rows = await const SupportService().conversations();
      if (!mounted) return;
      // Exactly the general thread: the server always sends it and always
      // first (`_conversation_items`, backend/main.py:8010), so one row that
      // is not a case is the whole of "they have nothing else to read".
      if (rows.length == 1 && !rows.single.isCase) {
        Navigator.of(context).pushReplacement(MaterialPageRoute(
            builder: (_) => SupportChatPage(ref: rows.single.ref)));
        return;
      }
      setState(() {
        _rows = rows;
        _loading = false;
      });
    } on SupportFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _failure = e;
        _loading = false;
      });
    }
  }

  /// The same read made quietly, after a conversation has been read: opening
  /// one is what clears its unread count (the server does that when it
  /// answers the messages route), so the pill on the row behind is stale the
  /// moment they come back.
  ///
  /// Deliberately not [_load]. That one raises `_loading`, which would blink
  /// the whole list every time a conversation is closed, and it redirects --
  /// and a case conversation that has gone away while they were in it would
  /// turn pressing Back into being dropped in the general chat. It also
  /// swallows its failure, for the reason `_poll` in support_chat_page.dart
  /// gives: the list on screen is already proof that the list can be read,
  /// and one request that did not come back is not evidence against it.
  Future<void> _refresh() async {
    try {
      final rows = await const SupportService().conversations();
      if (!mounted) return;
      setState(() => _rows = rows);
    } on SupportFailure {
      // No news. The list they are looking at stands.
    }
  }

  /// Whether asking the same thing again could be answered differently.
  ///
  /// The twin of `_worthAnotherAsk` in support_chat_page.dart:625, with the
  /// same reasoning: no answer at all is the one case where retrying this
  /// very request is the sensible offer, the server's own trouble may have
  /// passed by the next tap, a 429 lifts with time, and every other 4xx is a
  /// settled answer to this exact request that no button can change. Written
  /// out rather than imported because that one is private to the page it
  /// lives on; the day either moves, both move.
  static bool _worthAnotherAsk(SupportFailure failure) {
    final status = failure.status;
    return status == null || status < 400 || status >= 500 || status == 429;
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
              child: const SoftPageHeader(title: 'Support'),
            ),
            Expanded(child: _body()),
          ],
        ),
      ),
    );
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
                title: "We couldn't open your conversations",
                message: failure.message,
                action: SoftButton.secondary(
                  label: 'Try again',
                  icon: Icons.refresh_rounded,
                  compact: true,
                  onPressed: _load,
                ),
              )
            // A settled refusal ends the screen instead, in the server's own
            // words, with the header's Back as the way out. No button,
            // because there is nothing here that a second tap could answer
            // differently.
            : SoftEmptyState(
                icon: Icons.speaker_notes_off_outlined,
                title: "Your conversations aren't available",
                message: failure.message,
              ),
      );
    }
    final rows = _rows ?? const <SupportConversationSummary>[];
    // Split rather than sorted. The server puts the general thread first and
    // the cases after it, latest activity first with a conversation nobody
    // has written in yet last (`_conversation_items`, backend/main.py:8008),
    // and a list re-ordered here would disagree with the one the next screen
    // was built from. Partitioning keeps each row where the server put it
    // relative to its own kind, which is all this layout needs to know.
    final general = [
      for (final row in rows)
        if (!row.isCase) row,
    ];
    final cases = [
      for (final row in rows)
        if (row.isCase) row,
    ];
    // A Column in a scroll view rather than a lazy list: a traveller has a
    // handful of conversations, and the two groups have headings between them
    // that a builder would have to index around for no gain.
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
          GoYoSpace.xl, 0, GoYoSpace.xl, GoYoSpace.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (general.isNotEmpty)
            SoftGroup(children: [for (final row in general) _generalRow(row)]),
          if (cases.isNotEmpty) ...[
            if (general.isNotEmpty) const SizedBox(height: GoYoSpace.section),
            const SoftSectionHeader(title: 'Your reports'),
            const SizedBox(height: GoYoSpace.md),
            SoftGroup(children: [for (final row in cases) _caseRow(row)]),
          ],
        ],
      ),
    );
  }

  /// The thread every account has.
  ///
  /// This is the one row whose heading may come from the wire:
  /// [SupportConversationSummary.title] is "GoYo Chat Support" and that is
  /// who this conversation is actually with. The face and the mark come from
  /// support_identity.dart, which the chat header and the pinned Connect row
  /// draw too -- a second copy of a badge is a badge that can disagree with
  /// itself, and a mark that looks slightly different on one screen is worth
  /// nothing on any of them.
  Widget _generalRow(SupportConversationSummary row) => SoftListRow(
        leading: const SupportAvatar(),
        title: row.title,
        subtitle: _preview(row),
        onTap: () => _open(row),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // The bare tick, not the pill: the row already names us in the
            // line beside it, and a second "Official Support" in a list of
            // conversations would be louder than the conversation.
            const SupportVerifiedBadge(),
            ?_unreadPill(row),
          ],
        ),
      );

  /// One report, headed by the spot it is about.
  ///
  /// The reason and the GY- number go under the heading rather than into
  /// pills of their own: three pills in a phone row's trailing edge squeeze
  /// the spot name down to a word and a half, and neither of the two is a
  /// status to scan -- the reason reads as a sentence and the reference is a
  /// number to quote back at us. The status, which IS scanned, keeps its
  /// pill.
  Widget _caseRow(SupportConversationSummary row) {
    final header = row.caseHeader;
    final status = row.status;
    return SoftListRow(
      icon: Icons.flag_outlined,
      tone: SoftTone.brass,
      // Never `row.title`: see the trap this file opens with.
      title: header == null || header.placeName.isEmpty
          ? SupportInboxPage.untitledCase
          : header.placeName,
      subtitle: _caseDetail(header, row),
      onTap: () => _open(row),
      trailing: status == null
          ? _unreadPill(row)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                SoftPill(
                  label: status,
                  // The word is the server's and is shown exactly as it
                  // arrived; only the colour is read off `solved`, which is
                  // the server's own verdict rather than a guess from the
                  // wording. With no case object there is no verdict to read,
                  // so the pill carries none: a neutral status is the honest
                  // one when we cannot say whether it is settled.
                  tone: header == null
                      ? SoftTone.neutral
                      : header.solved
                          ? SoftTone.success
                          : SoftTone.brass,
                ),
                ?_unreadPillSpaced(row),
              ],
            ),
    );
  }

  /// What the case is about, over the preview of what was last said in it.
  ///
  /// Null when there is neither -- a case whose header never arrived and in
  /// which nothing has been said yet is a row with a heading and no more,
  /// which is better than a line of punctuation with nothing around it.
  static String? _caseDetail(
      SupportCaseHeader? header, SupportConversationSummary row) {
    final about = header == null
        ? null
        : [
            if (header.categoryLabel.isNotEmpty) header.categoryLabel,
            if (header.caseRef.isNotEmpty) header.caseRef,
          ].join(' \u00b7 ');
    final preview = _preview(row);
    if (about == null || about.isEmpty) return preview;
    return preview == null ? about : '$about\n$preview';
  }

  /// The last thing said in the conversation, or null when nothing has been.
  ///
  /// [SupportConversationSummary.lastAt], `lastText` and `lastFrom` are all
  /// null until somebody writes, and null there is an empty conversation and
  /// never a quiet one -- so an unstarted conversation gets no preview line
  /// at all. It is not given "No messages yet" either: the row is already a
  /// way in, and a line saying there is nothing to read is a line spent
  /// saying nothing, where the general thread in particular has only ever
  /// been waiting for them to write first.
  ///
  /// The two can part company, which is why they are tested apart: the server
  /// previews a picture-only message as the literal "Image", and
  /// [SupportConversationSummary.lastText]'s own doc keeps the door open to a
  /// message with nothing to preview. A stamp with no words still says
  /// something happened, so it stands alone rather than taking the words'
  /// absence as the conversation's.
  ///
  /// Through [ServerTime] like every other server stamp in the app: the
  /// backend writes UTC with no zone marker, and [DateTime.parse] reads a
  /// string like that as local -- which is how every message in the chat once
  /// showed an hour early. It answers '' for a stamp it cannot read, which is
  /// the same thing as not having one.
  static String? _preview(SupportConversationSummary row) {
    final when = ServerTime.day(row.lastAt);
    final text = row.lastText;
    if (when.isEmpty) return text;
    return text == null ? when : '$when \u00b7 $text';
  }

  /// Support's messages they have not read, or null when there are none.
  ///
  /// Zero is the ordinary state of a conversation, and a badge saying 0 is a
  /// badge that means nothing on most of the rows most of the time.
  Widget? _unreadPill(SupportConversationSummary row) => row.unread > 0
      ? SoftPill(label: '${row.unread} new', tone: SoftTone.accent)
      : null;

  /// The same pill under something else, carrying the gap so the caller does
  /// not have to put a spacer in a list it may not be adding anything to.
  Widget? _unreadPillSpaced(SupportConversationSummary row) {
    final pill = _unreadPill(row);
    return pill == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: GoYoSpace.xs),
            child: pill,
          );
  }

  /// Open one conversation, and pick the list back up when they come out of
  /// it: the visit cleared its unread count on the server, so the row they
  /// return to is already out of date.
  Future<void> _open(SupportConversationSummary row) async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => SupportChatPage(ref: row.ref)));
    if (!mounted) return;
    await _refresh();
  }
}
