/// A widget drawn once, off screen, into a picture.
///
/// The Earth surface draws GoYo's pins as pictures of Explore's own pin and
/// puck widgets: a whole globe of spots is then a few image draws a frame,
/// not a widget each, and the pictures are the map's pins exactly.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// [child] laid out in [size] logical px, centred, and drawn at the screen's
/// pixel ratio, in [context]'s themes, text direction and media query.
///
/// Synchronous: an image inside [child] is drawn only if it is already in
/// the image cache ([precacheImage]); one still loading is drawn as whatever
/// the widget shows meanwhile. Call it outside a build or a paint, a
/// post-frame callback for one: it runs a build, a layout and a paint of its
/// own.
ui.Image rasterizeWidget(BuildContext context, Widget child, Size size) {
  final view = View.of(context);
  // Read, not depended on: the picture is drawn once, and its owner decides
  // when it is out of date.
  final media =
      context.getInheritedWidgetOfExactType<MediaQuery>()?.data ??
      MediaQueryData.fromView(view);
  final direction =
      context.getInheritedWidgetOfExactType<Directionality>()?.textDirection ??
      TextDirection.ltr;
  final dpr = media.devicePixelRatio;

  final boundary = RenderRepaintBoundary();
  final centred = RenderPositionedBox(child: boundary);
  final renderView = RenderView(
    view: view,
    configuration: ViewConfiguration(
      logicalConstraints: BoxConstraints.tight(size),
      physicalConstraints: BoxConstraints.tight(size * dpr),
      devicePixelRatio: dpr,
    ),
    child: centred,
  );
  final pipeline = PipelineOwner()..rootNode = renderView;
  renderView.prepareInitialFrame();
  final focus = FocusManager();
  final owner = BuildOwner(focusManager: focus);
  final root = RenderObjectToWidgetAdapter<RenderBox>(
    container: boundary,
    child: InheritedTheme.captureAll(
      context,
      MediaQuery(
        data: media,
        child: Directionality(
          textDirection: direction,
          child: SizedBox.fromSize(size: size, child: Center(child: child)),
        ),
      ),
    ),
  ).attachToRenderTree(owner);
  try {
    owner
      ..buildScope(root)
      ..finalizeTree();
    pipeline
      ..flushLayout()
      ..flushCompositingBits()
      ..flushPaint();
    return boundary.toImageSync(pixelRatio: dpr);
  } finally {
    // Unmount the tree, so its states are disposed and its images let go.
    RenderObjectToWidgetAdapter<RenderBox>(
      container: boundary,
    ).attachToRenderTree(owner, root);
    owner
      ..buildScope(root)
      ..finalizeTree();
    focus.dispose();
    pipeline.rootNode = null;
    pipeline.dispose();
    // And the layers the paint made, now rather than at garbage collection.
    boundary.dispose();
    centred.dispose();
    renderView.dispose();
  }
}
