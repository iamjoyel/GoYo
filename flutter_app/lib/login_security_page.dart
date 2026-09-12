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
import 'services/app_sync.dart';
import 'services/passkey_store.dart';
import 'services/load_state.dart';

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
    final enrolled = await PasskeyStore.instance.isEnabledFor(email);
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
      backgroundColor: GoYo.bg,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20.0),
          children: [
            // Header
            Row(
              children: [
                Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: GoYo.card,
                  ),
                  child: IconButton(
                    icon: Icon(Icons.arrow_back, color: GoYo.ink),
                    onPressed: () => Navigator.pop(context),
                  ),
                ),
                const SizedBox(width: 15),
                Text(
                  'Login and security',
                  style: GoYoType.display,
                ),
              ],
            ),
            const SizedBox(height: 30),

            _buildPasskeySection(),
            Divider(color: GoYo.line, thickness: 1, height: 30),
            _buildDeviceHistorySection(),
            Divider(color: GoYo.line, thickness: 1, height: 30),
            _buildDeleteAccountSection(),
            const SizedBox(height: 30),
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceHistorySection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.devices_rounded, size: 20, color: GoYo.ink),
            const SizedBox(width: 8),
            Text(
              'Device history',
              style: GoYoType.heading,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Where your account has been signed in and used.',
          style: TextStyle(fontSize: 13, color: GoYo.textMuted),
        ),
        const SizedBox(height: 14),
        if (_loadingDevices)
          Center(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: CircularProgressIndicator(color: GoYo.accent),
            ),
          )
        else if (_devices.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: GoYo.card,
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              border: Border.all(color: GoYo.line),
            ),
            child: Text(
              'No sign-in activity recorded yet.',
              style: TextStyle(fontSize: 13, color: GoYo.textMuted),
            ),
          )
        else
          ..._devices.map((e) => _deviceTile(e, e['_current'] == true)),
      ],
    );
  }

  Widget _deviceTile(Map<String, dynamic> e, bool isCurrent) {
    final device = (e['device_name'] ?? 'Unknown device').toString();
    final location = (e['location'] ?? 'Unknown location').toString();
    final (date, time) = _formatDateTime(e['created_at']?.toString());

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(GoYoRadius.control),
        border: Border.all(color: GoYo.line),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: GoYo.verdigris.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(GoYoRadius.chip),
            ),
            child: Icon(Icons.smartphone_rounded, size: 20, color: GoYo.accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        device,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: GoYo.ink,
                        ),
                      ),
                    ),
                    if (isCurrent) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: GoYo.verdigris.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(GoYoRadius.card),
                        ),
                        child: Text(
                          'This device',
                          style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: GoYo.accent),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Icon(Icons.location_on_rounded,
                        size: 13, color: GoYo.textMuted),
                    const SizedBox(width: 3),
                    Expanded(
                      child: Text(
                        location,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, color: GoYo.textMuted),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '$date · $time',
                  style: TextStyle(fontSize: 12, color: GoYo.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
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
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Device Passkey',
                    style: GoYoType.heading,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _passkeyEnabled
                        ? 'Enabled for $_userEmail'
                        : _passkeyBlockedByDevice
                            ? 'Unavailable — this device has no fingerprint, '
                                'face unlock or screen lock set up.'
                            : 'Sign back in with your fingerprint, face or '
                                'screen lock instead of Google.',
                    style: GoYoType.subtle.copyWith(color: _passkeyBlockedByDevice
                          ? GoYo.danger
                          : GoYo.textMuted),
                  ),
                ],
              ),
            ),
            Switch.adaptive(
              value: _passkeyEnabled,
              activeThumbColor: GoYo.verdigris,
              activeTrackColor: GoYo.verdigris.withValues(alpha: 0.5),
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
          final prefs = await SharedPreferences.getInstance();
          final token = prefs.getString('session_token') ?? '';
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
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Remove', style: TextStyle(color: GoYo.danger)),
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
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Account management',
          style: GoYoType.heading,
        ),
        const SizedBox(height: 10),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Delete account',
              style: TextStyle(color: GoYo.danger, fontWeight: FontWeight.w600)),
          subtitle: Text('Restorable for 30 days. Your data is kept for up to 5 years.',
              style: TextStyle(color: GoYo.textMuted)),
          trailing: Icon(Icons.chevron_right, color: GoYo.danger),
          onTap: _showDeleteAccountDialog,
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
            const Text(
                'Your account will be deleted, but you can restore it by '
                'signing back in within 30 days. After that it can\'t be '
                'restored, though your data is kept for up to 5 years.'),
            const SizedBox(height: 15),
            TextField(
              controller: reasonController,
              decoration: const InputDecoration(
                labelText: 'Reason (optional)',
                border: OutlineInputBorder(),
              ),
              maxLines: 2,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Request Deletion', style: TextStyle(color: GoYo.danger)),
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
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Account deleted. Sign back in within 30 days to restore it.')),
        );
        // Sign out so the deletion sticks — signing back in within 30 days
        // is what restores the account (and its coins from the reserve).
        ItineraryGlobalState.instance.clear();
        ProgressSync.instance.clear();
        AuthService.instance.signOut();
        // Deletion has to take the conversation keys too, or they outlive the
        // account they belong to and sit in the keystore indefinitely.
        await ConnectCrypto.forgetCachedKeys();
        await ConnectCrypto.bindAccount(null);
        if (!mounted) return;
        final navigator = Navigator.of(context, rootNavigator: true);
        // Unlike sign-out, deletion must take the passkey with it — and
        // prefs.clear() no longer reaches the token now that it lives in the
        // keystore, so it has to be removed explicitly or it would outlive
        // the account it unlocks.
        await PasskeyStore.instance.clear();
        final prefs = await SharedPreferences.getInstance();
        await prefs.clear();
        // Back to the shell, which re-checks auth and starts the tabs over.
        // This used to push a fresh MainScreen, which froze the palette — see
        // _onAuthChanged in main.dart.
        navigator.popUntil((route) => route.isFirst);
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
