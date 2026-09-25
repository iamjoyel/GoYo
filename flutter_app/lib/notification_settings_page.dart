import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart' show openAppSettings;
import 'app_theme.dart';
import 'services/push_service.dart';
import 'services/settings_service.dart';
import 'widgets/soft.dart';

/// The four notification channels a traveller can toggle. Each persists to
/// the backend (and a local cache); in-app + device toggles gate real
/// behaviour, email + offers gate the backend's email/marketing sends.
class NotificationSettingsPage extends StatefulWidget {
  const NotificationSettingsPage({super.key});

  /// Test seam: widget tests have neither Firebase nor the permission
  /// channel, so the real check always answers "not blocked". Setting this
  /// lets a test answer for Android.
  @visibleForTesting
  static Future<bool> Function()? debugBlockedBySystem;

  @override
  State<NotificationSettingsPage> createState() =>
      _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends State<NotificationSettingsPage>
    with WidgetsBindingObserver {
  bool _loading = true;

  /// Whether Android is dropping GoYo's notifications. False until known and
  /// wherever it cannot be asked: no note is better than a wrong one.
  bool _blocked = false;
  final Map<String, bool> _prefs = {
    'in_app': true,
    'device': true,
    'email': true,
    'offers': true,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from Android's settings the switch there may have moved, so ask
  /// again: the note must go the moment it stops being true.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkBlocked();
  }

  Future<void> _load() async {
    final prefs = await SettingsService.instance.notificationPrefs();
    final blocked = await _blockedBySystem();
    if (mounted) {
      setState(() {
        _prefs.addAll(prefs);
        _blocked = blocked;
        _loading = false;
      });
    }
  }

  /// Whether Android is dropping GoYo's notifications. Only asked where push
  /// can work at all: on iOS, the web, or an install without Firebase there
  /// is no switch in Android to point at, and the note would be noise.
  static Future<bool> _blockedBySystem() {
    final debug = NotificationSettingsPage.debugBlockedBySystem;
    if (debug != null) return debug();
    final push = PushService.instance;
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        !push.isReady) {
      return Future.value(false);
    }
    return push.blockedBySystem();
  }

  Future<void> _checkBlocked() async {
    final blocked = await _blockedBySystem();
    if (mounted && blocked != _blocked) setState(() => _blocked = blocked);
  }

  /// The note shows only when it is both true and matters: phone alerts are
  /// on here, and Android is dropping them anyway.
  bool get _showBlockedNote =>
      !_loading && _prefs['device'] == true && _blocked;

  Future<void> _openSettings() async {
    try {
      await openAppSettings();
    } catch (_) {}
  }

  Future<void> _toggle(String key, bool value) async {
    setState(() => _prefs[key] = value); // optimistic
    // Switched on while Android blocks it: say why nothing will arrive now,
    // not on the next visit.
    if (key == 'device' && value) _checkBlocked();
    final ok = await SettingsService.instance.setNotificationPref(key, value);
    if (!ok && mounted) {
      setState(() => _prefs[key] = !value); // revert on failure
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save — check your connection')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(GoYoSpace.xl),
          children: [
            const SoftPageHeader(
              title: 'Notifications',
              subtitle: 'Choose how GoYo can reach you.',
            ),
            const SizedBox(height: GoYoSpace.xxl),
            if (_loading)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(30),
                  child: CircularProgressIndicator(color: GoYo.accent),
                ),
              )
            else
              SoftGroup(
                children: [
                  _tile(
                    Icons.notifications_active_rounded,
                    'In-app notifications',
                    'Connection, message and place updates inside the app',
                    'in_app',
                  ),
                  _tile(
                    Icons.phone_iphone_rounded,
                    'Device notifications',
                    'Alerts on your phone, including nearby-spot buzzes',
                    'device',
                  ),
                  _tile(
                    Icons.email_rounded,
                    'Email notifications',
                    'Account and trip emails',
                    'email',
                  ),
                  _tile(
                    Icons.local_offer_rounded,
                    'Offers and updates',
                    'Deals, new features and travel inspiration',
                    'offers',
                  ),
                ],
              ),
            // A cross-fade, which is also the reduced-motion form: the note
            // follows the switch that caused it without anything moving.
            AnimatedSwitcher(
              duration: GoYoMotion.quick,
              child: _showBlockedNote
                  ? _blockedNote()
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }

  /// Said the way Login & security says its passkey is blocked by the
  /// device: the one state on the page that is a problem rather than a
  /// preference, so a warning with an icon and the way out beside it. A live
  /// region, because it appears in answer to the switch just flipped and a
  /// screen reader should hear why that switch will not deliver anything.
  Widget _blockedNote() {
    return Semantics(
      container: true,
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: GoYoSpace.md),
        child: SoftNotice.warning(
          message: "Android is blocking GoYo's notifications, so none will "
              'reach this phone.',
          action: SoftButton.tertiary(
            label: 'Open settings',
            compact: true,
            onPressed: _openSettings,
          ),
        ),
      ),
    );
  }

  Widget _tile(IconData icon, String title, String subtitle, String key) {
    return SoftListRow.toggle(
      icon: icon,
      title: title,
      subtitle: subtitle,
      value: _prefs[key] ?? true,
      onChanged: (v) => _toggle(key, v),
    );
  }
}
