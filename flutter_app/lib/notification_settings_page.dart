import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'app_theme.dart';
import 'services/settings_service.dart';

/// The four notification channels a traveller can toggle. Each persists to
/// the backend (and a local cache); in-app + device toggles gate real
/// behaviour, email + offers gate the backend's email/marketing sends.
class NotificationSettingsPage extends StatefulWidget {
  const NotificationSettingsPage({super.key});

  @override
  State<NotificationSettingsPage> createState() =>
      _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends State<NotificationSettingsPage> {
  bool _loading = true;
  final Map<String, bool> _prefs = {
    'in_app': true,
    'device': true,
    'email': true,
    'offers': true,
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SettingsService.instance.notificationPrefs();
    if (mounted) {
      setState(() {
        _prefs.addAll(prefs);
        _loading = false;
      });
    }
  }

  Future<void> _toggle(String key, bool value) async {
    setState(() => _prefs[key] = value); // optimistic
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
                  'Notifications',
                  style: GoogleFonts.inter(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: GoYo.ink,
                    letterSpacing: -0.4,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Text(
                'Choose how GoYo can reach you.',
                style: TextStyle(fontSize: 13, color: GoYo.textMuted),
              ),
            ),
            const SizedBox(height: 20),
            if (_loading)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(30),
                  child: CircularProgressIndicator(color: GoYo.tealDark),
                ),
              )
            else
              Container(
                decoration: BoxDecoration(
                  color: GoYo.card,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: GoYo.line),
                  boxShadow: GoYo.softShadow,
                ),
                child: Column(
                  children: [
                    _tile(
                      Icons.notifications_active_rounded,
                      'In-app notifications',
                      'Connection, message and place updates inside the app',
                      'in_app',
                    ),
                    _divider(),
                    _tile(
                      Icons.phone_iphone_rounded,
                      'Device notifications',
                      'Alerts on your phone, including nearby-spot buzzes',
                      'device',
                    ),
                    _divider(),
                    _tile(
                      Icons.email_rounded,
                      'Email notifications',
                      'Account and trip emails',
                      'email',
                    ),
                    _divider(),
                    _tile(
                      Icons.local_offer_rounded,
                      'Offers and updates',
                      'Deals, new features and travel inspiration',
                      'offers',
                    ),
                  ],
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

  Widget _tile(IconData icon, String title, String subtitle, String key) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: GoYo.teal.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(10),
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
            value: _prefs[key] ?? true,
            onChanged: (v) => _toggle(key, v),
            activeTrackColor: GoYo.tealDark,
            activeThumbColor: Colors.white,
          ),
        ],
      ),
    );
  }
}
