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
///   • Android: `google-services.json` in `android/app/`, and your app's
///     SHA-1 fingerprint registered on the Android OAuth client.
///   • iOS: the reversed-client-id URL scheme in `ios/Runner/Info.plist`.
///
/// ── Apple ───────────────────────────────────────────────────────────────
/// "Sign in with Apple" works out of the box on iOS 13+ once the capability is
/// enabled in Xcode. For Android/web it needs a Services ID + return URL. The
/// backend accepts audience `com.goyoapp.app` by default (override with the
/// APPLE_CLIENT_IDS env var on the server).
class AuthConfig {
  /// Web OAuth client ID — the audience the backend expects. REQUIRED.
  static const String? googleServerClientId = null;

  /// iOS OAuth client ID (iOS only; null on Android).
  static const String? googleIosClientId = null;

  /// True once a Google server client ID has been provided.
  static bool get googleConfigured =>
      googleServerClientId != null && googleServerClientId!.isNotEmpty;
}
