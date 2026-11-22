import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';

import '../app_theme.dart';

/// The two places a traveller's photo is shown, each cropped to its frame.
enum PhotoShape {
  /// The profile picture: a circle everywhere it is drawn.
  avatar,

  /// The Connect main photo: the Discover deck card and the profile hero.
  card,

  /// A visit photo of a completed spot: any shape the traveller frames.
  visit,
}

/// What one shape asks the cropper for.
class CropSpec {
  final double ratioX;
  final double ratioY;
  final int maxWidth;
  final int maxHeight;
  final int quality;
  final bool circle;

  /// False lets the traveller drag the frame to any shape; it starts at
  /// the photo's own.
  final bool locked;

  const CropSpec({
    required this.ratioX,
    required this.ratioY,
    required this.maxWidth,
    required this.maxHeight,
    required this.quality,
    required this.circle,
    this.locked = true,
  });
}

/// The plugin's crop call, as a type, so a test can stand in for it and see
/// exactly what the cropper was asked for.
typedef CropCall =
    Future<CroppedFile?> Function({
      required String sourcePath,
      int? maxWidth,
      int? maxHeight,
      CropAspectRatio? aspectRatio,
      ImageCompressFormat compressFormat,
      int compressQuality,
      List<PlatformUiSettings>? uiSettings,
    });

/// Pick a photo, then crop it to where it will be shown.
///
/// Photos used to go up exactly as picked, and three things went wrong with
/// that besides framing. The server never applies EXIF rotation, so some
/// cameras' portraits landed sideways. HEIC went straight to a server that
/// takes only JPEG, PNG, GIF and WebP. And nothing kept a phone photo under
/// the 8 MB limit. Re-encoding through the cropper fixes all three: the
/// output is an upright JPEG at the size it is shown (a GIF becomes a still).
class PhotoCrop {
  PhotoCrop._();

  /// Square under a circle overlay, at most 1080 px: the largest the avatar
  /// is drawn, at 3x, with room to spare.
  ///
  /// The card is 3:4 portrait, at most 1200×1600. The deck card fills the
  /// deck, about 0.54–0.72 wide for its height, and the profile hero shows a
  /// 260 px strip of the same photo; 3:4 sits inside the first and keeps a
  /// face in the second. 1600 is also the server's own long-edge cap.
  static CropSpec spec(PhotoShape shape) => switch (shape) {
    PhotoShape.avatar => const CropSpec(
      ratioX: 1,
      ratioY: 1,
      maxWidth: 1080,
      maxHeight: 1080,
      quality: 90,
      circle: true,
    ),
    PhotoShape.card => const CropSpec(
      ratioX: 3,
      ratioY: 4,
      maxWidth: 1200,
      maxHeight: 1600,
      quality: 85,
      circle: false,
    ),
    // Shown as a square thumbnail on the spot card, so no one shape is
    // right: a landscape and a portrait both belong. 1600 px is the
    // server's own long-edge cap.
    PhotoShape.visit => const CropSpec(
      ratioX: 4,
      ratioY: 3,
      maxWidth: 1600,
      maxHeight: 1600,
      quality: 85,
      circle: false,
      locked: false,
    ),
  };

  /// The cropper's own screens, in GoYo's colours.
  ///
  /// Dark in both themes, on purpose. A photo is judged against a neutral
  /// dark surround (Photos edits on black for the same reason), and iOS's
  /// cropper is dark whatever the theme, so Android matches it rather than
  /// changing look by platform. The toolbar is the brand dark; edge to edge,
  /// the status bar sits on it, so its icons are light.
  static List<PlatformUiSettings> uiSettings(PhotoShape shape) {
    final s = spec(shape);
    final style = s.circle ? CropStyle.circle : CropStyle.rectangle;
    final title = switch (shape) {
      PhotoShape.avatar => 'Profile photo',
      PhotoShape.card => 'Main photo',
      PhotoShape.visit => 'Visit photo',
    };
    return [
      AndroidUiSettings(
        toolbarTitle: title,
        toolbarColor: GoYo.abyss,
        toolbarWidgetColor: Colors.white,
        statusBarLight: false,
        navBarLight: false,
        backgroundColor: Colors.black,
        activeControlsWidgetColor: GoYo.verdigris,
        cropFrameColor: Colors.white,
        // A grid helps square up a card; inside a circle it is only noise.
        showCropGrid: !s.circle,
        lockAspectRatio: s.locked,
        // uCrop's scale/rotate strip sits on a white panel no option here
        // can recolour, so the accent read 2.5:1 on it (measured on the
        // emulator) and any accent dark enough for white vanished on the
        // dark tab bar below. Without it the screen is the photo, the frame,
        // cancel and done -- iOS's "Move and Scale" -- and pinch and twist
        // still zoom and rotate; EXIF rotation needs no button.
        hideBottomControls: true,
        cropStyle: style,
      ),
      IOSUiSettings(
        title: title,
        doneButtonTitle: 'Use photo',
        cancelButtonTitle: 'Cancel',
        cropStyle: style,
        aspectRatioLockEnabled: s.locked,
        resetAspectRatioEnabled: false,
        aspectRatioPickerButtonHidden: true,
      ),
    ];
  }

  /// What to tell someone when [pick] threw.
  ///
  /// A refused permission is the common one (image_picker's
  /// `camera_access_denied` / `photo_access_denied`), and "try another
  /// photo" is the wrong advice for it: no photo will work until the
  /// permission is given back in Settings.
  static String failureMessage(Object error) {
    if (error is PlatformException && error.code.endsWith('access_denied')) {
      return 'Allow GoYo to use your camera and photos in Settings, '
          'then try again.';
    }
    return "Couldn't open that photo. Try another one.";
  }

  @visibleForTesting
  static Future<XFile?> Function({required ImageSource source}) pickSeam =
      ImagePicker().pickImage;

  @visibleForTesting
  static CropCall cropSeam = ImageCropper().cropImage;

  /// JPEG bytes ready to upload, or null when either step was cancelled.
  ///
  /// A failure in either plugin is thrown, not returned as null: null means
  /// the traveller changed their mind, and must stay silent, while a failure
  /// has to be said.
  static Future<Uint8List?> pick({
    required ImageSource source,
    required PhotoShape shape,
  }) async {
    final picked = await pickSeam(source: source);
    if (picked == null) return null;
    // No native cropper on web; the server still downscales what it gets.
    if (kIsWeb) return picked.readAsBytes();
    final s = spec(shape);
    final cropped = await cropSeam(
      sourcePath: picked.path,
      maxWidth: s.maxWidth,
      maxHeight: s.maxHeight,
      aspectRatio: s.locked
          ? CropAspectRatio(ratioX: s.ratioX, ratioY: s.ratioY)
          : null,
      compressFormat: ImageCompressFormat.jpg,
      compressQuality: s.quality,
      uiSettings: uiSettings(shape),
    );
    if (cropped == null) return null;
    final bytes = await cropped.readAsBytes();
    // The cropper writes each result into the cache folder and never
    // removes it; the bytes are in hand, so the file can go. Not awaited:
    // the upload has no reason to wait on housekeeping.
    unawaited(
      File(cropped.path).delete().then<void>((_) {}, onError: (Object _) {}),
    );
    return bytes;
  }
}
