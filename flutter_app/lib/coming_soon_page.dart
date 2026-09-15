import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'widgets/soft.dart';

class ComingSoonPage extends StatelessWidget {
  final String featureName;

  const ComingSoonPage({super.key, required this.featureName});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(GoYoSpace.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SoftPageHeader(title: featureName),
              Expanded(
                child: Center(
                  child: SoftEmptyState(
                    icon: Icons.rocket_launch_rounded,
                    tone: SoftTone.accent,
                    title: 'Coming soon!',
                    message: "We're working hard to bring you the $featureName "
                        'feature. Stay tuned!',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
