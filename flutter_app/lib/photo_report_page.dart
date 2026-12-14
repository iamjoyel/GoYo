import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'models/photo_report_reason.dart';
import 'services/photo_crop.dart';
import 'services/report_categories.dart';
import 'services/support_service.dart';
import 'services/visit_photos.dart';
import 'support_chat_page.dart';
import 'widgets/action_popover.dart';
import 'widgets/place_image.dart';
import 'widgets/soft.dart';

/// The most a report description may carry, matching `CASE_DESCRIPTION_MAX`
/// (backend/main.py:13578). The field stops here so the traveller finds the
/// limit while they are still writing, rather than losing the end of what
/// they wrote to a 400 after they pressed Send.
const int kCaseDescriptionMax = 1000;

/// How many pictures one report may carry, matching `CASE_FILES_PER_REPORT`
/// (backend/main.py:13579). `_claim_case_files` takes that many and no more,
/// so the sixth is refused here rather than silently dropped there.
const int kCaseFilesPerReport = 5;

/// The most one picture may weigh, matching `CASE_FILE_MAX_BYTES`
/// (backend/main.py:364). Checked while picking, where it can be said as
/// "that one was too big" beside the others that went in -- at send time it
/// would arrive as a 400 against a report the traveller has finished writing.
const int kCaseFileMaxBytes = 10 * 1024 * 1024;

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
/// Once the report is in, the page becomes the receipt for it rather than
/// popping: see [_receipt] for the three shapes one arrives in. Back still
/// hands the receipt to whoever opened the page, so the photo viewer behind
/// it learns the report went through however the traveller leaves.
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

  /// The row the gallery-or-camera choice comes out of, for the same reason.
  final _addFileKey = GlobalKey();

  /// Made once for the life of this page -- on first read, which is the
  /// first Send; see the class comment for why that matters more than when.
  late final String _clientRef = _newClientRef();

  PhotoReportReason? _reason;

  /// The shipped six until the admins' list arrives, never an empty list: a
  /// chooser with nothing in it is a dead end, and these are the keys the
  /// server accepts when no admin has changed anything.
  List<PhotoReportReason> _reasons = kPhotoReportReasons;

  /// The pictures picked as evidence, each with the token it has already
  /// won, if any.
  ///
  /// Read at pick time rather than at send time: the thumbnail is drawn from
  /// these ([XFile.path] is empty on some pickers and in widget tests, so
  /// there is no file to draw from), and the size limit below can be said
  /// while the traveller is still choosing.
  final List<_Picked> _files = [];

  bool _sending = false;

  /// The server's answer, once it has one, which turns this page from the
  /// form into the receipt for it. Null while there is still a form.
  ///
  /// Every field of a [PhotoReportReceipt] is nullable and two real paths
  /// deliver nulls, so the receipt below is three screens, not one: the
  /// ordinary 200 carries a case, a status and a conversation; a case with
  /// no conversation yet carries no `conversation_ref`
  /// (visit_photos.dart:256); and a photo already reported is a report that
  /// is in with nothing said about the case holding it, which
  /// `reportVisitPhoto` returns as an empty receipt
  /// (visit_photos.dart:330). None of the three may show a control that
  /// cannot work.
  PhotoReportReceipt? _receipt;

  /// How many of [_files] are up, counted and not estimated: the bar below
  /// reads this, and `uploadFile` offers nothing finer than "this one
  /// landed" -- it is one awaited `send()` with no progress of its own.
  int _uploaded = 0;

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

  /// Where a picture comes from. Two choices and nothing to read, so a
  /// popover out of the row rather than a sheet.
  ///
  /// Nothing picked here goes through [PhotoSafety] or `PhotoCheckPopover`,
  /// and that is deliberate: evidence of explicit content is the whole point
  /// of an explicit-content report, so the on-device check would refuse
  /// exactly the reports that matter most. The server agrees --
  /// `_store_case_file` (backend/main.py:700) is the one upload path that
  /// does not run the safety check, "proof of something explicit has to
  /// reach the admins".
  Future<void> _addFile() => ActionPopover.show(
        context: context,
        anchorKey: _addFileKey,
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

  /// Several at once from the gallery, up to what is left. The picker is
  /// asked for 1600 px at quality 85, so HEIC arrives as a JPEG that fits
  /// under [kCaseFileMaxBytes] without a crop step.
  Future<void> _fromGallery() async {
    final slots = kCaseFilesPerReport - _files.length;
    // Read before the first await, as in _send: a pick takes as long as the
    // traveller takes, and Back works throughout.
    final messenger = ScaffoldMessenger.of(context);
    final List<XFile> picked;
    try {
      // The shipped gallery pick, shared with a spot's own photos rather
      // than copied: 1600 px at quality 85 is what keeps a HEIC shot under
      // the server's cap, and a second copy of those numbers is a second
      // place to forget when the cap moves.
      picked = await multiPickSeam(limit: slots);
    } catch (e) {
      messenger.showSnackBar(
          SnackBar(content: Text(PhotoCrop.failureMessage(e))));
      return;
    }
    // Nothing picked is a change of mind, and must stay silent.
    if (picked.isEmpty) return;
    // Some pickers ignore the limit; a report still carries only so many.
    if (picked.length > slots) {
      messenger.showSnackBar(SnackBar(
          content: Text('A report carries $kCaseFilesPerReport pictures, so '
              'the first $slots ${slots == 1 ? 'was' : 'were'} kept.')));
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
    setState(() => _files.addAll(added));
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
      messenger.showSnackBar(
          SnackBar(content: Text(PhotoCrop.failureMessage(e))));
      return;
    }
    if (bytes == null) return;
    if (bytes.length > kCaseFileMaxBytes) {
      messenger.showSnackBar(SnackBar(content: Text(_tooBigMessage(1))));
      return;
    }
    if (!mounted) return;
    setState(() => _files.add(_Picked(bytes!)));
  }

  /// What was left out, and why, in the traveller's terms: the others still
  /// went in, so this says how many did not rather than that it failed.
  static String _tooBigMessage(int count) => count == 1
      ? 'One picture was over 10 MB, so it was left out.'
      : '$count pictures were over 10 MB, so they were left out.';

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
    setState(() {
      _sending = true;
      // Whatever an earlier attempt already got up is already up; see the
      // loop below for why those are not sent again.
      _uploaded = _files.where((file) => file.token != null).length;
    });
    // Every picture first, then one report naming them: a token has to exist
    // before `_claim_case_files` (backend/main.py:13579) can claim it, and a
    // report that named a token no upload had won would open a case with
    // evidence missing from it.
    for (var index = 0; index < _files.length; index++) {
      final file = _files[index];
      // A token already won is kept rather than won again. The server sweeps
      // one nothing claims after a day, so a second attempt after a picture
      // or two had landed re-sends only what is still missing -- on the weak
      // connection that caused the first failure, that is the traveller's
      // data and their wait.
      if (file.token == null) {
        try {
          final upload = await const SupportService().uploadFile(file.bytes);
          file.token = upload.token;
        } on SupportFailure catch (e) {
          // Which one, as the traveller sees them on the strip, and no
          // report at all: a case opened now would be missing this picture
          // and there would be no second case to put it in.
          messenger.showSnackBar(SnackBar(
              content:
                  Text("Picture ${index + 1} didn't go up. ${e.message}")));
          if (!mounted) return;
          setState(() => _sending = false);
          return;
        }
      }
      if (!mounted) return;
      // Counted from the tokens rather than from the loop's own index, which
      // is only the same number while the tokens already won happen to be
      // the first files in the list. They are today -- a failure stops the
      // loop, and removing a picture keeps the order -- but that is an
      // invariant nothing enforces, and reading the count back off the
      // tokens is right whether or not it holds.
      setState(() => _uploaded = _files.where((f) => f.token != null).length);
    }
    // Only what an upload actually won. A report with no pictures leaves the
    // field out of the body altogether rather than sending an empty list.
    final tokens = [
      for (final file in _files)
        if (file.token != null) file.token!,
    ];
    final written = _description.text.trim();
    final receipt = await reportVisitPhoto(
      widget.placeId,
      widget.photoId,
      reason.key,
      (message) => messenger.showSnackBar(SnackBar(content: Text(message))),
      description: written.isEmpty ? null : written,
      fileTokens: tokens.isEmpty ? null : tokens,
      clientRef: _clientRef,
    );
    if (!mounted) return;
    setState(() {
      _sending = false;
      // A null receipt is a failure that was already said in its own words,
      // and the form stays up so the same attempt can be sent again.
      _receipt = receipt;
    });
  }

  /// Leave, handing the receipt -- or null, if they left before sending --
  /// to whoever opened the page, so the photo viewer behind this one knows
  /// the photo was reported however the traveller got out.
  void _leave() => Navigator.pop(context, _receipt);

  /// Open the conversation the case opened, replacing this page: the form
  /// has been sent, so Back out of the chat belongs to the photo they
  /// reported and not to a form they can no longer use.
  ///
  /// Nothing is posted into the thread from here. The server already wrote
  /// the receipt line into it -- `CASE_RECEIVED_TEXT`
  /// (backend/main.py:13583) -- so a message of our own would open the chat
  /// saying the same thing twice.
  ///
  /// The receipt goes back with the replacement (`result` is what the route
  /// being replaced completes with): whoever pushed this page awaits it only
  /// to clear a busy flag nothing can see
  /// (place_sheet.dart:60 and photo_viewer.dart:388), so completing it as
  /// the chat opens costs nothing -- while answering "no case was opened"
  /// for a case the traveller is being shown at that moment is a lie the
  /// `Future<bool>` cannot take back once a caller starts reading it.
  void _openConversation(String ref) => Navigator.pushReplacement(
        context,
        MaterialPageRoute<void>(builder: (_) => SupportChatPage(ref: ref)),
        result: _receipt,
      );

  @override
  Widget build(BuildContext context) {
    final reason = _reason;
    final note = _note;
    final slots = kCaseFilesPerReport - _files.length;
    final receipt = _receipt;
    // The header's Back and the system's have to agree about what they hand
    // back, so the gesture is intercepted for exactly as long as there is a
    // receipt to hand over -- while there is a form, an ordinary pop already
    // answers null and the swipe is left alone.
    return PopScope(
      canPop: receipt == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        backgroundColor: GoYo.ground,
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
                GoYoSpace.xl, GoYoSpace.md, GoYoSpace.xl, GoYoSpace.xxl),
            children: receipt != null ? _sent(receipt) : [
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
              if (!_sending) ...[
                const SizedBox(height: GoYoSpace.section),
                SoftGroup(
                  children: [
                    if (_files.isNotEmpty) _strip(),
                    SoftListRow(
                      key: _addFileKey,
                      icon: Icons.add_photo_alternate_outlined,
                      title: _files.isEmpty
                          ? 'Add a picture'
                          : 'Add another picture',
                      // A full strip is a disabled row that says why, not a
                      // row that quietly does nothing when pressed.
                      subtitle: slots == 0
                          ? 'Five pictures is all a report carries.'
                          : '$slots ${slots == 1 ? 'picture' : 'pictures'} can '
                              'still go with this report.',
                      chevron: false,
                      enabled: slots > 0,
                      onTap: slots > 0 ? _addFile : null,
                    ),
                  ],
                ),
              ],
              if (_sending && _files.isNotEmpty) ...[
                const SizedBox(height: GoYoSpace.section),
                _progress(),
              ],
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
      ),
    );
  }

  /// The receipt the page becomes once the report is in.
  ///
  /// Written off what the server actually said rather than off what the
  /// ordinary 200 says: a case number is shown only when there is one, and
  /// Open conversation only when there is a conversation to open. The
  /// alternative is "Case null" and a button that leads nowhere on the one
  /// path a traveller reaches by reporting the same photo twice.
  ///
  /// All three shapes end on where an answer arrives, because none of them
  /// may read as a dead end: the empty one has no case to follow, and a case
  /// with no conversation yet has nothing to open.
  List<Widget> _sent(PhotoReportReceipt receipt) {
    final caseRef = receipt.caseRef;
    final statusLabel = receipt.statusLabel;
    final conversationRef = receipt.conversationRef;
    return [
      SoftPageHeader(title: 'Report sent', onBack: _leave),
      const SizedBox(height: GoYoSpace.xxl),
      SoftEmptyState(
        icon: Icons.check_rounded,
        tone: SoftTone.success,
        title: caseRef == null ? 'Your report is in' : 'Case $caseRef',
        message: caseRef == null
            ? 'GoYo has this photo to look at. An answer arrives in your '
                'notifications and in GoYo Chat Support.'
            : conversationRef == null
                ? 'Quote this number if you get in touch. An answer arrives '
                    'in your notifications and in GoYo Chat Support.'
                : 'Quote this number if you get in touch about this photo.',
        // The server's own word for where the case stands ('Received'), not
        // this build's guess at it -- and absent when the server named none.
        action: statusLabel == null
            ? null
            : SoftPill(label: statusLabel, tone: SoftTone.success),
      ),
      if (conversationRef != null) ...[
        const SizedBox(height: GoYoSpace.xl),
        SoftButton.primary(
          label: 'Open conversation',
          expand: true,
          onPressed: () => _openConversation(conversationRef),
        ),
      ],
    ];
  }

  /// How far the pictures have got, as a count of the ones that have landed
  /// over the ones there are. Nothing finer is measurable here -- see
  /// [_uploaded] -- and a bar that crept along on a timer would be showing an
  /// invented number as a measurement.
  Widget _progress() {
    final total = _files.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SoftProgressBar(
            value: _uploaded / total, semanticLabel: 'Pictures sent'),
        const SizedBox(height: GoYoSpace.sm),
        Text(
          _uploaded < total
              ? 'Picture ${_uploaded + 1} of $total'
              : 'All $total ${total == 1 ? 'picture is' : 'pictures are'} up.',
          style: GoYoType.caption,
          textAlign: TextAlign.center,
        ),
      ],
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

  /// The pictures picked so far, each with a round x to take it off again.
  /// Horizontal and scrollable: five thumbnails are wider than a small
  /// phone's card. Every one is built, not only the ones in view -- five is
  /// the most there can ever be, and a strip that drops the last thumbnail
  /// off the end of a narrow screen would be hiding a picture that IS going
  /// up with the report.
  Widget _strip() => Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.lg, vertical: GoYoSpace.md),
        child: SizedBox(
          height: _thumbSize,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var index = 0; index < _files.length; index++) ...[
                  if (index > 0) const SizedBox(width: GoYoSpace.sm),
                  _fileThumb(index),
                ],
              ],
            ),
          ),
        ),
      );

  /// One picked picture, drawn from the bytes in hand.
  Widget _fileThumb(int index) => SizedBox(
        width: _thumbSize,
        height: _thumbSize,
        child: Stack(
          children: [
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(GoYoRadius.chip),
                child: Image(
                    image: MemoryImage(_files[index].bytes),
                    fit: BoxFit.cover),
              ),
            ),
            // Inside the corner, not over it: an overhanging control would be
            // clipped by the strip that scrolls it.
            Positioned(
              top: 2,
              right: 2,
              child: SoftIconButton(
                icon: Icons.close_rounded,
                tooltip: 'Remove this picture',
                circle: true,
                size: 26,
                onPressed: () => setState(() => _files.removeAt(index)),
              ),
            ),
          ],
        ),
      );
}

/// One picked picture: the bytes the strip draws, and the token the upload
/// won for them, once it has.
///
/// The two travel as one object rather than as two lists side by side
/// precisely so that taking a picture off the strip takes its token with it
/// -- parallel lists would let the indexes slip, and the report would then
/// name a token belonging to a picture the traveller had removed.
class _Picked {
  _Picked(this.bytes);

  final Uint8List bytes;

  /// What `/api/app/support/files` handed back, or null while it has not
  /// been sent (or an attempt failed before reaching it).
  String? token;
}
