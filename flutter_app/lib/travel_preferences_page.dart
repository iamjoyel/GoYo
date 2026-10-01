import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'widgets/category_illustration.dart';
import 'widgets/soft.dart';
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
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(GoYoSpace.xl),
          children: [
            const SoftPageHeader(title: 'Travel preferences'),
            const SizedBox(height: GoYoSpace.sm),
            Text(
              'Answer once and every trip starts here. You can still change '
              'anything while planning.',
              style: GoYoType.subtle.copyWith(height: 1.45),
            ),
            const SizedBox(height: GoYoSpace.xxl),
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
                        style: GoYoType.caption,
                      )
                    : Wrap(
                        spacing: GoYoSpace.sm,
                        runSpacing: GoYoSpace.sm,
                        children: [
                          for (final category in _categories)
                            SoftChip(
                              label: category.name,
                              selected: _interests.contains(category.name),
                              // The same categories as Explore's map row, so
                              // the same pills: raised white, and a chosen
                              // one pressed down into its well. The food
                              // choices below match, so the page has one chip.
                              pressedIn: true,
                              illustration: CategoryIllustration.has(
                                      iconName: category.iconName,
                                      name: category.name)
                                  ? CategoryIllustration(
                                      name: category.name,
                                      iconName: category.iconName,
                                    )
                                  : null,
                              onTap: () => _toggle(_interests, category.name),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: GoYoSpace.lg),
              _section(
                icon: Icons.restaurant_rounded,
                title: 'What you eat',
                subtitle: 'Meal stops are chosen around these.',
                child: Wrap(
                  spacing: GoYoSpace.sm,
                  runSpacing: GoYoSpace.sm,
                  children: [
                    for (final option in _dietaryOptions)
                      SoftChip(
                        label: option,
                        selected: _dietary.contains(option),
                        pressedIn: true,
                        onTap: () => _toggle(_dietary, option),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: GoYoSpace.lg),
              // Status, not a warning: says where these are kept and what
              // signing in would change, without nagging a guest about it.
              Row(
                children: [
                  Icon(
                    _synced
                        ? Icons.cloud_done_rounded
                        : Icons.phone_iphone_rounded,
                    size: GoYoIconSize.small,
                    color: GoYo.textMuted,
                  ),
                  const SizedBox(width: GoYoSpace.sm),
                  Expanded(
                    child: Text(
                      _synced
                          ? 'Saved to your account.'
                          : _email == null
                              ? 'Saved on this phone. Sign in and they follow '
                                  'you to a new one.'
                              : 'Saved on this phone. We will sync them to '
                                  'your account when we can reach it.',
                      style: GoYoType.caption,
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
    return SoftSurface(
      padding: const EdgeInsets.all(GoYoSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: GoYoIconSize.small, color: GoYo.accent),
              const SizedBox(width: GoYoSpace.sm),
              Text(title, style: GoYoType.strong),
            ],
          ),
          const SizedBox(height: GoYoSpace.xs),
          // The control sits directly under what it affects, so the label
          // does not have to explain the mapping.
          Text(subtitle, style: GoYoType.caption),
          const SizedBox(height: 14),
          // Chips inside the card are made of the card, and their shadows
          // need room from the card's edge.
          child,
        ],
      ),
    );
  }
}

// _PreferenceChip, the press-aware chip this page used to draw by hand, is
// SoftChip now: every chip in the app answers the press the same way. Both
// sections draw Explore's category pills, where a chosen one sinks into a
// well rather than taking a fill.
