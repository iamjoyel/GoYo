import 'package:flutter/material.dart';
import '../app_theme.dart';

class BiometricAuthSheet extends StatefulWidget {
  final String title;
  final String subtitle;
  final bool isRegistering;
  final VoidCallback onSuccess;

  const BiometricAuthSheet({
    super.key,
    required this.title,
    required this.subtitle,
    this.isRegistering = false,
    required this.onSuccess,
  });

  @override
  State<BiometricAuthSheet> createState() => _BiometricAuthSheetState();
}

class _BiometricAuthSheetState extends State<BiometricAuthSheet> with SingleTickerProviderStateMixin {
  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;
  String _statusText = 'Ready to scan';
  bool _isScanning = true;
  bool _isSuccess = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..repeat(reverse: true);
    
    _pulseAnimation = Tween<double>(begin: 1.0, end: 1.25).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    _startScan();
  }

  void _startScan() async {
    setState(() {
      _statusText = widget.isRegistering ? 'Registering device passkey...' : 'Verifying identity...';
      _isScanning = true;
      _isSuccess = false;
    });

    // Simulate scanning delay
    await Future.delayed(const Duration(milliseconds: 1800));

    if (!mounted) return;

    setState(() {
      _isScanning = false;
      _isSuccess = true;
      _statusText = widget.isRegistering ? 'Passkey Registered!' : 'Authentication Successful';
    });

    _pulseController.stop();

    // Show success for a short moment before returning
    await Future.delayed(const Duration(milliseconds: 1000));
    
    if (mounted) {
      Navigator.pop(context);
      widget.onSuccess();
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 32.0),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24.0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black12,
            blurRadius: 20.0,
            spreadRadius: 5.0,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.center,
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            widget.title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: Colors.black87,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            widget.subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              color: Colors.grey.shade600,
            ),
          ),
          const SizedBox(height: 40),
          Center(
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (_isScanning)
                  AnimatedBuilder(
                    animation: _pulseAnimation,
                    builder: (context, child) {
                      return Container(
                        width: 100 * _pulseAnimation.value,
                        height: 100 * _pulseAnimation.value,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0xFF4EE2D6)
                              .withValues(alpha: 0.15),
                        ),
                      );
                    },
                  ),
                Container(
                  width: 90,
                  height: 90,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _isSuccess 
                        ? Colors.green.shade50 
                        : const Color(0xFF4EE2D6).withValues(alpha: 0.1),
                    border: Border.all(
                      color: _isSuccess 
                          ? Colors.green 
                          : const Color(0xFF4EE2D6),
                      width: 2,
                    ),
                  ),
                  child: Center(
                    child: Icon(
                      _isSuccess 
                          ? Icons.check 
                          : Icons.fingerprint_rounded,
                      size: 48,
                      color: _isSuccess ? Colors.green : const Color(0xFF4EE2D6),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 32),
          Text(
            _statusText,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: _isSuccess ? Colors.green.shade700 : Colors.black87,
            ),
          ),
          const SizedBox(height: 16),
          if (_isScanning)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text(
                'Cancel',
                style: TextStyle(color: Colors.redAccent, fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}
