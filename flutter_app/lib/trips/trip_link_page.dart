/// What is behind a link to a trip, for whoever opened it.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../groups/group_api.dart';
import '../services/app_routing.dart';
import '../services/connect_service.dart';
import '../widgets/soft.dart';
import '../widgets/user_avatar.dart';
import 'shared_trip_page.dart';
import 'trip_link_api.dart';

/// Turns into the trip as soon as it may be read. Until then it says whose it
/// is, and nothing of the trip, which the server does not tell it either.
class TripLinkPage extends StatefulWidget {
  const TripLinkPage({super.key, required this.token, required this.email});

  final String token;
  final String email;

  @override
  State<TripLinkPage> createState() => _TripLinkPageState();
}

class _TripLinkPageState extends State<TripLinkPage> {
  static const _api = TripLinkApi();

  TripLinkAnswer? _answer;
  GroupFailure? _failure;
  bool _asking = false;
  bool _looking = false;
  late final AppLifecycleListener _life;
  StreamSubscription<Map<String, dynamic>>? _events;

  @override
  void initState() {
    super.initState();
    _look();
    // Their request may be accepted while this waits here.
    _life = AppLifecycleListener(onResume: _lookAgain);
    _events = ConnectService.instance.events.listen((event) {
      if (const {'match', ConnectService.ready}.contains(event['type'])) {
        _lookAgain();
      }
    });
  }

  @override
  void dispose() {
    _life.dispose();
    _events?.cancel();
    super.dispose();
  }

  /// Quietly: a failure leaves what is shown.
  void _lookAgain() {
    final answer = _answer;
    if (answer is TripLinkStranger && !_asking) _look();
  }

  Future<void> _look() async {
    if (_looking) return;
    _looking = true;
    if (_failure != null) setState(() => _failure = null);
    try {
      await _show(await _api.open(widget.token));
    } on GroupFailure catch (e) {
      await _keepForSignIn(e);
      if (mounted && _answer == null) setState(() => _failure = e);
    } finally {
      _looking = false;
    }
  }

  Future<void> _ask() async {
    setState(() {
      _asking = true;
      _failure = null;
    });
    try {
      await _show(await _api.ask(widget.token));
    } on GroupFailure catch (e) {
      await _keepForSignIn(e);
      if (mounted) setState(() => _failure = e);
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  /// Their session had ended, which nobody knew until now. This page goes with
  /// it, and the link waits as for anybody who is signed out.
  Future<void> _keepForSignIn(GroupFailure e) async {
    if (e.status == 401) await WaitingTripLink.hold(widget.token);
  }

  Future<void> _show(TripLinkAnswer answer) async {
    // Kept until they have a card, also when they leave this page to make it.
    if (answer is TripLinkNeedsCard) {
      await WaitingTripLink.hold(widget.token, forCard: true);
    }
    if (mounted) setState(() => _answer = answer);
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    if (_answer case TripLinkOpen(:final ref)) {
      return SharedTripPage(ref: ref, email: widget.email, byLink: true);
    }
    final gutter =
        GoYoLayout.sideGutterOf(context, maxWidth: GoYoLayout.formMaxWidth);
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, GoYoSpace.md, gutter, 0),
              child: const SoftPageHeader(title: 'Shared trip'),
            ),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                      horizontal: gutter, vertical: GoYoSpace.lg),
                  child: _body(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body() => switch (_answer) {
        null when _failure != null => SoftNotice.error(
            title: "Couldn't open this link",
            message: _failure!.message,
            action: SoftButton.secondary(
                label: 'Try again', compact: true, onPressed: _look),
          ),
        // An open one is shown as the trip (build).
        null || TripLinkOpen() => CircularProgressIndicator(color: GoYo.accent),
        TripLinkGone() => const SoftEmptyState(
            icon: Icons.link_off_rounded,
            title: "This link doesn't work any more",
            message: 'Whoever sent it may have stopped it, or it is more than '
                '30 days old. Ask them for a new one.',
          ),
        TripLinkNeedsCard() => SoftEmptyState(
            icon: Icons.badge_rounded,
            title: 'Make your traveller card first',
            message: 'Trips are shared between travellers who are connected. '
                'Make your card in Connect and this trip opens after it.',
            action: SoftButton.primary(
              label: 'Make my card',
              onPressed: () =>
                  AppRouting.openTab.value = NotificationTarget.connect,
            ),
          ),
        final TripLinkStranger from => _stranger(from),
      };

  Widget _stranger(TripLinkStranger from) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          UserAvatar(path: from.photoUrl, radius: 44),
          const SizedBox(height: GoYoSpace.lg),
          Text('${from.name} shared a trip with you',
              textAlign: TextAlign.center, style: GoYoType.title),
          const SizedBox(height: GoYoSpace.sm),
          Text(
              from.asked
                  ? 'The trip opens here once ${from.name} accepts.'
                  : 'Connect with ${from.name} to open it. They see your '
                      'traveller card and decide.',
              textAlign: TextAlign.center,
              style: GoYoType.subtle),
          const SizedBox(height: GoYoSpace.xl),
          if (_failure != null) ...[
            SoftNotice.error(message: _failure!.message),
            const SizedBox(height: GoYoSpace.md),
          ],
          if (from.asked)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.hourglass_top_rounded,
                    size: GoYoIconSize.small, color: GoYo.accent),
                const SizedBox(width: GoYoSpace.sm),
                Flexible(
                  child: Text('Waiting for ${from.name} to accept',
                      style: GoYoType.strongSmall),
                ),
              ],
            )
          else
            SoftButton.primary(
              label: 'Ask to connect',
              icon: Icons.person_add_alt_rounded,
              expand: true,
              loading: _asking,
              onPressed: _ask,
            ),
        ],
      );
}
