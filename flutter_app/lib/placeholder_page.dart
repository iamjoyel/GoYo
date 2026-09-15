import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'widgets/soft.dart';

class PlaceholderPage extends StatelessWidget {
  final String title;

  const PlaceholderPage({super.key, required this.title});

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
              SoftPageHeader(title: title),
              Expanded(
                child: Center(
                  child: SoftEmptyState(
                    icon: Icons.description_rounded,
                    tone: SoftTone.accent,
                    title: title,
                    message: 'This section will be filled with content soon. '
                        'Thanks for your patience!',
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
