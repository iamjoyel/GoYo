import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_theme.dart';
import 'support_chat_page.dart';
import 'support_inbox_page.dart';
import 'widgets/feedback_popover.dart';
import 'widgets/soft.dart';
import 'widgets/support_identity.dart';

/// Answers first, a person second.
///
/// Most questions this app will get are the same handful, and an answer the
/// traveller can read immediately beats one they wait a day for. So the FAQ
/// leads and the conversation sits underneath it — reached by anyone the
/// answers did not help, rather than being the only route.
///
/// The conversation itself is no longer drawn here. It used to be a thread of
/// its own, hand-rolled on this page against a support endpoint only this
/// page spoke to; it is now GoYo Chat Support, which has an inbox, cases,
/// pictures and an appeal in it, and none of that could live under a FAQ. So
/// what is left of it here is a way in: one row, carrying the same face and
/// the same verified mark the chat header and the Connect row carry, because
/// a traveller tells us from somebody wearing our name by recognising the
/// mark in all three.
class HelpPage extends StatefulWidget {
  /// A message to start the box with, for a request the app already knows
  /// the shape of (a date-of-birth correction). The traveller still sends it.
  final String? draft;

  const HelpPage({super.key, this.draft});

  @override
  State<HelpPage> createState() => _HelpPageState();
}

class _Faq {
  final String q;
  final String a;
  const _Faq(this.q, this.a);
}

/// Written from how the app actually behaves — the 150 m ring, the 18+ gate,
/// the 30-day restore window — so the answers stay true rather than generic.
const List<_Faq> _faqs = [
  _Faq(
    'How do I check in to a place?',
    'Open the spot from the map or your trip, then slide to complete. You '
        'need to be within about 150 metres of it (200 m for large places '
        'like beaches and mountains), and GoYo checks your location to '
        'confirm you are really there.',
  ),
  _Faq(
    'It says I am too far away, but I am standing there',
    'Your phone may still be settling on a position, especially indoors or '
        'among tall buildings. Step outside if you can, wait a few seconds '
        'and try again. GoYo will not accept a weak location fix, because '
        'that is what stops people checking in from their sofa.',
  ),
  _Faq(
    'Can I use GoYo without signal?',
    'Partly. Map areas you have already looked at, and the spots you last '
        'loaded, keep showing with no connection. Check-ins you make out of '
        'range are saved on your phone and sent the moment you are back '
        'online — you do not have to do anything. Route-finding does need a '
        'connection.',
  ),
  _Faq(
    'What are XP, levels and GoYo Coins?',
    'They are in-app rewards for actually visiting places. They have no cash '
        'value and cannot be bought, sold or exchanged for money.',
  ),
  _Faq(
    'Why can I only sign in with Google or Apple?',
    'So there is no GoYo password to be guessed, reused or leaked. Your '
        'provider handles the sign-in and we never see your password.',
  ),
  _Faq(
    'Who can see my Connect profile?',
    'Only other travellers using Connect, and only while "Show me in '
        'Discover" is on — turn it off in your Connect profile and you stop '
        'appearing straight away. Your location is shown as a town or city, '
        'never a precise position. Connect is for adults only, 18 and over.',
  ),
  _Faq(
    'How do I report or block someone?',
    'On a traveller card or in a chat, use the flag icon to report and the '
        'block option to stop seeing each other entirely. Blocking works both '
        'ways, so they cannot see or message you either. In Offline Connect, '
        'use the ⋯ menu on a person, request or chat to do the same.',
  ),
  _Faq(
    'A place is wrong, or missing',
    'Add a missing spot from the map — it appears for everyone once we have '
        'checked it. If something is wrong with an existing place, message us '
        'below and say which one.',
  ),
  _Faq(
    'How do I delete my account?',
    'Profile → Account settings → Login and security → Delete account. You '
        'can undo it by signing back in within 30 days; after that your '
        'personal data is permanently erased.',
  ),
  _Faq(
    'Why does GoYo want my location?',
    'To confirm check-ins, to show what is near you, and to place you on the '
        'map. You can refuse it and still browse, plan trips and use most of '
        'the app.',
  ),
];

class _HelpPageState extends State<HelpPage> {
  /// Whether there is an account to converse from. The FAQ is for everybody,
  /// but support conversations belong to an account: a guest offered the row
  /// would be sent to a screen that can only answer "sign in", so they are
  /// pointed at feedback and the mailbox instead.
  bool _signedIn = false;

  /// Up until the one local read below has answered. It is a hair long, but
  /// drawing the signed-out wording first and swapping it a frame later tells
  /// a signed-in traveller to sign in.
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Who is reading, and — when they arrived with a request already
  /// written — hand straight over to the chat to send it.
  ///
  /// The two callers that pass a draft (personal_info_page.dart:617 and
  /// connect_page.dart:1574) open this page for one purpose: the traveller
  /// tapped "?" beside a date of birth they cannot edit, and the request is
  /// already composed. Making them read a FAQ and then find a row would be
  /// this page answering a question they did not ask, with the message they
  /// came to send hidden one tap further on. So a draft goes straight to the
  /// composer with the words in it.
  ///
  /// It replaces this route rather than pushing over it, the same way
  /// SupportInboxPage hands over to a single conversation and for the same
  /// reason: Back from the chat belongs on Personal information, where the
  /// "?" was tapped, and never on a Get help page the traveller never chose
  /// to open and would have to leave twice.
  ///
  /// Straight to the conversation, not to the inbox: there is one message to
  /// send and it is a general one, and an inbox between them and the composer
  /// is a list to read on the way to a box that is already full.
  ///
  /// Only for an account. A guest with a draft keeps the FAQ and the mailbox
  /// line below it, because a composer they cannot post from is worse than
  /// the address of somebody who will read it.
  ///
  /// `mounted` is checked after the await because this page is pushed: a
  /// traveller who presses Back while a local read is out leaves a dead State
  /// holding a Navigator.
  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final signedIn = (prefs.getString('user_email') ?? '').isNotEmpty;
    if (!mounted) return;
    final draft = widget.draft;
    if (signedIn && draft != null && draft.trim().isNotEmpty) {
      Navigator.of(context).pushReplacement(MaterialPageRoute(
          builder: (_) => SupportChatPage(ref: 'general', draft: draft)));
      return;
    }
    setState(() {
      _signedIn = signedIn;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: ListView(
        padding: const EdgeInsets.fromLTRB(
            GoYoSpace.xl, GoYoSpace.md, GoYoSpace.xl, GoYoSpace.xxl),
        children: [
          const SoftPageHeader(title: 'Get help'),
          const SizedBox(height: GoYoSpace.xxl),
          const SoftSectionHeader(title: 'Common questions'),
          const SizedBox(height: GoYoSpace.md),
          SoftSurface(
            radius: GoYoRadius.card,
            clipChild: true,
            child: Theme(
              data: Theme.of(context)
                  .copyWith(dividerColor: Colors.transparent),
              child: Column(
                children: [
                  for (var i = 0; i < _faqs.length; i++) ...[
                    if (i > 0)
                      Divider(
                          height: 1,
                          color: GoYo.lineStrong.withValues(alpha: 0.22)),
                    ExpansionTile(
                      title: Text(_faqs[i].q, style: GoYoType.strongSmall),
                      iconColor: GoYo.accent,
                      collapsedIconColor: GoYo.textMuted,
                      childrenPadding:
                          const EdgeInsets.fromLTRB(16, 0, 16, 14),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_faqs[i].a,
                            style: GoYoType.subtle.copyWith(height: 1.5)),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: GoYoSpace.section),
          const SoftSectionHeader(title: 'Still stuck? Ask us'),
          const SizedBox(height: GoYoSpace.xs),
          Text(
            _signedIn
                ? 'We usually reply within a day.'
                : 'Sign in to chat with us, send feedback below, or email $kSupportEmail.',
            style: GoYoType.caption,
          ),
          const SizedBox(height: GoYoSpace.md),
          // Open to guests too: a report needs no conversation to land in.
          // Hugs its label on the left rather than stretching across the
          // page, so it reads as an aside to the chat below, not its CTA.
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SoftButton.secondary(
              label: 'Send feedback',
              icon: Icons.rate_review_rounded,
              onPressed: () =>
                  FeedbackPopover.show(context: context, screen: 'help'),
            ),
          ),
          if (!_loading && _signedIn) ...[
            const SizedBox(height: GoYoSpace.md),
            SoftGroup(children: [_supportRow()]),
          ],
        ],
        ),
      ),
    );
  }

  /// The way in to GoYo Chat Support.
  ///
  /// It opens the inbox and not the conversation, even though most travellers
  /// have only the one: the inbox hands over to a single conversation itself
  /// (SupportInboxPage._load), so a traveller with nothing but the general
  /// thread lands in the chat either way — while one who has reported a
  /// photo gets the list their reports are on, which this row cannot know
  /// about without asking the same question the inbox asks. Opening the chat
  /// from here would be this page deciding, without looking, that they have
  /// filed nothing.
  ///
  /// The face and the mark come from support_identity.dart, which the chat
  /// header and the inbox row draw too: a second copy of a badge is a badge
  /// that can disagree with itself.
  Widget _supportRow() => SoftListRow(
        leading: const SupportAvatar(),
        title: 'GoYo Chat Support',
        subtitle: 'Message us about anything the answers above did not cover.',
        // The bare tick, not the pill: the row names us in the line beside
        // it, and "Official Support" spelled out under a FAQ would be louder
        // than the FAQ.
        trailing: const SupportVerifiedBadge(),
        onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const SupportInboxPage())),
      );
}

const String kSupportEmail = 'support@goyonders.com';
