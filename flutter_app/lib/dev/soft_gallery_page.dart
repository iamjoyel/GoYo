import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../widgets/category_illustration.dart';
import '../widgets/soft.dart';

/// Whether this build carries the design gallery. Off in every Play build;
/// switch on with `--dart-define=GOYO_GALLERY=true` for a review sideload.
const bool kSoftGallery = bool.fromEnvironment('GOYO_GALLERY');

/// Every soft-depth component in every state, in one scrolling page, plus
/// mock-ups of the pieces the Home/Explore pilot does not reach yet.
///
/// This exists so the system can be judged on the handset — shadows, rings
/// and recesses read differently on an OLED panel at arm's length than in any
/// screenshot — and so token values can be tuned against the real thing
/// before thirty screens depend on them.
class SoftGalleryPage extends StatefulWidget {
  const SoftGalleryPage({super.key});

  @override
  State<SoftGalleryPage> createState() => _SoftGalleryPageState();
}

class _SoftGalleryPageState extends State<SoftGalleryPage> {
  String _chip = 'Beach';
  String _segment = 'day1';
  bool _loading = false;
  final _error = TextEditingController(text: 'joyel@');

  @override
  void dispose() {
    _error.dispose();
    super.dispose();
  }

  static const _categories = [
    ('All', 'all'),
    ('Beach', 'beach'),
    ('Waterfall', 'waterfall'),
    ('Castle', 'castle'),
    ('Mountain peak', 'mountain_peak'),
    ('Church', 'church'),
    ('Museum', 'museum'),
    ('Historical landmark', 'historical_landmark'),
    ('Park', 'park'),
    ('Tourist attraction', 'tourist_attraction'),
    ('Bed & Food', 'bed_&_food'),
    ('Photo spot', 'photo_spot'),
    ('Movie spots', 'movie_spots'),
    ('River', 'river'),
    ('Lake', 'lake'),
    ('Activities', 'activities'),
    ('Benches', 'benches'),
  ];

  Widget _section(String title, List<Widget> children) => Padding(
        padding: const EdgeInsets.only(bottom: GoYoSpace.section),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SoftSectionHeader(title: title),
            const SizedBox(height: GoYoSpace.lg),
            ...children,
          ],
        ),
      );

  Widget _wrap(List<Widget> children) => Wrap(
        spacing: GoYoSpace.md,
        runSpacing: GoYoSpace.lg,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: children,
      );

  Widget _caption(String text) => Padding(
        padding: const EdgeInsets.only(top: GoYoSpace.sm),
        child: Text(text, style: GoYoType.caption),
      );

  void _openSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => SoftSheet(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Filter spots', style: GoYoType.title),
            const SizedBox(height: GoYoSpace.lg),
            SoftSegmented<String>(
              segments: const [('any', 'Any'), ('free', 'Free'), ('paid', 'Paid')],
              selected: 'free',
              onChanged: (_) {},
            ),
            const SizedBox(height: GoYoSpace.lg),
            const SoftSurface(
              padding: EdgeInsets.all(GoYoSpace.lg),
              child: Text('A raised card inside a sheet is made of the sheet.'),
            ),
            const SizedBox(height: GoYoSpace.xl),
            SoftButton.primary(
              label: 'Show 24 spots',
              expand: true,
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
              GoYoSpace.xl, GoYoSpace.md, GoYoSpace.xl, GoYoSpace.section * 3),
          children: [
            Row(
              children: [
                const SoftIconButton.back(),
                const SizedBox(width: GoYoSpace.md),
                Expanded(child: Text('Soft depth', style: GoYoType.title)),
                SoftIconButton(
                  icon: GoYo.dark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
                  tooltip: 'Switch theme',
                  circle: true,
                  onPressed: ThemeController.instance.toggle,
                ),
              ],
            ),
            const SizedBox(height: GoYoSpace.xxl),

            _section('Depth tiers', [
              _wrap([
                for (final (label, depth, lite) in const [
                  ('Inset', GoYoDepth.inset, false),
                  ('Inset-lite', GoYoDepth.inset, true),
                  ('Flat', GoYoDepth.flat, false),
                  ('Raised', GoYoDepth.raised, false),
                  ('Floating', GoYoDepth.floating, false),
                ])
                  Column(children: [
                    SizedBox(
                      width: 92,
                      height: 64,
                      child: SoftSurface(depth: depth, lite: lite,
                          radius: GoYoRadius.control),
                    ),
                    _caption(label),
                  ]),
              ]),
            ]),

            _section('Buttons', [
              SoftButton.primary(
                label: 'Build my trip',
                icon: Icons.auto_awesome_rounded,
                loading: _loading,
                expand: true,
                onPressed: () => setState(() => _loading = !_loading),
              ),
              _caption('Tap to toggle loading — the width holds.'),
              const SizedBox(height: GoYoSpace.lg),
              _wrap([
                SoftButton.secondary(label: 'Save', onPressed: () {}),
                SoftButton.tertiary(label: 'Not now', onPressed: () {}),
                SoftButton.destructive(label: 'Delete', onPressed: () {}),
              ]),
              const SizedBox(height: GoYoSpace.lg),
              _wrap([
                SoftButton.primary(label: 'View itinerary', compact: true, onPressed: () {}),
                SoftButton.secondary(label: 'View spot', compact: true, onPressed: () {}),
                const SoftButton.primary(label: 'Disabled', compact: true, onPressed: null),
                const SoftButton.secondary(label: 'Disabled', compact: true, onPressed: null),
              ]),
            ]),

            _section('Icon buttons', [
              _wrap([
                SoftIconButton(icon: Icons.notifications_rounded, tooltip: 'Raised', circle: true, onPressed: () {}),
                SoftIconButton(icon: Icons.my_location_rounded, tooltip: 'Active', active: true, onPressed: () {}),
                SoftIconButton(icon: Icons.navigation_rounded, tooltip: 'Filled', filled: true, circle: true, onPressed: () {}),
                SoftIconButton(icon: Icons.layers_rounded, tooltip: 'Busy', busy: true, onPressed: () {}),
                const SoftIconButton(icon: Icons.bookmark_rounded, tooltip: 'Disabled', onPressed: null),
              ]),
            ]),

            _section('Chips', [
              SizedBox(
                height: SoftChip.height + GoYoSpace.lg * 2,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  padding: const EdgeInsets.symmetric(vertical: GoYoSpace.lg),
                  itemCount: _categories.length,
                  separatorBuilder: (_, _) => const SizedBox(width: GoYoSpace.sm),
                  itemBuilder: (context, i) {
                    final (name, icon) = _categories[i];
                    return SoftChip(
                      label: name,
                      selected: _chip == name,
                      illustration: CategoryIllustration(name: name, iconName: icon),
                      onTap: () => setState(() => _chip = name),
                    );
                  },
                ),
              ),
              _wrap([
                SoftChip(label: 'Free entry', icon: Icons.sell_rounded, onTap: () {}),
                const SoftChip(label: 'Disabled', onTap: null),
                const SoftChip(label: 'Selected, disabled', selected: true, onTap: null),
              ]),
            ]),

            _section('Segmented', [
              SoftSegmented<String>(
                segments: const [('day1', 'Day 1'), ('day2', 'Day 2'), ('day3', 'Day 3')],
                selected: _segment,
                onChanged: (v) => setState(() => _segment = v),
              ),
            ]),

            _section('Fields', [
              const SoftField(label: 'Where to?', hint: 'A city, a beach, a trail',
                  prefixIcon: Icons.search_rounded),
              const SizedBox(height: GoYoSpace.lg),
              SoftField(controller: _error, label: 'Email',
                  errorText: 'That address is missing its domain'),
              const SizedBox(height: GoYoSpace.lg),
              const SoftField(label: 'Referral code', hint: 'GOYO-2026', success: true),
              const SizedBox(height: GoYoSpace.lg),
              const SoftField(label: 'Username', hint: 'Locked for 14 days', enabled: false),
            ]),

            _section('XP and achievement', [
              SoftSurface(
                padding: const EdgeInsets.all(GoYoSpace.lg),
                child: Row(
                  children: [
                    SizedBox(
                      width: 56,
                      height: 56,
                      child: SoftSurface(
                        color: GoYo.brass,
                        radius: GoYoRadius.pill,
                        child: Center(
                          child: Text('7', style: GoYoType.title.copyWith(color: GoYo.onBrass)),
                        ),
                      ),
                    ),
                    const SizedBox(width: GoYoSpace.lg),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Expanded(child: Text('Explorer · Level 7', style: GoYoType.strong)),
                            const SoftPill(label: '+40 XP', tone: SoftTone.brass,
                                icon: Icons.star_rounded),
                          ]),
                          const SizedBox(height: GoYoSpace.sm),
                          const SoftProgressBar(value: 0.62, semanticLabel: 'Level progress'),
                          _caption('620 of 1,000 XP to level 8'),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ]),

            _section('Itinerary', [
              SoftSurface(
                padding: const EdgeInsets.all(GoYoSpace.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      const SoftIconTile(icon: Icons.route_rounded),
                      const SizedBox(width: GoYoSpace.md),
                      Expanded(child: Text('Day 1 · Munnar', style: GoYoType.heading)),
                      const SoftPill(label: 'Today', tone: SoftTone.accent),
                    ]),
                    const SizedBox(height: GoYoSpace.lg),
                    for (final (i, name, time) in const [
                      (1, 'Mattupetty Dam', '9:00'),
                      (2, 'Echo Point', '10:40'),
                    ]) ...[
                      Row(children: [
                        Container(
                          width: 24,
                          height: 24,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(color: GoYo.ctaFill, shape: BoxShape.circle),
                          child: Text('$i', style: GoYoType.caption.copyWith(
                              color: GoYo.onCta, fontWeight: FontWeight.w700)),
                        ),
                        const SizedBox(width: GoYoSpace.md),
                        Expanded(child: Text(name, style: GoYoType.strong)),
                        Text(time, style: GoYoType.subtle),
                      ]),
                      if (i == 1)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: GoYoSpace.md),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: SoftPill(label: '12 min walk · 900 m',
                                icon: Icons.directions_walk_rounded, tone: SoftTone.accent),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: GoYoSpace.lg),
              Transform.rotate(
                angle: -0.012,
                child: SoftSurface(
                  depth: GoYoDepth.floating,
                  padding: const EdgeInsets.all(GoYoSpace.lg),
                  child: Row(children: [
                    const Icon(Icons.drag_indicator_rounded, size: GoYoIconSize.regular),
                    const SizedBox(width: GoYoSpace.sm),
                    Expanded(child: Text('Tea Museum — being dragged', style: GoYoType.strong)),
                  ]),
                ),
              ),
            ]),

            _section('Over the map', [
              ClipRRect(
                borderRadius: BorderRadius.circular(GoYoRadius.card),
                child: SizedBox(
                  height: 260,
                  child: Stack(children: [
                    // OpenStreetMap's own land, park and water colours.
                    Positioned.fill(child: Container(color: const Color(0xFFF2EFE9))),
                    Positioned(left: -30, top: 120, child: Container(width: 220, height: 160,
                        decoration: BoxDecoration(color: const Color(0xFFCDEBB0),
                            borderRadius: BorderRadius.circular(GoYoRadius.sheet)))),
                    Positioned(right: -40, top: 20, child: Container(width: 180, height: 120,
                        decoration: BoxDecoration(color: const Color(0xFFAAD3DF),
                            borderRadius: BorderRadius.circular(GoYoRadius.sheet)))),
                    Positioned(
                      left: GoYoSpace.md, right: GoYoSpace.md, top: GoYoSpace.md,
                      child: SoftSurface(
                        depth: GoYoDepth.floating,
                        radius: GoYoRadius.card,
                        padding: const EdgeInsets.symmetric(
                            horizontal: GoYoSpace.lg, vertical: GoYoSpace.md),
                        child: Row(children: [
                          Icon(Icons.search_rounded, size: GoYoIconSize.regular, color: GoYo.accent),
                          const SizedBox(width: GoYoSpace.md),
                          Expanded(child: Text('Search spots', style: GoYoType.body.copyWith(color: GoYo.textMuted))),
                          Icon(Icons.tune_rounded, size: GoYoIconSize.regular, color: GoYo.ink),
                        ]),
                      ),
                    ),
                    Positioned(
                      left: GoYoSpace.md, top: 76,
                      child: Row(children: [
                        SoftChip(label: 'Beach', floating: true, selected: true,
                            illustration: const CategoryIllustration(name: 'Beach'), onTap: () {}),
                        const SizedBox(width: GoYoSpace.sm),
                        SoftChip(label: 'Lake', floating: true,
                            illustration: const CategoryIllustration(name: 'Lake'), onTap: () {}),
                      ]),
                    ),
                    Positioned(
                      right: GoYoSpace.md, bottom: GoYoSpace.md,
                      child: Column(children: [
                        SoftIconButton(icon: Icons.add_rounded, tooltip: 'Zoom in', floating: true, onPressed: () {}),
                        const SizedBox(height: GoYoSpace.sm),
                        SoftIconButton(icon: Icons.my_location_rounded, tooltip: 'My location',
                            floating: true, active: true, onPressed: () {}),
                      ]),
                    ),
                  ]),
                ),
              ),
            ]),

            _section('Status', [
              const SoftNotice.info(message: 'Opening hours come from the venue and can change.'),
              const SizedBox(height: GoYoSpace.md),
              const SoftNotice.success(title: 'Spot verified', message: '+40 XP added to your level.'),
              const SizedBox(height: GoYoSpace.md),
              const SoftNotice.warning(message: 'Two spots on day 2 are closed on Mondays.'),
              const SizedBox(height: GoYoSpace.md),
              SoftNotice.error(
                title: 'Could not load highlights',
                message: 'Check your connection and try again.',
                action: SoftButton.primary(label: 'Try again', compact: true, onPressed: () {}),
              ),
              const SizedBox(height: GoYoSpace.lg),
              const Row(children: [
                SoftSkeleton(width: 64, height: 64),
                SizedBox(width: GoYoSpace.md),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SoftSkeleton(height: 16, width: 160),
                  SizedBox(height: GoYoSpace.sm),
                  SoftSkeleton(height: 12),
                ])),
              ]),
            ]),

            _section('Sheet', [
              SoftButton.secondary(label: 'Open a sheet', icon: Icons.expand_less_rounded,
                  expand: true, onPressed: _openSheet),
            ]),
          ],
        ),
      ),
    );
  }
}
