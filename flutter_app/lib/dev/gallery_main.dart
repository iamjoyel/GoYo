import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../app_theme.dart';
import 'soft_gallery_page.dart';

/// The design gallery on its own, for reviewing the soft-depth system in a
/// browser without a handset:
///
///   flutter run -d chrome -t lib/dev/gallery_main.dart
///
/// It imports only the theme and the components, none of the app's native
/// plugins, which is what lets it build for the web at all.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;
  await ThemeController.instance.load();
  runApp(const _GalleryApp());
}

class _GalleryApp extends StatelessWidget {
  const _GalleryApp();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: ThemeController.instance,
      builder: (context, dark, _) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildGoYoTheme(
          dark: dark,
          systemBars:
              dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        ),
        home: SoftGalleryPage(),
      ),
    );
  }
}
