import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import 'app_theme.dart';
import 'legal_pages.dart';
import 'services/auth_service.dart';

/// Sign-up onboarding, shown right after Google / Apple verified an email that
/// has no GoYo account yet.
///
/// Four short steps — name, date of birth, gender, then confirming the email
/// with a 6-digit code the GoYo team sends. **No account exists until the last
/// step succeeds**: everything here lives in memory plus the server-signed
/// [SignupTicket], so backing out leaves nothing behind.
///
/// Pops with the [AuthResult] of the freshly created account, or with null if
/// the traveller backed out.
class SignupFlowPage extends StatefulWidget {
  final SignupTicket ticket;

  const SignupFlowPage({super.key, required this.ticket});

  @override
  State<SignupFlowPage> createState() => _SignupFlowPageState();
}

class _SignupFlowPageState extends State<SignupFlowPage> {
  static const _stepCount = 4;

  final _firstName = TextEditingController();
  final _lastName = TextEditingController();
  final _referral = TextEditingController();
  final _code = TextEditingController();
  final _codeFocus = FocusNode();

  int _step = 0;
  DateTime? _dob;
  String? _gender;
  bool _busy = false;
  String _error = '';
  /// True only when the *entered code* was rejected — a delivery/network error
  /// must not paint the digit boxes red.
  bool _codeRejected = false;
  bool _showReferral = false;
  /// Explicit consent, required before the account is created (last step).
  bool _acceptedLegal = false;

  // Code delivery state (step 4).
  bool _codeSent = false;
  int _resendIn = 0;
  Timer? _resendTimer;

  @override
  void initState() {
    super.initState();
    _firstName.text = widget.ticket.suggestedFirstName ?? '';
    _lastName.text = widget.ticket.suggestedLastName ?? '';
    _firstName.addListener(_refresh);
    _lastName.addListener(_refresh);
    _code.addListener(_onCodeChanged);
    _codeFocus.addListener(_refresh);   // the caret box follows focus
  }

  @override
  void dispose() {
    _resendTimer?.cancel();
    _firstName.dispose();
    _lastName.dispose();
    _referral.dispose();
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  void _refresh() => setState(() {});

  void _onCodeChanged() {
    setState(() {
      if (_code.text.isNotEmpty) _codeRejected = false;  // retyping clears it
    });
    // Auto-submit as soon as all six digits are in — but never before the
    // traveller has accepted the Terms and Privacy Policy.
    if (_code.text.length == 6 && !_busy && _acceptedLegal) _submit();
  }

  // ── Step gating ─────────────────────────────────────────────────────────
  bool get _canContinue {
    switch (_step) {
      case 0:
        return _firstName.text.trim().length >= 2 &&
            _lastName.text.trim().isNotEmpty;
      case 1:
        return _dob != null;
      case 2:
        return _gender != null;
      case 3:
        // The account is created on this step, so consent is required here.
        return _code.text.length == 6 && _acceptedLegal;
    }
    return false;
  }

  Future<void> _next() async {
    if (!_canContinue || _busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _error = '';
      _codeRejected = false;
    });
    if (_step == _stepCount - 1) {
      await _submit();
      return;
    }
    setState(() => _step++);
    // Entering the verification step mails the code.
    if (_step == _stepCount - 1 && !_codeSent) await _sendCode();
  }

  void _back() {
    if (_busy) return;
    if (_step == 0) {
      Navigator.pop(context);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _step--;
      _error = '';
      _codeRejected = false;
    });
  }

  // ── Email confirmation ──────────────────────────────────────────────────
  Future<void> _sendCode({bool resend = false}) async {
    setState(() {
      _busy = true;
      _error = '';
      _codeRejected = false;
    });
    try {
      final ok = await AuthService.instance.sendSignupCode(widget.ticket);
      if (!mounted) return;
      if (!ok) {
        // Someone finished signing up with this address on another device.
        Navigator.pop(context);
        return;
      }
      setState(() {
        _codeSent = true;
        _resendIn = 60;
      });
      _startResendCountdown();
      if (resend) _toast('A new code is on its way.');
      _codeFocus.requestFocus();
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _startResendCountdown() {
    _resendTimer?.cancel();
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted || _resendIn <= 0) {
        t.cancel();
        return;
      }
      setState(() => _resendIn--);
    });
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
      _codeRejected = false;
    });
    try {
      final dob = _dob!;
      final result = await AuthService.instance.completeSignup(
        ticket: widget.ticket,
        code: _code.text.trim(),
        firstName: _firstName.text.trim(),
        lastName: _lastName.text.trim(),
        dob: '${dob.year.toString().padLeft(4, '0')}-'
            '${dob.month.toString().padLeft(2, '0')}-'
            '${dob.day.toString().padLeft(2, '0')}',
        gender: _gender!,
        referralCode: _referral.text.trim().toUpperCase(),
      );
      if (mounted) Navigator.pop(context, result);
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        // Only a rejected code should mark the digit boxes; a validation or
        // connection failure leaves what they typed alone.
        _codeRejected = e.message.toLowerCase().contains('code');
        if (_codeRejected) _code.clear();
      });
      _codeFocus.requestFocus();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: GoYo.navy,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      ),
    );
  }

  // ── Build ───────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        backgroundColor: GoYo.bg,
        body: SafeArea(
          child: Column(
            children: [
              _header(),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    switchInCurve: Curves.easeOut,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0.06, 0),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    ),
                    child: KeyedSubtree(
                      key: ValueKey(_step),
                      child: _stepBody(),
                    ),
                  ),
                ),
              ),
              _footer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 20, 6),
      child: Column(
        children: [
          Row(
            children: [
              Semantics(
                label: _step == 0 ? 'Cancel sign-up' : 'Previous step',
                button: true,
                child: IconButton(
                  onPressed: _back,
                  icon: Icon(Icons.arrow_back_rounded, color: GoYo.ink),
                ),
              ),
              Expanded(
                child: Text(
                  'Create your account',
                  style: GoogleFonts.inter(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: GoYo.ink,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              Text(
                '${_step + 1} of $_stepCount',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: GoYo.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Segmented progress bar — one filled pill per completed step.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: List.generate(_stepCount, (i) {
                return Expanded(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 260),
                    height: 5,
                    margin: EdgeInsets.only(right: i == _stepCount - 1 ? 0 : 6),
                    decoration: BoxDecoration(
                      color: i <= _step ? GoYo.tealDark : GoYo.line,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                );
              }),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepBody() {
    switch (_step) {
      case 0:
        return _nameStep();
      case 1:
        return _dobStep();
      case 2:
        return _genderStep();
      default:
        return _verifyStep();
    }
  }

  /// Shared heading: round tinted icon, title, supporting line.
  Widget _stepHeading(IconData icon, String title, String subtitle) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                GoYo.teal.withValues(alpha: 0.28),
                GoYo.tealDark.withValues(alpha: 0.16),
              ],
            ),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Icon(icon, color: GoYo.tealDark, size: 27),
        ),
        const SizedBox(height: 18),
        Text(
          title,
          style: GoogleFonts.inter(
            fontSize: 25,
            fontWeight: FontWeight.w800,
            color: GoYo.ink,
            letterSpacing: -0.7,
            height: 1.15,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: 13.5,
            color: GoYo.textMuted,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 26),
      ],
    );
  }

  // ── Step 1: name ────────────────────────────────────────────────────────
  Widget _nameStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _stepHeading(
          Icons.badge_rounded,
          "What's your name?",
          'This is how you appear to other travellers on GoYo.',
        ),
        _textField(
          controller: _firstName,
          label: 'First name',
          icon: Icons.person_rounded,
          textCapitalization: TextCapitalization.words,
          autofillHints: const [AutofillHints.givenName],
          autofocus: _firstName.text.isEmpty,
        ),
        const SizedBox(height: 14),
        _textField(
          controller: _lastName,
          label: 'Last name',
          icon: Icons.person_outline_rounded,
          textCapitalization: TextCapitalization.words,
          autofillHints: const [AutofillHints.familyName],
        ),
        const SizedBox(height: 18),
        // The provider-verified address, shown read-only for reassurance.
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            color: GoYo.tealDark.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              Icon(Icons.verified_user_rounded,
                  size: 18, color: GoYo.tealDark),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.ticket.email,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: GoYo.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // Optional referral code, tucked away until asked for.
        if (!_showReferral)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _showReferral = true),
              icon: Icon(Icons.card_giftcard_rounded,
                  size: 18, color: GoYo.tealDark),
              label: Text(
                'Have a referral code?',
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: GoYo.tealDark,
                ),
              ),
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
            ),
          )
        else
          _textField(
            controller: _referral,
            label: 'Referral code (optional)',
            hint: 'GOYO-ABC123',
            icon: Icons.card_giftcard_rounded,
            textCapitalization: TextCapitalization.characters,
            autofocus: true,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9\-]')),
              LengthLimitingTextInputFormatter(12),
            ],
          ),
      ],
    );
  }

  // ── Step 2: date of birth ───────────────────────────────────────────────
  Widget _dobStep() {
    final dob = _dob;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _stepHeading(
          Icons.cake_rounded,
          'When were you born?',
          'We use this to keep GoYo age-appropriate and to show your age on '
              'Connect. You must be at least 18.',
        ),
        GestureDetector(
          onTap: _pickDate,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
            decoration: BoxDecoration(
              color: GoYo.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: dob == null ? GoYo.line : GoYo.tealDark,
                width: dob == null ? 1.4 : 1.8,
              ),
              boxShadow: GoYo.softShadow,
            ),
            child: Row(
              children: [
                Icon(Icons.calendar_month_rounded,
                    size: 21, color: dob == null ? GoYo.textMuted : GoYo.tealDark),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    dob == null ? 'Select your date of birth' : _formatDob(dob),
                    style: GoogleFonts.inter(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: dob == null ? GoYo.textMuted : GoYo.ink,
                    ),
                  ),
                ),
                Icon(Icons.expand_more_rounded, color: GoYo.textMuted),
              ],
            ),
          ),
        ),
        if (dob != null) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              Icon(Icons.check_circle_rounded, size: 17, color: GoYo.tealDark),
              const SizedBox(width: 8),
              Text(
                "You're ${_ageFrom(dob)} years old",
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: GoYo.textMuted,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  String _formatDob(DateTime d) {
    const months = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December',
    ];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  int _ageFrom(DateTime dob) {
    final now = DateTime.now();
    var age = now.year - dob.year;
    if (now.month < dob.month ||
        (now.month == dob.month && now.day < dob.day)) {
      age--;
    }
    return age;
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    // The picker itself enforces the 18+ rule the server also checks.
    final latest = DateTime(now.year - 18, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: _dob ?? DateTime(now.year - 24, now.month, now.day),
      firstDate: DateTime(now.year - 100),
      lastDate: latest,
      helpText: 'Select your date of birth',
      builder: (context, child) => Theme(
        data: (GoYo.dark ? ThemeData.dark() : ThemeData.light()).copyWith(
          colorScheme: (GoYo.dark
                  ? const ColorScheme.dark()
                  : const ColorScheme.light())
              .copyWith(
            primary: GoYo.tealDark,
            onPrimary: Colors.white,
            surface: GoYo.card,
            onSurface: GoYo.ink,
          ),
        ),
        child: child!,
      ),
    );
    if (picked != null) setState(() => _dob = picked);
  }

  // ── Step 3: gender ──────────────────────────────────────────────────────
  Widget _genderStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _stepHeading(
          Icons.wc_rounded,
          'How do you identify?',
          'Used for Connect matching. You can change it any time, and hide it '
              'from your Connect profile.',
        ),
        _genderCard('male', 'Male', Icons.male_rounded),
        const SizedBox(height: 12),
        _genderCard('female', 'Female', Icons.female_rounded),
        const SizedBox(height: 12),
        _genderCard('other', 'Other', Icons.transgender_rounded),
      ],
    );
  }

  Widget _genderCard(String value, String label, IconData icon) {
    final selected = _gender == value;
    return Semantics(
      selected: selected,
      button: true,
      child: GestureDetector(
        onTap: () => setState(() => _gender = value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 17),
          decoration: BoxDecoration(
            color: selected
                ? GoYo.tealDark.withValues(alpha: 0.10)
                : GoYo.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? GoYo.tealDark : GoYo.line,
              width: selected ? 1.8 : 1.4,
            ),
            boxShadow: selected ? null : GoYo.softShadow,
          ),
          child: Row(
            children: [
              Icon(icon,
                  size: 22, color: selected ? GoYo.tealDark : GoYo.textMuted),
              const SizedBox(width: 13),
              Expanded(
                child: Text(
                  label,
                  style: GoogleFonts.inter(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: GoYo.ink,
                  ),
                ),
              ),
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 21,
                color: selected ? GoYo.tealDark : GoYo.line,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Step 4: confirm the email ───────────────────────────────────────────
  Widget _verifyStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _stepHeading(
          Icons.mark_email_read_rounded,
          'Confirm your email',
          'The GoYo team sent a 6-digit code to ${widget.ticket.email}. '
              'Enter it below to finish creating your account.',
        ),
        _codeBoxes(),
        const SizedBox(height: 22),
        Center(
          child: _resendIn > 0
              ? Text(
                  'You can request a new code in ${_resendIn}s',
                  style: TextStyle(fontSize: 12.5, color: GoYo.textMuted),
                )
              : TextButton.icon(
                  onPressed: _busy ? null : () => _sendCode(resend: true),
                  icon: Icon(Icons.refresh_rounded,
                      size: 18, color: GoYo.tealDark),
                  label: Text(
                    'Send a new code',
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: GoYo.tealDark,
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 6),
        Center(
          child: Text(
            "Can't find it? Check your spam folder.",
            style: TextStyle(fontSize: 12, color: GoYo.textMuted),
          ),
        ),
      ],
    );
  }

  /// Six digit boxes driven by one hidden field, so the OS keyboard and
  /// one-time-code autofill behave normally.
  Widget _codeBoxes() {
    final digits = _code.text.split('');
    return Stack(
      alignment: Alignment.center,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: List.generate(6, (i) {
            final filled = i < digits.length;
            final active = i == digits.length && _codeFocus.hasFocus;
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: i == 5 ? 0 : 8),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  height: 58,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: GoYo.card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _codeRejected
                          ? GoYo.danger
                          : (filled || active ? GoYo.tealDark : GoYo.line),
                      width: filled || active || _codeRejected ? 1.8 : 1.4,
                    ),
                    boxShadow: GoYo.softShadow,
                  ),
                  child: Text(
                    filled ? digits[i] : '',
                    style: GoogleFonts.inter(
                      fontSize: 23,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink,
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
        // Invisible input laid over the boxes; tapping anywhere focuses it.
        Positioned.fill(
          child: Opacity(
            opacity: 0,
            child: TextField(
              controller: _code,
              focusNode: _codeFocus,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              autofillHints: const [AutofillHints.oneTimeCode],
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ],
              decoration: const InputDecoration(
                counterText: '',
                border: InputBorder.none,
              ),
              onTap: () => setState(() {}),
            ),
          ),
        ),
      ],
    );
  }

  // ── Shared field + footer ───────────────────────────────────────────────
  Widget _textField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    String? hint,
    bool autofocus = false,
    TextCapitalization textCapitalization = TextCapitalization.none,
    List<String>? autofillHints,
    List<TextInputFormatter>? inputFormatters,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: GoYo.line, width: 1.4),
        boxShadow: GoYo.softShadow,
      ),
      child: TextField(
        controller: controller,
        autofocus: autofocus,
        textCapitalization: textCapitalization,
        autofillHints: autofillHints,
        inputFormatters: inputFormatters,
        textInputAction: TextInputAction.next,
        style: GoogleFonts.inter(
          fontSize: 15.5,
          fontWeight: FontWeight.w700,
          color: GoYo.ink,
        ),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          labelStyle: TextStyle(color: GoYo.textMuted, fontSize: 14),
          floatingLabelStyle:
              TextStyle(color: GoYo.tealDark, fontWeight: FontWeight.w700),
          hintStyle: TextStyle(color: GoYo.textMuted, fontWeight: FontWeight.w400),
          icon: Icon(icon, size: 20, color: GoYo.tealDark),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 16),
        ),
      ),
    );
  }

  /// Consent gate for the final step. Lives in the sticky footer, right above
  /// "Create account", so it can never be scrolled past.
  Widget _legalConsent() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            checked: _acceptedLegal,
            label: 'I agree to the Terms of Service and Privacy Policy',
            child: GestureDetector(
              key: const Key('signup_consent_checkbox'),
              behavior: HitTestBehavior.opaque,
              onTap: () =>
                  setState(() => _acceptedLegal = !_acceptedLegal),
              // Generous padding so the tap target clears the 22px box.
              child: Padding(
                padding: const EdgeInsets.only(right: 11, bottom: 10, top: 1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color:
                        _acceptedLegal ? GoYo.tealDark : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _acceptedLegal ? GoYo.tealDark : GoYo.line,
                      width: 1.8,
                    ),
                  ),
                  child: _acceptedLegal
                      ? const Icon(Icons.check_rounded,
                          size: 15, color: Colors.white)
                      : null,
                ),
              ),
            ),
          ),
          Expanded(
            child: Text.rich(
              TextSpan(
                text: 'I agree to the ',
                children: [
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: _legalLink(
                        'Terms of Service', () => _openLegal(LegalDoc.terms)),
                  ),
                  const TextSpan(text: ' and the '),
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: _legalLink(
                        'Privacy Policy', () => _openLegal(LegalDoc.privacy)),
                  ),
                  const TextSpan(text: '.'),
                ],
              ),
              style: TextStyle(
                fontSize: 12.5,
                color: GoYo.textMuted,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Tappable underlined link inside the consent sentence.
  Widget _legalLink(String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          height: 1.45,
          color: GoYo.tealDark,
          fontWeight: FontWeight.w700,
          decoration: TextDecoration.underline,
          decorationColor: GoYo.tealDark,
        ),
      ),
    );
  }

  void _openLegal(LegalDoc doc) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => LegalDocumentPage(doc: doc)),
    );
  }

  Widget _footer() {
    final last = _step == _stepCount - 1;
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
      decoration: BoxDecoration(
        color: GoYo.bg,
        border: Border(top: BorderSide(color: GoYo.line)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (last) _legalConsent(),
          if (_error.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: GoYo.dangerTint,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(Icons.error_outline_rounded,
                      size: 18, color: GoYo.danger),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      _error,
                      style: TextStyle(
                        color: GoYo.danger,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          FilledButton(
            onPressed: (_canContinue && !_busy) ? _next : null,
            style: FilledButton.styleFrom(
              backgroundColor: GoYo.navy,
              foregroundColor: Colors.white,
              disabledBackgroundColor: GoYo.line,
              disabledForegroundColor: GoYo.textMuted,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            child: _busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.2, color: Colors.white),
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        last ? 'Create account' : 'Continue',
                        style: GoogleFonts.inter(
                            fontSize: 15.5, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        last
                            ? Icons.check_circle_rounded
                            : Icons.arrow_forward_rounded,
                        size: 19,
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
