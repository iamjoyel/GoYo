import 'package:flutter/material.dart';

/// Close the page [context] is on, and what lies over it. Nothing happens when
/// it is closed already: it stays mounted while it slides away, and a plain pop
/// then takes the page under it.
void closePage<T extends Object?>(BuildContext context, [T? result]) {
  final page = ModalRoute.of(context);
  if (page == null || !page.isActive || page.isFirst) return;
  Navigator.of(context)
    ..popUntil((route) => route == page)
    ..pop(result);
}
