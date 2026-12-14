import 'dart:math';

import 'package:flutter/material.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'models/photo_report_reason.dart';
import 'services/report_categories.dart';
import 'services/visit_photos.dart';
import 'widgets/action_popover.dart';
import 'widgets/place_image.dart';
import 'widgets/soft.dart';

/// The most a report description may carry, matching `CASE_DESCRIPTION_MAX`
/// (backend/main.py:13578). The field stops here so the traveller finds the
/// limit while they are still writing, rather than losing the end of what
/// they wrote to a 400 after they pressed Send.
const int kCaseDescriptionMax = 1000;

/// How big the reported photo is shown: enough to be sure it is the right
/// one, which is all it is here for -- they have just come from the full
/// screen viewer.
const double _thumbSize = 64;

/// Reporting someone else's spot photo: the page that turns a tap on a
/// reason into a case an admin can answer.
///
/// The one thing to understand before changing this page is [_clientRef]. It
/// names the ATTEMPT, not the request, so it is made once when the page
/// opens and never again -- that is what lets a traveller whose answer was
/// lost on a weak connection press Send again and get the case the first
/// attempt already opened, instead of a 409 refusing the duplicate and a case
/// they can never reach. Making it per attempt would be worse than sending
/// none at all.
///
/// The page pops the [PhotoReportReceipt] the server gave back, or nothing
/// when the traveller left. B6 turns that into an in-page receipt.
class PhotoReportPage extends StatefulWidget {
  const PhotoReportPage({
    super.key,
    required this.placeId,
    required this.photoId,
    required this.placeName,
    required this.photoPath,
    this.reason,
  });

  final int placeId;
  final int photoId;

  /// The spot the photo is on, named so the traveller can see they are
  /// reporting the picture they think they are.
  final String placeName;

  /// The stored public path of the photo (`/uploads/...`). An ordinary spot
  /// photo, so it goes through [PlaceImage] like every other one.
  final String photoPath;

  /// The reason already chosen in the viewer's popover. The common path: the
  /// page opens with it set, and the description below is optional.
  final PhotoReportReason? reason;

  @override
  State<PhotoReportPage> createState() => _PhotoReportPageState();
}

class _PhotoReportPageState extends State<PhotoReportPage> {
  final _description = TextEditingController();

  /// The row the category popover comes out of, so the choice appears to
  /// grow from the thing it changes.
  final _categoryKey = GlobalKey();

  /// Made once for the life of this page -- on first read, which is the
  /// first Send; see the class comment for why that matters more than when.
  late final String _clientRef = _newClientRef();

  PhotoReportReason? _reason;

  /// The shipped six until the admins' list arrives, never an empty list: a
  /// chooser with nothing in it is a dead end, and these are the keys the
  /// server accepts when no admin has changed anything.
  List<PhotoReportReason> _reasons = kPhotoReportReasons;

  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _reason = widget.reason;
    _loadReasons();
  }

  @override
  void dispose() {
    _description.dispose();
    super.dispose();
  }

  Future<void> _loadReasons() async {
    final reasons = await fetchReportReasons();
    if (!mounted) return;
    setState(() {
      _reasons = reasons;
      // The chosen reason takes the server's wording for its own key: admins
      // rename a category, and the viewer handed this page whatever this
      // build shipped with. Matched by key, so a reason the traveller
      // changed to while the call was out is left alone.
      //
      // A key that is not in the list at all has been switched off since this
      // build shipped, and the server will refuse it. Letting it stand would
      // leave a reason plainly on screen, Send ready, and a 400 "Choose a
      // reason" as the answer -- which reads as a fault in the app. Dropping
      // it hands the traveller the page's own note instead.
      final chosen = _reason;
      if (chosen != null) {
        _reason = null;
        for (final reason in reasons) {
          if (reason.key == chosen.key) _reason = reason;
        }
      }
    });
  }

  /// A key the server will take: `_CLIENT_REF_RE` is
  /// `[A-Za-z0-9_-]{8,64}` (main.py:13582) and answers anything else with
  /// 400 "Invalid request key" -- wording that would reach the traveller as
  /// the reason their report failed. Sixteen characters of that alphabet
  /// from a secure source: 96 bits, so two travellers cannot collide.
  static String _newClientRef() {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'
        'abcdefghijklmnopqrstuvwxyz0123456789_-';
    final rng = Random.secure();
    return String.fromCharCodes([
      for (var i = 0; i < 16; i++)
        alphabet.codeUnitAt(rng.nextInt(alphabet.length)),
    ]);
  }

  /// Why Send cannot be pressed, in the traveller's terms, or null when it
  /// can. A disabled button with no reason beside it is a dead end.
  String? get _note {
    if (_sending) return 'Sending your report…';
    if (_reason == null) {
      return "Choose what's wrong with this photo to send your report.";
    }
    return null;
  }

  Future<void> _chooseReason() => ActionPopover.show(
        context: context,
        anchorKey: _categoryKey,
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text("What's wrong with this photo?", style: GoYoType.heading),
            const SizedBox(height: GoYoSpace.xs),
            Text('GoYo will look at it.', style: GoYoType.subtle),
          ],
        ),
        actions: [
          for (final reason in _reasons)
            PopoverAction(
              icon: reason.icon,
              label: reason.label,
              onSelected: () => setState(() => _reason = reason),
            ),
        ],
      );

  /// Send the report. [reason] arrives as an argument because the button is
  /// disabled without one, so the state cannot be read back as null here.
  ///
  /// `SoftButton` nulls its own tap while `loading`, so a second press is
  /// already impossible; the guard below is for the frame before that
  /// rebuild, and it is cheaper than reasoning about whether a second
  /// `Navigator.pop` would take the host route with it.
  Future<void> _send(PhotoReportReason reason) async {
    if (_sending) return;
    // Read before the await: the report says how it went through this, and
    // by then the page may be gone (Back works mid-send). The messenger is
    // the app's, so it outlives the page.
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sending = true);
    final written = _description.text.trim();
    final receipt = await reportVisitPhoto(
      widget.placeId,
      widget.photoId,
      reason.key,
      (message) => messenger.showSnackBar(SnackBar(content: Text(message))),
      description: written.isEmpty ? null : written,
      clientRef: _clientRef,
    );
    if (!mounted) return;
    setState(() => _sending = false);
    if (receipt != null) Navigator.pop(context, receipt);
  }

  @override
  Widget build(BuildContext context) {
    final reason = _reason;
    final note = _note;
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
              GoYoSpace.xl, GoYoSpace.md, GoYoSpace.xl, GoYoSpace.xxl),
          children: [
            // Back keeps working while a send is out: nothing here is worth
            // holding someone on the page for.
            const SoftPageHeader(title: 'Report photo'),
            const SizedBox(height: GoYoSpace.xxl),
            // The photo and the reason share one card: the reason describes
            // the picture beside it, and reads as belonging to it.
            SoftGroup(
              children: [
                _photo(),
                SoftListRow(
                  key: _categoryKey,
                  icon: reason?.icon ?? Icons.flag_outlined,
                  title: reason?.label ?? 'Choose a reason',
                  subtitle: 'Reason for the report',
                  chevron: false,
                  trailing: Icon(Icons.unfold_more_rounded,
                      size: GoYoIconSize.regular, color: GoYo.textMuted),
                  onTap: _sending ? null : _chooseReason,
                ),
              ],
            ),
            const SizedBox(height: GoYoSpace.section),
            SoftField(
              controller: _description,
              label: 'Add a note (optional)',
              hint: 'What should an admin look for?',
              helperText: 'A line or two helps us see what you see.',
              maxLines: 5,
              // The field's own counter is the live count, so the number
              // shown and the number enforced are one thing. It counts
              // grapheme clusters and the server counts code points, which
              // agree on everything but long runs of flags and other
              // multi-code-point characters; the server stays the judge and
              // says so in its own words if it ever disagrees.
              maxLength: kCaseDescriptionMax,
              enabled: !_sending,
              textCapitalization: TextCapitalization.sentences,
            ),
            const SizedBox(height: GoYoSpace.xl),
            SoftButton.primary(
              label: 'Send report',
              expand: true,
              loading: _sending,
              onPressed: reason == null ? null : () => _send(reason),
            ),
            if (note != null) ...[
              const SizedBox(height: GoYoSpace.sm),
              Text(note, style: GoYoType.caption, textAlign: TextAlign.center),
            ],
          ],
        ),
      ),
    );
  }

  Widget _photo() => Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.lg, vertical: GoYoSpace.md),
        child: Row(
          children: [
            PlaceImage(
              path: widget.photoPath,
              size: ImageVariant.thumb,
              width: _thumbSize,
              height: _thumbSize,
              borderRadius: BorderRadius.circular(GoYoRadius.chip),
            ),
            const SizedBox(width: GoYoSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(widget.placeName,
                      style: GoYoType.strong,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text("Another traveller's photo of this spot",
                      style: GoYoType.caption),
                ],
              ),
            ),
          ],
        ),
      );
}
