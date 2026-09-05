import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'models/place_model.dart';
import 'services/secure_http.dart' as http;
import 'services/travel_prefs.dart';

/// The interests and food choices a traveller states once.
///
/// The wizard already asks these on every trip and forgets them the moment
/// it closes, so the same questions came back each time — and a quick build,
/// which asks nothing at all, had nothing to personalise with. Answered here,
/// they become the starting point for both builders.
///
/// Deliberately not a form: there is no Save button and nothing to submit.
/// Each tap is the change, saved as it happens, because a preference is a
/// small reversible thing and making someone confirm it would be ceremony.
class TravelPreferencesPage extends StatefulWidget {
  const TravelPreferencesPage({super.key});

  @override
  State<TravelPreferencesPage> createState() => _TravelPreferencesPageState();
}

class _TravelPreferencesPageState extends State<TravelPreferencesPage> {
  /// Food choices the planner understands — kept in step with the wizard's
  /// own `_dietaryNeedOptions`, which the backend splits out of `travel_needs`
  /// into `dietary_needs`.
  static const _dietaryOptions = <String>[
    'Vegetarian',
    'Vegan',
    'Halal',
    'Kosher',
    'Gluten-free',
    'No seafood',
  ];

  final Set<String> _interests = {};
  final Set<String> _dietary = {};
  List<CategoryModel> _categories = [];
  bool _loading = true;
  String? _email;
  /// Whether the ACCOUNT copy is actually up to date -- not merely whether
  /// somebody is signed in. The footer says where the answers are kept, and
  /// it has to be true when it says "your account".
  bool _synced = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email');
    final loaded = await loadTravelPrefsWithStatus(email: email);
    final saved = loaded.prefs;
    final categories = await _fetchCategories();
    if (!mounted) return;
    setState(() {
      _email = (email != null && email.isNotEmpty) ? email : null;
      _synced = loaded.syncedWithAccount;
      _interests
        ..clear()
        ..addAll(saved.interests);
      _dietary
        ..clear()
        ..addAll(saved.dietary);
      _categories = categories;
      _loading = false;
    });
  }

  Future<List<CategoryModel>> _fetchCategories() async {
    try {
      final res = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/app/categories'))
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return const [];
      return (jsonDecode(res.body) as List)
          .whereType<Map>()
          .map((c) => CategoryModel.fromJson(Map<String, dynamic>.from(c)))
          .toList();
    } catch (_) {
      // An interest list that will not load is a quieter failure than an
      // error screen: the food choices below still work.
      return const [];
    }
  }

  void _toggle(Set<String> into, String value) {
    setState(() {
      if (!into.add(value)) into.remove(value);
    });
    // The device write inside happens first and unconditionally; the account
    // half may not land, and the footer is corrected either way rather than
    // claiming a sync that did not happen.
    saveTravelPrefs(
      TravelPrefs(interests: {..._interests}, dietary: {..._dietary}),
      email: _email,
    ).then((synced) {
      if (mounted && synced != _synced) setState(() => _synced = synced);
    });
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
                Expanded(
                  child: Text('Travel preferences', style: GoYoType.title),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Answer once and every trip starts here. You can still change '
              'anything while planning.',
              style: TextStyle(
                fontSize: 13,
                height: 1.45,
                color: GoYo.textMuted,
              ),
            ),
            const SizedBox(height: 22),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              _section(
                icon: Icons.interests_rounded,
                title: 'What you like',
                subtitle: 'Trips lean towards these when there is a choice.',
                child: _categories.isEmpty
                    ? Text(
                        'Interests will appear once categories load.',
                        style: TextStyle(
                            fontSize: 12.5, color: GoYo.textMuted),
                      )
                    : Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final category in _categories)
                            _PreferenceChip(
                              label: category.name,
                              selected: _interests.contains(category.name),
                              onTap: () => _toggle(_interests, category.name),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 16),
              _section(
                icon: Icons.restaurant_rounded,
                title: 'What you eat',
                subtitle: 'Meal stops are chosen around these.',
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final option in _dietaryOptions)
                      _PreferenceChip(
                        label: option,
                        selected: _dietary.contains(option),
                        onTap: () => _toggle(_dietary, option),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              // Status, not a warning: says where these are kept and what
              // signing in would change, without nagging a guest about it.
              Row(
                children: [
                  Icon(
                    _synced
                        ? Icons.cloud_done_rounded
                        : Icons.phone_iphone_rounded,
                    size: 15,
                    color: GoYo.textMuted,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      _synced
                          ? 'Saved to your account.'
                          : _email == null
                              ? 'Saved on this phone. Sign in and they follow '
                                  'you to a new one.'
                              : 'Saved on this phone. We will sync them to '
                                  'your account when we can reach it.',
                      style:
                          TextStyle(fontSize: 12, color: GoYo.textMuted),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _section({
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(GoYoRadius.card),
        border: Border.all(color: GoYo.line),
        boxShadow: GoYo.softShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: GoYo.verdigrisDeep),
              const SizedBox(width: 8),
              Text(
                title,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  color: GoYo.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          // The control sits directly under what it affects, so the label
          // does not have to explain the mapping.
          Text(
            subtitle,
            style: TextStyle(fontSize: 12, color: GoYo.textMuted),
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

/// A chip that answers the press, not the release.
///
/// The wizard's own chip only changes on tap completion, so a finger held
/// down on it gets nothing back until it lifts. Here the press is
/// acknowledged the instant it lands and the selection settles afterwards --
/// the difference between a control that feels connected and one that feels
/// like it is thinking about it.
class _PreferenceChip extends StatefulWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _PreferenceChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  State<_PreferenceChip> createState() => _PreferenceChipState();
}

class _PreferenceChipState extends State<_PreferenceChip> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    // Respect the platform's reduce-motion setting: the state change still
    // reads, it just stops moving to say so.
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    return GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapCancel: () => setState(() => _pressed = false),
      onTapUp: (_) => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _pressed && !reduceMotion ? 0.96 : 1.0,
        duration: GoYoMotion.press,
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: reduceMotion ? Duration.zero : GoYoMotion.settle,
          curve: GoYoMotion.settleCurve,
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? GoYo.abyss : GoYo.bg,
            borderRadius: BorderRadius.circular(GoYoRadius.card),
            border: Border.all(color: selected ? GoYo.abyss : GoYo.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (selected) ...[
                Icon(Icons.check_rounded, size: 14, color: GoYo.verdigris),
                const SizedBox(width: 5),
              ],
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: selected ? Colors.white : GoYo.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
