import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;

/// OAuth client IDs for social sign-in.
///
/// These come from your Google Cloud Console and Apple Developer account.
/// Until they are filled in, the app shows a clear "not configured yet"
/// message instead of silently failing.
///
/// ── Google ──────────────────────────────────────────────────────────────
/// In Google Cloud Console → APIs & Services → Credentials, create OAuth
/// client IDs and paste them here:
///
///   • [googleServerClientId] — the **Web** client ID. REQUIRED. The backend
///     verifies the ID token against this audience, and Android asks Google to
///     mint the ID token for this audience. Without it, login is refused.
///
///   • [googleIosClientId] — the **iOS** client ID (iOS only). On Android the
///     client ID comes from `android/app/google-services.json`, so leave this
///     null there.
///
/// You also need, per platform:
///   • Android: an Android OAuth client registering package
///     `com.goyonders.goyo` + your signing SHA-1. That's all — google_sign_in
///     7.x takes the client ID from [googleServerClientId] below, so there is
///     NO `google-services.json` to add (nothing here reads it: the project
///     applies no `com.google.gms.google-services` Gradle plugin). Each signing
///     key needs its own client — debug, upload, and the Play App Signing
///     certificate all have different fingerprints.
///   • iOS: the reversed-client-id URL scheme in `ios/Runner/Info.plist`.
///
/// Never ship the `client_secret_*.json` the console offers for download — the
/// secret is for server-side flows and is extractable from any APK.
///
/// ── Apple ───────────────────────────────────────────────────────────────
/// "Sign in with Apple" works out of the box on iOS 13+ once the capability is
/// enabled in Xcode. For Android/web it needs a Services ID + return URL. The
/// backend accepts audience `com.goyonders.goyo` by default (override with the
/// APPLE_CLIENT_IDS env var on the server).
class AuthConfig {
  /// Web OAuth client ID — the audience the backend expects. REQUIRED.
  ///
  /// This is deliberately the **Web** client, not the Android one: on Android
  /// `google_sign_in` asks Google to mint the ID token for this audience, and
  /// the backend checks exactly this value. Client IDs are public (the client
  /// *secret* is not, and isn't needed here), so committing this is fine.
  static const String googleServerClientId =
      '960756394652-5a81m4gup0kare1qq66au7nqp2iltgcc.apps.googleusercontent.com';

  /// iOS OAuth client ID. Apple platforms only — see [platformClientId].
  static const String googleIosClientId =
      '960756394652-ssfqftsg01ghp77tmv5pof75r9kknhjo.apps.googleusercontent.com';

  /// The client ID to hand `google_sign_in` on the CURRENT platform.
  ///
  /// Apple platforms need the iOS client explicitly. Android must get `null`:
  /// its client ID comes from `android/app/google-services.json`, and handing
  /// it the iOS client instead makes sign-in fail with a DEVELOPER_ERROR
  /// (`ApiException: 10`).
  static String? get platformClientId =>
      (!kIsWeb &&
              (defaultTargetPlatform == TargetPlatform.iOS ||
                  defaultTargetPlatform == TargetPlatform.macOS))
          ? googleIosClientId
          : null;

  /// True once a Google server client ID has been provided.
  static bool get googleConfigured => googleServerClientId.isNotEmpty;
}
