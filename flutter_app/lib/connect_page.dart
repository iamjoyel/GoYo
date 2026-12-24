import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'connect_search_page.dart';
import 'groups/create_group_page.dart';
import 'groups/group_api.dart';
import 'groups/group_chat_page.dart';
import 'groups/group_lines.dart';
import 'groups/group_models.dart';
import 'groups/group_tiles.dart';
import 'groups/kept_group.dart';
import 'help_page.dart';
import 'personal_info_page.dart' show dobChangeRequestDraft;
import 'nearby_mesh_page.dart';
import 'support_inbox_page.dart';
import 'services/auth_service.dart';
import 'package:flutter/services.dart';
import 'services/connect_crypto.dart';
import 'services/message_filter.dart';
import 'services/app_routing.dart';
import 'services/server_time.dart';
import 'services/tab_refresh.dart';
import 'trips/saved_trip_picker.dart';
import 'trips/shared_trip.dart';
import 'trips/trip_actions.dart';
import 'trips/trip_share_api.dart';
import 'widgets/action_popover.dart';
import 'services/voice_note_service.dart';
import 'widgets/message_bubble.dart';
import 'widgets/mute_actions.dart';
import 'services/connect_service.dart';
import 'services/people_cache.dart';
import 'widgets/user_avatar.dart';
import 'widgets/people_image.dart';
import 'widgets/place_image.dart';
import 'widgets/report_reasons.dart';
import 'widgets/soft.dart';
import 'widgets/support_identity.dart';
import 'services/location_access.dart';
import 'services/field_limits.dart';
import 'services/load_state.dart';
import 'services/photo_crop.dart';
import 'services/photo_safety.dart';

/// Ethnicity options — shared by the profile editor and the discovery filter,
/// so a selected filter reliably matches what profiles store.
const List<String> kEthnicityOptions = [
  'Asian',
  'Black / African',
  'East Asian',
  'Hispanic / Latino',
  'Middle Eastern',
  'Mixed',
  'Native American',
  'Pacific Islander',
  'South Asian',
  'White / Caucasian',
  'Other',
];

/// True for the server's answer to an account under 18: GoYo starts at 13,
/// Connect at 18 (CONNECT_MIN_AGE in main.py), and the server reads the
/// account's own birth date. Only that exact refusal counts; any other 403
/// is a failed load, never "too young".
bool connectAdultsOnly(int statusCode, String body) {
  if (statusCode != 403) return false;
  try {
    final json = jsonDecode(body);
    return json is Map && json['reason'] == 'adults_only';
  } catch (_) {
    return false;
  }
}

/// Connect tab: meet fellow travellers.
///
/// Two sub-pages — Discover (swipe-based user discovery with a
/// radius/age/gender filter engine) and Chats (matches + real-time chat).
/// Matching is mutual-opt-in: a conversation only opens when both sides
/// swiped right on each other.
class ConnectPage extends StatefulWidget {
  /// Lets guests jump to trip planning (Connect itself needs an account).
  final VoidCallback? onOpenTrips;

  const ConnectPage({super.key, this.onOpenTrips});

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  String? _email;
  bool _loading = true;
  Map<String, dynamic>? _profile;
  int _subPage = 0; // 0 = Discover, 1 = Chats

  /// Chats has been shown, so its view exists. Sticky: see [build].
  bool _chatsOpened = false;
  StreamSubscription? _eventSub;
  final GlobalKey<_ChatsViewState> _chatsKey = GlobalKey();
  final GlobalKey<_DiscoverViewState> _discoverKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _init();
    AppRouting.openChatMatchId.addListener(_handleChatIntent);
    AppRouting.openChatsList.addListener(_handleChatsListIntent);
    AppRouting.openGroupRef.addListener(_handleGroupIntent);
    // Redraw when the gate opens or shuts. Answering the challenge at the
    // door has to reach the list that is already built and showing "Locked".
    ConnectCrypto.lockState.addListener(_onLockChanged);
    // The tab may already have an intent waiting: the notification is tapped
    // on Home, which switches to Connect, so by the time this runs the value
    // is set. Without this the very first redirect of a session is dropped.
    _handleChatIntent();
    _handleChatsListIntent();
    _handleGroupIntent();
    TabRefresh.request.addListener(_onTabRefresh);
  }

  /// A hold on Connect's nav-bar tab (TabRefresh): the view on screen reloads
  /// as it would by itself. Chats as its pull does; Discover deals a fresh
  /// deck, as opening Connect does. A guest, an under-18 account or one
  /// still filling in its card has neither view, so nothing happens.
  void _onTabRefresh() {
    if (!mounted || !TabRefresh.isFor(TabRefresh.connect)) return;
    if (_subPage == 1) {
      _chatsKey.currentState?.refreshFromTab();
    } else {
      _discoverKey.currentState?.refreshFromTab();
    }
  }

  void _handleChatsListIntent() {
    if (!AppRouting.openChatsList.value) return;
    AppRouting.consumeChatsList();
    if (mounted) setState(() => _subPage = 1);
    // What was tapped may be newer than the list, and waits at its top.
    _chatsKey.currentState
      ?..refresh()
      ..showTop();
  }

  void _handleGroupIntent() {
    final ref = AppRouting.openGroupRef.value;
    if (ref == null) return;
    AppRouting.consumeGroup();
    if (!mounted) return;
    setState(() => _subPage = 1);
    _openGroup(ref);
  }

  /// The page looks the group up itself: it may be one they are no longer in.
  Future<void> _openGroup(String ref) async {
    // This can run from initState, where nothing can be pushed yet.
    await Future<void>.value();
    if (!mounted) return;
    await Navigator.push(context,
        MaterialPageRoute<void>(builder: (_) => GroupChatPage(ref: ref)));
    _chatsKey.currentState?.refresh();
  }

  Future<void> _handleChatIntent() async {
    final matchId = AppRouting.openChatMatchId.value;
    if (matchId == null) return;
    AppRouting.consumeChat();
    if (!mounted) return;
    setState(() => _subPage = 1);
    // initState calls this straight after _init, which sets _email only once
    // SharedPreferences has loaded, so the first intent of a session found no
    // email and stopped on the Chats list. That first intent is a cold-start
    // push tap, so read the email here when _init hasn't got there yet.
    final email = _email ??
        (await SharedPreferences.getInstance()).getString('user_email');
    if (!mounted) return;
    if (email == null || email.isEmpty) return;
    // Look the conversation up rather than trusting the notification payload:
    // it may be hours old, and the chat needs the other person's current
    // identity key or nothing in it will decrypt.
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/matches/${Uri.encodeComponent(email)}'));
      if (res.statusCode != 200 || !mounted) return;
      final matches = (jsonDecode(res.body)['matches'] as List);
      final hit = matches.firstWhere(
        (m) => m['match_id'] == matchId,
        orElse: () => null,
      );
      if (hit == null || !mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => _ChatScreen(
              email: email,
              matchId: matchId,
              other: Map<String, dynamic>.from(hit['other']),
              muted: hit['muted'] == true),
        ),
      );
      _chatsKey.currentState?.refresh();
    } catch (_) {
      // A failed lookup still leaves them on the Chats list, which is the
      // right place to be — better than a dead end or an error dialog.
    }
  }

  @override
  void dispose() {
    AppRouting.openChatMatchId.removeListener(_handleChatIntent);
    AppRouting.openChatsList.removeListener(_handleChatsListIntent);
    AppRouting.openGroupRef.removeListener(_handleGroupIntent);
    ConnectCrypto.lockState.removeListener(_onLockChanged);
    TabRefresh.request.removeListener(_onTabRefresh);
    _eventSub?.cancel();
    super.dispose();
  }

  /// The gate opened or shut: repaint, and refetch whatever holds content.
  void _onLockChanged() {
    if (!mounted) return;
    setState(() {});
    _chatsKey.currentState?.refresh();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email');
    if (!mounted) return;
    if (email == null || email.isEmpty) {
      setState(() => _loading = false);
      return;
    }
    _email = email;
    // Bind BEFORE anything touches the key: the identity is per-account, and
    // a key derived under the wrong account would publish the wrong public
    // half and open nothing.
    await ConnectCrypto.bindAccount(email);
    await _fetchMyProfile();
    ConnectService.instance.connect(email);
    _eventSub = ConnectService.instance.events.listen(_onLiveEvent);
    if (mounted) setState(() => _loading = false);
  }

  /// Publish this device's public key so other people can encrypt to it.
  ///
  /// Make sure this account has its keys before anything needs them.
  ///
  /// Fetching the master key is what CREATES it on a first sign-in, and what
  /// restores it after a reinstall — so doing it here, once, is what makes a
  /// returning traveller's history readable again.
  Future<void> _ensureKeys() async {
    // No challenge here. This runs from the page's own load, which happens at
    // app start because the tabs are an IndexedStack -- raising it here put
    // the prompt in front of people who were still on Home. Opening the
    // Connect tab is what asks now (see `_challengeForConnect` in main).
    //
    // Warming the master key is not a read of anyone's messages: it fetches
    // and caches the key, and `decryptBytes` still refuses while locked.
    try {
      await ConnectCrypto.warmUp();
    } catch (_) {}
  }

  /// True when the last profile fetch failed, as opposed to the server
  /// telling us there is no profile. The difference is what stands
  /// between a retry and a blank onboarding form.
  bool _profileLoadFailed = false;

  /// The account is under 18, so Connect is closed to it (see
  /// [connectAdultsOnly]): neither a card form nor a retry would help.
  bool _adultsOnly = false;

  Future<void> _fetchMyProfile() async {
    try {
      // Owner view (coordinates, phone, hidden fields) — the server requires
      // a session token for it, so an email in the URL proves nothing.
      final res = await http.get(
          Uri.parse('${ApiConfig.baseUrl}/api/connect/profile/$_email'),
          headers: await AuthService.authHeaders());
      if (res.statusCode == 200) {
        _profile = Map<String, dynamic>.from(jsonDecode(res.body));
        _profileLoadFailed = false;
        // Make sure the key others encrypt to is the one this device holds.
        // Done on every open rather than once: a reinstall generates a new
        // identity, and a stale key on the server would mean messages arriving
        // that this phone cannot open.
        unawaited(_ensureKeys());
        // A card exists, so a lock this phone never stored an answer for
        // stays on, as it always was, and is asked for once here -- the
        // door in main skips an undecided gate. Only while Connect is the
        // tab on screen (a hidden IndexedStack child has tickers off): a
        // slow answer must not raise the prompt over Home, and once this
        // has stored '1' the door asks on the next open anyway.
        if (await ConnectCrypto.settleGateDefault(
                email: _email!, hasProfile: true) &&
            mounted &&
            TickerMode.valuesOf(context).enabled) {
          unawaited(
              ConnectCrypto.unlock(reason: 'Unlock your Connect messages'));
        }
      } else if (res.statusCode == 404) {
        // The one answer that genuinely means "you have no traveller card".
        _profile = null;
        _profileLoadFailed = false;
        // Nothing to lock yet, so a new traveller starts with it off.
        await ConnectCrypto.settleGateDefault(
            email: _email!, hasProfile: false);
      } else if (connectAdultsOnly(res.statusCode, res.body)) {
        // An account under 18. Nothing to lock either, and the gate stays
        // undecided, so the door in main never asks.
        _profile = null;
        _profileLoadFailed = false;
        _adultsOnly = true;
      } else {
        _profileLoadFailed = true;
      }
    } catch (_) {
      // A 500, a 401 or being offline is not the same as having no profile.
      // Setting _profile = null here put a traveller with a complete card in
      // front of the blank "create your traveller card" form -- no error, no
      // retry, and no way back to Discover or Chats. It read as though the
      // account had lost its profile.
      _profileLoadFailed = true;
    }
  }

  /// In-app alert layer for the live match/message push events.
  void _onLiveEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    if (event['type'] == 'match') {
      final other = Map<String, dynamic>.from(event['other'] ?? {});
      _showMatchDialog(other, event['match_id']);
      _chatsKey.currentState?.refresh();
    } else if (event['type'] == 'message') {
      _chatsKey.currentState?.refresh();
      if (_subPage != 1 && ConnectService.isUnread(event)) {
        final msg = event['message'] ?? {};
        // Never the payload. Sealed, it is a line of base64; unsealed while
        // the gate is shut, it is the message the gate exists to withhold --
        // and a snackbar is exactly where someone glancing at a borrowed
        // phone would read it.
        final tellable = msg['encrypted'] != true &&
            ConnectCrypto.isUnlocked &&
            (msg['text'] ?? '').toString().isNotEmpty;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              tellable ? 'New message: ${msg['text']}' : 'New message'),
          duration: const Duration(seconds: 2),
        ));
      }
    } else if (event['type'] == 'intro') {
      _chatsKey.currentState?.refresh();
      final sender = Map<String, dynamic>.from(event['sender'] ?? {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            '${sender['first_name'] ?? 'Someone'} sent you an intro message!'),
        duration: const Duration(seconds: 2),
      ));
    } else if (const {
      'message_changed', 'group_message', 'group_message_changed',
      'group_changed', 'group_invite', ConnectService.ready,
    }.contains(event['type'])) {
      _chatsKey.currentState?.refreshSoon();
      // Neither says in which group, for the reason given above.
      final said = event['type'] == 'group_invite'
          ? 'You have been invited to a group'
          : ConnectService.isUnread(event)
              ? 'New group message'
              : null;
      if (said != null && _subPage != 1) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(said),
          duration: const Duration(seconds: 2),
        ));
      }
    }
  }

  void _showMatchDialog(Map<String, dynamic> other, dynamic matchId) {
    final img = (other['images'] ?? {})['main'] as String?;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SoftIconTile(
              icon: Icons.celebration_rounded,
              tone: SoftTone.brass,
              size: 64,
              iconSize: GoYoIconSize.display,
            ),
            const SizedBox(height: 10),
            Text("It's a match!",
                style: GoYoType.title),
            const SizedBox(height: 6),
            Text(
              'You and ${other['display_name'] ?? 'a traveller'} both want to connect.',
              textAlign: TextAlign.center,
              style: GoYoType.subtle,
            ),
            const SizedBox(height: 14),
            UserAvatar(
              path: img,
              radius: 42,
              background: GoYo.surfaceInset,
            ),
          ],
        ),
        actions: [
          SoftButton.tertiary(
            label: 'Keep swiping',
            compact: true,
            onPressed: () => Navigator.pop(ctx),
          ),
          SoftButton.primary(
            label: 'Say hi',
            compact: true,
            onPressed: () {
              Navigator.pop(ctx);
              setState(() => _subPage = 1);
              _chatsKey.currentState?.refresh();
            },
          ),
        ],
      ),
    );
  }

  void _openProfileEditor() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: GoYo.ground,
          body: SafeArea(
            child: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(
                      GoYoSpace.xl, GoYoSpace.md, GoYoSpace.xl, 0),
                  child: SoftPageHeader(title: 'Your traveller card'),
                ),
                Expanded(
                  child: _ProfileSetupForm(
                    email: _email!,
                    existing: _profile,
                    onSaved: (p) => setState(() => _profile = p),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Center(
          child: CircularProgressIndicator(color: GoYo.accent));
    }
    if (_email == null) return _guestInvite();
    // Connect can be closed to a signed-in traveller for three reasons --
    // too young, the card could not be read, or there is no card yet -- and
    // on each of those screens Connect offers nobody to ask about it. The
    // way to reach us is added once, here, because which of the three is
    // showing is not a reason for a different way to reach us; a guest is
    // above this line because support is an account's own conversation and
    // there is no account yet to hold it.
    final closed = _closedNotice();
    if (closed != null) return ConnectSupportRow(child: closed);

    // Chats is built the first time it is shown, then kept, as the shell
    // does for its tabs: built with the page, it sent its three GETs the
    // moment Connect opened, for someone who may only ever swipe Discover.
    // Read here so every way in (the tab, a match, a push tap) counts.
    if (_subPage == 1) _chatsOpened = true;

    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
            child: Row(
              children: [
                Text('Connect',
                    style: GoYoType.title),
                const Spacer(),
                // Find someone by username — for when you already know who
                // you are looking for and swiping is the wrong tool.
                SoftIconButton(
                  icon: Icons.search_rounded,
                  tooltip: 'Find a traveller by username',
                  iconColor: GoYo.accent,
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => ConnectSearchPage(email: _email!)),
                  ),
                ),
                const SizedBox(width: GoYoSpace.sm),
                SoftIconButton(
                  icon: Icons.bluetooth_searching_rounded,
                  tooltip: 'Offline Connect',
                  iconColor: GoYo.accent,
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        // Not const: a const page is never rebuilt, so it
                        // keeps the palette it was built with (see
                        // test/route_rebuild_test.dart).
                        builder: (_) => NearbyMeshPage()),
                  ),
                ),
                const SizedBox(width: GoYoSpace.sm),
                SoftIconButton(
                  icon: Icons.manage_accounts_rounded,
                  tooltip: 'Edit your traveller card',
                  iconColor: GoYo.accent,
                  onPressed: _openProfileEditor,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: SoftSurface(
              depth: GoYoDepth.inset,
              edge: true,
              radius: GoYoRadius.control,
              padding: const EdgeInsets.all(GoYoSpace.xs),
              child: Row(
                children: [
                  _segTab(0, Icons.style_rounded, 'Discover'),
                  _segTab(1, Icons.chat_bubble_rounded, 'Chats'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: IndexedStack(
              index: _subPage,
              children: [
                _DiscoverView(
                  key: _discoverKey,
                  email: _email!,
                  onMatchChat: () {
                    setState(() => _subPage = 1);
                    _chatsKey.currentState?.refresh();
                  },
                ),
                if (_chatsOpened)
                  _ChatsView(key: _chatsKey, email: _email!)
                else
                  const SizedBox.shrink(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _segTab(int index, IconData icon, String label) {
    final selected = _subPage == index;
    return Expanded(
      child: SoftPressable(
        selected: selected,
        scale: false,
        onTap: () {
          setState(() => _subPage = index);
          if (index == 1) {
            ConnectService.instance.unreadCount.value = 0;
            _chatsKey.currentState?.refresh();
          }
        },
        // The chosen tab is the raised thumb in the recessed track, the way
        // SoftSegmented draws it; the other tab is the track itself.
        builder: (context, s) => SoftSurface(
          depth: selected ? GoYoDepth.raised : GoYoDepth.flat,
          color: selected ? null : Colors.transparent,
          radius: GoYoRadius.chip,
          ring: s.focused ? GoYo.accent : null,
          ringWidth: 2,
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: GoYoIconSize.small, color: selected ? GoYo.accent : GoYo.textMuted),
              const SizedBox(width: 6),
              Text(label,
                  style: GoYoType.strongSmall.copyWith(color: selected ? GoYo.ink : GoYo.textMuted)),
              if (index == 1)
                ValueListenableBuilder<int>(
                  valueListenable: ConnectService.instance.unreadCount,
                  builder: (_, count, _) => count > 0
                      ? Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: GoYo.ctaFill,
                            borderRadius: BorderRadius.circular(GoYoRadius.pill),
                          ),
                          child: Text('$count',
                              style: GoYoType.caption.copyWith(
                                  fontWeight: FontWeight.w800,
                                  color: GoYo.onCta)),
                        )
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// The screen Connect shows instead of itself, or null when Connect is
  /// open to this traveller. The three live together because one caller
  /// pins the support row above all of them, and reading them in a row is
  /// also the only way to see that they are mutually exclusive.
  Widget? _closedNotice() {
    if (_adultsOnly) return _adultsOnlyNotice();
    if (_profile == null && _profileLoadFailed) {
      return SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: SoftEmptyState(
              icon: Icons.cloud_off_rounded,
              title: "Couldn't load your traveller card",
              message:
                  'Check your connection and try again. Nothing has been lost.',
              action: SoftButton.primary(
                label: 'Try again',
                onPressed: () {
                  setState(() => _loading = true);
                  _init();
                },
              ),
            ),
          ),
        ),
      );
    }
    if (_profile == null) {
      return SafeArea(
        child: _ProfileSetupForm(
          email: _email!,
          existing: null,
          onSaved: (p) {
            setState(() => _profile = p);
            // A link to a trip may have waited for this card.
            AppRouting.openTab.value = NotificationTarget.tripLink;
          },
        ),
      );
    }
    return null;
  }

  Widget _guestInvite() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: SoftEmptyState(
          icon: Icons.people_alt_rounded,
          tone: SoftTone.accent,
          title: 'Meet fellow travellers',
          message:
              'Swipe, match and chat with people exploring the same places.\nLog in from the Profile tab to start connecting.',
          action: widget.onOpenTrips == null
              ? null
              : SoftButton.secondary(
                  label: 'Plan trips without an account',
                  icon: Icons.route_rounded,
                  onPressed: widget.onOpenTrips,
                ),
        ),
      ),
    );
  }

  /// A signed-in traveller under 18: the rest of GoYo is theirs, so say so
  /// and lead to it rather than leave a closed door.
  Widget _adultsOnlyNotice() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: SoftEmptyState(
          icon: Icons.people_alt_rounded,
          tone: SoftTone.accent,
          title: 'Connect is for travellers 18 and over',
          message: 'You can still explore spots, plan trips and check in.',
          action: widget.onOpenTrips == null
              ? null
              : SoftButton.secondary(
                  label: 'Plan a trip',
                  icon: Icons.route_rounded,
                  onPressed: widget.onOpenTrips,
                ),
        ),
      ),
    );
  }
}

/// GoYo Chat Support, pinned above whatever Connect is showing.
///
/// It wraps a screen instead of being written into one because four screens
/// want the same row in the same place -- the conversations, the empty state
/// behind them, and the three notices Connect shows instead of itself -- and
/// a row copied into each of them is a row that goes missing from the next
/// screen somebody adds. Wrapping is also what makes it a pin: the row sits
/// outside the body's own scroll, so it cannot slide away up a long list of
/// conversations at the moment it is wanted.
class ConnectSupportRow extends StatelessWidget {
  const ConnectSupportRow({super.key, required this.child});

  /// The screen the row sits above. It takes the rest of the height, so a
  /// list still scrolls its own and a centred notice stays centred in what
  /// is left.
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
        children: [
          // Only the row is held out of the status bar. Inside Connect's own
          // shell an ancestor has already taken that inset, so this consumes
          // nothing; on the notices, which are not inside it, it is the only
          // thing standing between the row and the clock.
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: SoftGroup(
                children: [
                  SoftListRow(
                    // The face and the mark come from support_identity.dart,
                    // which the chat header and the conversations inbox draw
                    // too: a traveller tells us from somebody wearing our
                    // name by meeting the same mark in all three.
                    leading: const SupportAvatar(),
                    title: 'GoYo Chat Support',
                    subtitle: 'Ask us anything, or follow up a report',
                    // The bare tick, not the pill: the line beside it already
                    // says who this is, and a second "Official Support" in a
                    // row that names us would only be louder.
                    trailing: const SupportVerifiedBadge(),
                    // The inbox, never a chat: a traveller who has filed a
                    // report has more than one conversation with us, and the
                    // inbox is the page that knows whether to show the list
                    // or hand straight over to the single thread.
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => SupportInboxPage()),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(child: child),
        ],
      );
}

// ═══════════════════════════════════════════════════════════════════════════
// Profile setup — text metadata + Main / Profile / Traveler image categories
// ═══════════════════════════════════════════════════════════════════════════
class _ProfileSetupForm extends StatefulWidget {
  final String email;
  final Map<String, dynamic>? existing;
  final ValueChanged<Map<String, dynamic>> onSaved;

  const _ProfileSetupForm(
      {required this.email, required this.existing, required this.onSaved});

  @override
  State<_ProfileSetupForm> createState() => _ProfileSetupFormState();
}

class _ProfileSetupFormState extends State<_ProfileSetupForm> {
  late final TextEditingController _firstName;
  late final TextEditingController _lastName;
  late final TextEditingController _phone;
  late final TextEditingController _bio;
  late final TextEditingController _interestInput;
  late final TextEditingController _jobTitle;
  late final TextEditingController _work;
  late final TextEditingController _ethnicity;
  late final TextEditingController _languageInput;

  String _gender = 'other';
  bool _showGender = true;
  final List<String> _interests = [];
  double? _lat;
  double? _lon;
  String _locationName = '';
  bool _locating = false;
  bool _discoverable = true;
  /// Mirrors [ConnectCrypto.gateEnabled]; read once so the switch can be
  /// drawn without waiting on storage.
  bool _lockMessages = ConnectCrypto.gateEnabled;
  bool _saving = false;
  bool _uploadingMain = false;
  Map<String, dynamic>? _saved;
  String? _dpUrl;

  String? _education;
  String? _diet;
  DateTime? _dob;
  /// The account's date of birth, once read. The server takes the card's age
  /// from it and ignores the card's own date, so while it is set the form
  /// shows it read-only. Null: not read yet, failed, or the account has none.
  String? _accountDob;
  /// True once [_fetchAccountDob] has finished, so the picker cannot be
  /// opened in the moment before the account's date arrives.
  bool _accountDobChecked = false;
  final List<String> _languages = [];
  List<String> _languageSuggestions = [];
  String _drinking = 'Prefer not to say';
  String _smoking = 'Prefer not to say';
  String _drugs = 'Prefer not to say';

  static const List<String> _countryCodes = [
    '+1', '+44', '+91', '+61', '+81', '+49', '+33', '+86', '+7', '+55', '+39', '+34', '+65', '+971', '+64'
  ];
  String _selectedCountryCode = '+44';

  void _parsePhone(String phone) {
    if (phone.isEmpty) {
      _selectedCountryCode = '+44';
      _phone.text = '';
      return;
    }
    for (final code in _countryCodes) {
      if (phone.startsWith(code)) {
        _selectedCountryCode = code;
        _phone.text = phone.substring(code.length);
        return;
      }
    }
    if (phone.startsWith('+')) {
      final match = RegExp(r'^\+(\d+)').firstMatch(phone);
      if (match != null) {
        final code = match.group(0)!;
        _selectedCountryCode = code;
        _phone.text = phone.substring(code.length);
        return;
      }
    }
    _selectedCountryCode = '+44';
    _phone.text = phone;
  }

  bool _showJobTitle = true;
  bool _showWork = true;
  bool _showEducation = true;
  bool _showLanguages = true;
  bool _showEthnicity = true;
  bool _showDiet = true;
  bool _showDrinking = true;
  bool _showSmoking = true;
  bool _showDrugs = true;

  static const int _maxInterests = 8;

  static const List<String> _allLanguages = [
    'English', 'Spanish', 'French', 'German', 'Chinese', 'Hindi', 'Arabic',
    'Portuguese', 'Bengali', 'Russian', 'Japanese', 'Punjabi',
    'Javanese', 'Telugu', 'Vietnamese', 'Korean', 'Marathi',
    'Tamil', 'Turkish', 'Italian', 'Thai', 'Urdu', 'Gujarati', 'Polish',
    'Ukrainian', 'Malayalam', 'Kannada', 'Odia', 'Dutch', 'Swedish',
    'Norwegian', 'Danish', 'Finnish', 'Greek', 'Hebrew', 'Czech',
    'Hungarian', 'Romanian', 'Malay', 'Indonesian', 'Tagalog', 'Persian',
    'Swahili', 'Zulu', 'Afrikaans'
  ];

  int? get _calculatedAge {
    if (_dob == null) return null;
    final today = DateTime.now();
    int age = today.year - _dob!.year;
    if (today.month < _dob!.month || (today.month == _dob!.month && today.day < _dob!.day)) {
      age--;
    }
    return age;
  }

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _saved = e;
    _firstName = TextEditingController(text: e?['first_name'] ?? '');
    _lastName = TextEditingController(text: e?['last_name'] ?? '');
    _phone = TextEditingController();
    _parsePhone(e?['phone'] ?? '');
    _bio = TextEditingController(text: e?['bio'] ?? '');
    _interestInput = TextEditingController();
    _jobTitle = TextEditingController(text: e?['job_title'] ?? '');
    _work = TextEditingController(text: e?['work'] ?? '');
    _ethnicity = TextEditingController(text: e?['ethnicity'] ?? '');
    _languageInput = TextEditingController();
    _lockMessages = ConnectCrypto.gateEnabled;

    _fetchLatest();
    _fetchAccountDob();

    if (e != null) {
      _gender = e['gender'] ?? 'other';
      _showGender = e['show_gender'] ?? true;
      _interests.addAll((e['interests'] as List? ?? []).cast<String>());
      _discoverable = e['discoverable'] ?? true;
      _locationName = e['location_name'] ?? e['home_name'] ?? '';
      _lat = (e['lat'] as num?)?.toDouble();
      _lon = (e['lon'] as num?)?.toDouble();
      _education = e['education']?.toString().isEmpty == true ? null : e['education'];
      _diet = e['diet']?.toString().isEmpty == true ? null : e['diet'];
      if (e['dob'] != null && e['dob'].toString().isNotEmpty) {
        _dob = DateTime.tryParse(e['dob']);
      }
      _languages.addAll((e['languages'] as List? ?? []).cast<String>());
      _drinking = e['drinking'] ?? 'Prefer not to say';
      _smoking = e['smoking'] ?? 'Prefer not to say';
      _drugs = e['drugs'] ?? 'Prefer not to say';

      _showJobTitle = e['show_job_title'] as bool? ?? true;
      _showWork = e['show_work'] as bool? ?? true;
      _showEducation = e['show_education'] as bool? ?? true;
      _showLanguages = e['show_languages'] as bool? ?? true;
      _showEthnicity = e['show_ethnicity'] as bool? ?? true;
      _showDiet = e['show_diet'] as bool? ?? true;
      _showDrinking = e['show_drinking'] as bool? ?? true;
      _showSmoking = e['show_smoking'] as bool? ?? true;
      _showDrugs = e['show_drugs'] as bool? ?? true;
    }
    _loadDp();
  }

  Future<void> _fetchLatest() async {
    try {
      final res = await http.get(
          Uri.parse('${ApiConfig.baseUrl}/api/connect/profile/${widget.email}'),
          headers: await AuthService.authHeaders());
      if (res.statusCode == 200) {
        final e = Map<String, dynamic>.from(jsonDecode(res.body));
        if (!mounted) return;
        setState(() {
          _saved = e;
          _firstName.text = e['first_name'] ?? '';
          _lastName.text = e['last_name'] ?? '';
          _parsePhone(e['phone'] ?? '');
          _bio.text = e['bio'] ?? '';
          _jobTitle.text = e['job_title'] ?? '';
          _work.text = e['work'] ?? '';
          _ethnicity.text = e['ethnicity'] ?? '';
          
          _gender = e['gender'] ?? 'other';
          _showGender = e['show_gender'] ?? true;
          _interests.clear();
          _interests.addAll((e['interests'] as List? ?? []).cast<String>());
          _discoverable = e['discoverable'] ?? true;
          _locationName = e['location_name'] ?? e['home_name'] ?? '';
          _lat = (e['lat'] as num?)?.toDouble();
          _lon = (e['lon'] as num?)?.toDouble();
          _education = e['education']?.toString().isEmpty == true ? null : e['education'];
          _diet = e['diet']?.toString().isEmpty == true ? null : e['diet'];
          if (_accountDob == null && e['dob'] != null && e['dob'].toString().isNotEmpty) {
            _dob = DateTime.tryParse(e['dob']);
          }
          _languages.clear();
          _languages.addAll((e['languages'] as List? ?? []).cast<String>());
          _drinking = e['drinking'] ?? 'Prefer not to say';
          _smoking = e['smoking'] ?? 'Prefer not to say';
          _drugs = e['drugs'] ?? 'Prefer not to say';

          _showJobTitle = e['show_job_title'] as bool? ?? true;
          _showWork = e['show_work'] as bool? ?? true;
          _showEducation = e['show_education'] as bool? ?? true;
          _showLanguages = e['show_languages'] as bool? ?? true;
          _showEthnicity = e['show_ethnicity'] as bool? ?? true;
          _showDiet = e['show_diet'] as bool? ?? true;
          _showDrinking = e['show_drinking'] as bool? ?? true;
          _showSmoking = e['show_smoking'] as bool? ?? true;
          _showDrugs = e['show_drugs'] as bool? ?? true;
        });
      }
    } catch (_) {}
  }

  /// Reads the account's date of birth. Any failure leaves [_accountDob]
  /// null and the picker in place, which is harmless: the server still
  /// decides the card's age from the account.
  Future<void> _fetchAccountDob() async {
    try {
      final res = await http.get(
          Uri.parse('${ApiConfig.baseUrl}/api/app/user/'
              '${Uri.encodeComponent(widget.email)}'),
          headers: await AuthService.authHeaders());
      if (res.statusCode == 200) {
        final dob = (jsonDecode(res.body)['dob'] ?? '').toString().trim();
        final parsed = DateTime.tryParse(dob);
        if (dob.isNotEmpty && parsed != null) {
          _accountDob = dob;
          _dob = parsed;
        }
      }
    } catch (_) {}
    if (mounted) setState(() => _accountDobChecked = true);
  }

  Future<void> _loadDp() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() => _dpUrl = prefs.getString('profile_image_url'));
    }
  }

  @override
  void dispose() {
    _firstName.dispose();
    _lastName.dispose();
    _phone.dispose();
    _bio.dispose();
    _interestInput.dispose();
    _jobTitle.dispose();
    _work.dispose();
    _ethnicity.dispose();
    _languageInput.dispose();
    super.dispose();
  }

  /// Live location: read the device GPS, then reverse-geocode a readable
  /// place name for display and discovery.
  Future<void> _useMyLocation() async {
    setState(() => _locating = true);
    try {
      // Had no timeLimit: indoors on a weak fix this could spin without
      // bound, and the pinned client sets no connection timeout either.
      final located = await getLocation();
      if (!located.ok) {
        _snack(located.message);
        return;
      }
      final pos = located.position!;
      _lat = pos.latitude;
      _lon = pos.longitude;
      String name =
          '${pos.latitude.toStringAsFixed(2)}, ${pos.longitude.toStringAsFixed(2)}';
      try {
        // zoom=10 asks Nominatim for the CITY, not the building. Without it
        // the default (18) returns a full street address, which is shown to
        // other travellers — "Edinburgh", never "22 Gilmerton Dykes Street".
        // The server coarsens this again on save; this keeps the preview
        // honest about what will actually be stored.
        final url = Uri.parse(
            'https://nominatim.openstreetmap.org/reverse?lat=${pos.latitude}'
            '&lon=${pos.longitude}&format=json&zoom=10&addressdetails=1');
        final res = await http
            .get(url, headers: {'User-Agent': ApiConfig.userAgent})
            .timeout(const Duration(seconds: 10));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          final addr = (data['address'] as Map<String, dynamic>?) ?? {};
          final city = addr['city'] ??
              addr['town'] ??
              addr['village'] ??
              addr['state'] ??
              addr['county'];
          final country = addr['country'];
          final parts = [city, country]
              .where((p) => p != null && p.toString().trim().isNotEmpty)
              .map((p) => p.toString().trim())
              .toList();
          if (parts.isNotEmpty) {
            name = parts.join(', ');
          } else if (data['display_name'] != null) {
            // Fall back to the broadest parts of the free-text name.
            final bits = (data['display_name'] as String).split(',');
            name = bits.length > 2
                ? bits.sublist(bits.length - 2).join(',').trim()
                : bits.join(',').trim();
          }
        }
      } catch (_) {}
      if (mounted) setState(() => _locationName = name);
    } catch (e) {
      _snack(LoadOutcome.failed(classifyError(e)).message);
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  /// Type an interest and press space or enter to save it (max 8).
  void _commitInterest(String raw) {
    final t = raw.trim();
    _interestInput.clear();
    if (t.isEmpty) return;
    if (_interests.length >= _maxInterests) {
      _snack('Up to $_maxInterests interests — remove one to add another.');
      return;
    }
    if (_interests.any((i) => i.toLowerCase() == t.toLowerCase())) return;
    setState(() => _interests.add(t));
  }

  void _commitLanguage(String raw) {
    final t = raw.trim().replaceAll(',', '');
    _languageInput.clear();
    setState(() {
      _languageSuggestions = [];
    });
    if (t.isEmpty) return;
    if (_languages.any((l) => l.toLowerCase() == t.toLowerCase())) return;
    setState(() => _languages.add(t));
  }

  Future<void> _save() async {
    final age = _calculatedAge;
    if (_firstName.text.trim().isEmpty || age == null) {
      _snack('Add your first name and select your Date of Birth to continue.');
      return;
    }
    if (age < 18 || age > 100) {
      _snack('You must be 18 or older to use Connect.');
      return;
    }
    if (_lat == null || _lon == null) {
      _snack('Tap "Use my location" so travellers nearby can find you.');
      return;
    }
    // Field-by-field checks, in the order they appear on the card, so the
    // message points at the thing the traveller has to change.
    //
    // Only "first name is non-empty" was checked before. The last name was
    // trimmed and never looked at, so it could be saved blank; the phone
    // number reached the database with no check on either side, because the
    // route never called validate_phone either.
    final nameError =
        validateName(_firstName.text, label: 'First name') ??
            validateName(_lastName.text, label: 'Last name');
    if (nameError != null) {
      _snack(nameError);
      return;
    }
    final phoneError = validatePhoneDigits(_phone.text);
    if (phoneError != null) {
      _snack(phoneError);
      return;
    }
    setState(() => _saving = true);

    try {
      final res = await http.put(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/profile/${widget.email}'),
        headers: {
          'Content-Type': 'application/json',
          ...await AuthService.authHeaders(),
        },
        body: jsonEncode({
          'first_name': _firstName.text.trim(),
          'last_name': _lastName.text.trim(),
          'phone': _phone.text.trim().isEmpty ? '' : '$_selectedCountryCode${_phone.text.trim()}',
          'age': age,
          'gender': _gender,
          'show_gender': _showGender,
          'bio': _bio.text.trim(),
          'interests': _interests,
          'lat': _lat,
          'lon': _lon,
          'location_name': _locationName,
          'discoverable': _discoverable,
          'job_title': _jobTitle.text.trim(),
          'work': _work.text.trim(),
          'education': _education ?? '',
          'languages': _languages,
          'ethnicity': _ethnicity.text.trim(),
          'diet': _diet ?? '',
          'dob': _dob != null
              ? "${_dob!.year.toString().padLeft(4, '0')}-${_dob!.month.toString().padLeft(2, '0')}-${_dob!.day.toString().padLeft(2, '0')}"
              : '',
          'drinking': _drinking,
          'smoking': _smoking,
          'drugs': _drugs,
          'show_job_title': _showJobTitle,
          'show_work': _showWork,
          'show_education': _showEducation,
          'show_languages': _showLanguages,
          'show_ethnicity': _showEthnicity,
          'show_diet': _showDiet,
          'show_drinking': _showDrinking,
          'show_smoking': _showSmoking,
          'show_drugs': _showDrugs,
        }),
      );
      if (!mounted) return;
      if (res.statusCode == 200) {
        final saved = Map<String, dynamic>.from(jsonDecode(res.body));
        // Keep the self-view fields the edit form needs on re-entry.
        saved['last_name'] = _lastName.text.trim();
        saved['phone'] = _phone.text.trim().isEmpty ? '' : '$_selectedCountryCode${_phone.text.trim()}';
        saved['location_name'] = _locationName;
        saved['lat'] = _lat;
        saved['lon'] = _lon;
        saved['show_job_title'] = _showJobTitle;
        saved['show_work'] = _showWork;
        saved['show_education'] = _showEducation;
        saved['show_languages'] = _showLanguages;
        saved['show_ethnicity'] = _showEthnicity;
        saved['show_diet'] = _showDiet;
        saved['show_drinking'] = _showDrinking;
        saved['show_smoking'] = _showSmoking;
        saved['show_drugs'] = _showDrugs;
        setState(() => _saved = saved);
        widget.onSaved(saved);
        // "Now add your main photo" is only true the first time. Telling
        // someone who already has one to add it made every later edit look
        // like it had failed to save something.
        final hasMainPhoto =
            ((saved['images'] ?? {})['main'] ?? '').toString().isNotEmpty;
        _snack(hasMainPhoto
            ? 'Profile saved.'
            : 'Profile saved. Add your main photo so travellers can see you.');
      } else {
        String detail = res.body;
        try {
          detail = jsonDecode(res.body)['detail'] ?? res.body;
        } catch (_) {}
        _snack(detail);
      }
    } catch (e) {
      _snack(LoadOutcome.failed(classifyError(e)).message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickMainImage() async {
    if (_saved == null) {
      _snack('Save your profile first, then add your photo.');
      return;
    }
    // Cropped to the 3:4 card it is shown in. The cropper also does what
    // maxWidth and imageQuality did here, and makes the result an upright
    // JPEG; a cancel at either step says nothing.
    Uint8List? bytes;
    try {
      bytes = await PhotoCrop.pick(
          source: ImageSource.gallery, shape: PhotoShape.card);
    } catch (e) {
      _snack(PhotoCrop.failureMessage(e));
      return;
    }
    if (bytes == null || !mounted) return;
    // Checked on the phone before it goes anywhere; the server checks too.
    final refusal =
        PhotoSafety.refusalForOwnPicture(await PhotoSafety.check(bytes));
    if (refusal != null) {
      _snack(refusal);
      return;
    }
    if (!mounted) return;
    setState(() => _uploadingMain = true);
    try {
      final request = http.MultipartRequest(
        'POST',
        Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/profile/${widget.email}/image?category=main'),
      );
      // Replacing a photo is owner-only and deletes the old file, so the
      // server requires the session token.
      request.headers.addAll(await AuthService.authHeaders());
      request.files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: 'main.jpg'));
      final streamed = await http.pinnedClient.send(request);
      final res = await http.Response.fromStream(streamed);
      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        setState(() {
          final images = Map<String, dynamic>.from(_saved!['images'] ?? {});
          images['main'] = data['url'];
          _saved!['images'] = images;
        });
        widget.onSaved(_saved!);
      } else {
        // Surfaces the face-check rejection message.
        String detail = 'Upload failed (${res.statusCode}).';
        try {
          detail = jsonDecode(res.body)['detail'] ?? detail;
        } catch (_) {}
        _snack(detail);
      }
    } catch (e) {
      _snack(LoadOutcome.failed(classifyError(e)).message);
    } finally {
      if (mounted) setState(() => _uploadingMain = false);
    }
  }

  void _snack(String msg) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  // Every field and dropdown on the card sinks into the same recess.
  InputDecoration _dec(String hint) => softInputDecoration(
        hint: hint,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      );

  /// Turning the lock OFF has to be proved; turning it on does not.
  ///
  /// The switch used to flip on tap and persist immediately, which made the
  /// whole gate decorative: anyone holding an unlocked phone could reach the
  /// traveller card and switch the lock off in one tap, then read everything
  /// it was protecting. Off is the direction that removes protection, so off
  /// is the direction that needs proof.
  ///
  /// [ConnectCrypto.unlock] cannot do this -- it returns true without asking
  /// whenever the gate is already off or the day's grace is live, which is
  /// precisely this situation. [ConnectCrypto.challenge] always asks.
  ///
  /// The state is NOT flipped optimistically: a dismissed prompt has to leave
  /// the switch exactly where it was, the same rule `_enablePasskey` follows.
  Future<void> _setLockMessages(bool on) async {
    final messenger = ScaffoldMessenger.of(context);

    if (!on) {
      final proved = await ConnectCrypto.challenge(
          reason: 'Confirm it is you to turn off the message lock');
      if (!mounted) return;
      if (!proved) {
        messenger.showSnackBar(const SnackBar(
            content: Text('Not changed — the lock stays on.')));
        return;
      }
    }

    final saved = await ConnectCrypto.setGateEnabled(on);
    if (!mounted) return;
    if (!saved) {
      messenger.showSnackBar(const SnackBar(
          content: Text("Couldn't save that. The lock is unchanged.")));
      return;
    }
    setState(() => _lockMessages = on);
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6, top: 14),
        child: Text(text,
            style: GoYoType.strongSmall),
      );

  Widget _visibleCheckbox(bool value, ValueChanged<bool?> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 20,
            height: 20,
            child: Checkbox(
              value: value,
              onChanged: onChanged,
              activeColor: GoYo.accent,
              checkColor: GoYo.onCta,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            'Visible on profile',
            style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted),
          ),
        ],
      ),
    );
  }

  /// Renders your own card exactly as it appears in someone else's
  /// Discover deck — visibility toggles and gender preference applied.
  void _openPreview() {
    if (_saved == null) return;
    final p = Map<String, dynamic>.from(_saved!);
    p['gender'] = _showGender ? p['gender'] : null;
    if (!_showJobTitle) p['job_title'] = '';
    if (!_showWork) p['work'] = '';
    if (!_showEducation) p['education'] = '';
    if (!_showLanguages) p['languages'] = <String>[];
    if (!_showEthnicity) p['ethnicity'] = '';
    if (!_showDiet) p['diet'] = '';
    if (!_showDrinking) p['drinking'] = 'Prefer not to say';
    if (!_showSmoking) p['smoking'] = 'Prefer not to say';
    if (!_showDrugs) p['drugs'] = 'Prefer not to say';
    p['starred_you'] = false;
    p.remove('distance_km');
    p.remove('shared_interests');

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: GoYo.ground,
          body: SafeArea(
            child: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(
                      GoYoSpace.xl, GoYoSpace.md, GoYoSpace.xl, GoYoSpace.sm),
                  child: SoftPageHeader(title: 'How others see you'),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                    child: ProfileCard(profile: p, onReport: null),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final images = Map<String, dynamic>.from(_saved?['images'] ?? {});
    final mainUrl = images['main'] as String?;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 120),
      children: [
        if (widget.existing == null) ...[
          Text('Create your traveller card',
              style: GoYoType.title),
          const SizedBox(height: 4),
          Text(
            'This is what other travellers see when you show up in Discover.',
            style: GoYoType.caption,
          ),
          const SizedBox(height: 12),
        ],
        // Preview: your card exactly as it appears in others' Discover.
        if (_saved != null) ...[
          SoftButton.secondary(
            label: 'See how others see your profile',
            icon: Icons.visibility_rounded,
            expand: true,
            onPressed: _openPreview,
          ),
          const SizedBox(height: 14),
        ],
        // 1. Show me in Discover switch (first widget)
        Row(
          children: [
            Icon(Icons.visibility_rounded, size: GoYoIconSize.regular, color: GoYo.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Show me in Discover',
                  style: GoYoType.strongSmall.inheritsColour),
            ),
            Switch(
              value: _discoverable,
              onChanged: (v) => setState(() => _discoverable = v),
              activeTrackColor: GoYo.accent,
              activeThumbColor: GoYo.onCta,
            ),
          ],
        ),
        const SizedBox(height: 4),
        // Turning the challenge off is a legitimate choice, so it is stated
        // plainly rather than buried: plenty of people already unlock the
        // phone itself with a fingerprint and do not want a second one in
        // front of their messages. The subtitle says what does NOT change,
        // because "off" must not read as "unencrypted".
        //
        // Not on the create form: there are no messages to lock before the
        // card exists, and a new traveller's lock starts off (see
        // ConnectCrypto.settleGateDefault). It is here to turn on once
        // there is something behind it.
        if (widget.existing != null)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.lock_rounded, size: GoYoIconSize.regular, color: GoYo.accent),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Lock my messages',
                        style: GoYoType.strongSmall.inheritsColour),
                    const SizedBox(height: 2),
                    Text(
                      _lockMessages
                          ? 'Asked once a day when you open Connect.'
                          : 'Off. Messages stay encrypted either way — this '
                              'only turns off the check.',
                      style: GoYoType.caption,
                    ),
                  ],
                ),
              ),
              Switch(
                value: _lockMessages,
                onChanged: _setLockMessages,
                activeTrackColor: GoYo.accent,
                activeThumbColor: GoYo.onCta,
              ),
            ],
          ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // 2. Photos slot and preview (second position)
        _label('Photos'),
        Text(
          _saved == null
              ? 'Save your profile first to unlock the photo upload.'
              : 'Your main photo should show you — a selfie or any photo you\'re in. Your profile picture comes from the Profile page.',
          style: GoYoType.caption,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: _mainImageSlot(mainUrl)),
            const SizedBox(width: 10),
            Expanded(child: _dpPreviewSlot()),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 3. Name row
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _label('First name'),
                  TextField(
                      controller: _firstName,
                      inputFormatters: [nameCharacters],
                      maxLength: FieldLimits.name,
                      buildCounter: (context,
                              {required currentLength,
                              required isFocused,
                              required maxLength}) =>
                          null,
                      style: GoYoType.body,
                      decoration: _dec('Required')),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _label('Last name'),
                  TextField(
                      controller: _lastName,
                      inputFormatters: [nameCharacters],
                      maxLength: FieldLimits.name,
                      buildCounter: (context,
                              {required currentLength,
                              required isFocused,
                              required maxLength}) =>
                          null,
                      style: GoYoType.body,
                      decoration: _dec('Optional')),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 4. Phone number
        _label('Phone number'),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 85,
              child: SoftSurface(
                depth: GoYoDepth.inset,
                edge: true,
                radius: GoYoRadius.control,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: _selectedCountryCode,
                    dropdownColor: GoYo.floatSurface,
                    style: GoYoType.body,
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => _selectedCountryCode = v);
                      }
                    },
                    items: _countryCodes.map((code) => DropdownMenuItem(
                      value: code,
                      child: Text(code),
                    )).toList(),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                // TextInputType.phone is a hint about which keys to show, not
                // a restriction: it offers * # + - , ; of its own accord, and
                // a paste skips the keyboard entirely. This field had only the
                // hint, so "12345678901234567890" and lines of punctuation
                // were both accepted and stored.
                inputFormatters: [digitsOnly],
                maxLength: FieldLimits.phoneDigitsMax,
                buildCounter: (context,
                        {required currentLength,
                        required isFocused,
                        required maxLength}) =>
                    null,
                style: GoYoType.body,
                decoration: _dec('Optional'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 5. Location
        _label('Location'),
        SoftSurface(
          depth: GoYoDepth.inset,
          edge: true,
          radius: GoYoRadius.control,
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          child: Row(
            children: [
              Icon(Icons.my_location_rounded,
                  size: GoYoIconSize.regular,
                  color: _lat != null ? GoYo.accent : GoYo.textMuted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _locationName.isNotEmpty
                      ? _locationName
                      : 'No location set yet',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoYoType.strongSmall.copyWith(color: _locationName.isNotEmpty ? GoYo.ink : GoYo.textMuted),
                ),
              ),
              SoftButton.tertiary(
                label: 'Use my location',
                icon: Icons.gps_fixed_rounded,
                compact: true,
                loading: _locating,
                onPressed: _useMyLocation,
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 6. DOB & Gender
        _label(_calculatedAge != null
            ? 'Date of Birth (Age: $_calculatedAge)'
            : 'Date of Birth'),
        if (_accountDob != null)
          // The account's date, read-only: a correction goes through support,
          // the same "?" as Personal information.
          Row(
            children: [
              Expanded(child: Text(_accountDob!, style: GoYoType.body)),
              SoftIconButton(
                icon: Icons.help_outline_rounded,
                tooltip: 'Ask support to correct your date of birth',
                iconColor: GoYo.accent,
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => HelpPage(
                      draft: dobChangeRequestDraft(
                          email: widget.email, currentDob: _accountDob!),
                    ),
                  ),
                ),
              ),
            ],
          )
        else
        SoftPressable(
          onTap: () async {
            if (!_accountDobChecked) return;
            final date = await showDatePicker(
              context: context,
              initialDate: _dob ??
                  DateTime.now().subtract(const Duration(days: 18 * 365)),
              firstDate: DateTime.now().subtract(const Duration(days: 100 * 365)),
              lastDate: DateTime.now(),
            );
            if (date != null) {
              setState(() => _dob = date);
            }
          },
          builder: (context, s) => SoftSurface(
            depth: GoYoDepth.inset,
            edge: true,
            ring: s.focused ? GoYo.accent : null,
            ringWidth: 2,
            radius: GoYoRadius.control,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _dob != null
                      ? "${_dob!.year.toString().padLeft(4, '0')}-${_dob!.month.toString().padLeft(2, '0')}-${_dob!.day.toString().padLeft(2, '0')}"
                      : 'Select DOB',
                  style: GoYoType.body.copyWith(color: _dob != null ? GoYo.ink : GoYo.textMuted),
                ),
                Icon(Icons.calendar_today_rounded, size: GoYoIconSize.regular, color: GoYo.textMuted),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        _label('Gender'),
        SoftSegmented<String>(
          segments: const [
            ('male', 'Male'),
            ('female', 'Female'),
            ('other', 'Other'),
          ],
          selected: _gender,
          onChanged: (g) => setState(() => _gender = g),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Icon(Icons.wc_rounded, size: GoYoIconSize.small, color: GoYo.textMuted),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Show my gender in Discover',
                  style: GoYoType.strongSmall),
            ),
            Switch(
              value: _showGender,
              onChanged: (v) => setState(() => _showGender = v),
              activeTrackColor: GoYo.accent,
              activeThumbColor: GoYo.onCta,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 7. About you
        _label('About you'),
        TextField(
            controller: _bio,
            maxLines: 3,
            maxLength: 300,
            style: GoYoType.body,
            decoration: _dec('Where have you been? Where to next?')),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        // 8. Travel interests
        Row(
          children: [
            _label('Travel interests'),
            const Spacer(),
            Text('${_interests.length}/$_maxInterests',
                style: GoYoType.caption.copyWith(fontWeight: FontWeight.w700)),
          ],
        ),
        Text('Type an interest and press space or enter to save it.',
            style: GoYoType.caption),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ..._interests.map((i) => Chip(
                  label: Text(i,
                      style: GoYoType.caption.copyWith(
                          fontWeight: FontWeight.w700, color: GoYo.ink)),
                  backgroundColor: GoYo.surfaceInset,
                  side: BorderSide(color: GoYo.lineStrong),
                  deleteIcon:
                      Icon(Icons.close_rounded, size: GoYoIconSize.small, color: GoYo.ink),
                  onDeleted: () => setState(() => _interests.remove(i)),
                )),
            if (_interests.length < _maxInterests)
              SizedBox(
                width: 160,
                child: TextField(
                  controller: _interestInput,
                  style: GoYoType.subtle.copyWith(color: GoYo.ink),
                  decoration: _dec('e.g. hiking'),
                  onChanged: (v) {
                    if (v.endsWith(' ')) _commitInterest(v);
                  },
                  onSubmitted: _commitInterest,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // --- NEW FIELDS ---
        
        // 9. Job Title & Company/Work
        _label('Job Title'),
        TextField(
          controller: _jobTitle,
          maxLength: FieldLimits.shortText,
          buildCounter: (context,
                  {required currentLength,
                  required isFocused,
                  required maxLength}) =>
              null,
          style: GoYoType.body,
          decoration: _dec('e.g. Engineer'),
        ),
        _visibleCheckbox(_showJobTitle, (v) => setState(() => _showJobTitle = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        _label('Company / Work'),
        TextField(
          controller: _work,
          maxLength: FieldLimits.shortText,
          buildCounter: (context,
                  {required currentLength,
                  required isFocused,
                  required maxLength}) =>
              null,
          style: GoYoType.body,
          decoration: _dec('e.g. Google'),
        ),
        _visibleCheckbox(_showWork, (v) => setState(() => _showWork = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // 10. Education Level & Ethnicity
        _label('Education'),
        DropdownButtonFormField<String>(
          initialValue: _education,
          decoration: _dec('Select education'),
          dropdownColor: GoYo.floatSurface,
          style: GoYoType.body,
          onChanged: (v) => setState(() => _education = v),
          items: ['High school', 'Undergraduate', 'Postgraduate', 'Doctorate', 'Prefer not to say']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showEducation, (v) => setState(() => _showEducation = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        _label('Ethnicity'),
        DropdownButtonFormField<String>(
          initialValue:
              kEthnicityOptions.contains(_ethnicity.text) ? _ethnicity.text : null,
          decoration: _dec('Select ethnicity'),
          dropdownColor: GoYo.floatSurface,
          style: GoYoType.body,
          isExpanded: true,
          hint: Text('Prefer not to say',
              style: GoYoType.body.copyWith(color: GoYo.textMuted)),
          onChanged: (v) => setState(() => _ethnicity.text = v ?? ''),
          items: kEthnicityOptions
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showEthnicity, (v) => setState(() => _showEthnicity = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // 11. Diet Preference
        _label('Diet Preference'),
        DropdownButtonFormField<String>(
          initialValue: _diet,
          decoration: _dec('Select diet preference'),
          dropdownColor: GoYo.floatSurface,
          style: GoYoType.body,
          onChanged: (v) => setState(() => _diet = v),
          items: ['Vegan', 'Vegetarian', 'Non-vegetarian', 'Halal', 'Kosher', 'Pescatarian', 'Other', 'Prefer not to say']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showDiet, (v) => setState(() => _showDiet = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // 12. Languages Spoken Search Chip Input
        _label('Languages Spoken'),
        if (_languages.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _languages.map((l) => Chip(
              label: Text(l, style: GoYoType.caption.copyWith(fontWeight: FontWeight.w700, color: GoYo.ink)),
              backgroundColor: GoYo.surfaceInset,
              side: BorderSide(color: GoYo.lineStrong),
              deleteIcon: Icon(Icons.close_rounded, size: GoYoIconSize.small, color: GoYo.ink),
              onDeleted: () => setState(() => _languages.remove(l)),
            )).toList(),
          ),
          const SizedBox(height: 8),
        ],
        TextField(
          controller: _languageInput,
          style: GoYoType.body,
          decoration: _dec('Search or type languages...'),
          onChanged: (val) {
            if (val.endsWith(' ') || val.endsWith(',')) {
              _commitLanguage(val);
              return;
            }
            final query = val.trim().toLowerCase();
            setState(() {
              if (query.isEmpty) {
                _languageSuggestions = [];
              } else {
                _languageSuggestions = _allLanguages
                    .where((lang) =>
                        lang.toLowerCase().contains(query) &&
                        !_languages.contains(lang))
                    .toList();
              }
            });
          },
          onSubmitted: _commitLanguage,
        ),
        if (_languageSuggestions.isNotEmpty) ...[
          const SizedBox(height: 8),
          // Suggestions float over the form, like any menu.
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 150),
            child: SoftSurface(
              depth: GoYoDepth.floating,
              radius: GoYoRadius.control,
              clipChild: true,
              child: Material(
                type: MaterialType.transparency,
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  children: _languageSuggestions.map((lang) => ListTile(
                    dense: true,
                    title: Text(lang, style: GoYoType.body.copyWith(fontWeight: FontWeight.w600)),
                    onTap: () {
                      setState(() {
                        _languages.add(lang);
                        _languageInput.clear();
                        _languageSuggestions = [];
                      });
                    },
                  )).toList(),
                ),
              ),
            ),
          ),
        ],
        _visibleCheckbox(_showLanguages, (v) => setState(() => _showLanguages = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),
        
        // 13. Habits (Drinking, Smoking, Drugs)
        _label('Drinking'),
        DropdownButtonFormField<String>(
          initialValue: _drinking,
          decoration: _dec('Drinking'),
          dropdownColor: GoYo.floatSurface,
          style: GoYoType.body,
          onChanged: (v) => setState(() => _drinking = v ?? 'Prefer not to say'),
          items: ['Never', 'Socially', 'Regularly', 'Prefer not to say']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showDrinking, (v) => setState(() => _showDrinking = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        _label('Smoking'),
        DropdownButtonFormField<String>(
          initialValue: _smoking,
          decoration: _dec('Smoking'),
          dropdownColor: GoYo.floatSurface,
          style: GoYoType.body,
          onChanged: (v) => setState(() => _smoking = v ?? 'Prefer not to say'),
          items: ['Never', 'Socially', 'Regularly', 'Prefer not to say']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showSmoking, (v) => setState(() => _showSmoking = v ?? true)),
        const SizedBox(height: 8),
        Divider(height: 24, color: GoYo.line),

        _label('Drugs'),
        DropdownButtonFormField<String>(
          initialValue: _drugs,
          decoration: _dec('Drugs'),
          dropdownColor: GoYo.floatSurface,
          style: GoYoType.body,
          onChanged: (v) => setState(() => _drugs = v ?? 'Prefer not to say'),
          items: ['Never', 'Socially', 'Regularly', 'Prefer not to say']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
        ),
        _visibleCheckbox(_showDrugs, (v) => setState(() => _showDrugs = v ?? true)),
        
        const SizedBox(height: 24),
        SoftButton.primary(
          label: _saved == null ? 'Create profile' : 'Save changes',
          icon: Icons.check_rounded,
          loading: _saving,
          expand: true,
          onPressed: _save,
        ),
      ],
    );
  }

  Widget _mainImageSlot(String? url) {
    return SoftPressable(
      semanticLabel: url == null || url.isEmpty
          ? 'Add your main photo'
          : 'Change your main photo',
      onTap: _uploadingMain ? null : _pickMainImage,
      builder: (context, s) => Column(
        children: [
          // The photo is a PeopleImage under the slot's content, not a
          // DecorationImage: that glued the path to the API host (a 302
          // before the CDN) and decoded the full original for a 110 px slot.
          // The border moves to the foreground so the photo cannot cover it.
          Container(
            height: 110,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: GoYo.surfaceInset,
              borderRadius: BorderRadius.circular(GoYoRadius.control),
            ),
            foregroundDecoration: BoxDecoration(
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              // Brass while empty: this photo is the one the card needs.
              border: Border.all(
                  color: s.focused
                      ? GoYo.accent
                      : (url == null || url.isEmpty
                          ? GoYo.brassInk
                          : GoYo.lineStrong),
                  width: url == null || url.isEmpty || s.focused ? 1.5 : 1),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (url != null && url.isNotEmpty)
                  PeopleImage(path: url, size: ImageVariant.medium),
                if (_uploadingMain)
                  Center(
                      child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: GoYo.accent)))
                else if (url == null || url.isEmpty)
                  Center(
                      child: Icon(Icons.add_a_photo_rounded,
                          size: GoYoIconSize.large, color: GoYo.textMuted)),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text('Main · must show you',
              style: GoYoType.caption.copyWith(fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  /// Read-only: the account picture from the Profile page. Never uploaded
  /// here — "no image" simply stays empty until they set one there.
  Widget _dpPreviewSlot() {
    final resolved = ApiConfig.mediaUrl(_dpUrl);
    final empty = Center(
        child: Text('No image',
            style: GoYoType.caption.copyWith(fontWeight: FontWeight.w600)));
    return Column(
      children: [
        // As the main slot: the medium copy, kept on disk, under a border
        // drawn in front of it.
        Container(
          height: 110,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: GoYo.surfaceInset,
            borderRadius: BorderRadius.circular(GoYoRadius.control),
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(GoYoRadius.control),
            border: Border.all(color: GoYo.lineStrong),
          ),
          child: resolved == null
              ? empty
              : SizedBox.expand(
                  child: PeopleImage(
                      path: _dpUrl, size: ImageVariant.medium),
                ),
        ),
        const SizedBox(height: 4),
        Text('Profile picture',
            style: GoYoType.caption.copyWith(fontWeight: FontWeight.w700)),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Discover — high-velocity swipe deck with radius/age/gender filters
// ═══════════════════════════════════════════════════════════════════════════
class _DiscoverView extends StatefulWidget {
  final String email;
  final VoidCallback onMatchChat;

  const _DiscoverView(
      {super.key, required this.email, required this.onMatchChat});

  @override
  State<_DiscoverView> createState() => _DiscoverViewState();
}

class _DiscoverViewState extends State<_DiscoverView> {
  List<Map<String, dynamic>> _profiles = [];
  int _index = 0;
  bool _loading = true;

  Offset _drag = Offset.zero;
  int _fling = 0; // -1 flying left, 1 flying right
  String _flingAction = ''; // pass | like | star (drives the stamp)
  bool _resolving = false;
  /// Undo is a network round trip; a second tap during it used to pop a
  /// second profile off the history that nobody had asked to restore.
  bool _undoing = false;

  /// Profiles passed this session, newest last — fuels the Undo button.
  final List<Map<String, dynamic>> _passedHistory = [];

  double _radiusKm = 100;
  RangeValues _ageRange = const RangeValues(18, 80);
  String _gender = 'any';
  // My neighbourhood: distance origin. null lat/lon = use my saved home area.
  double? _fromLat;
  double? _fromLon;
  String _fromLabel = 'My home area';
  // Empty = open to all; otherwise the set of allowed ethnicities.
  Set<String> _ethnicities = {};
  String _smokingPref = 'any'; // any | user | non
  String _drinkingPref = 'any';

  static const _swipeVelocity = 900.0; // px/s — the "high-velocity" trigger
  static const _swipeDistance = 130.0;

  @override
  void initState() {
    super.initState();
    _loadFiltersAndFetch();
  }

  Future<void> _loadFiltersAndFetch() async {
    final prefs = await SharedPreferences.getInstance();
    _radiusKm = prefs.getDouble('connect_radius_km') ?? 100;
    _ageRange = RangeValues(
      (prefs.getInt('connect_min_age') ?? 18).toDouble(),
      (prefs.getInt('connect_max_age') ?? 80).toDouble(),
    );
    _gender = prefs.getString('connect_gender') ?? 'any';
    _fromLat = prefs.getDouble('connect_from_lat');
    _fromLon = prefs.getDouble('connect_from_lon');
    _fromLabel = prefs.getString('connect_from_label') ?? 'My home area';
    _ethnicities =
        (prefs.getStringList('connect_ethnicities') ?? const []).toSet();
    _smokingPref = prefs.getString('connect_smoking') ?? 'any';
    _drinkingPref = prefs.getString('connect_drinking') ?? 'any';
    await _fetch();
  }

  /// A hold on Connect's nav-bar tab, while Discover is showing: a fresh
  /// deck, the same request opening Connect sends. Cards already swiped stay
  /// gone, since the server leaves them out. Not mid-swipe or mid-undo,
  /// whose answers would land on a deck that has been dealt again.
  void refreshFromTab() {
    if (_loading || _resolving || _undoing) return;
    unawaited(_fetch());
  }

  Future<void> _fetch({bool recyclePassed = false}) async {
    setState(() => _loading = true);
    try {
      final neighbourhood = (_fromLat != null && _fromLon != null)
          ? '&from_lat=$_fromLat&from_lon=$_fromLon'
          : '';
      final ethn = _ethnicities.isNotEmpty
          ? '&ethnicity=${Uri.encodeComponent(_ethnicities.join(','))}'
          : '';
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/discover?email=${Uri.encodeComponent(widget.email)}'
          '&radius_km=$_radiusKm&min_age=${_ageRange.start.round()}&max_age=${_ageRange.end.round()}'
          '&gender=$_gender&limit=30&recycle_passed=$recyclePassed'
          '$neighbourhood$ethn&smoking=$_smokingPref&drinking=$_drinkingPref'));
      if (res.statusCode == 200 && mounted) {
        final body = jsonDecode(res.body);
        setState(() {
          _profiles = (body['profiles'] as List)
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          _index = 0;
          _drag = Offset.zero;
          _fling = 0;
        });
        _warmAhead();
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Map<String, dynamic>? get _top =>
      _index < _profiles.length ? _profiles[_index] : null;

  /// Card photos already sent to disk this session.
  final Set<String> _warmed = {};

  /// Puts the next two cards' photos on disk ahead of them. The deck only
  /// began a card's download when it came to the front, so every swipe
  /// waited on the network. Same width as the card's PeopleImage, so it is
  /// the same disk entry; no decode here, only the download.
  void _warmAhead() {
    for (final url in ProfileCard.aheadUrls(_profiles, _index)) {
      if (_warmed.add(url)) unawaited(PeopleCache.warm(url, maxWidth: 800));
    }
  }

  /// Left = pass (next user), right = connect; star is a priority like that
  /// also surfaces you at the top of their deck.
  /// When the current card came to the top — the basis for dwell_ms.
  ///
  /// Sent with every swipe so the server can tell a considered decision from
  /// one made before the profile could possibly have been read. It is a
  /// duration, not an identity: no timestamp leaves the device.
  DateTime _cardShownAt = DateTime.now();

  int _dwellMs() {
    final ms = DateTime.now().difference(_cardShownAt).inMilliseconds;
    // A card can be rebuilt without the person having looked away; clamp so a
    // stale clock cannot report an absurd think-time.
    return ms.clamp(0, 120000);
  }

  Future<void> _resolve(String action) async {
    final target = _top;
    if (target == null || _resolving) return;
    _resolving = true;
    setState(() {
      _fling = action == 'pass' ? -1 : 1;
      _flingAction = action;
    });

    Map<String, dynamic>? swipeResult;
    var recorded = false;
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/swipe'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'swiper_email': widget.email,
          'target_id': target['id'],
          'action': action,
          'source': 'deck',
          'dwell_ms': _dwellMs(),
        }),
      );
      if (res.statusCode == 200) {
        recorded = true;
        swipeResult = Map<String, dynamic>.from(jsonDecode(res.body));
      }
    } catch (_) {
      // Swallowed, and the deck advanced anyway -- so offline a traveller
      // could swipe through every profile they had and none of it was
      // recorded, with nothing said. The card now stays put instead.
    }

    if (!recorded) {
      if (!mounted) return;
      setState(() {
        _drag = Offset.zero;
        _fling = 0;
        _flingAction = '';
      });
      _resolving = false;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text("Couldn't save that — check your connection."),
      ));
      return;
    }

    await Future.delayed(const Duration(milliseconds: 230));
    if (!mounted) return;
    setState(() {
      if (action == 'pass') _passedHistory.add(target);
      _index++;
      _cardShownAt = DateTime.now();
      _drag = Offset.zero;
      _fling = 0;
      _flingAction = '';
    });
    _warmAhead();
    _resolving = false;

    // Mutual opt-in confirmed server-side → celebrate.
    if (action != 'pass' && swipeResult?['matched'] == true) {
      _showLocalMatch(Map<String, dynamic>.from(swipeResult!['other'] ?? {}));
    }
  }

  /// Take back the most recent pass — the profile returns to the deck.
  Future<void> _undoPass() async {
    if (_passedHistory.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Nothing to undo — you haven\'t passed anyone yet.')));
      return;
    }
    // Peeked, not popped. Removing before the request meant a non-200 -- which
    // had no `else` at all -- left the profile neither restored to the deck nor
    // in the undo history: the traveller tapped Undo, nothing came back, and it
    // could never be recovered. It only leaves the history once the server has
    // actually undone it.
    if (_undoing) return;
    final last = _passedHistory.last;
    setState(() => _undoing = true);
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/swipe/undo'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'swiper_email': widget.email,
          'target_id': last['id'],
        }),
      );
      if (!mounted) return;
      if (res.statusCode == 200) {
        setState(() {
          _passedHistory.removeLast();
          _profiles.insert(_index.clamp(0, _profiles.length), last);
          _drag = Offset.zero;
        });
        _warmAhead();
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text('${last['first_name'] ?? 'Profile'} is back in your deck.')));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text("Couldn't undo that — try again in a moment.")));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text("Couldn't undo that — check your connection.")));
      }
    } finally {
      if (mounted) setState(() => _undoing = false);
    }
  }

  /// One short hello (≤30 words) without connecting.
  void _showIntroSheet() {
    final target = _top;
    if (target == null) return;
    final controller = TextEditingController();
    bool sending = false;

    showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.floatSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => SoftGround(floating: true, child: StatefulBuilder(
        builder: (ctx, setSheet) {
          final words = controller.text.trim().isEmpty
              ? 0
              : controller.text.trim().split(RegExp(r'\s+')).length;
          final over = words > 30;
          return Padding(
            padding: EdgeInsets.fromLTRB(
                24, 18, 24, 24 + MediaQuery.of(ctx).viewInsets.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.waving_hand_rounded,
                        size: GoYoIconSize.regular, color: GoYo.brassInk),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Say hi to ${target['first_name'] ?? 'them'}',
                        style: GoYoType.heading,
                      ),
                    ),
                    Text(
                      '$words/30',
                      style: GoYoType.strongSmall.copyWith(color: over ? GoYo.danger : GoYo.textMuted),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'One short message, no connection needed — max 30 words.',
                  style: GoYoType.caption,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 4,
                  onChanged: (_) => setSheet(() {}),
                  style: GoYoType.body,
                  cursorColor: GoYo.accent,
                  decoration: softInputDecoration(
                    hint: 'e.g. Your Kyoto photos are amazing — any tips?',
                  ),
                ),
                const SizedBox(height: 14),
                SoftButton.primary(
                  expand: true,
                  label: 'Send message',
                  icon: Icons.send_rounded,
                  loading: sending,
                  // `loading` already refuses taps; nulling this too would
                  // grey the button out as if it were disabled.
                  onPressed: words == 0 || over
                      ? null
                      : () async {
                          setSheet(() => sending = true);
                          try {
                            final res = await http.post(
                              Uri.parse(
                                  '${ApiConfig.baseUrl}/api/connect/intro'),
                              headers: {
                                'Content-Type': 'application/json'
                              },
                              body: jsonEncode({
                                'sender_email': widget.email,
                                'target_id': target['id'],
                                'text': controller.text.trim(),
                              }),
                            );
                            if (!ctx.mounted) return;
                            if (res.statusCode == 200) {
                              Navigator.pop(ctx);
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                        content: Text(
                                            'Message sent to ${target['first_name'] ?? 'them'}!')));
                              }
                            } else {
                              String detail = res.body;
                              try {
                                detail = jsonDecode(res.body)['detail'] ??
                                    res.body;
                              } catch (_) {}
                              setSheet(() => sending = false);
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                  SnackBar(content: Text(detail)));
                            }
                          } catch (e) {
                            if (ctx.mounted) {
                              setSheet(() => sending = false);
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                  SnackBar(
                                      content: Text(LoadOutcome.failed(classifyError(e)).message)));
                            }
                          }
                        },
                ),
              ],
            ),
          );
        },
      )),
    );
  }

  void _showLocalMatch(Map<String, dynamic> other) {
    final img = (other['images'] ?? {})['main'] as String?;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SoftIconTile(
              icon: Icons.celebration_rounded,
              tone: SoftTone.brass,
              size: 64,
              iconSize: GoYoIconSize.display,
            ),
            const SizedBox(height: 10),
            Text("It's a match!",
                style: GoYoType.title),
            const SizedBox(height: 6),
            Text(
              '${other['display_name'] ?? 'They'} liked you back. Start planning together!',
              textAlign: TextAlign.center,
              style: GoYoType.subtle,
            ),
            const SizedBox(height: 14),
            UserAvatar(
              path: img,
              radius: 42,
              background: GoYo.surfaceInset,
            ),
          ],
        ),
        actions: [
          SoftButton.tertiary(
            label: 'Keep swiping',
            compact: true,
            onPressed: () => Navigator.pop(ctx),
          ),
          SoftButton.primary(
            label: 'Say hi',
            compact: true,
            onPressed: () {
              Navigator.pop(ctx);
              widget.onMatchChat();
            },
          ),
        ],
      ),
    );
  }

  /// Blocks the traveller on top of the deck. Blocking is mutual and takes
  /// effect immediately: neither of you appears to the other in Discover or
  /// Nearby, any existing match disappears from both Chats tabs, and neither
  /// can message the other again.
  Future<void> _blockTop() async {
    final target = _top;
    if (target == null) return;
    final name = (target['display_name'] ?? 'this traveller').toString();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Block $name?',
            style: GoYoType.heading),
        content: Text(
          "You won't see each other in Discover, any match between you is "
          'removed, and neither of you can message the other. You can undo '
          'this from Account settings.',
          style: GoYoType.subtle.copyWith(height: 1.45),
        ),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          SoftButton.destructive(
            label: 'Block',
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/block'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'blocker_email': widget.email,
          'blocked_id': target['id'],
        }),
      );
      if (res.statusCode != 200) {
        _showSnack('Could not block right now — please try again.');
        return;
      }
    } catch (_) {
      _showSnack('Could not reach GoYo — check your connection.');
      return;
    }
    if (!mounted) return;
    _showSnack('$name blocked.');
    // Blocked profiles never come back, so move on without a "pass" swipe.
    setState(() {
      _index++;
      _cardShownAt = DateTime.now();
      _drag = Offset.zero;
    });
    _warmAhead();
  }

  Future<void> _reportTop() async {
    final target = _top;
    if (target == null) return;
    final reason = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: GoYo.floatSurface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Report ${target['display_name']}',
                  style: GoYoType.heading),
            ),
            for (final r in [
              'Scam or fake profile',
              'Inappropriate content',
              'Harassment',
              'Other'
            ])
              ListTile(
                leading: Icon(Icons.flag_rounded, size: GoYoIconSize.regular, color: GoYo.danger),
                title: Text(r,
                    style: GoYoType.body),
                onTap: () => Navigator.pop(ctx, r),
              ),
            Divider(height: 1, color: GoYo.line),
            // Reporting is for us; blocking is for them. Someone who wants the
            // person gone shouldn't have to file a report to get it.
            ListTile(
              leading:
                  Icon(Icons.block_rounded, size: GoYoIconSize.regular, color: GoYo.danger),
              title: Text('Block instead',
                  style: GoYoType.strong),
              subtitle: Text('You both disappear from each other',
                  style: GoYoType.caption),
              onTap: () => Navigator.pop(ctx, '__block__'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (reason == null || !mounted) return;
    if (reason == '__block__') {
      await _blockTop();
      return;
    }
    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/report'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'reporter_email': widget.email,
          'reported_id': target['id'],
          'reason': reason,
        }),
      );
    } catch (_) {}
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Report received — thanks for keeping GoYo safe.')));
    // Reported profiles never reappear; skip past without a "pass" swipe.
    setState(() {
      _index++;
      _cardShownAt = DateTime.now();
      _drag = Offset.zero;
    });
    _warmAhead();
  }

  void _showSnack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  /// Like a specific traveller (used by the Nearby list). Returns true if it
  /// produced a mutual match (a celebration is shown in that case).
  Future<bool> _likeProfile(Map<String, dynamic> p,
      {String source = 'deck'}) async {
    // One implementation, shared with the search results — see
    // ConnectService.like, so a like cannot behave differently depending on
    // which screen sent it.
    final r = await ConnectService.like(
        widget.email, (p['id'] ?? '').toString(), source: source);
    if (r != null && r['limited'] == true) {
      _showSnack(r['detail'].toString());
      return false;
    }
    if (r != null && r['matched'] == true) {
      _showLocalMatch(Map<String, dynamic>.from(r['other'] ?? {}));
      return true;
    }
    return false;
  }

  /// "Find nearby people" — uses live GPS to list travellers closest to you
  /// right now, sorted by distance, each likeable in one tap.
  Future<void> _openNearby() async {
    double lat, lon;
    try {
      final located = await getLocation();
      if (!located.ok) {
        _showSnack(located.message);
        return;
      }
      lat = located.position!.latitude;
      lon = located.position!.longitude;
    } catch (_) {
      _showSnack('Could not get your location');
      return;
    }

    List<Map<String, dynamic>> people = [];
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/nearby?email=${Uri.encodeComponent(widget.email)}'
          '&lat=$lat&lon=$lon&radius_km=25&limit=60'));
      if (res.statusCode == 200) {
        people = (jsonDecode(res.body)['profiles'] as List)
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {
      _showSnack("Couldn't load nearby travellers");
      return;
    }
    if (!mounted) return;

    await showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.floatSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => SoftGround(floating: true, child: StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.8),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.near_me_rounded,
                          color: GoYo.accent, size: GoYoIconSize.regular),
                      const SizedBox(width: 8),
                      Text('Nearby travellers',
                          style: GoYoType.heading),
                      const Spacer(),
                      Text('${people.length}',
                          style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text('Within 25 km of where you are now',
                      style: GoYoType.caption),
                  const SizedBox(height: 12),
                  if (people.isEmpty)
                    const Center(
                      child: SoftEmptyState(
                        icon: Icons.explore_off_rounded,
                        title: 'No travellers within 25 km yet',
                        message: 'Check back as more people join near you',
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: people.length,
                        separatorBuilder: (_, _) =>
                            Divider(height: 18, color: GoYo.line),
                        itemBuilder: (_, i) {
                          final p = people[i];
                          final images =
                              Map<String, dynamic>.from(p['images'] ?? {});
                          final img = images['dp'] ?? images['main'];
                          final name = p['first_name'] ??
                              p['display_name'] ??
                              'Traveller';
                          return Row(
                            children: [
                              UserAvatar(
                                path: img,
                                radius: 26,
                                background: GoYo.surfaceInset,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '$name${p['age'] != null ? ', ${p['age']}' : ''}',
                                      style: GoYoType.strong,
                                    ),
                                    const SizedBox(height: 2),
                                    Row(
                                      children: [
                                        Icon(Icons.near_me_rounded,
                                            size: GoYoIconSize.small, color: GoYo.accent),
                                        const SizedBox(width: 3),
                                        Text('${p['distance_km']} km away',
                                            style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted)),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              SoftIconButton(
                                icon: Icons.favorite_rounded,
                                tooltip: 'Like $name',
                                filled: true,
                                circle: true,
                                onPressed: () async {
                                  final nm = name;
                                  final matched =
                                      await _likeProfile(p, source: 'nearby');
                                  if (!ctx.mounted) return;
                                  setSheet(() => people.removeAt(i));
                                  if (!matched) {
                                    _showSnack(
                                        "Liked $nm — you'll match if they like you back");
                                  }
                                },
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      )),
    );
  }

  Future<void> _openFilters() async {
    double radius = _radiusKm;
    RangeValues ages = _ageRange;
    String gender = _gender;
    double? fromLat = _fromLat;
    double? fromLon = _fromLon;
    String fromLabel = _fromLabel;
    final ethnicities = {..._ethnicities};
    String smoking = _smokingPref;
    String drinking = _drinkingPref;
    final searchCtrl = TextEditingController();
    bool searching = false;
    // Which section is expanded. Empty = all collapsed, so the sheet opens as
    // a scannable list of every filter and its current value.
    String openSection = '';

    final applied = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: GoYo.floatSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => SoftGround(floating: true, child: StatefulBuilder(
        builder: (ctx, setSheet) {
          // Collapsible filter row: title + the value currently chosen, so the
          // whole sheet reads as a summary until you open something. One
          // section at a time keeps it short on small screens.
          Widget section({
            required String id,
            required IconData icon,
            required String title,
            required String summary,
            required Widget child,
          }) {
            final open = openSection == id;
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              // Raised while closed, a recess with the accent ring once open.
              // The transparent Material keeps the header's ripple above the
              // surface's fill instead of under it.
              child: SoftSurface(
                radius: GoYoRadius.control,
                selected: open,
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        button: true,
                        expanded: open,
                        label: '$title, $summary',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(GoYoRadius.control),
                          onTap: () =>
                              setSheet(() => openSection = open ? '' : id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 13, vertical: 13),
                            child: Row(
                              children: [
                                Icon(icon, size: GoYoIconSize.regular, color: GoYo.accent),
                                const SizedBox(width: 10),
                                Text(title,
                                    style: GoYoType.strongSmall),
                                const Spacer(),
                                Flexible(
                                  child: Text(
                                    summary,
                                    textAlign: TextAlign.right,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                AnimatedRotation(
                                  turns: open ? 0.5 : 0,
                                  duration: GoYoMotion.quick,
                                  child: Icon(Icons.expand_more_rounded,
                                      size: GoYoIconSize.regular, color: GoYo.textMuted),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      AnimatedCrossFade(
                        firstChild: const SizedBox(width: double.infinity),
                        secondChild: Padding(
                          padding: const EdgeInsets.fromLTRB(13, 0, 13, 14),
                          child: SizedBox(width: double.infinity, child: child),
                        ),
                        crossFadeState: open
                            ? CrossFadeState.showSecond
                            : CrossFadeState.showFirst,
                        duration: GoYoMotion.quick,
                        sizeCurve: Curves.easeOut,
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          String labelFor(String v, Map<String, String> labels) =>
              labels[v] ?? v;
          const habitLabels = {
            'any': 'Open to all',
            'user': 'Uses',
            'non': "Doesn't",
          };

          // A 3-way "Open to all / Uses / Doesn't" habit selector.
          Widget habit(String current, void Function(String) onPick) => Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final o in const [
                    ['any', 'Open to all'],
                    ['user', 'Uses'],
                    ['non', "Doesn't"],
                  ])
                    SoftChip(
                      label: o[1],
                      selected: current == o[0],
                      onTap: () => onPick(o[0]),
                    ),
                ],
              );

          Future<void> useLiveLocation() async {
            try {
              final located = await getLocation();
              if (!located.ok) {
                _showSnack(located.message);
                return;
              }
              final pos = located.position!;
              setSheet(() {
                fromLat = pos.latitude;
                fromLon = pos.longitude;
                fromLabel = 'My live location';
              });
            } catch (_) {
              _showSnack('Could not get your location');
            }
          }

          Future<void> searchLocation() async {
            final q = searchCtrl.text.trim();
            if (q.length < 2) return;
            setSheet(() => searching = true);
            try {
              final r = await http.get(Uri.parse(
                  '${ApiConfig.baseUrl}/api/app/geocode?q=${Uri.encodeQueryComponent(q)}'));
              if (r.statusCode == 200) {
                final d = jsonDecode(r.body);
                setSheet(() {
                  fromLat = (d['latitude'] as num).toDouble();
                  fromLon = (d['longitude'] as num).toDouble();
                  fromLabel = (d['name'] as String).split(',').first.trim();
                });
              } else {
                _showSnack('Couldn\'t find "$q"');
              }
            } catch (_) {
              _showSnack('Search failed — check your connection');
            } finally {
              setSheet(() => searching = false);
            }
          }

          final neighbourhoodBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
                    SoftSurface(
                      depth: GoYoDepth.inset,
                      lite: true,
                      radius: GoYoRadius.control,
                      padding: const EdgeInsets.fromLTRB(12, 2, 2, 2),
                      child: Row(
                        children: [
                          Icon(Icons.place_rounded,
                              size: GoYoIconSize.regular, color: GoYo.accent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(fromLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoYoType.strongSmall),
                          ),
                          if (fromLat != null)
                            SoftButton.tertiary(
                              label: 'Reset',
                              compact: true,
                              onPressed: () => setSheet(() {
                                fromLat = null;
                                fromLon = null;
                                fromLabel = 'My home area';
                              }),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        SoftButton.secondary(
                          label: 'Live location',
                          icon: Icons.my_location_rounded,
                          onPressed: useLiveLocation,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: searchCtrl,
                      style: GoYoType.body,
                      cursorColor: GoYo.accent,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => searchLocation(),
                      decoration: softInputDecoration(
                        hint: 'Search a city or area…',
                        suffixIcon: searching
                            ? Padding(
                                padding: const EdgeInsets.all(12),
                                child: SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: GoYo.accent)))
                            : IconButton(
                                tooltip: 'Search',
                                icon: Icon(Icons.search_rounded,
                                    size: GoYoIconSize.regular,
                                    color: GoYo.accent),
                                onPressed: searchLocation,
                              ),
                      ),
                    ),
            ],
          );

          final distanceBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Slider(
                value: radius,
                min: 5,
                max: 500,
                activeColor: GoYo.accent,
                label: '${radius.round()} km',
                divisions: 99,
                onChanged: (v) => setSheet(() => radius = v),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('5 km', style: GoYoType.caption),
                  Text('500 km', style: GoYoType.caption),
                ],
              ),
            ],
          );

          final ageBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RangeSlider(
                values: ages,
                min: 18,
                max: 100,
                divisions: 82,
                activeColor: GoYo.accent,
                labels: RangeLabels(
                    '${ages.start.round()}', '${ages.end.round()}'),
                onChanged: (v) => setSheet(() => ages = v),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('18', style: GoYoType.caption),
                  Text('100+', style: GoYoType.caption),
                ],
              ),
            ],
          );

          final genderBody = Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final g in ['any', 'male', 'female', 'other'])
                          SoftChip(
                            label: g[0].toUpperCase() + g.substring(1),
                            selected: gender == g,
                            onTap: () => setSheet(() => gender = g),
                          ),
                      ],
          );

          final ethnicityBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final e in kEthnicityOptions)
                          SoftChip(
                            label: e,
                            selected: ethnicities.contains(e),
                            onTap: () => setSheet(() => ethnicities.contains(e)
                                ? ethnicities.remove(e)
                                : ethnicities.add(e)),
                          ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        ethnicities.isEmpty
                            ? 'No selection = open to all'
                            : '${ethnicities.length} selected',
                        style: GoYoType.caption,
                      ),
                    ),
            ],
          );

          final anyFilterSet = fromLat != null ||
              radius != 100 ||
              ages.start != 18 ||
              ages.end != 100 ||
              gender != 'any' ||
              ethnicities.isNotEmpty ||
              smoking != 'any' ||
              drinking != 'any';

          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.85),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Grab handle + title + reset stay put while the list scrolls.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 12, 16, 4),
                    child: Row(
                      children: [
                        Text('Discovery filters',
                            style: GoYoType.heading),
                        const Spacer(),
                        if (anyFilterSet)
                          SoftButton.tertiary(
                            label: 'Reset all',
                            compact: true,
                            onPressed: () => setSheet(() {
                              radius = 100;
                              ages = const RangeValues(18, 100);
                              gender = 'any';
                              fromLat = null;
                              fromLon = null;
                              fromLabel = 'My home area';
                              ethnicities.clear();
                              smoking = 'any';
                              drinking = 'any';
                            }),
                          ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          section(
                            id: 'area',
                            icon: Icons.place_rounded,
                            title: 'Neighbourhood',
                            summary: fromLabel,
                            child: neighbourhoodBody,
                          ),
                          section(
                            id: 'distance',
                            icon: Icons.social_distance_rounded,
                            title: 'Distance',
                            summary: 'Within ${radius.round()} km',
                            child: distanceBody,
                          ),
                          section(
                            id: 'age',
                            icon: Icons.cake_rounded,
                            title: 'Age',
                            summary:
                                '${ages.start.round()}–${ages.end.round()}',
                            child: ageBody,
                          ),
                          section(
                            id: 'gender',
                            icon: Icons.wc_rounded,
                            title: 'Show me',
                            summary: gender == 'any'
                                ? 'Everyone'
                                : gender[0].toUpperCase() +
                                    gender.substring(1),
                            child: genderBody,
                          ),
                          section(
                            id: 'ethnicity',
                            icon: Icons.diversity_3_rounded,
                            title: 'Ethnicity',
                            summary: ethnicities.isEmpty
                                ? 'Open to all'
                                : '${ethnicities.length} selected',
                            child: ethnicityBody,
                          ),
                          section(
                            id: 'smoking',
                            icon: Icons.smoking_rooms_rounded,
                            title: 'Smoking',
                            summary: labelFor(smoking, habitLabels),
                            child: habit(
                                smoking, (v) => setSheet(() => smoking = v)),
                          ),
                          section(
                            id: 'drinking',
                            icon: Icons.local_bar_rounded,
                            title: 'Drinking',
                            summary: labelFor(drinking, habitLabels),
                            child: habit(drinking,
                                (v) => setSheet(() => drinking = v)),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Apply is pinned so it's reachable without scrolling back.
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                    decoration: BoxDecoration(
                      color: GoYo.floatSurface,
                      border: Border(top: BorderSide(color: GoYo.line)),
                    ),
                    child: SoftButton.primary(
                      label: 'Apply filters',
                      expand: true,
                      onPressed: () {
                        _radiusKm = radius;
                        _ageRange = ages;
                        _gender = gender;
                        _fromLat = fromLat;
                        _fromLon = fromLon;
                        _fromLabel = fromLabel;
                        _ethnicities = ethnicities;
                        _smokingPref = smoking;
                        _drinkingPref = drinking;
                        Navigator.pop(ctx, true);
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      )),
    );
    searchCtrl.dispose();
    if (applied == true) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('connect_radius_km', _radiusKm);
      await prefs.setInt('connect_min_age', _ageRange.start.round());
      await prefs.setInt('connect_max_age', _ageRange.end.round());
      await prefs.setString('connect_gender', _gender);
      if (_fromLat != null && _fromLon != null) {
        await prefs.setDouble('connect_from_lat', _fromLat!);
        await prefs.setDouble('connect_from_lon', _fromLon!);
      } else {
        await prefs.remove('connect_from_lat');
        await prefs.remove('connect_from_lon');
      }
      await prefs.setString('connect_from_label', _fromLabel);
      await prefs.setStringList(
          'connect_ethnicities', _ethnicities.toList());
      await prefs.setString('connect_smoking', _smokingPref);
      await prefs.setString('connect_drinking', _drinkingPref);
      await _fetch();
    }
  }

  /// Info block sits just above the bottom action circles (which sit above
  /// the floating nav bar). Kept low so the photo has room to breathe.
  static const double _cardBottomInset = 104;

  @override
  Widget build(BuildContext context) {
    // How far the card is dragged right (like) or left (pass), 0→1 over the
    // swipe threshold — drives the heart/pass buttons lighting up in step.
    final dx = _drag.dx + _fling * 500.0;
    final likeIntensity = (dx / _swipeDistance).clamp(0.0, 1.0);
    final passIntensity = (-dx / _swipeDistance).clamp(0.0, 1.0);

    return Stack(
      children: [
        // The card owns the whole page, edge to edge and down to the bottom.
        Positioned.fill(
          child: _loading
              ? Center(
                  child: CircularProgressIndicator(color: GoYo.accent))
              : _top == null
                  ? _emptyDeck()
                  : Stack(
                      children: [
                        if (_index + 1 < _profiles.length)
                          Positioned.fill(
                            child: ProfileCard(
                              profile: _profiles[_index + 1],
                              onReport: null,
                              bottomInset: _cardBottomInset,
                              borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(GoYoRadius.sheet)),
                            ),
                          ),
                        Positioned.fill(child: _buildTopCard()),
                      ],
                    ),
        ),
        // Slim utility strip stays up top.
        if (_top != null && !_loading)
          Positioned(
            top: 10,
            left: 0,
            right: 0,
            child: _glassUtilityStrip(),
          ),
        // Reference-style action circles along the bottom of the card:
        // undo · pass · star · connect · message. The pass and connect
        // circles "light up" as the card is dragged left/right so the
        // gesture and the buttons read as the same action.
        if (_top != null && !_loading)
          Positioned(
            bottom: 22,
            left: 0,
            right: 0,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _glassAction(Icons.replay_rounded, GoYo.textMuted,
                      _undoPass,
                      tooltip: 'Undo last pass'),
                  _glassAction(Icons.close_rounded, GoYo.danger,
                      () => _resolve('pass'),
                      big: true, tooltip: 'Pass',
                      highlight: passIntensity,
                      onHighlight: GoYo.onDanger),
                  _glassAction(Icons.star_rounded, GoYo.brassInk,
                      () => _resolve('star'),
                      tooltip: 'Priority star'),
                  _glassAction(Icons.favorite_rounded,
                      GoYo.accent, () => _resolve('like'),
                      // Not just 'Connect': a screen reader already says that
                      // for the tab and the page title, so three different
                      // things answered to the same word.
                      big: true, tooltip: 'Connect with this traveller',
                      highlight: likeIntensity),
                  _glassAction(Icons.send_rounded, GoYo.ink,
                      _showIntroSheet,
                      tooltip: 'Send a message (30 words)'),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// A floating circle over the photo.
  ///
  /// The floating surface reads over any picture, pale or dark, where the
  /// old frosted black circle vanished into a night shot. [highlight] (0→1)
  /// fills the circle with [color] as the card is dragged toward that
  /// action, with the glyph in [onHighlight], so the gesture and the button
  /// read as one.
  Widget _glassAction(IconData icon, Color color, VoidCallback onTap,
      {bool big = false,
      String? tooltip,
      double highlight = 0.0,
      Color? onHighlight}) {
    final size = big ? 60.0 : 48.0;
    final fill = Color.lerp(GoYo.floatSurface, color, highlight)!;
    final iconColor = Color.lerp(color, onHighlight ?? GoYo.onCta, highlight)!;
    return Tooltip(
      message: tooltip ?? '',
      child: AnimatedScale(
        scale: GoYoMotion.calm(context) ? 1 : 1.0 + 0.12 * highlight,
        duration: GoYoMotion.quick,
        curve: Curves.easeOut,
        child: SoftPressable(
          onTap: onTap,
          semanticLabel: tooltip,
          builder: (context, s) => SizedBox(
            width: size,
            height: size,
            child: SoftSurface(
              depth: GoYoDepth.floating,
              color: fill,
              radius: size / 2,
              pressed: s.pressed,
              ring: s.focused ? GoYo.accent : null,
              ringWidth: 2,
              child: Center(
                child: Icon(icon,
                    size: big ? GoYoIconSize.display : GoYoIconSize.large,
                    color: iconColor),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Deck counter + refresh + filters in a slim frosted strip.
  Widget _glassUtilityStrip() {
    return Center(
      child: SoftSurface(
        depth: GoYoDepth.floating,
        radius: GoYoRadius.pill,
        padding: const EdgeInsets.fromLTRB(14, 0, 4, 0),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${_profiles.length - _index} nearby',
              style: GoYoType.caption
                  .copyWith(fontWeight: FontWeight.w800, color: GoYo.ink),
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Refresh',
              onPressed: _fetch,
              icon: Icon(Icons.refresh_rounded,
                  size: GoYoIconSize.regular, color: GoYo.textMuted),
            ),
            IconButton(
              tooltip: 'Nearby',
              onPressed: _openNearby,
              icon: Icon(Icons.near_me_rounded,
                  size: GoYoIconSize.regular, color: GoYo.accent),
            ),
            IconButton(
              tooltip: 'Filters',
              onPressed: _openFilters,
              icon: Icon(Icons.tune_rounded,
                  size: GoYoIconSize.regular, color: GoYo.accent),
            ),
            IconButton(
              tooltip: 'Report this traveller',
              onPressed: _reportTop,
              icon: Icon(Icons.flag_rounded,
                  size: GoYoIconSize.regular, color: GoYo.danger),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopCard() {
    final dx = _drag.dx + _fling * 500.0;
    final likeOpacity = (dx / _swipeDistance).clamp(0.0, 1.0);
    final passOpacity = (-dx / _swipeDistance).clamp(0.0, 1.0);

    return GestureDetector(
      onPanUpdate: (d) {
        if (_fling != 0) return;
        setState(() => _drag += d.delta);
      },
      onPanEnd: (d) {
        if (_fling != 0) return;
        final vx = d.velocity.pixelsPerSecond.dx;
        if (vx > _swipeVelocity || _drag.dx > _swipeDistance) {
          _resolve('like'); // right = connect / friend request
        } else if (vx < -_swipeVelocity || _drag.dx < -_swipeDistance) {
          _resolve('pass'); // left = next user
        } else {
          setState(() => _drag = Offset.zero);
        }
      },
      child: AnimatedContainer(
        duration: _fling != 0
            ? GoYoMotion.quick
            : Duration.zero,
        curve: Curves.easeOut,
        transform: Matrix4.identity()
          ..translateByDouble(dx, _drag.dy * 0.25, 0, 1)
          ..rotateZ(dx * 0.0009),
        transformAlignment: Alignment.center,
        child: Stack(
          children: [
            Positioned.fill(
              // Report lives in the glass utility strip now.
              child: ProfileCard(
                profile: _top!,
                onReport: null,
                bottomInset: _cardBottomInset,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet)),
              ),
            ),
            // Swipe stamps (below the slim utility strip)
            Positioned(
              top: 70,
              left: 22,
              child: Opacity(
                opacity: likeOpacity,
                child: _flingAction == 'star'
                    ? _stamp('STAR', GoYo.brass)
                    : _stamp('CONNECT', GoYo.accent),
              ),
            ),
            Positioned(
              top: 70,
              right: 22,
              child: Opacity(
                opacity: passOpacity,
                child: _stamp('PASS', GoYo.danger),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stamp(String text, Color color) => Transform.rotate(
        angle: text == 'CONNECT' ? -0.3 : 0.3,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            border: Border.all(color: color, width: 3),
            borderRadius: BorderRadius.circular(GoYoRadius.chip),
          ),
          child: Text(text,
              style: GoYoType.title.copyWith(color: color)),
        ),
      );

  Widget _emptyDeck() {
    return Center(
      child: SingleChildScrollView(
        child: SoftEmptyState(
          icon: Icons.travel_explore_rounded,
          title: 'No more travellers right now',
          message:
              'Refresh to see profiles you passed on,\nor widen your filters to meet more people.',
          action: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SoftButton.primary(
                label: 'Refresh — show passed profiles',
                icon: Icons.replay_rounded,
                onPressed: () => _fetch(recyclePassed: true),
              ),
              const SizedBox(height: GoYoSpace.md),
              SoftButton.secondary(
                label: 'Adjust filters',
                icon: Icons.tune_rounded,
                onPressed: _openFilters,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ProfileCard extends StatelessWidget {
  final Map<String, dynamic> profile;
  final VoidCallback? onReport;

  /// Space reserved below the info block — the discover deck lifts it above
  /// the bottom action buttons and the floating nav bar.
  final double bottomInset;
  final BorderRadius? borderRadius;

  const ProfileCard({
    super.key,
    required this.profile,
    required this.onReport,
    this.bottomInset = 16,
    this.borderRadius,
  });

  /// The photos the two cards after [index] will paint: the medium copy, as
  /// [build] asks for it, so warming them fills the very disk entry the card
  /// reads. A card with no photo, or an odd payload, is skipped.
  static List<String> aheadUrls(
      List<Map<String, dynamic>> profiles, int index) {
    final urls = <String>[];
    for (var i = index + 1; i <= index + 2 && i < profiles.length; i++) {
      final images = profiles[i]['images'];
      final main = images is Map ? images['main'] : null;
      final url = ApiConfig.mediaUrl(
          ApiConfig.mediaPath(main is String ? main : null),
          variant: ImageVariant.medium);
      if (url != null) urls.add(url);
    }
    return urls;
  }

  @override
  Widget build(BuildContext context) {
    final images = Map<String, dynamic>.from(profile['images'] ?? {});
    final main = images['main'] as String?;
    final interests = (profile['interests'] as List? ?? []).cast<String>();

    String? jobWork;
    final jobTitle = profile['job_title']?.toString();
    final work = profile['work']?.toString();
    if (jobTitle != null && jobTitle.isNotEmpty && work != null && work.isNotEmpty) {
      jobWork = "$jobTitle at $work";
    } else if (jobTitle != null && jobTitle.isNotEmpty) {
      jobWork = jobTitle;
    } else if (work != null && work.isNotEmpty) {
      jobWork = work;
    }

    return Container(
      clipBehavior: Clip.antiAlias,
      // A photo, edge to edge: no shadow to lift it — on the deck it runs to
      // the bottom of the screen, where a shadow has nowhere to fall.
      decoration: BoxDecoration(
        color: GoYo.surfaceInset,
        borderRadius: borderRadius ?? BorderRadius.circular(GoYoRadius.sheet),
        border: Border.all(color: GoYo.line),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // The medium copy, kept on disk: the full original was decoded for
          // a phone-width card and downloaded again on every launch.
          PeopleImage(
            path: main,
            size: ImageVariant.medium,
            placeholder: _placeholder(),
          ),
          // Legibility gradient
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.center,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.75),
                  ],
                ),
              ),
            ),
          ),
          if (onReport != null)
            Positioned(
              top: 12,
              right: 12,
              child: SoftIconButton(
                icon: Icons.flag_rounded,
                tooltip: 'Report this traveller',
                floating: true,
                circle: true,
                iconColor: GoYo.danger,
                onPressed: onReport,
              ),
            ),
          Positioned(
            left: 18,
            right: 18,
            bottom: bottomInset,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Priority star: they boosted themselves to the top of
                // your deck — show them you know.
                if (profile['starred_you'] == true)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: GoYo.brass.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(GoYoRadius.control),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.star_rounded,
                            size: GoYoIconSize.small, color: GoYo.onBrass),
                        const SizedBox(width: 4),
                        Text('Starred you',
                            style: GoYoType.caption.copyWith(
                                fontWeight: FontWeight.w800,
                                color: GoYo.onBrass)),
                      ],
                    ),
                  ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // dp comes from the account's Profile page; when never
                    // uploaded there, the avatar simply shows a placeholder.
                    UserAvatar(
                      path: images['dp'] ?? images['main'],
                      radius: 19,
                      background: Colors.white.withValues(alpha: 0.25),
                      iconColor: Colors.white,
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        profile['first_name'] ?? profile['display_name'] ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoYoType.title.copyWith(color: Colors.white),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('${profile['age'] ?? ''}',
                        style: GoYoType.title.copyWith(color: Colors.white.withValues(alpha: 0.85))),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    // Only shown when the user opted in via show_gender.
                    if (profile['gender'] != null)
                      _pill(Icons.wc_rounded,
                          '${profile['gender']}'.replaceRange(0, 1,
                              '${profile['gender']}'[0].toUpperCase())),
                    if (profile['distance_km'] != null)
                      _pill(Icons.near_me_rounded,
                          '${profile['distance_km']} km away'),
                    if (profile['home_name'] != null &&
                        (profile['home_name'] as String).isNotEmpty)
                      _pill(Icons.home_rounded, profile['home_name']),
                    if ((profile['shared_interests'] ?? 0) > 0)
                      _pill(Icons.favorite_rounded,
                          '${profile['shared_interests']} shared interests'),
                    if (jobWork != null)
                      _pill(Icons.work_rounded, jobWork),
                    if (profile['education'] != null &&
                        profile['education'].toString().isNotEmpty &&
                        profile['education'].toString() != 'Prefer not to say')
                      _pill(Icons.school_rounded, profile['education']),
                    if (profile['languages'] != null &&
                        (profile['languages'] as List).isNotEmpty)
                      _pill(Icons.translate_rounded, (profile['languages'] as List).join(', ')),
                    if (profile['ethnicity'] != null &&
                        profile['ethnicity'].toString().isNotEmpty &&
                        profile['ethnicity'].toString() != 'Prefer not to say')
                      _pill(Icons.people_rounded, profile['ethnicity']),
                    if (profile['diet'] != null &&
                        profile['diet'].toString().isNotEmpty &&
                        profile['diet'].toString() != 'Prefer not to say')
                      _pill(Icons.restaurant_rounded, profile['diet']),
                    if (profile['drinking'] != null &&
                        profile['drinking'].toString().isNotEmpty &&
                        profile['drinking'].toString() != 'Prefer not to say')
                      _pill(Icons.local_bar_rounded, 'Drinks: ${profile['drinking']}'),
                    if (profile['smoking'] != null &&
                        profile['smoking'].toString().isNotEmpty &&
                        profile['smoking'].toString() != 'Prefer not to say')
                      _pill(Icons.smoking_rooms_rounded, 'Smokes: ${profile['smoking']}'),
                    if (profile['drugs'] != null &&
                        profile['drugs'].toString().isNotEmpty &&
                        profile['drugs'].toString() != 'Prefer not to say')
                      _pill(Icons.warning_rounded, 'Drugs: ${profile['drugs']}'),
                  ],
                ),
                if ((profile['bio'] ?? '').toString().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    profile['bio'],
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: GoYoType.caption.copyWith(color: Colors.white.withValues(alpha: 0.9), height: 1.3),
                  ),
                ],
                if (interests.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: interests
                        .take(4)
                        .map((i) => Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 9, vertical: 4),
                              decoration: BoxDecoration(
                                color: GoYo.verdigris.withValues(alpha: 0.25),
                                borderRadius: BorderRadius.circular(GoYoRadius.chip),
                              ),
                              child: Text(i,
                                  style: GoYoType.caption.copyWith(
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white)),
                            ))
                        .toList(),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _placeholder() => Container(
        color: GoYo.surfaceInset,
        child: Center(
            child: Icon( // ignore: soft-depth -- placeholder art filling the photo
                Icons.person_rounded, size: 64, color: GoYo.textMuted)),
      );

  Widget _pill(IconData icon, String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(GoYoRadius.chip),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: GoYoIconSize.small, color: GoYo.verdigris),
            const SizedBox(width: 4),
            Text(text,
                style: GoYoType.caption.copyWith(
                    fontWeight: FontWeight.w700, color: Colors.white)),
          ],
        ),
      );
}

// ═══════════════════════════════════════════════════════════════════════════
// Chats — matches list + real-time conversation
// ═══════════════════════════════════════════════════════════════════════════
/// The Chats list on its own, for tests: the page around it wants a session
/// and a profile first.
@visibleForTesting
Widget connectChatsForTest(String email, http.Client client) =>
    _ChatsView(email: email, client: client);

class _ChatsView extends StatefulWidget {
  final String email;


  /// What the lists are fetched with, in tests.
  final http.Client? client;

  const _ChatsView({super.key, required this.email, this.client});

  @override
  State<_ChatsView> createState() => _ChatsViewState();
}

class _ChatsViewState extends State<_ChatsView> {
  List<Map<String, dynamic>> _matches = [];
  List<Map<String, dynamic>> _intros = [];
  /// Travellers who liked you and are waiting on an answer. Shown as a row of
  /// faces above the conversations so a mutual interest does not depend on the
  /// deck happening to deal the right card.
  List<Map<String, dynamic>> _likedYou = [];
  List<GroupSummary> _groups = [];
  Map<String, String> _groupLines = {};
  List<GroupInvitation> _invitations = [];

  /// Chats they kept of groups they are out of.
  List<KeptGroup> _keptGroups = [];

  /// The refs of the invitations whose answer is on its way.
  final Set<String> _answering = {};

  /// The last time, one of them did not come. What was there before stays.
  bool _matchesFailed = false;
  bool _groupsFailed = false;

  /// Until there is something to show, or both have been answered.
  bool get _loading =>
      (_chatsFrom == 0 || _groupsFrom == 0) &&
      _matches.isEmpty && _intros.isEmpty && _likedYou.isEmpty &&
      _groups.isEmpty && _invitations.isEmpty;

  /// Counts the reloads, and which of them the chats and the groups on the
  /// screen are from, so that an answer changes nothing once a later one has
  /// come. One that was only overtaken still counts: in a lively group there is
  /// always another on its way.
  int _reload = 0;
  int _chatsFrom = 0;
  int _groupsFrom = 0;
  Timer? _soon;

  /// Something happened while nobody could see the list.
  bool _due = false;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    _soon?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  /// For live events, which come in bursts: one reload for all of them, and
  /// none while another tab or page is in front, such as the very chat it all
  /// happens in.
  void refreshSoon() {
    if (_soon?.isActive ?? false) return;
    if (_inFront) {
      _soon = Timer(ConnectService.burst, refresh);
    } else {
      _due = true;
    }
  }

  bool get _inFront =>
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      TickerMode.valuesOf(context).enabled;

  /// Hears of it when the list comes to the front again.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_inFront && _due) refreshSoon();
  }

  void showTop() {
    if (_scroll.hasClients) {
      _scroll.animateTo(0,
          duration: GoYoMotion.quick, curve: GoYoMotion.settleCurve);
    }
  }

  /// The list's pull-to-refresh, so a hold on the tab can show the same
  /// spinner.
  final _pullKey = GlobalKey<RefreshIndicatorState>();

  /// A hold on Connect's nav-bar tab, while Chats is showing: exactly what a
  /// pull does, spinner and all. The empty state has no pull, so it asks for
  /// the same reload directly; the first load is already on its way.
  void refreshFromTab() {
    if (_loading) return;
    final pull = _pullKey.currentState;
    if (pull != null) {
      pull.show();
    } else {
      unawaited(refresh());
    }
  }

  Future<void> refresh() async {
    _soon?.cancel();
    _due = false;
    final reload = ++_reload;
    // Neither waits for the other: a group whose key is slow to come must not
    // keep the chats away.
    await Future.wait([_readChats(reload), _readGroups(reload)]);
  }

  Future<void> _readGroups(int reload) async {
    final groups = await _groupList();
    if (!mounted || reload < _groupsFrom) return;
    setState(() {
      _groupsFrom = reload;
      _groupsFailed = groups == null;
      _groups = groups?.groups ?? _groups;
      _invitations = groups?.invitations ?? _invitations;
      _keptGroups = groups?.kept ?? _keptGroups;
    });
    if (groups == null) return;
    final lines = await groupPreviews(groups.groups);
    if (mounted && reload == _groupsFrom) setState(() => _groupLines = lines);
  }

  Future<void> _readChats(int reload) async {
    try {
      // Side by side: one after another, the list waited on the sum of all
      // three. Each may fail on its own (a throw comes back null) — before,
      // a dropped intros request threw the matches away with it. The
      // matches still decide whether anything is applied.
      Future<http.Response?> list(String what) =>
          (widget.client ?? http.pinnedClient)
          .get(Uri.parse('${ApiConfig.baseUrl}/api/connect/$what/'
              '${Uri.encodeComponent(widget.email)}'))
          .timeout(http.kRequestTimeout)
          .then<http.Response?>((r) => r, onError: (Object _) => null);
      final replies = await Future.wait(
          [list('matches'), list('intros'), list('likes')]);
      final res = replies[0];
      final introRes = replies[1];
      final likesRes = replies[2];
      if (res != null && res.statusCode == 200 && mounted) {
        final body = jsonDecode(res.body);
        final intros = introRes != null && introRes.statusCode == 200
            ? (jsonDecode(introRes.body)['intros'] as List)
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
            : _intros;
        // The last-message preview arrives sealed — the server cannot open it,
        // so the list would otherwise show a slab of base64 where the message
        // should be. Decrypt here, once, before anything is drawn.
        final matchList = (body['matches'] as List)
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        // Reads the gate, does not raise it. The challenge is asked once,
        // when the Connect tab is opened; a list refresh that re-asked would
        // put a prompt in front of every pull-to-refresh.
        final unlocked = ConnectCrypto.isUnlocked;
        for (final m in matchList) {
          final last = m['last_message'];
          if (last is! Map) continue;
          if (!unlocked) {
            last['text'] = 'Locked';
            last['encrypted'] = false;
            continue;
          }
          if (last['encrypted'] == true) {
            final clear = await ConnectCrypto.decrypt(
                m['match_id'] as int, (last['text'] ?? '').toString());
            last['text'] = clear ?? 'Encrypted message';
            last['encrypted'] = false;
          }
        }
        final likedYou = likesRes != null && likesRes.statusCode == 200
            ? (jsonDecode(likesRes.body)['profiles'] as List)
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
            : _likedYou;
        // ConnectCrypto.decrypt above is awaited per message, so the earlier
        // `mounted` check is stale by the time we get here.
        if (!mounted || reload < _chatsFrom) return;
        setState(() {
          _chatsFrom = reload;
          _matchesFailed = false;
          _matches = matchList;
          _intros = intros;
          _likedYou = likedYou;
        });
        return;
      }
    } catch (_) {
      // An answer nothing could be read from is not an empty list.
    }
    // Whatever was not a 200 comes here as well: a 401 from an expired session,
    // a 404 or a 500 once left the spinner turning for good.
    if (mounted && reload >= _chatsFrom) {
      setState(() {
        _chatsFrom = reload;
        _matchesFailed = true;
      });
    }
  }

  /// Null when it did not come, which is not the same as having none.
  Future<GroupList?> _groupList() async {
    try {
      return await const GroupApi().list();
    } on GroupFailure {
      return null;
    }
  }

  Future<void> _openGroup(String ref, {KeptGroup? kept}) async {
    await Navigator.push(
        context,
        MaterialPageRoute<void>(
            builder: (_) => GroupChatPage(ref: ref, kept: kept)));
    refresh();
  }

  /// The chat of a group they are out of, held.
  void _onKeptHeld(KeptGroup kept, Offset at) => ActionPopover.show(
        context: context,
        anchorPoint: at,
        header: Text(kept.name, style: GoYoType.heading),
        actions: [
          PopoverAction(
            icon: Icons.delete_rounded,
            label: 'Delete chat',
            destructive: true,
            onSelected: () async {
              if (!mounted || !await deleteKeptChat(context, kept)) return;
              if (!mounted) return;
              setState(() => _keptGroups =
                  [for (final k in _keptGroups) if (k.ref != kept.ref) k]);
              refresh();
            },
          ),
        ],
      );

  Future<void> _createGroup() async {
    final made = await Navigator.push<GroupSummary>(
        context,
        MaterialPageRoute(
            builder: (_) => CreateGroupPage(email: widget.email)));
    if (made != null && mounted) await _openGroup(made.ref);
  }

  Future<void> _answer(GroupInvitation invitation, {required bool join}) async {
    const api = GroupApi();
    setState(() => _answering.add(invitation.ref));
    try {
      if (join) {
        await api.accept(invitation.ref);
      } else {
        await api.decline(invitation.ref);
      }
      if (!mounted) return;
      setState(() => _invitations.remove(invitation));
      if (join) await _openGroup(invitation.ref);
    } on GroupFailure catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.gone
              ? 'This invitation is no longer open.'
              : e.message)));
    } finally {
      _answering.remove(invitation.ref);
      if (mounted) unawaited(refresh());
    }
  }

  /// Intro received without a connection: reader can connect back, pass,
  /// or just dismiss it.
  void _openIntro(Map<String, dynamic> intro) {
    final sender = Map<String, dynamic>.from(intro['sender'] ?? {});
    final dp = (sender['images'] ?? {})['dp'] ?? (sender['images'] ?? {})['main'];

    Future<void> act(String action) async {
      try {
        Map<String, dynamic>? result;
        if (action != 'dismiss') {
          final res = await http.post(
            Uri.parse('${ApiConfig.baseUrl}/api/connect/swipe'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'swiper_email': widget.email,
              'target_id': sender['id'],
              'action': action,
            }),
          );
          if (res.statusCode == 200) {
            result = Map<String, dynamic>.from(jsonDecode(res.body));
          }
        }
        await http.post(Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/intros/${intro['id']}/dismiss?email=${Uri.encodeComponent(widget.email)}'));
        if (!mounted) return;
        refresh();
        if (result?['matched'] == true) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(
                  "It's a match with ${sender['first_name'] ?? 'them'}! Say hi from your chats.")));
        }
      } catch (_) {}
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.floatSurface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => SoftGround(floating: true, child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  UserAvatar(
                    path: dp,
                    radius: 24,
                    background: GoYo.surfaceInset,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${sender['first_name'] ?? 'Traveller'}, ${sender['age'] ?? ''}',
                          style: GoYoType.heading,
                        ),
                        Text(
                          'sent you a message without connecting',
                          style: GoYoType.caption,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: SoftSurface(
                  depth: GoYoDepth.inset,
                  lite: true,
                  radius: GoYoRadius.control,
                  padding: const EdgeInsets.all(14),
                  // An intro IS a message someone sent you, so it sits behind
                  // the same gate. `refresh()` only ever masked `last_message`,
                  // which left the Chats tab showing every preview as "Locked"
                  // with a stranger's full intro legible directly above them.
                  child: Text(
                    ConnectCrypto.isUnlocked
                        ? (intro['text'] ?? '')
                        : 'Locked \u2014 verify it is you to read this',
                    style: GoYoType.body.copyWith(height: 1.4),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: SoftButton.secondary(
                      label: 'Pass',
                      expand: true,
                      onPressed: () {
                        Navigator.pop(ctx);
                        act('pass');
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: SoftButton.primary(
                      label: 'Connect back',
                      icon: Icons.favorite_rounded,
                      expand: true,
                      onPressed: () {
                        Navigator.pop(ctx);
                        act('like');
                      },
                    ),
                  ),
                ],
              ),
              Center(
                child: SoftButton.tertiary(
                  label: 'Just dismiss',
                  onPressed: () {
                    Navigator.pop(ctx);
                    act('dismiss');
                  },
                ),
              ),
            ],
          ),
        ),
      )),
    );
  }

  Widget _introTile(Map<String, dynamic> intro) {
    final sender = Map<String, dynamic>.from(intro['sender'] ?? {});
    final dp = (sender['images'] ?? {})['dp'] ?? (sender['images'] ?? {})['main'];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SoftPressable(
        onTap: () => _openIntro(intro),
        // Raised with a brass edge: someone reached out, and it waits for an
        // answer.
        builder: (context, s) => SoftSurface(
          radius: GoYoRadius.control,
          pressed: s.pressed,
          ring: s.focused ? GoYo.accent : GoYo.brass,
          ringWidth: s.focused ? 2 : 1.5,
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              UserAvatar(
                path: dp,
                radius: 22,
                background: GoYo.surfaceInset,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(sender['first_name'] ?? 'Traveller',
                        style: GoYoType.strongSmall),
                    const SizedBox(height: 2),
                    Text(
                      ConnectCrypto.isUnlocked
                          ? (intro['text'] ?? '')
                          : 'Locked',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoYoType.caption,
                    ),
                  ],
                ),
              ),
              Icon(Icons.waving_hand_rounded,
                  size: GoYoIconSize.regular, color: GoYo.brassInk),
            ],
          ),
        ),
      ),
    );
  }

  /// One face in the "Liked you" row.
  ///
  /// Tapping opens the same card Discover shows, with a Connect button — the
  /// whole point is that answering someone who already likes you should be one
  /// tap, not a hunt through the deck.
  Widget _likedYouAvatar(Map<String, dynamic> p) {
    final images = Map<String, dynamic>.from(p['images'] ?? {});
    final img = (images['main'] ?? images['dp'])?.toString();
    final name = (p['display_name'] ?? '').toString();
    final starred = p['starred'] == true;
    final wantsTrip = p['wants_trip'] == true;

    return SoftPressable(
      onTap: () => _openLikedYou(p),
      semanticLabel: wantsTrip
          ? '$name wants to open your trip. Open their card'
          : starred
              ? '$name starred you. Open their card'
              : '$name liked you. Open their card',
      builder: (context, s) => SizedBox(
        width: 66,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              children: [
                Container(
                  width: 62,
                  height: 62,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: GoYo.verdigris, width: 2.5),
                  ),
                  // The thumb, kept on disk: this glued the path to the API
                  // host (a 302 before the CDN) and decoded the original.
                  child: ClipOval(
                    child: PeopleImage(
                      path: img,
                      size: ImageVariant.thumb,
                      width: 62,
                      height: 62,
                      placeholder: _likedYouInitial(name),
                    ),
                  ),
                ),
                if (starred || wantsTrip)
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                          color: GoYo.floatSurface, shape: BoxShape.circle),
                      child: Icon(
                          wantsTrip ? Icons.map_rounded : Icons.star_rounded,
                          size: GoYoIconSize.small,
                          color: wantsTrip ? GoYo.accent : GoYo.brassInk),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoYoType.caption
                  .copyWith(fontWeight: FontWeight.w700, color: GoYo.ink),
            ),
          ],
        ),
      ),
    );
  }

  Widget _likedYouInitial(String name) => Container(
        color: GoYo.verdigris.withValues(alpha: 0.15),
        alignment: Alignment.center,
        child: Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
            style: GoYoType.title.copyWith(color: GoYo.accent)),
      );

  /// Their card, with the one action that matters: connect back.
  void _openLikedYou(Map<String, dynamic> p) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.86,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        builder: (_, controller) => Container(
          decoration: BoxDecoration(
            color: GoYo.floatSurface,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            children: [
              Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                    color: GoYo.lineStrong.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(height: 12),
              Expanded(child: ProfileCard(profile: p, onReport: null)),
              const SizedBox(height: 12),
              if (p['wants_trip'] == true) ...[
                Text(
                    'Wants to open your trip. Connecting opens it for them and '
                    'starts a chat.',
                    textAlign: TextAlign.center,
                    style: GoYoType.subtle),
                const SizedBox(height: 12),
              ],
              SoftButton.primary(
                expand: true,
                label: 'Connect',
                icon: Icons.favorite_rounded,
                onPressed: () async {
                  Navigator.pop(ctx);
                  await _connectBack(p);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// They already liked you, so connecting back always matches — unless the
  /// daily budget is spent, which the server decides, not the button.
  Future<void> _connectBack(Map<String, dynamic> p) async {
    final r = await ConnectService.like(
        widget.email, (p['id'] ?? '').toString(), source: 'deck');
    if (!mounted) return;
    final name = (p['display_name'] ?? 'They').toString();
    if (r != null && r['limited'] == true) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(r['detail'].toString())));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(r == null
          ? "Couldn't connect just now. Please try again."
          : "You're connected with $name — say hello below."),
    ));
    await refresh();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Center(
          child: CircularProgressIndicator(color: GoYo.accent));
    }
    // The row goes above the body rather than into it, because the body is
    // two bodies: the conversations, and the empty state a traveller with no
    // matches, no intros and nobody waiting gets instead. Written into the
    // list alone it would have been missing from exactly that screen -- the
    // one with nothing on it, reached by the account most likely to be
    // asking us something, and until now a dead end.
    return ConnectSupportRow(child: _conversations());
  }

  /// Whatever Chats has to show under the support row: the conversations, or
  /// the empty state when there are none of any kind.
  Widget _conversations() {
    final failed = _matchesFailed || _groupsFailed;
    if (_matches.isEmpty && _intros.isEmpty && _likedYou.isEmpty &&
        _groups.isEmpty && _invitations.isEmpty && _keptGroups.isEmpty &&
        !failed) {
      return Center(
        child: SingleChildScrollView(
          child: SoftEmptyState(
            icon: Icons.chat_bubble_outline_rounded,
            title: 'No chats yet',
            message: 'When you and another traveller both swipe right, your '
                'chat opens here. Then you can make a group with your friends.',
            action: SoftButton.secondary(
              label: 'New group',
              icon: Icons.group_add_rounded,
              onPressed: _createGroup,
            ),
          ),
        ),
      );
    }
    final chats = latestFirst(_matches, _groups, _keptGroups);
    return RefreshIndicator(
      key: _pullKey,
      onRefresh: refresh,
      color: GoYo.accent,
      child: ListView(
        controller: _scroll,
        // The pull has to work when all of it fits, and after a failure.
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 110),
        children: [
          if (failed)
            Padding(
              padding: const EdgeInsets.only(bottom: GoYoSpace.md),
              child: SoftNotice.warning(
                message: _groupsFailed && !_matchesFailed
                    ? "Your groups couldn't be loaded just now."
                    : "Your chats couldn't be loaded just now.",
                action: SoftButton.secondary(
                    label: 'Try again', compact: true, onPressed: refresh),
              ),
            ),
          if (_invitations.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(top: GoYoSpace.sm, bottom: 8),
              child: Text('Group invitations', style: GoYoType.strong),
            ),
            for (final invitation in _invitations)
              Padding(
                key: ValueKey(invitation.ref),
                padding: const EdgeInsets.only(bottom: GoYoSpace.md),
                child: GroupInvitationCard(
                  invitation: invitation,
                  hasOldChat: _keptGroups.any((k) => k.ref == invitation.ref),
                  answering: _answering.contains(invitation.ref),
                  onJoin: () => _answer(invitation, join: true),
                  onDecline: () => _answer(invitation, join: false),
                ),
              ),
            const SizedBox(height: 8),
          ],
          if (_likedYou.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Icon(Icons.favorite_rounded, size: GoYoIconSize.small, color: GoYo.danger),
                  const SizedBox(width: 6),
                  Text('Liked you',
                      style: GoYoType.strongSmall),
                  const SizedBox(width: 6),
                  Text('${_likedYou.length}',
                      style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted)),
                ],
              ),
            ),
            SizedBox(
              height: 92,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _likedYou.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (_, i) => _likedYouAvatar(_likedYou[i]),
              ),
            ),
            const SizedBox(height: 18),
          ],
          if (_intros.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('Intro messages',
                  style: GoYoType.strong),
            ),
            ..._intros.map(_introTile),
            const SizedBox(height: 8),
          ],
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            // One under the other when the text is too large for both.
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Chats', style: GoYoType.strong),
                SoftButton.tertiary(
                  label: 'New group',
                  icon: Icons.group_add_rounded,
                  compact: true,
                  onPressed: _createGroup,
                ),
              ],
            ),
          ),
          if (chats.isNotEmpty)
            SoftGroup(
              dividerIndent: 76,
              children: [
                for (final chat in chats)
                  switch (chat) {
                    GroupSummary() => GroupTile(
                        group: chat,
                        preview: _groupLines[chat.ref],
                        onTap: () => _openGroup(chat.ref),
                      ),
                    KeptGroup() => KeptGroupTile(
                        kept: chat,
                        onTap: () => _openGroup(chat.ref, kept: chat),
                        onHeld: (at) => _onKeptHeld(chat, at),
                      ),
                    _ => _matchTile(chat as Map<String, dynamic>),
                  },
              ],
            ),
        ],
      ),
    );
  }

  Widget _matchTile(Map<String, dynamic> m) {
    final other = Map<String, dynamic>.from(m['other'] ?? {});
    final last = m['last_message'];
    return ChatListRow(
      // 'dp' is the account picture the API returns; a 'profile' key
      // never existed server-side, so this avatar was always empty.
      leading: UserAvatar(
        path: (other['images'] ?? {})['dp'] ?? (other['images'] ?? {})['main'],
        radius: 24,
        background: GoYo.surfaceInset,
      ),
      title: other['display_name'] ?? '',
      preview: last != null
          ? '${last['mine'] == true ? 'You: ' : ''}'
              '${withoutUpdateLine('${last['text']}')}'
          : 'You matched — say hi!',
      unread: m['unread'] ?? 0,
      muted: m['muted'] == true,
      onTap: () async {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => _ChatScreen(
                email: widget.email,
                matchId: m['match_id'],
                other: other,
                muted: m['muted'] == true,
                client: widget.client),
          ),
        );
        refresh();
      },
    );
  }
}

class _ChatScreen extends StatefulWidget {
  final String email;
  final int matchId;
  final Map<String, dynamic> other;

  /// As the list had it when this was opened.
  final bool muted;

  /// What the messages go through, in tests.
  final http.Client? client;

  const _ChatScreen(
      {required this.email,
      required this.matchId,
      required this.other,
      this.muted = false,
      this.client});

  @override
  State<_ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<_ChatScreen> {
  final List<Map<String, dynamic>> _messages = [];
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();

  /// Anchors the overflow menu to the button that opens it, so the card
  /// unfolds out of the control rather than arriving from nowhere.
  final GlobalKey _moreKey = GlobalKey();
  final GlobalKey _addKey = GlobalKey();
  StreamSubscription? _sub;
  Timer? _again;
  bool _loading = true;
  bool _sending = false;

  late final http.Client _client = widget.client ?? http.pinnedClient;

  late bool _muted = widget.muted;

  void _chooseMute() {
    if (!mounted) return;
    askHowLongToMute(context,
        anchorKey: _moreKey,
        onChosen: (hours) => _setMuted(true, hours: hours));
  }

  /// Silence this chat for [hours], or with null until they end it; or end it.
  /// The menu says the other thing only once the server has heard.
  Future<void> _setMuted(bool muted, {double? hours}) async {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    String said;
    try {
      await const GroupApi().connect(muted ? 'PUT' : 'DELETE',
          '/mutes/${widget.matchId}', muted ? {'hours': hours} : null);
      if (mounted) setState(() => _muted = muted);
      said = !muted
          ? 'Notifications are back on for this chat.'
          : switch (hours) {
              null => 'Muted until you turn it back on.',
              < 24 => 'Muted for ${hours.round()} hours.',
              _ => 'Muted for a week.',
            };
    } on GroupFailure catch (e) {
      said = '${muted ? 'Not muted' : 'Still muted'}. ${e.message}';
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(said)));
  }

  /// Block the person you're talking to, then leave the conversation — the
  /// server drops the match for both sides, so staying here would only show a
  /// dead screen.
  Future<void> _confirmBlock() async {
    final name = (widget.other['display_name'] ?? 'this traveller').toString();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Block $name?',
            style: GoYoType.heading),
        content: Text(
          'This conversation is removed for both of you, you stop appearing '
          'to each other in Discover, and neither can message the other. You '
          'can undo it from Account settings.',
          style: GoYoType.subtle.copyWith(height: 1.45),
        ),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          SoftButton.destructive(
            label: 'Block',
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/block'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'blocker_email': widget.email,
          'blocked_id': widget.other['id'],
        }),
      );
      if (!mounted) return;
      if (res.statusCode != 200) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not block — please try again.')));
        return;
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Could not reach GoYo — check your connection.')));
      return;
    }
    if (!mounted) return;
    Navigator.pop(context, 'blocked');   // back to Chats, which refetches
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$name blocked.')));
  }

  @override
  void initState() {
    super.initState();
    _fetch();
    // Real-time delivery: append messages for this match as they arrive.
    //
    // The payload used to go into the list verbatim, which got three things
    // wrong at once. It never passed through [_readable], so a sealed message
    // rendered as its own base64. It ignored the lock, so a message arriving
    // while the thread was locked walked in behind the gate. And it never
    // checked whether the message was already there, so one that the fetch
    // had also returned -- or one of your own, echoed back over the socket --
    // appeared twice with the same text.
    // An open thread has to follow the gate too: sitting in a conversation
    // across the 24h boundary used to leave it decrypted and the composer
    // live, with no lock anywhere on screen.
    ConnectCrypto.lockState.addListener(_onLockChanged);
    _sub = ConnectService.instance.events.listen((event) async {
      // Something further up is not what it was, or this phone was away and
      // may have missed anything. Both can come many times over.
      if (event['type'] == ConnectService.ready ||
          (event['type'] == 'message_changed' &&
              event['match_id'] == widget.matchId)) {
        _fetchSoon();
        return;
      }
      if (event['type'] != 'message' ||
          event['match_id'] != widget.matchId ||
          !mounted) {
        return;
      }
      final raw = Map<String, dynamic>.from(event['message']);
      if (!ConnectCrypto.isUnlocked) {
        // Say the thread has moved on; do not say what was said.
        setState(() {
          _locked = true;
          _messages.clear();
        });
        return;
      }
      try {
        final ready = await _readable(raw);
        if (!mounted) return;
        // The server tells of a message even when it could not add its trip.
        if (ready['trip'] == null && looksLikeTrip('${ready['text']}')) {
          _fetchSoon();
        }
        final id = ready['id'];
        if (id != null && _messages.any((m) => m['id'] == id)) return;
        setState(() {
          // The gate can only have opened since the check above, so a panel
          // still showing here would strand the thread: `_locked` was set by
          // this listener and only `_fetch` ever cleared it.
          _locked = false;
          _messages.add(ready);
        });
        _scrollToEnd();
      } on ConnectLockedException {
        // The window can expire between the check above and the decrypt.
        // Without this the throw escapes an async listener body into the
        // zone as an unhandled error rather than reaching the subscription.
        if (mounted) {
          setState(() {
            _locked = true;
            _messages.clear();
          });
        }
      } catch (_) {
        // A single undisplayable message must not take the stream down.
      }
    });
  }

  /// The gate moved under an open conversation.
  void _onLockChanged() {
    if (!mounted) return;
    if (!ConnectCrypto.isUnlocked) {
      setState(() {
        _messages.clear();
        _locked = true;
      });
    } else if (_locked) {
      _fetch();
    }
  }

  @override
  void dispose() {
    ConnectCrypto.lockState.removeListener(_onLockChanged);
    _sub?.cancel();
    _again?.cancel();
    _recordTimer?.cancel();
    _input.dispose();
    _scroll.dispose();
    // Leaving the conversation must not leave decrypted copies of voice notes
    // sitting in the cache, and an abandoned recording must not survive at all.
    VoiceNoteService.cancel();
    VoicePlayer.stop();
    VoiceNoteService.clearPlaybackCache();
    super.dispose();
  }

  /// Turn a stored message into something displayable.
  ///
  /// A blob we cannot open is not an error to hide: it means the sender used a
  /// different device or replaced their key, and saying so is better than a
  /// blank bubble or a wall of base64.
  Future<Map<String, dynamic>> _readable(Map<String, dynamic> m) async {
    final out = Map<String, dynamic>.from(m);

    // A quoted message is stored sealed like any other, so the quote has to be
    // opened here too — otherwise replies show a line of base64 above them.
    final quote = out['reply_to'];
    if (quote is Map) {
      final q = Map<String, dynamic>.from(quote);
      if (q['encrypted'] == true) {
        final clear = ConnectCrypto.isUnlocked
            ? await ConnectCrypto.decrypt(
                widget.matchId, (q['text'] ?? '').toString())
            : null;
        q['text'] = clear ?? 'Message';
        q['encrypted'] = false;
      }
      if (q['voice'] == true) q['text'] = 'Voice note';
      q['text'] = withoutUpdateLine('${q['text'] ?? ''}');
      out['reply_to'] = q;
    }

    // The gate check sits ABOVE the plaintext early-return on purpose.
    // Below it, a message stored in the clear (sent before this pair had a
    // key) walked straight out of this function whatever the gate said --
    // harmless only because today's two callers pre-check, and a trap for
    // the third one somebody adds later.
    if (!ConnectCrypto.isUnlocked) {
      out['text'] = 'Locked \u2014 verify it is you to read this';
      out['undecryptable'] = false;
      out['encrypted'] = false;
      return out;
    }

    out['text'] = withoutUpdateLine('${m['text'] ?? ''}');
    if (m['encrypted'] != true) return out;
    // Locked and unreadable are different problems with different answers:
    // one is fixed by the prompt, the other means this device lost the key.
    // Saying the second when the first is true sends people to reinstall
    // over a prompt they dismissed.
    if (!ConnectCrypto.isUnlocked) {
      out['text'] = 'Locked \u2014 verify it is you to read this';
      out['undecryptable'] = false;
      out['encrypted'] = false;
      return out;
    }
    final clear = await ConnectCrypto.decrypt(
        widget.matchId, (m['text'] ?? '').toString());
    out['text'] = clear == null
        ? "Message can't be read on this device"
        : withoutUpdateLine(clear);
    out['undecryptable'] = clear == null;
    out['encrypted'] = false;
    return out;
  }

  /// Shown in place of the thread when the challenge was not answered.
  ///
  /// A dismissed prompt used to leave no trace at all -- the conversation
  /// simply opened and every line was readable. It replaces the messages
  /// rather than sitting above them, because a banner over a legible thread
  /// would be a label, not a gate.
  Widget _lockedPanel() => Center(
        child: SoftEmptyState(
          icon: Icons.lock_rounded,
          tone: SoftTone.accent,
          title: 'Messages are locked',
          message: 'Verify it is you to read this conversation.',
          action: SoftButton.primary(
            label: 'Unlock',
            icon: Icons.lock_open_rounded,
            onPressed: _unlockAndReload,
          ),
        ),
      );

  /// Ask again, because the traveller asked us to.
  Future<void> _unlockAndReload() async {
    if (await ConnectCrypto.unlock(
        reason: 'Unlock your Connect messages')) {
      await _fetch();
    }
  }

  /// Shown once per conversation so the promise is legible, and so the two
  /// people can compare codes if they want certainty rather than trust.
  Future<void> _showEncryptionInfo() async {
    // `keyFingerprint` withholds the code while the gate is shut, so
    // without this a locked chat would be announced as "Not encrypted yet" --
    // a claim about the conversation made from a fact about the lock.
    final locked = !ConnectCrypto.isUnlocked;
    final code = await ConnectCrypto.keyFingerprint(widget.matchId);
    if (!mounted) return;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
            locked
                ? 'Locked'
                : (code == null ? 'Not encrypted yet' : 'Encrypted'),
            style: GoYoType.heading),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              locked
                  ? 'Unlock this conversation to see its encryption details.'
                  : code == null
                  ? 'This chat is still setting up its key, so messages are '
                      'stored in readable form for now. Reopen the chat in a '
                      'moment.'
                  : 'Messages and voice notes in this chat are encrypted with '
                      'a key of their own. GoYo keeps that key so signing in '
                      'again on a new phone restores your conversations — '
                      'which does mean we are able to read them, and we only '
                      'do where we must, such as acting on a report. The code '
                      "below identifies this chat's key; if it ever changes, "
                      'the conversation was re-keyed.',
              style: GoYoType.subtle,
            ),
            if (code != null) ...[
              const SizedBox(height: 14),
              SelectableText(
                code,
                style: GoYoType.mono,
              ),
            ],
          ],
        ),
        actions: [
          SoftButton.tertiary(
            label: 'Close',
            compact: true,
            onPressed: () => Navigator.pop(ctx),
          ),
        ],
      ),
    );
  }

  /// Whether every message in this conversation is sealed — which is what
  /// the padlock claims, and therefore what it must be computed from.
  bool _encrypted = false;

  /// The prompt was raised for this conversation and not answered. Distinct
  /// from [_encrypted], which is about whether a key exists at all.
  bool _locked = false;

  /// Counts the reads, and which of them is on the screen, so that one that was
  /// overtaken changes nothing.
  int _reads = 0;
  int _shown = 0;

  /// For live events, which come in bursts: one read for all of them.
  void _fetchSoon() {
    if (_again?.isActive ?? false) return;
    _again = Timer(ConnectService.burst, () => _fetch(follow: false));
  }

  /// The message [m] as it is in the list now: a read puts new maps there.
  Map<String, dynamic> _current(Map<String, dynamic> m) =>
      _messages.firstWhere((x) => x['id'] == m['id'], orElse: () => m);

  /// Change [m] where it is shown. A read on its way was answered before this,
  /// so there has to be another.
  void _change(Map<String, dynamic> m, void Function(Map<String, dynamic>) how) {
    setState(() => how(_current(m)));
    if (_reads > _shown) _fetchSoon();
  }

  /// Add what was sent, unless a read has brought it already.
  void _put(Map<String, dynamic> sent) {
    final at = _messages.indexWhere((m) => m['id'] == sent['id']);
    at < 0 ? _messages.add(sent) : _messages[at] = sent;
  }

  /// [follow] goes to the newest message whatever they are looking at. Without
  /// it, only when they are there already.
  Future<void> _fetch({bool follow = true}) async {
    final read = ++_reads;
    try {
      final res = await _client.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/chat/${widget.matchId}/messages?email=${Uri.encodeComponent(widget.email)}'))
          .timeout(http.kRequestTimeout);
      if (res.statusCode == 200 && mounted) {
        final body = jsonDecode(res.body);
        final list = body['messages'] as List;
        // The padlock says the MESSAGES are sealed. `ready()` only says a
        // key EXISTS for this pair, which is a different claim -- and the gap
        // between them is where a real bug hid: messages sent before the key
        // are stored in the clear, so the icon sat closed over conversations
        // that were entirely plaintext. One readable line means the thread is
        // not sealed, and the icon should say so.
        //
        // The padlock closes on the KEY, not on a survey of the rows.
        //
        // The rule went through three shapes to get here. "A key exists" drew
        // a closed padlock over threads stored in the clear. "Every row is
        // flagged encrypted" then counted a voice note as plaintext -- the
        // audio is sealed, the row is not -- and reported sealed threads as
        // partly readable. The honest middle only held while the dialog said
        // so too, and Joyel asked for the dialog to read Encrypted outright.
        //
        // So the icon follows the dialog rather than contradicting it. What
        // this gives up is stated in the plan: on a chat holding messages
        // sent before its key existed, both now say Encrypted, and those
        // older lines are still readable on the server.
        final hasKey = await ConnectCrypto.ready(widget.matchId);
        if (mounted && hasKey != _encrypted) {
          setState(() => _encrypted = hasKey);
        }
        // If the keystore has lost this account's identity, every sealed
        // message in the list is unopenable. Detect it once here so the screen
        // can say so plainly instead of stamping "can't be read" on each line
        // with no explanation and no way forward.
        // Ask for the fingerprint only when there is actually something sealed
        // to open — an all-plaintext thread should not raise a prompt.
        // Gate the THREAD, not the sealed lines inside it: a message sent
        // before this pair had a key is stored in the clear, so asking "is
        // this line encrypted?" left whole plaintext conversations open.
        //
        // Reads the gate rather than raising it -- the challenge is asked on
        // the way into Connect. The locked panel's button asks again, because
        // that one is the traveller choosing to.
        final locked = !ConnectCrypto.isUnlocked;
        final decoded = <Map<String, dynamic>>[];
        if (!locked) {
          for (final raw in list) {
            decoded.add(await _readable(Map<String, dynamic>.from(raw)));
          }
        }
        if (!mounted || read < _shown) return;
        _shown = read;
        final atEnd = !_scroll.hasClients ||
            _scroll.position.extentAfter < 80;
        // Sent or received since this was answered.
        final newest = decoded.isEmpty ? 0 : decoded.last['id'] as int;
        final later = [
          if (!locked)
            for (final m in _messages)
              if (m['id'] case final int id when id > newest) m,
        ];
        setState(() {
          _messages
            ..clear()
            ..addAll(decoded)
            ..addAll(later);
          _locked = locked;
          _loading = false;
        });
        if (!locked && (follow || atEnd)) _scrollToEnd();
      } else if (mounted) {
        // Anything but 200 used to skip the whole block, `_loading = false`
        // included, so the thread showed a spinner that never stopped.
        setState(() => _loading = false);
      }
    } on ConnectLockedException {
      // The one exception whose entire purpose is "do not show this" was
      // being caught by the bare handler below and turned into "keep showing
      // it": `_messages` kept the previous decrypted contents and `_locked`
      // kept its old value, so the thread rendered in full.
      if (!mounted) return;
      setState(() {
        _messages.clear();
        _locked = true;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  /// The message being answered, or null. Set by swiping a bubble or by the
  /// Reply entry in its long-press menu; cleared once the reply is sent.
  Map<String, dynamic>? _replyingTo;

  /// Toggle a heart. The count moves immediately and is corrected by the
  /// server's answer, so a double-tap never feels like it did nothing.
  Future<void> _toggleLike(Map<String, dynamic> m) async {
    final id = m['id'];
    if (id is! int) return;
    final wasLiked = _current(m)['liked_by_me'] == true;

    void applyLocal(bool liked) => _change(m, (now) {
          if ((now['liked_by_me'] == true) == liked) return;
          now['liked_by_me'] = liked;
          now['likes'] = ((now['likes'] as int?) ?? 0) + (liked ? 1 : -1);
        });

    applyLocal(!wasLiked);
    HapticFeedback.selectionClick();
    try {
      final res = await _client.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/chat/'
            '${widget.matchId}/messages/$id/like'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'email': widget.email}),
      ).timeout(http.kRequestTimeout);
      if (!mounted) return;
      if (res.statusCode == 200) {
        final body = jsonDecode(res.body);
        _change(m, (now) {
          now['liked_by_me'] = body['liked'] == true;
          now['likes'] = body['likes'] ?? now['likes'];
        });
      } else {
        applyLocal(wasLiked);   // put it back
      }
    } catch (_) {
      if (mounted) applyLocal(wasLiked);
    }
  }

  static const _editWindow = Duration(minutes: 10);

  /// Whether [m] is still the sender's to change.
  ///
  /// Parsed from the server's timestamp rather than a local clock, so a phone
  /// with the wrong time does not get a longer or shorter window than anyone
  /// else — and an unparseable one is treated as too old rather than forever.
  bool _stillEditable(Map<String, dynamic> m) {
    if (m['mine'] != true || m['deleted'] == true) return false;
    // ServerTime, not DateTime.tryParse: the stamp is UTC without a marker,
    // so parsing it raw made every message look an hour old in BST and the
    // window never opened.
    final age = ServerTime.since(m['created_at']);
    if (age == null) return false;
    return age <= _editWindow;
  }

  Future<void> _editMessage(Map<String, dynamic> m) async {
    final controller =
        TextEditingController(text: (m['text'] ?? '').toString());
    // A bottom sheet, not a dialog. Editing is typing, and typing belongs
    // next to the keyboard — a dialog floating in the middle of the screen
    // gets shoved around by the keyboard and lands wherever there is room.
    // The sheet rises from the same edge the keyboard does, so the two move
    // together.
    HapticFeedback.mediumImpact();
    final updated = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,     // so it can sit above the keyboard
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.3),
      // Springs rather than a fixed curve: it arrives with a little weight
      // and settles, instead of stopping dead on a timer.
      transitionAnimationController: AnimationController(
        vsync: Navigator.of(context),
        duration: GoYoMotion.momentum,
        reverseDuration: GoYoMotion.settle,
      ),
      builder: (ctx) => Padding(
        // The keyboard inset is what keeps the field visible as it opens.
        padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: Container(
          decoration: BoxDecoration(
            color: GoYo.floatSurface,
            borderRadius: const BorderRadius.vertical(
                top: Radius.circular(GoYoRadius.sheet)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: GoYo.lineStrong.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text('Edit message', style: GoYoType.heading),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  minLines: 1,
                  maxLines: 5,
                  maxLength: 2000,
                  style: GoYoType.body,
                  cursorColor: GoYo.accent,
                  decoration: softInputDecoration(
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                  ).copyWith(counterText: ''),
                  onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    SoftButton.tertiary(
                      label: 'Cancel',
                      compact: true,
                      onPressed: () => Navigator.pop(ctx),
                    ),
                    const SizedBox(width: 6),
                    SoftButton.primary(
                      label: 'Save',
                      compact: true,
                      onPressed: () {
                        HapticFeedback.selectionClick();
                        Navigator.pop(ctx, controller.text.trim());
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // Not disposed of here: the sheet is still sliding away with the field in
    // it, and builds it again as the keyboard closes. Only the sheet holds it.
    if (updated == null || updated.isEmpty || !mounted) return;
    if (updated == (m['text'] ?? '').toString()) return;
    if (MessageFilter.isInappropriate(updated)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('That message breaks the community guidelines.')));
      return;
    }

    // Re-sealed before it goes, exactly like sending: an edit must not be the
    // hole through which plaintext reaches the server.
    String? sealed;
    try {
      {
        if (!await ConnectCrypto.unlock(reason: 'Confirm it is you to edit')) {
          return;
        }
      }
      sealed = await ConnectCrypto.encrypt(widget.matchId, updated);
    } on ConnectLockedException {
      return;
    }

    // Sending falls back to plaintext when no key is available, by design --
    // a first message should not be dropped because the key has not arrived.
    // An EDIT is different: the message is already sealed on the server, and
    // saving it in the clear would silently downgrade existing ciphertext,
    // which no amount of "the network was flaky" justifies.
    if (sealed == null && m['encrypted'] == true) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text("Not saved — couldn't re-encrypt. Try again.")));
      return;
    }

    try {
      final res = await _client.patch(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/chat/'
            '${widget.matchId}/messages/${m['id']}'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': widget.email,
          'text': sealed ?? updated,
          'encrypted': sealed != null,
        }),
      ).timeout(http.kRequestTimeout);
      if (!mounted) return;
      if (res.statusCode == 200) {
        _change(m, (now) {
          now['text'] = updated;
          now['edited'] = true;
        });
      } else {
        String detail = 'Could not edit.';
        try {
          detail = (jsonDecode(res.body)['detail'] ?? detail).toString();
        } catch (_) {}
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(detail)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(
                content: Text(LoadOutcome.failed(classifyError(e)).message)));
      }
    }
  }

  Future<void> _deleteMessage(Map<String, dynamic> m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this message?'),
        content: const Text(
            'It will be removed for both of you. They will see that a '
            'message was deleted.'),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          SoftButton.destructive(
            label: 'Delete',
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final res = await _client.delete(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/chat/'
            '${widget.matchId}/messages/${m['id']}'
            '?email=${Uri.encodeComponent(widget.email)}'),
      ).timeout(http.kRequestTimeout);
      if (!mounted) return;
      if (res.statusCode == 200) {
        _change(m, (now) {
          now['deleted'] = true;
          now['text'] = '';
          now['audio_url'] = null;
          now['trip'] = null;
          now['likes'] = 0;
          now['liked_by_me'] = false;
        });
      } else {
        String detail = 'Could not delete.';
        try {
          detail = (jsonDecode(res.body)['detail'] ?? detail).toString();
        } catch (_) {}
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(detail)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(
                content: Text(LoadOutcome.failed(classifyError(e)).message)));
      }
    }
  }

  /// Sits above the composer while a reply is being written, so what you are
  /// answering stays visible as you type it.
  Widget _replyBar() {
    final r = _replyingTo!;
    final isVoice = (r['audio_url'] ?? '').toString().isNotEmpty;
    return Container(
      width: double.infinity,
      color: GoYo.ground,
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
        decoration: BoxDecoration(
          color: GoYo.surfaceInset,
          borderRadius: BorderRadius.circular(GoYoRadius.chip),
          border: Border(left: BorderSide(color: GoYo.verdigris, width: 3)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    r['mine'] == true
                        ? 'Replying to yourself'
                        : 'Replying to ${widget.other['display_name'] ?? 'them'}',
                    style: GoYoType.caption.copyWith(
                        fontWeight: FontWeight.w700, color: GoYo.accent),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (isVoice)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Icon(Icons.mic_rounded,
                              size: GoYoIconSize.small, color: GoYo.textMuted),
                        ),
                      Expanded(
                        child: Text(
                          isVoice
                              ? 'Voice note'
                              : (r['text'] ?? '').toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              GoYoType.caption,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Cancel reply',
              icon: Icon(Icons.close_rounded, size: GoYoIconSize.regular, color: GoYo.textMuted),
              onPressed: () => setState(() => _replyingTo = null),
            ),
          ],
        ),
      ),
    );
  }

  // ── Voice notes ────────────────────────────────────────────────────────
  bool _recording = false;
  int _recordSecs = 0;
  Timer? _recordTimer;

  Future<void> _startRecording() async {
    if (_recording || _sending) return;
    // No key, no voice note. A text message falls back to plaintext when the
    // other side has no key yet; a recording of someone's voice does not get
    // that fallback, so refuse rather than send it in the clear.
    if (!await ConnectCrypto.ready(widget.matchId)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Still setting up this chat — try again in a moment.')));
      return;
    }
    if (!await ConnectCrypto.unlock(reason: 'Confirm it is you to record')) {
      return;
    }
    if (!await VoiceNoteService.start()) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Microphone permission is needed to record.')));
      return;
    }
    HapticFeedback.mediumImpact();
    if (!mounted) return;
    setState(() {
      _recording = true;
      _recordSecs = 0;
    });
    _recordTimer?.cancel();
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _recordSecs++);
      // Stop at the cap ourselves rather than letting the server reject an
      // upload the user already waited through.
      if (_recordSecs >= VoiceNoteService.maxSeconds) {
        _finishRecording(send: true);
      }
    });
  }

  Future<void> _finishRecording({required bool send}) async {
    if (!_recording) return;
    _recordTimer?.cancel();
    final secs = _recordSecs;
    setState(() {
      _recording = false;
      _recordSecs = 0;
    });

    // Under a second is almost always a mis-press, and sending it would just
    // put a blip in the conversation neither person wanted.
    if (!send || secs < 1) {
      await VoiceNoteService.cancel();
      return;
    }

    setState(() => _sending = true);
    try {
      final upload = await VoiceNoteService.stopAndUpload(
        senderEmail: widget.email,
        matchId: widget.matchId,
        seconds: secs,
      );
      if (upload == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text("Voice note couldn't be sent.")));
        }
        return;
      }
      final res = await http.post(
        Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/chat/${widget.matchId}/messages'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'sender_email': widget.email,
          'text': '',
          'encrypted': false,
          'audio_url': upload.url,
          'audio_secs': upload.seconds,
          'reply_to_id': _replyingTo?['id'],
        }),
      );
      if (res.statusCode == 200 && mounted) {
        final sent = Map<String, dynamic>.from(jsonDecode(res.body));
        sent['audio_url'] = upload.url;
        sent['audio_secs'] = upload.seconds;
        setState(() {
          _put(sent);
          _replyingTo = null;
        });
        _scrollToEnd();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(LoadOutcome.failed(classifyError(e)).message)));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// The context menu for a message: an Apple-style floating card rather than
  /// a bottom sheet.
  ///
  /// A sheet slides up from the bottom of the screen with no relationship to
  /// the message it acts on. This scales up out of the bubble that was
  /// pressed, over a dimmed and blurred conversation, so what you touched and
  /// what appeared are obviously the same thing.
  ///
  /// Delete is last and red. There is no undo for it, so the finger has to
  /// travel past every safe action to reach it.
  Future<void> _messageActions(Map<String, dynamic> m,
      {Rect? rect, Widget? lifted}) {
    final text = (m['text'] ?? '').toString();
    final isVoice = (m['audio_url'] ?? '').toString().isNotEmpty;
    final mine = m['mine'] == true;
    final liked = m['liked_by_me'] == true;
    final hasWords = !isVoice && text.isNotEmpty && m['undecryptable'] != true;
    final editable = _stillEditable(m);
    final trip = SharedTripCard.fromJson(m['trip']);

    return ActionPopover.show(
      context: context,
      liftedRect: rect,
      liftedChild: lifted,
      actions: [
        PopoverAction(
          icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          label: liked ? 'Unlike' : 'Like',
          onSelected: () => _toggleLike(m),
        ),
        PopoverAction(
          icon: Icons.reply_rounded,
          label: 'Reply',
          onSelected: () => setState(() => _replyingTo = m),
        ),
        if (trip != null)
          ...tripActions(context, trip,
              messageId: m['id'] as int,
              group: false,
              origin: rect,
              onStopped: () => _change(
                  m, (now) => now['trip'] = {'shared': false, 'mine': true})),
        if (hasWords && trip == null)
          PopoverAction(
            icon: Icons.copy_rounded,
            label: 'Copy',
            onSelected: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Copied'),
                  duration: Duration(seconds: 1)));
            },
          ),
        if (mine && editable && !isVoice && trip == null)
          PopoverAction(
            icon: Icons.edit_rounded,
            label: 'Edit',
            onSelected: () => _editMessage(m),
          ),
        if (!mine && !isVoice)
          PopoverAction(
            icon: Icons.flag_rounded,
            label: 'Report',
            onSelected: () => _reportMessage(m),
          ),
        if (mine && editable)
          PopoverAction(
            icon: Icons.delete_rounded,
            label: 'Delete',
            destructive: true,
            onSelected: () => _deleteMessage(m),
          ),
      ],
    );
  }

  Future<void> _openTrip(Map<String, dynamic> m) async {
    final trip = SharedTripCard.fromJson(m['trip']);
    if (trip == null || !await openSharedTrip(context, trip)) return;
    if (!mounted || _locked) return;
    final now = _current(m);
    if (now['deleted'] != true) setState(() => _replyingTo = now);
  }

  Future<void> _shareSaved() async {
    final sent = await shareSavedTrip(context,
        anchorKey: _addKey,
        to: TripChat.friend(
            widget.matchId, (widget.other['display_name'] ?? 'Friend').toString(),
            photoUrl: GroupPerson.fromMatch({'other': widget.other})?.photoUrl));
    if (sent && mounted) await _fetch();
  }

  /// Report one message. Its text is the plaintext as it was displayed —
  /// on an encrypted chat this device holds the only readable copy, so it
  /// travels with the report or moderators have nothing to judge.
  Future<void> _reportMessage(Map<String, dynamic> m) async {
    final text = (m['text'] ?? '').toString();
    final reason = await askReportReason(context,
        title: 'Report this message', quoted: text);
    if (reason == null || !mounted) return;
    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/report-message'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'reporter_email': widget.email,
          'match_id': widget.matchId,
          'reason': reason,
          'message_text': text,
          // Which one it is, so that a trip is judged by what is in it.
          'message_id': m['id'],
        }),
      );
    } catch (_) {
      // Swallowed on purpose: telling someone their report failed to send
      // invites them to give up on reporting. It is queued in their mind as
      // done, and the block below is the part that protects them now.
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Reported. Our team will review this conversation.')));
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    // Once a message is sealed the server cannot read it, so its own filter
    // never gets a look. Check here instead, before encrypting.
    if (MessageFilter.isInappropriate(text)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('That message breaks the community guidelines.')));
      return;
    }
    setState(() => _sending = true);
    try {
      // Sealed to their key before it leaves the phone. If they have not
      // published one yet — an older build, or a profile made before this
      // existed — the message goes in the clear rather than not at all, and
      // the banner above the conversation says which is happening.

      String? sealed;
      try {
        {
          if (!await ConnectCrypto.unlock(
              reason: 'Confirm it is you before sending')) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Not sent — unlock to use this chat.')));
            }
            return;
          }
        }
        sealed = await ConnectCrypto.encrypt(widget.matchId, text);
      } on ConnectLockedException {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Not sent — unlock to use this chat.')));
        }
        return;
      }
      final res = await _client.post(
        Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/chat/${widget.matchId}/messages'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'sender_email': widget.email,
          'text': sealed ?? text,
          'encrypted': sealed != null,
          'reply_to_id': _replyingTo?['id'],
        }),
      ).timeout(http.kRequestTimeout);
      if (res.statusCode == 200 && mounted) {
        _input.clear();
        final sent = Map<String, dynamic>.from(jsonDecode(res.body));
        // Show what was typed, not the blob we just sent.
        sent['text'] = text;
        sent['encrypted'] = false;
        // The server does not echo the quote back, and re-fetching the whole
        // conversation just to draw it would be a round trip for something
        // already on screen.
        if (_replyingTo != null) {
          sent['reply_to'] = {
            'id': _replyingTo!['id'],
            'mine': _replyingTo!['mine'],
            'text': (_replyingTo!['audio_url'] ?? '').toString().isNotEmpty
                ? 'Voice note'
                : (_replyingTo!['text'] ?? '').toString(),
            'voice': (_replyingTo!['audio_url'] ?? '').toString().isNotEmpty,
            'encrypted': false,
          };
        }
        setState(() {
          _put(sent);
          _replyingTo = null;
        });
        _scrollToEnd();
      } else if (mounted) {
        String detail = 'Message not sent.';
        try {
          detail = (jsonDecode(res.body)['detail'] ?? detail).toString();
        } catch (_) {}
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(detail)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(LoadOutcome.failed(classifyError(e)).message)));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 'dp' is the account picture the API returns; a 'profile' key never
    // existed server-side, so this chat header showed no avatar at all.
    final img = (widget.other['images'] ?? {})['dp'] ??
        (widget.other['images'] ?? {})['main'];
    return Scaffold(
      backgroundColor: GoYo.ground,
      appBar: AppBar(
        backgroundColor: GoYo.ground,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        iconTheme: IconThemeData(color: GoYo.ink),
        leadingWidth: 60,
        leading: const Padding(
          padding: EdgeInsets.only(left: GoYoSpace.lg),
          child: Center(child: SoftIconButton.back()),
        ),
        title: Row(
          children: [
            UserAvatar(
              path: img,
              radius: 17,
              background: GoYo.surfaceInset,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(widget.other['display_name'] ?? 'Chat',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoYoType.heading),
            ),
          ],
        ),
        actions: [
          // The lock is the only visible sign that anything changed, so it has
          // to be tappable — a padlock nobody can interrogate is decoration.
          IconButton(
            tooltip: 'Encryption',
            onPressed: _showEncryptionInfo,
            icon: Icon(
              _encrypted
                  ? Icons.lock_rounded
                  : Icons.lock_open_rounded,
              size: GoYoIconSize.regular,
              color: GoYo.accent,
            ),
          ),
          // Matched users can open each other's full profile.
          IconButton(
            tooltip: 'View profile',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => _MatchProfilePage(
                      viewerEmail: widget.email,
                      otherEmail: widget.other['id']),
                ),
              );
            },
            icon: Icon(Icons.account_circle_rounded,
                size: GoYoIconSize.large, color: GoYo.accent),
          ),
          // Harassment usually happens mid-conversation, so blocking has to be
          // reachable from here — not only from the Discover deck.
          IconButton(
            key: _moreKey,
            tooltip: 'More',
            icon: Icon(Icons.more_vert_rounded, color: GoYo.ink),
            onPressed: () => ActionPopover.show(
              context: context,
              anchorKey: _moreKey,
              actions: [
                PopoverAction(
                  icon: _muted
                      ? Icons.notifications_active_rounded
                      : Icons.notifications_off_rounded,
                  label: _muted
                      ? 'Turn notifications back on'
                      : 'Mute notifications',
                  onSelected: _muted ? () => _setMuted(false) : _chooseMute,
                ),
                PopoverAction(
                  icon: Icons.block_rounded,
                  label: 'Block',
                  destructive: true,
                  onSelected: _confirmBlock,
                ),
              ],
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _loading
                ? Center(
                    child: CircularProgressIndicator(color: GoYo.accent))
                : _locked
                    ? _lockedPanel()
                    : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    itemCount: _messages.length,
                    itemBuilder: (_, i) {
                      final m = _messages[i];
                      return MessageBubble(
                        key: ValueKey(m['id'] ?? i),
                        message: m,
                        matchId: widget.matchId,
                        trip: SharedTripCard.fromJson(m['trip']),
                        onOpenTrip: () => _openTrip(m),
                        onReply: () => setState(() => _replyingTo = m),
                        onLike: () => _toggleLike(m),
                        onMenu: (rect, lifted) =>
                            _messageActions(m, rect: rect, lifted: lifted),
                      );
                    },
                  ),
          ),
          if (!_locked && _replyingTo != null) _replyBar(),
          if (!_locked && _recording)
            Container(
              width: double.infinity,
              color: GoYo.dangerTint,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.fiber_manual_record_rounded,
                      size: GoYoIconSize.small, color: GoYo.danger),
                  const SizedBox(width: 8),
                  Text('Recording  ${_recordSecs}s',
                      style: GoYoType.strongSmall.copyWith(color: GoYo.danger)),
                  const Spacer(),
                  Text('release to send · slide away to cancel',
                      style: GoYoType.caption),
                ],
              ),
            ),
          if (!_locked)
            SafeArea(
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              color: GoYo.ground,
              child: Row(
                children: [
                  SoftIconButton(
                    key: _addKey,
                    icon: Icons.add_rounded,
                    tooltip: 'Share a saved trip',
                    circle: true,
                    onPressed: _recording ? null : _shareSaved,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _input,
                      style: GoYoType.body,
                      minLines: 1,
                      maxLines: 4,
                      // The server caps a message at 2000 characters, and this
                      // had no cap at all -- so a pasted 100k-character blob
                      // was accepted, run through message_filter's O(tokens x
                      // 23) scan on the UI thread, and posted to be rejected.
                      // counterText is blanked so the counter only appears as
                      // the limit approaches rather than sitting under every
                      // message.
                      maxLength: 2000,
                      buildCounter: (context,
                              {required currentLength,
                              required isFocused,
                              required maxLength}) =>
                          currentLength > 1800
                              ? Text('$currentLength / $maxLength',
                                  style: GoYoType.caption)
                              : null,
                      cursorColor: GoYo.accent,
                      decoration: softInputDecoration(
                        hint: 'Message…',
                        radius: GoYoRadius.card,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                      ),
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Mic while there is nothing typed, send once there is. Two
                  // permanent buttons in a row this narrow leaves the text
                  // field too cramped to read what you are writing.
                  if (_input.text.trim().isEmpty && !_sending)
                    // Hold-to-record needs the long-press start, end and
                    // cancel, which a plain button does not expose; the face
                    // is the same filled circle as Send.
                    Semantics(
                      button: true,
                      label: 'Voice note. Hold to record',
                      child: GestureDetector(
                        onLongPressStart: (_) => _startRecording(),
                        onLongPressEnd: (_) => _finishRecording(send: true),
                        onLongPressCancel: () => _finishRecording(send: false),
                        onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                                content: Text('Hold to record a voice note'),
                                duration: Duration(seconds: 2))),
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: SoftSurface(
                            color: _recording ? GoYo.danger : GoYo.ctaFill,
                            radius: 22,
                            pressed: _recording,
                            child: Icon(
                                _recording
                                    ? Icons.mic_rounded
                                    : Icons.mic_none_rounded,
                                size: GoYoIconSize.regular,
                                color: _recording ? GoYo.onDanger : GoYo.onCta),
                          ),
                        ),
                      ),
                    )
                  else
                    SoftIconButton(
                      icon: Icons.send_rounded,
                      tooltip: 'Send',
                      filled: true,
                      circle: true,
                      busy: _sending,
                      onPressed: _send,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Match profile — basic details + contributions + traveled places
// ═══════════════════════════════════════════════════════════════════════════
class _MatchProfilePage extends StatefulWidget {
  final String viewerEmail;
  final String otherEmail;

  const _MatchProfilePage(
      {required this.viewerEmail, required this.otherEmail});

  @override
  State<_MatchProfilePage> createState() => _MatchProfilePageState();
}

class _MatchProfilePageState extends State<_MatchProfilePage> {
  Map<String, dynamic>? _details;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/profile/${Uri.encodeComponent(widget.otherEmail)}/details'
          '?viewer=${Uri.encodeComponent(widget.viewerEmail)}'));
      if (!mounted) return;
      if (res.statusCode == 200) {
        setState(() {
          _details = Map<String, dynamic>.from(jsonDecode(res.body));
          _loading = false;
        });
      } else {
        String detail = 'Could not load profile (${res.statusCode}).';
        try {
          detail = jsonDecode(res.body)['detail'] ?? detail;
        } catch (_) {}
        setState(() {
          _error = detail;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Network error: $e';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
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
        title: Text('Traveller profile',
            style: GoYoType.heading),
      ),
      body: _loading
          ? Center(
              child: CircularProgressIndicator(color: GoYo.accent))
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(_error!,
                        textAlign: TextAlign.center,
                        style:
                            GoYoType.subtle),
                  ),
                )
              : _body(),
    );
  }

  Widget _body() {
    final d = _details!;
    final images = Map<String, dynamic>.from(d['images'] ?? {});
    final main = images['main'] as String?;
    final dp = images['dp'] as String?;
    final interests = (d['interests'] as List? ?? []).cast<String>();
    final contributions = (d['contributions'] as List? ?? [])
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final traveled = (d['traveled_places'] as List? ?? []).cast<String>();

    return ListView(
      padding: const EdgeInsets.only(bottom: 40),
      children: [
        if (ApiConfig.mediaUrl(main) != null)
          ClipRRect(
            borderRadius:
                const BorderRadius.vertical(bottom: Radius.circular(GoYoRadius.sheet)),
            // Full size, the medium copy (on disk from the deck card) shown
            // while it loads.
            // A photo that fails leaves no hero, as before, not an empty block.
            child: PeopleImage(
                path: main,
                size: ImageVariant.full,
                height: 260,
                width: double.infinity,
                failed: const SizedBox.shrink()),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          child: Row(
            children: [
              UserAvatar(
                path: dp,
                radius: 26,
                background: GoYo.surfaceInset,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${d['first_name'] ?? ''}, ${d['age'] ?? ''}',
                      style: GoYoType.title,
                    ),
                    Text(
                      [
                        if (d['gender'] != null)
                          '${d['gender']}'.replaceRange(0, 1,
                              '${d['gender']}'[0].toUpperCase()),
                        if ((d['home_name'] ?? '').toString().isNotEmpty)
                          d['home_name'],
                      ].join(' · '),
                      style:
                          GoYoType.caption,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if ((d['bio'] ?? '').toString().isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: Text(d['bio'],
                style:
                    GoYoType.subtle.copyWith(color: GoYo.ink, height: 1.4)),
          ),
        _buildAboutMeDetails(d),
        if (interests.isNotEmpty) ...[
          _sectionTitle('Interests'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: interests
                  .map((i) => SoftPill(label: i, tone: SoftTone.accent))
                  .toList(),
            ),
          ),
        ],
        // Contributions: only shown when they actually added images/places.
        if (contributions.isNotEmpty) ...[
          _sectionTitle(
              'Contributions · ${d['contribution_count'] ?? contributions.length}'),
          SizedBox(
            height: 130,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: contributions.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (_, i) {
                final c = contributions[i];
                final img = c['image_url'] as String?;
                return SizedBox(
                  width: 120,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(GoYoRadius.chip),
                          // A place photo, so PlaceImage's thumb: 120 px wide
                          // here, and it decoded the full original.
                          child: ApiConfig.mediaUrl(img) != null
                              ? PlaceImage(
                                  path: img,
                                  size: ImageVariant.thumb,
                                  width: 120)
                              : Container(
                                  color: GoYo.surfaceInset,
                                  child: Center(
                                      child: Icon(Icons.landscape_rounded,
                                          size: GoYoIconSize.large,
                                          color: GoYo.textMuted))),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(c['place_name'] ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoYoType.caption.copyWith(
                              fontWeight: FontWeight.w700, color: GoYo.ink)),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
        if (traveled.isNotEmpty) ...[
          _sectionTitle('Places travelled'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: traveled
                  .map((t) =>
                      SoftPill(label: t, icon: Icons.where_to_vote_rounded))
                  .toList(),
            ),
          ),
        ],
        if ((d['member_since'] ?? '').toString().isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Text('GoYo member since ${d['member_since']}',
                style: GoYoType.caption),
          ),
      ],
    );
  }

  Widget _buildAboutMeDetails(Map<String, dynamic> d) {
    final jobTitle = d['job_title']?.toString();
    final work = d['work']?.toString();
    String? jobWork;
    if (jobTitle != null && jobTitle.isNotEmpty && work != null && work.isNotEmpty) {
      jobWork = "$jobTitle at $work";
    } else if (jobTitle != null && jobTitle.isNotEmpty) {
      jobWork = jobTitle;
    } else if (work != null && work.isNotEmpty) {
      jobWork = work;
    }

    final education = d['education']?.toString();
    final ethnicity = d['ethnicity']?.toString();
    final diet = d['diet']?.toString();
    final languages = d['languages'] as List?;
    final drinking = d['drinking']?.toString();
    final smoking = d['smoking']?.toString();
    final drugs = d['drugs']?.toString();

    final List<Widget> details = [];

    void addDetail(IconData icon, String label, String value) {
      if (value.isNotEmpty && value != 'Prefer not to say') {
        details.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Icon(icon, size: GoYoIconSize.small, color: GoYo.accent),
                const SizedBox(width: 10),
                Text(
                  "$label: ",
                  style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted),
                ),
                Expanded(
                  child: Text(
                    value,
                    style: GoYoType.strongSmall,
                  ),
                ),
              ],
            ),
          ),
        );
      }
    }

    if (jobWork != null && jobWork.isNotEmpty) {
      addDetail(Icons.work_rounded, 'Work', jobWork);
    }
    if (education != null && education.isNotEmpty) {
      addDetail(Icons.school_rounded, 'Education', education);
    }
    if (ethnicity != null && ethnicity.isNotEmpty) {
      addDetail(Icons.people_rounded, 'Ethnicity', ethnicity);
    }
    if (diet != null && diet.isNotEmpty) {
      addDetail(Icons.restaurant_rounded, 'Diet', diet);
    }
    if (languages != null && languages.isNotEmpty) {
      addDetail(Icons.translate_rounded, 'Languages', languages.join(', '));
    }
    if (drinking != null && drinking.isNotEmpty) {
      addDetail(Icons.local_bar_rounded, 'Drinking', drinking);
    }
    if (smoking != null && smoking.isNotEmpty) {
      addDetail(Icons.smoking_rooms_rounded, 'Smoking', smoking);
    }
    if (drugs != null && drugs.isNotEmpty) {
      addDetail(Icons.warning_rounded, 'Drugs', drugs);
    }

    if (details.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle('About me'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: SoftSurface(
            radius: GoYoRadius.card,
            padding: const EdgeInsets.all(14),
            child: Column(
              children: details,
            ),
          ),
        ),
      ],
    );
  }

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
        child: Text(text,
            style: GoYoType.strong),
      );
}
