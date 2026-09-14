import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'services/settings_service.dart';
import 'widgets/soft.dart';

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
          ],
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
