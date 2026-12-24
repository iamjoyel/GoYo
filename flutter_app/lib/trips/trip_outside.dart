/// Sending a trip outside GoYo: a picture of its card, with a link to it.
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../api_config.dart';
import '../app_theme.dart';
import '../groups/group_api.dart';
import '../widgets/widget_raster.dart';
import 'shared_trip.dart';
import 'trip_card.dart';
import 'trip_link_api.dart';
import 'trip_share_api.dart';

/// The phone's own share menu, unless a test passes its own.
@visibleForTesting
Future<void> Function(String text, Uint8List? picture, Rect? origin)
    sendOutside = systemSend;

/// What draws the picture, unless a test passes its own.
@visibleForTesting
Future<Uint8List?> Function(BuildContext context, SharedTripCard trip)
    drawTrip = tripPicture;

@visibleForTesting
Future<void> systemSend(String text, Uint8List? picture, Rect? origin) async {
  File? file;
  if (picture != null) {
    try {
      file = File('${(await getTemporaryDirectory()).path}/goyo_trip.png');
      await file.writeAsBytes(picture, flush: true);
    } catch (_) {
      file = null;
    }
  }
  try {
    await SharePlus.instance.share(ShareParams(
      text: text,
      files: file == null ? null : [XFile(file.path, mimeType: 'image/png')],
      sharePositionOrigin: origin,
    ));
  } finally {
    // The menu took a copy of its own.
    try {
      await file?.delete();
    } catch (_) {}
  }
}

/// Whether the picture goes along. On an iPhone some apps, WhatsApp among them,
/// take the picture and drop the words, and the link is in the words.
bool get sharesPicture => defaultTargetPlatform == TargetPlatform.android;

/// Hand [link] to the phone, with a picture of [trip]. Whoever gets the picture
/// can read it, so its words are the link's own: the phone's may say where a
/// hidden stay is. The link itself still says nothing of the trip to strangers.
/// Throws if the menu does not open.
Future<void> shareOutside(BuildContext context, SharedTripCard trip,
    TripLink link, Rect? origin) async {
  Uint8List? picture;
  if (sharesPicture && context.mounted) {
    try {
      picture = await drawTrip(
          context,
          SharedTripCard(
            title: link.title,
            destination: link.destination,
            start: trip.start,
            end: trip.end,
            days: trip.days,
            coverUrl: trip.coverUrl,
            shared: true,
            mine: true,
          ));
    } catch (_) {
      // The link is what matters.
    }
  }
  await sendOutside('I planned a trip on GoYo. Open it here: ${link.url}',
      picture, origin);
}

/// Of the trips in chats, by their ref: the request that made a link to one,
/// and the link. Asked for again, it is the same link while that one works.
final _made = <String, ({String clientId, TripLink? link})>{};

@visibleForTesting
void forgetOutsideLinks() => _made.clear();

/// Share one of the traveller's own trips from the message that carries it.
/// Never the stay, even where the chat was shown it: a link can be passed on.
/// Answers whether the menu was opened, which it is not once they have left the
/// chat. Throws a [GroupFailure] when there is no link.
Future<bool> shareTripMessage(
    BuildContext context, SharedTripCard trip, Rect? origin) async {
  const api = TripLinkApi();
  final ref = trip.ref!;
  var made = _made[ref];
  if (made?.link case final link?) {
    final works = (await api.list()).any((l) => l.token == link.token);
    if (!works) made = null;
  }
  made ??= (clientId: newClientId(), link: null);
  _made[ref] = made;
  var link = made.link;
  if (link == null) {
    final whole = await const TripShareApi().open(ref);
    try {
      link = await api.make(
        clientId: made.clientId,
        title: trip.title,
        destination: trip.destination,
        plan: whole.plan,
        payload: whole.payload,
        includeStay: false,
      );
    } on GroupFailure catch (e) {
      // It was made by a try whose answer was lost, and has ended since.
      if (e.status == 409) _made.remove(ref);
      rethrow;
    }
    _made[ref] = (clientId: made.clientId, link: link);
  }
  if (!context.mounted) return false;
  await shareOutside(context, trip, link, origin);
  return true;
}

const _size = Size(360, 300);

/// The card, drawn off screen. Null when it cannot be.
@visibleForTesting
Future<Uint8List?> tripPicture(BuildContext context, SharedTripCard trip) async {
  final cover = await _cover(trip.coverUrl);
  ui.Image? drawn;
  try {
    if (!context.mounted) return null;
    drawn = rasterizeWidget(
      context,
      // The same for everybody it is sent to, however large this phone's text.
      MediaQuery(
        data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.noScaling, boldText: false),
        child: Material(
          color: GoYo.ground,
          child: Padding(
            padding: const EdgeInsets.all(GoYoSpace.md),
            child: TripCard.picture(
              trip: trip,
              cover: cover == null
                  ? null
                  : RawImage(image: cover, fit: BoxFit.cover),
            ),
          ),
        ),
      ),
      _size,
    );
    final bytes = await drawn.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  } finally {
    drawn?.dispose();
    cover?.dispose();
  }
}

/// The photo on the card, most likely on this phone already (at the width
/// `PlaceImage` keeps it). Nobody waits long for it.
Future<ui.Image?> _cover(String? path) async {
  // A GIF has no smaller copy, only itself.
  for (final size in const [ImageVariant.medium, ImageVariant.full]) {
    final url = ApiConfig.mediaUrl(path, variant: size);
    if (url == null) return null;
    final image = await _load(CachedNetworkImageProvider(url, maxWidth: 800));
    if (image != null) return image;
  }
  return null;
}

Future<ui.Image?> _load(ImageProvider provider) {
  final done = Completer<ui.Image?>();
  final stream = provider.resolve(ImageConfiguration.empty);
  void finish(ui.Image? image) {
    if (done.isCompleted) {
      image?.dispose();
    } else {
      done.complete(image);
    }
  }

  final listener = ImageStreamListener((info, _) {
    finish(info.image.clone());
    info.dispose();
  }, onError: (_, _) => finish(null));
  stream.addListener(listener);
  final late = Timer(const Duration(seconds: 3), () => finish(null));
  return done.future.whenComplete(() {
    late.cancel();
    stream.removeListener(listener);
  });
}
