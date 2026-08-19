import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'app_theme.dart';
import 'blocked_travellers_page.dart';
import 'placeholder_page.dart';
import 'personal_info_page.dart';
import 'login_security_page.dart';
import 'notification_settings_page.dart';
import 'services/proximity_alert_service.dart';
import 'services/telemetry_service.dart';

class AccountSettingsPage extends StatefulWidget {
  const AccountSettingsPage({super.key});

  @override
  State<AccountSettingsPage> createState() => _AccountSettingsPageState();
}

class _AccountSettingsPageState extends State<AccountSettingsPage> {
  bool _proximityAlerts = true;
  bool _diagnostics = true;

  @override
  void initState() {
    super.initState();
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
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: GoYo.line),
                    ),
                    child: Icon(Icons.arrow_back_rounded,
                        color: GoYo.ink, size: 20),
                  ),
                ),
                const SizedBox(width: 14),
                Text(
                  'Account settings',
                  style: GoogleFonts.inter(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: GoYo.ink,
                    letterSpacing: -0.4,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Container(
              decoration: BoxDecoration(
                color: GoYo.card,
                borderRadius: BorderRadius.circular(18),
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
                  _appearanceItem(context),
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

  /// Theme choice, with "Use device setting" as a real option rather than an
  /// implied one. It also decides the launcher icon, which is applied when the
  /// app is next backgrounded — switching it while running closes the app.
  Widget _appearanceItem(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: ThemeController.instance,
      builder: (context, _, _) {
        const labels = {
          GoYoTheme.system: 'Use device setting',
          GoYoTheme.light: 'Light',
          GoYoTheme.dark: 'Dark',
        };
        final mode = ThemeController.instance.mode;
        return Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.brightness_6_rounded, size: 21, color: GoYo.tealDark),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Appearance',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: GoYo.ink)),
                    const SizedBox(height: 2),
                    Text(labels[mode]!,
                        style:
                            TextStyle(fontSize: 12.5, color: GoYo.textMuted)),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final entry in labels.entries)
                          ChoiceChip(
                            label: Text(entry.value,
                                style: const TextStyle(fontSize: 12.5)),
                            selected: mode == entry.key,
                            onSelected: (_) =>
                                ThemeController.instance.setMode(entry.key),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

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
              color: GoYo.teal.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, size: 19, color: GoYo.tealDark),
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
            activeTrackColor: GoYo.tealDark,
            activeThumbColor: Colors.white,
          ),
        ],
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
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: GoYo.teal.withValues(alpha: 0.13),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 19, color: GoYo.tealDark),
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
