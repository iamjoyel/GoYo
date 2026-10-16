import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'widgets/soft.dart';
import 'blocked_travellers_page.dart';
import 'personal_info_page.dart';
import 'login_security_page.dart';
import 'notification_settings_page.dart';
import 'services/proximity_alert_service.dart';
import 'services/tile_cache.dart';
import 'services/telemetry_service.dart';

class AccountSettingsPage extends StatefulWidget {
  const AccountSettingsPage({super.key});

  @override
  State<AccountSettingsPage> createState() => _AccountSettingsPageState();
}

class _AccountSettingsPageState extends State<AccountSettingsPage> {
  bool _proximityAlerts = true;
  bool _diagnostics = true;
  // null while unmeasured -- rendering it as "0 B" before the directory has
  // been walked would state a fact nobody checked.
  int? _mapCacheBytes;
  bool _clearingCache = false;

  @override
  void initState() {
    super.initState();
    _loadMapCacheSize();
    ProximityAlertService.instance.isEnabled().then((value) {
      if (mounted) setState(() => _proximityAlerts = value);
    });
    TelemetryService.instance.isEnabled().then((value) {
      if (mounted) setState(() => _diagnostics = value);
    });
  }

  void _toggleProximityAlerts(bool value) {
    setState(() => _proximityAlerts = value);
    ProximityAlertService.instance.setEnabled(value);
  }

  Future<void> _loadMapCacheSize() async {
    try {
      final bytes = await TileCache.instance.cacheSizeBytes();
      if (mounted) setState(() => _mapCacheBytes = bytes);
    } catch (_) {
      // Leave it null: "we could not measure" reads as no subtitle, not 0 B.
    }
  }

  String _formatBytes(int b) {
    if (b >= 1024 * 1024) return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    if (b >= 1024) return '${(b / 1024).round()} KB';
    return '$b B';
  }

  Future<void> _clearMapCache() async {
    if (_clearingCache) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Clear map cache?', style: GoYoType.heading),
        content: Text(
          'Saved map tiles are deleted. Maps will look blank until each area '
          'loads again, so do this on a connection you are happy to use.',
          style: GoYoType.subtle,
        ),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          SoftButton.tertiary(
            label: 'Clear',
            danger: true,
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearingCache = true);
    try {
      await TileCache.instance.clearAll();
    } catch (_) {
      // Nothing to tell the user that the refreshed size will not show.
    }
    if (!mounted) return;
    setState(() => _clearingCache = false);
    await _loadMapCacheSize();
  }

  void _toggleDiagnostics(bool value) {
    setState(() => _diagnostics = value);
    TelemetryService.instance.setEnabled(value);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(GoYoSpace.xl),
          children: [
            const SoftPageHeader(title: 'Account settings'),
            const SizedBox(height: GoYoSpace.xxl),
            SoftGroup(
              children: [
                  _item(
                    context,
                    Icons.person_rounded,
                    'Personal information',
                    'Name, address and phone number',
                    (_) => PersonalInfoPage(),
                  ),
                  _item(
                    context,
                    Icons.lock_rounded,
                    'Login and security',
                    'Password and account protection',
                    (_) => LoginSecurityPage(),
                  ),
                  _item(
                    context,
                    Icons.block_rounded,
                    'Blocked travellers',
                    'People you\'ve blocked in Connect',
                    (_) => BlockedTravellersPage(),
                  ),
                  _item(
                    context,
                    Icons.notifications_rounded,
                    'Notifications',
                    'In-app, device, email and offers',
                    (_) => NotificationSettingsPage(),
                  ),
                  // The only way to clear map tiles used to be the offline-maps
                  // screen, which is gone. Without a control here a cache that
                  // picked up bad tiles could never be emptied from the app.
                  _actionItem(
                    Icons.layers_clear_rounded,
                    'Map cache',
                    _mapCacheBytes == null
                        ? 'Saved map tiles for places you have already viewed'
                        : 'Saved map tiles — ${_formatBytes(_mapCacheBytes!)}',
                    _clearingCache ? null : _clearMapCache,
                  ),
                  _switchItem(
                    Icons.vibration_rounded,
                    'Nearby spot alerts',
                    'Vibrate when you\'re within 100 m of a spot on today\'s itinerary',
                    _proximityAlerts,
                    _toggleProximityAlerts,
                  ),
                  _switchItem(
                    Icons.insights_rounded,
                    'Share diagnostics',
                    'Send crash reports and speed measurements to help fix '
                        'problems. Never includes your name, location or messages.',
                    _diagnostics,
                    _toggleDiagnostics,
                  ),
                  // "Payments — cards and payment methods" and "Accessibility"
                  // were removed: both led to an empty placeholder, and a
                  // settings row promising to store card details is worse than
                  // absent when the app takes no payments at all and has told
                  // Google exactly that. They belong back here when they do
                  // something.
              ],
            ),
            const SizedBox(height: GoYoSpace.section),
            Center(
              child: Text(
                'GoYo · Version 1.0.0',
                style: GoYoType.caption,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _switchItem(IconData icon, String title, String subtitle,
      bool value, ValueChanged<bool> onChanged) {
    return SoftListRow.toggle(
      icon: icon,
      title: title,
      subtitle: subtitle,
      value: value,
      onChanged: onChanged,
    );
  }

  /// A row that DOES something rather than going somewhere. Same shape as
  /// [_item] minus the chevron, which would promise a screen that is not
  /// there. A null [onTap] renders it disabled, for work already in flight.
  Widget _actionItem(IconData icon, String title, String subtitle,
      VoidCallback? onTap) {
    return SoftListRow(
      icon: icon,
      title: title,
      subtitle: subtitle,
      chevron: false,
      enabled: onTap != null,
      // Kept tappable-looking while disabled, so the row does not collapse
      // into plain information mid-clear.
      onTap: onTap ?? () {},
    );
  }

  Widget _item(BuildContext context, IconData icon, String title,
      String subtitle, WidgetBuilder targetPage) {
    return SoftListRow(
      icon: icon,
      title: title,
      subtitle: subtitle,
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            // A builder, not a ready-made page: the route calls it again on a
            // theme flip, and only a freshly built page picks up the new
            // palette. A const page handed in here never rebuilt at all (see
            // test/route_rebuild_test.dart).
            builder: targetPage,
          ),
        );
      },
    );
  }
}
