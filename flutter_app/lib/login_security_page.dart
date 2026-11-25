import 'dart:async';

import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'dart:convert';
import 'api_config.dart';
import 'services/connect_crypto.dart';
import 'widgets/biometric_auth_sheet.dart';
import 'services/settings_service.dart';
import 'services/auth_service.dart';
import 'models/itinerary_state.dart';
import 'services/account_caches.dart';
import 'services/account_identity.dart';
import 'services/app_sync.dart';
import 'services/mesh_service.dart';
import 'services/offline_store.dart';
import 'services/passkey_store.dart';
import 'services/session_token_store.dart';
import 'services/push_service.dart';
import 'services/load_state.dart';
import 'widgets/soft.dart';

class LoginSecurityPage extends StatefulWidget {
  const LoginSecurityPage({super.key});

  @override
  State<LoginSecurityPage> createState() => _LoginSecurityPageState();
}

class _LoginSecurityPageState extends State<LoginSecurityPage> {
  bool _passkeyEnabled = false;
  /// Enrolled, but the device has since lost every way of verifying the user.
  bool _passkeyBlockedByDevice = false;
  String _userEmail = '';
  String _userName = '';

  // Read-only device history.
  List<Map<String, dynamic>> _devices = [];
  bool _loadingDevices = true;
  /// In-flight guard for the deletion request.
  bool _deleting = false;

  @override
  void initState() {
    super.initState();
    _loadPasskeyState();
    _loadDevices();
  }

  Future<void> _loadPasskeyState() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email') ?? '';
    // This account's passkey, not one another account left at the same
    // address (an address can pass to another account).
    final enrolled = await PasskeyStore.instance
        .belongsTo(email, await AccountIdentity.current());
    // Show the toggle as on only if the device can still verify the user. If
    // the screen lock and every biometric were removed after enrolment there
    // is nothing left to challenge, and the login screen already hides the
    // shortcut — reporting "Enabled" here would contradict it.
    final usable = enrolled && await BiometricAvailability.isAvailable();
    if (!mounted) return;
    setState(() {
      _userEmail = email;
      _userName = prefs.getString('user_name') ?? 'User';
      _passkeyEnabled = usable;
      _passkeyBlockedByDevice = enrolled && !usable;
    });
  }

  Future<void> _loadDevices() async {
    final events = await SettingsService.instance.loginEvents();
    final thisDevice = await SettingsService.instance.deviceName();

    // Show one row per device: this device first, then the most recent
    // sign-in from each OTHER device — not the full per-device history.
    final byDevice = <String, Map<String, dynamic>>{};
    for (final e in events) {
      final name = (e['device_name'] ?? 'Unknown device').toString();
      // events arrive newest-first, so the first seen per device is latest.
      byDevice.putIfAbsent(name, () => e);
    }
    final ordered = <Map<String, dynamic>>[];
    if (byDevice.containsKey(thisDevice)) {
      ordered.add({...byDevice.remove(thisDevice)!, '_current': true});
    }
    ordered.addAll(byDevice.values);

    if (mounted) {
      setState(() {
        _devices = ordered;
        _loadingDevices = false;
      });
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
            const SoftPageHeader(title: 'Login and security'),
            const SizedBox(height: GoYoSpace.xxl),

            _buildPasskeySection(),
            const SizedBox(height: GoYoSpace.section),
            _buildDeviceHistorySection(),
            const SizedBox(height: GoYoSpace.section),
            _buildDeleteAccountSection(),
            const SizedBox(height: GoYoSpace.section),
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceHistorySection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SoftSectionHeader(title: 'Device history'),
        const SizedBox(height: GoYoSpace.xs),
        Text(
          'Where your account has been signed in and used.',
          style: GoYoType.subtle,
        ),
        const SizedBox(height: GoYoSpace.lg),
        if (_loadingDevices)
          Center(
            child: Padding(
              padding: const EdgeInsets.all(GoYoSpace.lg),
              child: CircularProgressIndicator(color: GoYo.accent),
            ),
          )
        else if (_devices.isEmpty)
          const SoftNotice.info(
            icon: Icons.devices_rounded,
            message: 'No sign-in activity recorded yet.',
          )
        else
          SoftGroup(
            children: [
              for (final e in _devices) _deviceTile(e, e['_current'] == true),
            ],
          ),
      ],
    );
  }

  Widget _deviceTile(Map<String, dynamic> e, bool isCurrent) {
    final device = (e['device_name'] ?? 'Unknown device').toString();
    final location = (e['location'] ?? 'Unknown location').toString();
    final (date, time) = _formatDateTime(e['created_at']?.toString());

    return SoftListRow(
      icon: Icons.smartphone_rounded,
      title: device,
      subtitle: '$location\n$date · $time',
      trailing: isCurrent
          ? const SoftPill(label: 'This device', tone: SoftTone.success)
          : null,
    );
  }

  /// ISO timestamp → ("16 Jul 2026", "7:19 pm").
  (String, String) _formatDateTime(String? iso) {
    if (iso == null) return ('—', '');
    try {
      final dt = DateTime.parse(iso).toLocal();
      const months = [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
      ];
      final date = '${dt.day} ${months[dt.month - 1]} ${dt.year}';
      final h24 = dt.hour;
      final h = h24 % 12 == 0 ? 12 : h24 % 12;
      final ampm = h24 < 12 ? 'am' : 'pm';
      final time = '$h:${dt.minute.toString().padLeft(2, '0')} $ampm';
      return (date, time);
    } catch (_) {
      return (iso, '');
    }
  }

  Widget _buildPasskeySection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SoftGroup(
          children: [
            SoftListRow.toggle(
              icon: Icons.fingerprint_rounded,
              title: 'Device passkey',
              subtitle: _passkeyEnabled
                  ? 'Enabled for $_userEmail'
                  : 'Sign back in with your fingerprint, face or screen lock '
                      'instead of Google.',
              value: _passkeyEnabled,
              onChanged: (value) {
                if (value) {
                  _enablePasskey();
                } else {
                  _disablePasskey();
                }
              },
            ),
          ],
        ),
        // The one state that is a problem, not a preference: said as a
        // warning with an icon rather than as a subtitle turned red.
        if (_passkeyBlockedByDevice) ...[
          const SizedBox(height: GoYoSpace.md),
          const SoftNotice.warning(
            message: 'Unavailable — this device has no fingerprint, face '
                'unlock or screen lock set up.',
          ),
        ],
      ],
    );
  }

  Future<void> _enablePasskey() async {
    if (_userEmail.isEmpty) return;

    final messenger = ScaffoldMessenger.of(context);

    // Never offer a lock the device can't enforce: with no screen lock and no
    // enrolled biometric there is nothing to challenge, and the passkey would
    // be a sign-in with no check at all.
    if (!await BiometricAvailability.isAvailable()) {
      if (!mounted) return;
      setState(() => _passkeyEnabled = false);
      messenger.showSnackBar(const SnackBar(
        content: Text(
            'Set up a fingerprint, face unlock or screen lock on this device '
            'first — the passkey needs it to verify you.'),
      ));
      return;
    }

    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      // A dismissed sheet must leave the toggle off, not half-on.
      builder: (context) => BiometricAuthSheet(
        title: 'Register Passkey',
        subtitle: 'Save this device as a secure passkey for $_userEmail.',
        isRegistering: true,
        onFailure: (message) {
          if (!mounted) return;
          setState(() => _passkeyEnabled = false);
          messenger.showSnackBar(SnackBar(content: Text(message)));
        },
        onSuccess: () async {
          // Keep a copy of the session token with the passkey: signing back in
          // this way has to restore a real session, or token-gated endpoints
          // (your own Connect profile) would refuse the request afterwards.
          // It goes to the keystore, never to plain preferences.
          String token = '';
          try {
            token = await SessionTokenStore.instance.read();
          } on SessionTokenUnavailable {
            // Unreadable just now: said below, as for no token at all.
          }
          if (token.isEmpty) {
            messenger.showSnackBar(const SnackBar(
                content: Text(
                    'Could not register the passkey — please sign in again.')));
            return;
          }
          await PasskeyStore.instance
              .save(email: _userEmail, name: _userName, token: token);
          // Confirm it really landed: a keystore write can fail silently on a
          // locked or unsupported device, and a passkey that isn't stored
          // would fail at sign-in instead of here.
          if (await PasskeyStore.instance.read() == null) {
            messenger.showSnackBar(const SnackBar(
                content: Text(
                    "This device wouldn't store the passkey securely, so it "
                    'has not been enabled.')));
            return;
          }
          if (!mounted) return;
          setState(() {
            _passkeyEnabled = true;
            _passkeyBlockedByDevice = false;
          });
          messenger.showSnackBar(
            const SnackBar(content: Text('Device passkey registered.')),
          );
        },
      ),
    );
  }

  Future<void> _disablePasskey() async {
    final messenger = ScaffoldMessenger.of(context);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Disable Passkey'),
        // There is no password to fall back on — sign-in is Google/Apple only,
        // so promising one was simply untrue.
        content: const Text(
            'Remove the passkey from this device? You’ll sign in with Google '
            'next time instead.'),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          SoftButton.tertiary(
            label: 'Remove',
            danger: true,
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await PasskeyStore.instance.clear();
      if (!mounted) return;
      setState(() {
        _passkeyEnabled = false;
        _passkeyBlockedByDevice = false;
      });
      messenger.showSnackBar(
        const SnackBar(content: Text('Passkey removed.')),
      );
    }
  }

  Widget _buildDeleteAccountSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SoftSectionHeader(title: 'Account management'),
        const SizedBox(height: GoYoSpace.md),
        SoftGroup(
          children: [
            SoftListRow(
              icon: Icons.delete_forever_rounded,
              title: 'Delete account',
              subtitle:
                  'Restorable for 30 days, then your personal data is erased.',
              destructive: true,
              // The request is already in flight; the row says so by dimming
              // instead of inviting a second tap.
              enabled: !_deleting,
              onTap: _showDeleteAccountDialog,
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _showDeleteAccountDialog() async {
    final reasonController = TextEditingController();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Account'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Says what the day-30 purge really does (purge_personal_data in
            // main.py): only the deletion record outlives it, as the Privacy
            // Policy and the /delete-account page already say.
            const Text(
                'Your account will be deleted, but you can restore it by '
                'signing back in within 30 days. After that your personal '
                'data is erased for good. We keep only your email address '
                'and coin totals for up to 5 years, to stop sign-up rewards '
                'being abused.'),
            const SizedBox(height: GoYoSpace.lg),
            SoftField(
              controller: reasonController,
              label: 'Reason (optional)',
              maxLines: 2,
            ),
          ],
        ),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          SoftButton.tertiary(
            label: 'Request deletion',
            danger: true,
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );

    if (confirm == true) {
      _submitDeletionRequest(reasonController.text);
    }
  }

  Future<void> _submitDeletionRequest(String reason) async {
    if (_userEmail.isEmpty || _deleting) return;
    // There was no progress indicator and no disabled state, so during a slow
    // post the screen looked inert and invited a second tap.
    setState(() => _deleting = true);
    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/deletion-requests'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'user_name': _userName,
          'email': _userEmail,
          'reason': reason.isEmpty ? 'No reason provided' : reason,
        }),
      );

      if (response.statusCode == 200) {
        // Only the message needs the page. The sign-out below must run even
        // if it was closed while the request was out, or the deleted account
        // stays signed in on this phone with its session token.
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Account deleted. Sign back in within 30 days to restore it.')),
          );
        }
        // Sign out so the deletion sticks — signing back in within 30 days
        // is what restores the account (and its coins from the reserve).
        ItineraryGlobalState.instance.clear();
        ProgressSync.instance.clear();
        AuthService.instance.signOut();
        // And this phone's push token, before prefs.clear() below: the
        // deleted account must stop buzzing a phone it no longer signs in on.
        PushService.instance.signOut();
        // Deletion has to take the conversation keys too, or they outlive the
        // account they belong to and sit in the keystore indefinitely.
        await ConnectCrypto.forgetCachedKeys();
        await ConnectCrypto.bindAccount(null);
        // Offline Connect too: off, nothing of the account left in memory,
        // and its history deleted while prefs still say whose it is.
        unawaited(MeshService.instance.signOut());
        await OfflineStore.instance.deleteAccountHistory();
        // Unlike sign-out, deletion must take the passkey with it — and
        // prefs.clear() no longer reaches the token now that it lives in the
        // keystore, so it has to be removed explicitly or it would outlive
        // the account it unlocks.
        await PasskeyStore.instance.clear();
        // The session token too: in the keystore, out of prefs.clear()'s reach.
        // All of it before the mounted check: a page closed meanwhile used to
        // skip the wipe and leave the deleted account signed in.
        await SessionTokenStore.instance.clear();
        final prefs = await SharedPreferences.getInstance();
        AccountCaches.clearBeforeWipe();
        await prefs.clear();
        AccountCaches.clearAfterWipe();
        // Back to the shell, which re-checks auth and starts the tabs over.
        // This used to push a fresh MainScreen, which froze the palette — see
        // _onAuthChanged in main.dart.
        if (mounted) {
          Navigator.of(context, rootNavigator: true)
              .popUntil((route) => route.isFirst);
        }
        AuthSync.instance.bump();
      } else {
        // "Error: Exception: Failed to submit request" is what this used to
        // render, on the account-deletion screen Play reviews specifically.
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text(LoadOutcome.failed(classifyStatus(response.statusCode))
                    .message),
          ));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(LoadOutcome.failed(classifyError(e)).message)),
        );
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

}
