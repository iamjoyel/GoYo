import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'blocked_travellers_page.dart';
import 'placeholder_page.dart';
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
        backgroundColor: GoYo.card,
        title: Text('Clear map cache?', style: GoYoType.heading),
        content: Text(
          'Saved map tiles are deleted. Maps will look blank until each area '
          'loads again, so do this on a connection you are happy to use.',
          style: TextStyle(fontSize: 13.5, color: GoYo.textMuted, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: GoYo.textMuted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Clear',
                style: TextStyle(
                    color: GoYo.danger, fontWeight: FontWeight.w800)),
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
      backgroundColor: GoYo.bg,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20.0),
          children: [
            Row(
              children: [
                GestureDetector(
                  onTap: () => Navigator.pop(context),
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: GoYo.card,
                      borderRadius: BorderRadius.circular(GoYoRadius.control),
                      border: Border.all(color: GoYo.line),
                    ),
                    child: Icon(Icons.arrow_back_rounded,
                        color: GoYo.ink, size: 20),
                  ),
                ),
                const SizedBox(width: 14),
                Text(
                  'Account settings',
                  style: GoYoType.title,
                ),
              ],
            ),
            const SizedBox(height: 24),
            Container(
              decoration: BoxDecoration(
                color: GoYo.card,
                borderRadius: BorderRadius.circular(GoYoRadius.card),
                border: Border.all(color: GoYo.line),
                boxShadow: GoYo.softShadow,
              ),
              child: Column(
                children: [
                  _item(
                    context,
                    Icons.person_rounded,
                    'Personal information',
                    'Name, address and phone number',
                    const PersonalInfoPage(),
                  ),
                  _divider(),
                  _item(
                    context,
                    Icons.lock_rounded,
                    'Login and security',
                    'Password and account protection',
                    const LoginSecurityPage(),
                  ),
                  _divider(),
                  _item(
                    context,
                    Icons.block_rounded,
                    'Blocked travellers',
                    'People you\'ve blocked in Connect',
                    const BlockedTravellersPage(),
                  ),
                  _divider(),
                  _item(
                    context,
                    Icons.notifications_rounded,
                    'Notifications',
                    'In-app, device, email and offers',
                    const NotificationSettingsPage(),
                  ),
                  _divider(),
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
                  _divider(),
                  _switchItem(
                    Icons.vibration_rounded,
                    'Nearby spot alerts',
                    'Vibrate when you\'re within 100 m of a spot on today\'s itinerary',
                    _proximityAlerts,
                    _toggleProximityAlerts,
                  ),
                  _divider(),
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
            ),
            const SizedBox(height: 32),
            Center(
              child: Text(
                'GoYo · Version 1.0.0',
                style: TextStyle(fontSize: 12, color: GoYo.textMuted),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _divider() => Padding(
        padding: const EdgeInsets.only(left: 62),
        child: Container(height: 1, color: GoYo.line),
      );

  Widget _switchItem(IconData icon, String title, String subtitle,
      bool value, ValueChanged<bool> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: GoYo.verdigris.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(GoYoRadius.chip),
            ),
            child: Icon(icon, size: 19, color: GoYo.accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: GoYo.ink,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 12, color: GoYo.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(
            value: value,
            onChanged: onChanged,
            activeTrackColor: GoYo.accent,
            activeThumbColor: GoYo.onCta,
          ),
        ],
      ),
    );
  }

  /// A row that DOES something rather than going somewhere. Same shape as
  /// [_item] minus the chevron, which would promise a screen that is not
  /// there. A null [onTap] renders it disabled, for work already in flight.
  Widget _actionItem(IconData icon, String title, String subtitle,
      VoidCallback? onTap) {
    final enabled = onTap != null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(GoYoRadius.card),
      child: Opacity(
        opacity: enabled ? 1 : 0.5,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: GoYo.verdigris.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(GoYoRadius.chip),
                ),
                child: Icon(icon, size: 19, color: GoYo.accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: GoYo.ink,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      style: TextStyle(fontSize: 12, color: GoYo.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _item(BuildContext context, IconData icon, String title,
      String subtitle, Widget? targetPage) {
    return InkWell(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => targetPage ?? PlaceholderPage(title: title),
          ),
        );
      },
      borderRadius: BorderRadius.circular(GoYoRadius.card),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: GoYo.verdigris.withValues(alpha: 0.13),
                borderRadius: BorderRadius.circular(GoYoRadius.chip),
              ),
              child: Icon(icon, size: 19, color: GoYo.accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: GoYo.ink,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 12, color: GoYo.textMuted),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: 20, color: GoYo.textMuted),
          ],
        ),
      ),
    );
  }
}
