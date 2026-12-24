/// Sending a copy of a trip to friends and groups, or a link to it elsewhere.
library;

import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../groups/group_api.dart';
import '../groups/group_tiles.dart';
import '../models/place_model.dart';
import '../services/connect_crypto.dart';
import '../widgets/soft.dart';
import '../widgets/user_avatar.dart';
import 'shared_trip.dart';
import 'trip_card.dart';
import 'trip_link_api.dart';
import 'trip_links_section.dart';
import 'trip_share_api.dart';

/// Pops with true once it was sent.
class ShareTripPage extends StatefulWidget {
  const ShareTripPage({
    super.key,
    required this.email,
    required this.plan,
    required this.payload,
    this.coverUrl,
    this.only,
  });

  final String email;
  final ItineraryPlan plan;

  /// The request the plan was built from. The server takes from it only what
  /// may be shown.
  final Map<String, dynamic>? payload;

  /// The photo the card will have, as near as this side can tell.
  final String? coverUrl;

  /// The chat they came from, to send it there and nowhere else.
  final TripChat? only;

  @override
  State<ShareTripPage> createState() => _ShareTripPageState();
}

class _ShareTripPageState extends State<ShareTripPage> {
  static const _api = TripShareApi();

  late final String? _destination = tripDestination(widget.payload);
  late final _title = TextEditingController(
      text: suggestedTripTitle(_destination, widget.plan.days.length));
  final _search = TextEditingController();

  /// One for the whole page, so that however often they try, it is sent once.
  final String _clientId = newClientId();

  List<TripChat>? _chats;

  /// Why there are no chats at all, and why the groups among them are missing.
  GroupFailure? _failure, _groupsFailure;

  /// By [TripChat.id].
  final _to = <String, TripChat>{};
  bool _includeStay = false;
  bool _sending = false;
  String? _problem;

  /// A try failed in a way that does not say whether it was sent. If it was,
  /// the next one sends nothing and is answered with it, so until one says, a
  /// change to what is sent would be lost without a word: nothing can be
  /// changed.
  bool _unsure = false;

  bool get _frozen => _sending || _unsure;

  @override
  void initState() {
    super.initState();
    final only = widget.only;
    if (only == null) {
      _load();
    } else {
      _to[only.id] = only;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_failure != null || _groupsFailure != null) {
      setState(() => _failure = _groupsFailure = null);
    }
    try {
      final (:chats, :failure) = await _api.chats(widget.email);
      if (!mounted) return;
      setState(() {
        _chats = chats;
        _groupsFailure = failure;
      });
    } on GroupFailure catch (e) {
      if (mounted) setState(() => _failure = e);
    }
  }

  void _toggle(TripChat chat) {
    if (_to.remove(chat.id) == null) {
      if (_to.length >= TripShareApi.maxChats) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(
              content: Text('You can share with up to '
                  '${TripShareApi.maxChats} chats at a time.')));
        return;
      }
      _to[chat.id] = chat;
    }
    setState(() {});
  }

  /// Whether [status] says for certain that this trip was not sent, now or by
  /// an earlier try. The server looks for that one first, except when it turns
  /// the traveller away or has been asked too often.
  bool _settles(int? status) =>
      status != null &&
      status >= 400 &&
      status < 500 &&
      (!_unsure || !const {401, 403, 408, 429}.contains(status));

  String _orSent(String problem) => _unsure
      ? '$problem It may have been sent already. Trying again will not send it '
          'twice.'
      : problem;

  Future<void> _send() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _problem = null;
    });
    String problem;
    try {
      if (!await ConnectCrypto.unlock(reason: 'Confirm it is you to share')) {
        throw const ConnectLockedException();
      }
      final sent = await _api.share(
        clientId: _clientId,
        title: _title.text.trim(),
        plan: widget.plan,
        payload: widget.payload,
        includeStay: _includeStay,
        to: _to.values.toList(),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(sent == 1 && _to.length == 1
              ? 'Shared with ${_to.values.single.name}'
              : 'Shared in $sent ${sent == 1 ? 'chat' : 'chats'}')));
      Navigator.pop(context, true);
      return;
    } on ConnectLockedException {
      problem = 'Unlock your messages to share this trip.';
    } on TripNotSent catch (e) {
      // This try sent nothing. An earlier one may have, as before.
      problem = _orSent(e.why.message);
    } on GroupFailure catch (e) {
      _unsure = !_settles(e.status);
      problem = _orSent(e.message);
    }
    if (mounted) {
      setState(() {
        _sending = false;
        _problem = problem;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final gutter =
        GoYoLayout.sideGutterOf(context, maxWidth: GoYoLayout.formMaxWidth);
    final ready = _title.text.trim().isNotEmpty && _to.isNotEmpty;
    return PopScope(
      // The answer would come back to a page that is gone.
      canPop: !_sending,
      child: Scaffold(
        backgroundColor: GoYo.ground,
        body: SafeArea(
          child: Column(
            children: [
              const SizedBox(height: GoYoSpace.md),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: gutter),
                child: SoftPageHeader(
                  title: 'Share trip',
                  onBack: () => Navigator.maybePop(context),
                ),
              ),
              const SizedBox(height: GoYoSpace.sm),
              Expanded(child: _content(gutter)),
              if (_problem != null)
                Padding(
                  padding: EdgeInsets.fromLTRB(gutter, GoYoSpace.sm, gutter, 0),
                  child: SoftNotice.error(message: _problem!),
                ),
              Padding(
                padding: EdgeInsets.symmetric(
                    horizontal: gutter, vertical: GoYoSpace.md),
                child: SoftButton.primary(
                  label: _unsure
                      ? 'Try again'
                      : _to.length > 1
                          ? 'Send to ${_to.length} chats'
                          : 'Send',
                  icon: Icons.send_rounded,
                  expand: true,
                  loading: _sending,
                  onPressed: ready ? _send : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _content(double gutter) {
    final chats = _chats, failure = _failure;
    final wanted = _search.text.trim().toLowerCase();
    final shown = [
      for (final c in chats ?? const <TripChat>[])
        if (c.name.toLowerCase().contains(wanted)) c,
    ];
    return CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      // Inside what scrolls, which would cut the shadows off at the gutter.
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: SliverMainAxisGroup(slivers: [
            SliverToBoxAdapter(child: _header()),
            if (widget.only case final only?)
              SliverToBoxAdapter(child: _person(only))
            else if (failure != null)
              SliverToBoxAdapter(
                child: failure.gone
                    ? const SoftEmptyState(
                        icon: Icons.badge_rounded,
                        title: 'Make your traveller card first',
                        message: 'You share trips with the friends you make in '
                            'Connect. Open it to make your card.',
                      )
                    : SoftNotice.error(
                        title: "Couldn't load your chats",
                        message: failure.message,
                        action: SoftButton.secondary(
                            label: 'Try again', compact: true, onPressed: _load),
                      ),
              )
            else if (chats == null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(GoYoSpace.xxl),
                  child: Center(
                      child: CircularProgressIndicator(color: GoYo.accent)),
                ),
              )
            else ...[
              if (_groupsFailure != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: GoYoSpace.sm),
                    child: SoftNotice.error(
                      title: "Couldn't load your groups",
                      message: _groupsFailure!.message,
                      action: SoftButton.secondary(
                          label: 'Try again', compact: true, onPressed: _load),
                    ),
                  ),
                ),
              if (chats.isEmpty && _groupsFailure == null)
                const SliverToBoxAdapter(
                  child: SoftEmptyState(
                    icon: Icons.person_add_alt_rounded,
                    title: 'Nobody to share with yet',
                    message: 'You can share with travellers you are connected with '
                        'and with your groups. Find some in Connect.',
                  ),
                ),
              if (chats.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: GoYoSpace.sm),
                    child: SoftField(
                      controller: _search,
                      hint: 'Search friends and groups',
                      prefixIcon: Icons.search_rounded,
                      textInputAction: TextInputAction.search,
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ),
              if (chats.isNotEmpty && shown.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(GoYoSpace.xl),
                    child: Text('No friend or group by that name.',
                        textAlign: TextAlign.center, style: GoYoType.subtle),
                  ),
                ),
              SliverList.builder(
                itemCount: shown.length,
                itemBuilder: (context, i) => _row(shown[i]),
              ),
            ],
          ]),
        ),
      ],
    );
  }

  Widget _header() {
    final days = widget.plan.days;
    final title = _title.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: GoYoSpace.sm),
        Center(
          child: TripCard(
            trip: SharedTripCard(
              title: title.isEmpty ? 'Your trip' : title,
              destination: _destination,
              start: days.isEmpty ? null : DateTime.tryParse(days.first.date),
              end: days.isEmpty ? null : DateTime.tryParse(days.last.date),
              days: days.length,
              coverUrl: widget.coverUrl,
              shared: true,
              mine: true,
            ),
          ),
        ),
        const SizedBox(height: GoYoSpace.lg),
        SoftField(
          controller: _title,
          label: 'Title',
          enabled: !_frozen,
          maxLength: TripShareApi.maxTitle,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: GoYoSpace.md),
        SoftGroup(children: [
          SoftListRow.toggle(
            icon: Icons.night_shelter_rounded,
            title: "Include where we're staying",
            subtitle: _includeStay
                ? 'They see your stay and the time of each stop.'
                : 'They see the places in order, without your stay or times.',
            value: _includeStay,
            enabled: !_frozen,
            onChanged:
                _frozen ? null : (on) => setState(() => _includeStay = on),
          ),
        ]),
        const SizedBox(height: GoYoSpace.sm),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.xs),
          child: Text(
              'They get a copy as it is now. Your budget, your needs and who '
              'you travel with are never shared.',
              style: GoYoType.caption),
        ),
        // With no traveller card there is nobody to be asked as.
        if (widget.only == null && _failure?.gone != true) ...[
          const SizedBox(height: GoYoSpace.xl),
          TripLinksSection(
            enabled: title.isNotEmpty && !_sending,
            content: (title, _includeStay),
            make: _makeLink,
          ),
        ],
        const SizedBox(height: GoYoSpace.xl),
        Padding(
          padding:
              const EdgeInsets.only(left: GoYoSpace.xs, bottom: GoYoSpace.sm),
          child: Text(widget.only == null ? 'Share with' : 'Sharing with',
              style: GoYoType.strongSmall),
        ),
      ],
    );
  }

  Widget _row(TripChat chat) {
    final ticked = _to.containsKey(chat.id);
    return SoftPressable(
      key: ValueKey(chat.id),
      onTap: _frozen ? null : () => _toggle(chat),
      selected: ticked,
      scale: false,
      builder: (context, s) => AnimatedContainer(
        duration: GoYoMotion.press,
        decoration: BoxDecoration(
          color:
              s.pressed ? GoYo.ink.withValues(alpha: 0.05) : Colors.transparent,
          borderRadius: BorderRadius.circular(GoYoRadius.control),
        ),
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.sm, vertical: GoYoSpace.sm + 2),
        child: _person(
          chat,
          mark: Icon(
            ticked ? Icons.check_circle_rounded : Icons.circle_outlined,
            size: GoYoIconSize.large,
            color: ticked ? GoYo.accent : GoYo.textMuted,
          ),
        ),
      ),
    );
  }

  Future<TripLink> _makeLink(String clientId) => const TripLinkApi().make(
        clientId: clientId,
        title: _title.text.trim(),
        plan: widget.plan,
        payload: widget.payload,
        includeStay: _includeStay,
      );

  Widget _person(TripChat chat, {Widget? mark}) => Row(
        children: [
          chat.groupRef == null
              ? UserAvatar(path: chat.photoUrl, radius: 22)
              : GroupAvatar(photoUrl: chat.photoUrl, radius: 22),
          const SizedBox(width: GoYoSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(chat.name, style: GoYoType.strong),
                if (chat.people case final people?)
                  Text(peopleLine(people), style: GoYoType.caption),
              ],
            ),
          ),
          if (mark != null) ...[const SizedBox(width: GoYoSpace.sm), mark],
        ],
      );
}
