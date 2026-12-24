/// Choosing a photo for a group.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Uint8List;
import 'package:image_picker/image_picker.dart' show ImageSource;

import '../services/photo_crop.dart';
import '../services/photo_safety.dart';
import '../widgets/action_popover.dart';

/// Swappable for tests, where there is no gallery and no cropper.
@visibleForTesting
Future<Uint8List?> Function(ImageSource source) groupPhotoPicker =
    (source) => PhotoCrop.pick(source: source, shape: PhotoShape.avatar);

/// Ask where from, out of the control with [anchorKey], then crop it round as a
/// profile picture is and check it on the phone. The server checks it too.
///
/// [onPicked] hears of a photo that may be used and nothing else: a refusal and
/// a failure are said here, and a change of mind needs no words. [onRemove]
/// adds a way to have none.
Future<void> chooseGroupPhoto(
  BuildContext context, {
  required GlobalKey anchorKey,
  required ValueChanged<Uint8List> onPicked,
  VoidCallback? onRemove,
}) {
  // Read now, as choosing takes as long as they take, and Back works
  // throughout. It is the app's own, so it outlives the page.
  final messenger = ScaffoldMessenger.of(context);
  void say(String line) =>
      messenger.showSnackBar(SnackBar(content: Text(line)));

  Future<void> from(ImageSource source) async {
    final Uint8List? bytes;
    try {
      bytes = await groupPhotoPicker(source);
    } catch (e) {
      say(PhotoCrop.failureMessage(e));
      return;
    }
    if (bytes == null) return;
    final refusal =
        PhotoSafety.refusalForOwnPicture(await PhotoSafety.check(bytes));
    if (refusal != null) {
      say(refusal);
      return;
    }
    onPicked(bytes);
  }

  return ActionPopover.show(
    context: context,
    anchorKey: anchorKey,
    actions: [
      PopoverAction(
        icon: Icons.photo_library_rounded,
        label: 'Choose from gallery',
        onSelected: () => from(ImageSource.gallery),
      ),
      PopoverAction(
        icon: Icons.photo_camera_rounded,
        label: 'Take a photo',
        onSelected: () => from(ImageSource.camera),
      ),
      if (onRemove != null)
        PopoverAction(
          icon: Icons.delete_outline_rounded,
          label: 'Remove photo',
          destructive: true,
          onSelected: onRemove,
        ),
    ],
  );
}
