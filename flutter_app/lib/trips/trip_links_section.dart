/// Sending a trip outside GoYo, and the links that were sent before.
library;

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../app_theme.dart';
import '../groups/group_api.dart';
import '../widgets/soft.dart';
import 'shared_trip.dart';
import 'trip_link_api.dart';

/// A part of the page that shares a trip. Saved trips are only on the phone, so
/// the server cannot say which one a link was made from: it lists them all.
class TripLinksSection extends StatefulWidget {
  const TripLinksSection({
    super.key,
    required this.enabled,
    required this.content,
    required this.make,
  });

  final bool enabled;

  /// What [make] would put behind a link now, to tell one link from the next.
  final Object content;
  final Future<TripLink> Function(String clientId) make;

  /// The phone's own share menu, unless a test passes its own.
  @visibleForTesting
  static Future<void> Function(String text, Rect? origin) shareText =
      systemShare;

  static Future<void> systemShare(String text, Rect? origin) => SharePlus
      .instance
      .share(ShareParams(text: text, sharePositionOrigin: origin));

  @override
  State<TripLinksSection> createState() => _TripLinksSectionState();
}

class _TripLinksSectionState extends State<TripLinksSection> {
  static const _api = TripLinkApi();

  List<TripLink>? _links;
  bool _failed = false;

  /// How often one was made or stopped here. A list that was asked for before
  /// that may not have it.
  int _changes = 0;

  /// The links are folded away: whom to share with comes below them.
  bool _unfolded = false;
  bool _making = false;

  /// Being stopped.
  final _stopping = <String>{};
  String? _problem;

  /// For [TripLinksSection.content] as it was at the last try. The same again
  /// is the same link, whether or not the answer to that try arrived.
  Object? _madeOf;
  String _clientId = newClientId();
  TripLink? _made;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_failed) setState(() => _failed = false);
    try {
      List<TripLink> links;
      int before;
      do {
        before = _changes;
        links = await _api.list();
      } while (mounted && before != _changes);
      if (mounted) setState(() => _links = links);
    } on GroupFailure {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _share(BuildContext row) async {
    FocusScope.of(context).unfocus();
    // Where an iPad's share menu points.
    final box = row.findRenderObject() as RenderBox?;
    final origin = box != null && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    if (_madeOf != widget.content) {
      _madeOf = widget.content;
      _clientId = newClientId();
      _made = null;
    }
    setState(() {
      _making = true;
      _problem = null;
    });
    try {
      final link = _made ??= await widget.make(_clientId);
      _changes++;
      if (!mounted) return;
      if (!(_links ?? const []).any((l) => l.token == link.token)) {
        setState(() => _links = [link, ...?_links]);
      }
      await TripLinksSection.shareText(
          'I planned a trip on GoYo. Open it here: ${link.url}', origin);
    } on GroupFailure catch (e) {
      if (mounted) setState(() => _problem = e.message);
    } catch (_) {
      if (mounted) {
        setState(
            () => _problem = "Your phone's share menu didn't open. Try again.");
      }
    } finally {
      if (mounted) setState(() => _making = false);
    }
  }

  Future<void> _stop(TripLink link) async {
    if (!await _confirmStop(context) || !mounted) return;
    setState(() {
      _stopping.add(link.token);
      _problem = null;
    });
    try {
      await _api.stop(link.token);
      _changes++;
      if (!mounted) return;
      setState(() {
        _links = [
          for (final l in _links ?? const <TripLink>[])
            if (l.token != link.token) l,
        ];
        // The next one is a new link. Of a try whose answer was lost, this may
        // have been the link.
        if (_made == null || _made!.token == link.token) _made = _madeOf = null;
      });
    } on GroupFailure catch (e) {
      if (mounted) setState(() => _problem = 'Still working. ${e.message}');
    } finally {
      if (mounted) setState(() => _stopping.remove(link.token));
    }
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final links = _links ?? const <TripLink>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SoftGroup(children: [
          Builder(
            builder: (row) => SoftListRow(
              icon: Icons.ios_share_rounded,
              title: 'Share outside GoYo',
              subtitle: 'A link for WhatsApp and other apps. It works for 30 '
                  'days and opens only in GoYo, for people you are connected '
                  'with. Anybody else sees your first name and photo and can '
                  'ask to connect.',
              enabled: widget.enabled && !_making,
              onTap: () => _share(row),
              trailing: _making
                  ? SizedBox.square(
                      dimension: GoYoIconSize.regular,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: GoYo.accent),
                    )
                  : null,
            ),
          ),
          if (links.isNotEmpty)
            SoftListRow(
              icon: Icons.link_rounded,
              title: links.length == 1
                  ? '1 working link'
                  : '${links.length} working links',
              onTap: () => setState(() => _unfolded = !_unfolded),
              trailing: Icon(
                  _unfolded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: GoYoIconSize.regular,
                  color: GoYo.textMuted),
            ),
          if (_unfolded)
            for (final link in links) _row(link),
        ]),
        if (_problem != null) ...[
          const SizedBox(height: GoYoSpace.sm),
          SoftNotice.error(message: _problem!),
        ],
        if (_failed) ...[
          const SizedBox(height: GoYoSpace.sm),
          SoftNotice.error(
            message: "Your working links couldn't be loaded.",
            action: SoftButton.secondary(
                label: 'Load links', compact: true, onPressed: _load),
          ),
        ],
      ],
    );
  }

  Widget _row(TripLink link) => Padding(
        key: ValueKey(link.token),
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.lg, vertical: GoYoSpace.sm),
        child: SizedBox(
          width: double.infinity,
          // The button goes below a title that leaves no room beside it.
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(link.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoYoType.strong),
                  if (link.until case final until?)
                    Text('Until ${tripDates(until, null)}',
                        style: GoYoType.caption),
                ],
              ),
              SoftButton.tertiary(
                label: 'Stop link',
                danger: true,
                compact: true,
                loading: _stopping.contains(link.token),
                onPressed: () => _stop(link),
              ),
            ],
          ),
        ),
      );
}

Future<bool> _confirmStop(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop this link?'),
        content: const Text('Nobody can open the trip with it any more. Copies '
            'people have already saved stay with them.'),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          SoftButton.destructive(
            label: 'Stop',
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    ) ??
    false;
