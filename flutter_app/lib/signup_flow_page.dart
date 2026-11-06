import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'legal_pages.dart';
import 'services/auth_service.dart';
import 'widgets/action_popover.dart';
import 'widgets/soft.dart';

/// Whether [email] is an address Apple's Hide My Email made up for GoYo.
///
/// The domain exactly, after the `@`: a suffix match alone would also take
/// `x@privaterelay.appleid.com.evil.com`.
bool isApplePrivateRelay(String email) =>
    email.trim().toLowerCase().endsWith('@privaterelay.appleid.com');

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

  /// Called just before the page pops, when the traveller leaves sign-up to
  /// share their real email instead of Apple's relay address. Apple only asks
  /// once per app, so the sign-in page shows how to make it ask again.
  final VoidCallback? onUseRealEmail;

  /// Mails the confirmation code; tests pass a fake. False means the address
  /// already has an account.
  final Future<bool> Function(SignupTicket ticket)? sendCode;

  const SignupFlowPage({
    super.key,
    required this.ticket,
    this.onUseRealEmail,
    this.sendCode,
  });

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
    if (!mounted) return;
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
      final send = widget.sendCode ?? AuthService.instance.sendSignupCode;
      final ok = await send(widget.ticket);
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
        backgroundColor: GoYo.inverseSurface,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(GoYoRadius.chip)),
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
        backgroundColor: GoYo.ground,
        body: SafeArea(
          child: Column(
            children: [
              _header(),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                  child: AnimatedSwitcher(
                    duration: GoYoMotion.quick,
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
      padding: const EdgeInsets.fromLTRB(GoYoSpace.lg, 10, GoYoSpace.xl, 6),
      child: Column(
        children: [
          Row(
            children: [
              SoftIconButton(
                icon: Icons.arrow_back_rounded,
                tooltip: _step == 0 ? 'Cancel sign-up' : 'Previous step',
                onPressed: _back,
              ),
              const SizedBox(width: GoYoSpace.md),
              Expanded(
                child: Text(
                  'Create your account',
                  style: GoYoType.strong,
                ),
              ),
              Text(
                '${_step + 1} of $_stepCount',
                style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted),
              ),
            ],
          ),
          const SizedBox(height: GoYoSpace.md),
          // Segmented progress bar — one filled pill per completed step, the
          // unfilled ones recessed tracks.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.xs),
            child: Row(
              children: List.generate(_stepCount, (i) {
                return Expanded(
                  child: AnimatedContainer(
                    duration: GoYoMotion.quick,
                    height: 6,
                    margin: EdgeInsets.only(right: i == _stepCount - 1 ? 0 : 6),
                    decoration: BoxDecoration(
                      // GoYo.line was 1.05:1 on the soft ground: the steps
                      // still to come had no visible shape at all.
                      color: i <= _step
                          ? GoYo.accent
                          : GoYo.lineStrong.withValues(alpha: 0.35),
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
        const SizedBox(height: GoYoSpace.sm),
        SoftIconTile(icon: icon, size: 56, iconSize: GoYoIconSize.large),
        const SizedBox(height: GoYoSpace.lg),
        Text(
          title,
          style: GoYoType.display,
        ),
        const SizedBox(height: GoYoSpace.sm),
        Text(
          subtitle,
          style: GoYoType.subtle.copyWith(height: 1.45),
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
        SoftSurface(
          depth: GoYoDepth.inset,
          lite: true,
          radius: GoYoRadius.control,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Icon(Icons.verified_user_rounded,
                  size: GoYoIconSize.regular, color: GoYo.success),
              const SizedBox(width: GoYoSpace.md),
              Expanded(
                child: Text(
                  widget.ticket.email,
                  overflow: TextOverflow.ellipsis,
                  style: GoYoType.strongSmall,
                ),
              ),
            ],
          ),
        ),
        // Hide My Email. A first-class choice, so this explains rather than
        // warns -- but Apple never asks again, and this is the last moment
        // nothing has been created, so it is also where to change one's mind.
        if (isApplePrivateRelay(widget.ticket.email)) ...[
          const SizedBox(height: GoYoSpace.md),
          SoftNotice.info(
            icon: Icons.alternate_email_rounded,
            message: "This is Apple's private relay address. Mail from GoYo "
                'still reaches your inbox, and GoYo never sees your real '
                'address.',
            action: Builder(
              builder: (anchor) => SoftButton.tertiary(
                label: 'Use my real email instead',
                compact: true,
                onPressed: () => _offerRealEmail(anchor),
              ),
            ),
          ),
        ],
        const SizedBox(height: GoYoSpace.lg),
        // Optional referral code, tucked away until asked for.
        if (!_showReferral)
          Align(
            alignment: Alignment.centerLeft,
            child: SoftButton.tertiary(
              label: 'Have a referral code?',
              icon: Icons.card_giftcard_rounded,
              compact: true,
              onPressed: () => setState(() => _showReferral = true),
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

  /// Leaving sign-up to start again with the real address. Nothing exists
  /// yet, so there is nothing to undo; the cost is the steps already done,
  /// which is why it asks first. The choice is read after the card has
  /// closed, so the page pops with nothing on top of it.
  ///
  /// The card grows from the button, found through [anchor] (its own
  /// context) rather than a GlobalKey: the step switcher holds two copies of
  /// this step for a moment when Back follows Continue inside its cross-fade,
  /// and one GlobalKey in both is a crash.
  Future<void> _offerRealEmail(BuildContext anchor) async {
    final box = anchor.findRenderObject() as RenderBox?;
    var cancel = false;
    await ActionPopover.show(
      context: context,
      anchorPoint: box != null && box.hasSize
          ? box.localToGlobal(box.size.center(Offset.zero))
          : null,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Use your real email?', style: GoYoType.heading),
          const SizedBox(height: GoYoSpace.xs),
          Text(
            "Apple only asks once. We'll cancel this sign-up — nothing is "
            "saved — and show you how to reset it on your iPhone.",
            style: GoYoType.caption,
          ),
        ],
      ),
      actions: [
        PopoverAction(
          icon: Icons.close_rounded,
          label: 'Cancel sign-up',
          onSelected: () => cancel = true,
        ),
        PopoverAction(
          icon: Icons.lock_outline_rounded,
          label: 'Keep private address',
          onSelected: () {},
        ),
      ],
    );
    if (!cancel || !mounted) return;
    widget.onUseRealEmail?.call();
    Navigator.pop(context);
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
              'Connect. You must be at least 13, and 18 to use Connect.',
        ),
        // A field that opens a picker: recessed like a field, with the edge a
        // field carries, and the accent ring once a date is chosen.
        SoftPressable(
          onTap: _pickDate,
          builder: (context, s) => SoftSurface(
            depth: GoYoDepth.inset,
            edge: dob == null,
            ring: dob != null || s.focused ? GoYo.accent : null,
            ringWidth: s.focused ? 2 : 1.5,
            radius: GoYoRadius.control,
            padding: const EdgeInsets.symmetric(
                horizontal: GoYoSpace.lg, vertical: 18),
            child: Row(
              children: [
                Icon(Icons.calendar_month_rounded,
                    size: GoYoIconSize.regular,
                    color: dob == null ? GoYo.textMuted : GoYo.accent),
                const SizedBox(width: GoYoSpace.md),
                Expanded(
                  child: Text(
                    dob == null ? 'Select your date of birth' : _formatDob(dob),
                    style: GoYoType.strong.copyWith(color: dob == null ? GoYo.textMuted : GoYo.ink),
                  ),
                ),
                Icon(Icons.expand_more_rounded, color: GoYo.textMuted),
              ],
            ),
          ),
        ),
        if (dob != null) ...[
          const SizedBox(height: GoYoSpace.md),
          Row(
            children: [
              Icon(Icons.check_circle_rounded,
                  size: GoYoIconSize.small, color: GoYo.success),
              const SizedBox(width: GoYoSpace.sm),
              Text(
                "You're ${_ageFrom(dob)} years old",
                style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted),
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
    // The picker itself enforces the 13+ rule the server also checks
    // (SIGNUP_MIN_AGE in main.py). Connect's 18+ is the server's to hold.
    final latest = DateTime(now.year - 13, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: _dob ?? DateTime(now.year - 24, now.month, now.day),
      firstDate: DateTime(now.year - 100),
      lastDate: latest,
      helpText: 'Select your date of birth',
      builder: (context, child) => Theme(
        data: goYoPickerTheme(context),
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
    return SoftPressable(
      selected: selected,
      onTap: () => setState(() => _gender = value),
      builder: (context, s) => SoftSurface(
          radius: GoYoRadius.control,
          pressed: s.pressed,
          selected: selected,
          ring: s.focused ? GoYo.accent : null,
          padding: const EdgeInsets.symmetric(
              horizontal: GoYoSpace.lg, vertical: GoYoSpace.lg),
          child: Row(
            children: [
              Icon(icon,
                  size: GoYoIconSize.regular,
                  color: selected ? GoYo.accent : GoYo.textMuted),
              const SizedBox(width: GoYoSpace.md),
              Expanded(
                child: Text(
                  label,
                  style: GoYoType.strong
                      .copyWith(color: selected ? GoYo.accent : GoYo.ink),
                ),
              ),
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: GoYoIconSize.regular,
                color: selected ? GoYo.accent : GoYo.lineStrong,
              ),
            ],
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
                  style: GoYoType.caption,
                )
              : SoftButton.tertiary(
                  label: 'Send a new code',
                  icon: Icons.refresh_rounded,
                  compact: true,
                  onPressed: _busy ? null : () => _sendCode(resend: true),
                ),
        ),
        const SizedBox(height: GoYoSpace.xs),
        Center(
          child: Text(
            "Can't find it? Check your spam folder.",
            style: GoYoType.caption,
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
                // Recessed digit wells: the edge while empty, the accent ring
                // on the current and filled boxes, danger on a rejected code.
                child: SizedBox(
                  height: 58,
                  child: SoftSurface(
                    depth: GoYoDepth.inset,
                    lite: true,
                    radius: GoYoRadius.control,
                    edge: !(_codeRejected || filled || active),
                    ring: _codeRejected
                        ? GoYo.danger
                        : (filled || active ? GoYo.accent : null),
                    ringWidth: 1.8,
                    child: Center(
                      child: Text(
                        filled ? digits[i] : '',
                        style: GoYoType.title,
                      ),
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
    // A recessed well around the field, ringed while it has focus. The
    // Focus/Builder pair is how the well learns about the TextField's focus
    // without this page owning a FocusNode per field.
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      child: Builder(builder: (context) {
        final focused = Focus.of(context).hasFocus;
        return SoftSurface(
          depth: GoYoDepth.inset,
          edge: !focused,
          ring: focused ? GoYo.accent : null,
          ringWidth: 2,
          radius: GoYoRadius.control,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: TextField(
            controller: controller,
            autofocus: autofocus,
            textCapitalization: textCapitalization,
            autofillHints: autofillHints,
            inputFormatters: inputFormatters,
            textInputAction: TextInputAction.next,
            style: GoYoType.strong,
            decoration: InputDecoration(
              labelText: label,
              hintText: hint,
              labelStyle: GoYoType.body.copyWith(color: GoYo.textMuted),
              floatingLabelStyle:
                  TextStyle(color: GoYo.accent, fontWeight: FontWeight.w700),
              hintStyle: TextStyle(color: GoYo.textMuted, fontWeight: FontWeight.w400),
              icon: Icon(icon, size: GoYoIconSize.regular, color: GoYo.accent),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 16),
            ),
          ),
        );
      }),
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
                  duration: GoYoMotion.quick,
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color:
                        _acceptedLegal ? GoYo.accent : GoYo.surfaceInset,
                    // A 22px box: the chip radius would make it a circle.
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      // lineStrong, not line: an unticked box has to be seen
                      // to be ticked.
                      color: _acceptedLegal ? GoYo.accent : GoYo.lineStrong,
                      width: 1.8,
                    ),
                  ),
                  child: _acceptedLegal
                      ? Icon(Icons.check_rounded,
                          size: GoYoIconSize.small, color: GoYo.onCta)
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
              style: GoYoType.subtle.copyWith(height: 1.45),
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
        style: GoYoType.subtle.copyWith(
          height: 1.45,
          color: GoYo.accent,
          fontWeight: FontWeight.w700,
          decoration: TextDecoration.underline,
          decorationColor: GoYo.accent,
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
        color: GoYo.ground,
        border: Border(
            top: BorderSide(color: GoYo.lineStrong.withValues(alpha: 0.22))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (last) _legalConsent(),
          if (_error.isNotEmpty) ...[
            SoftNotice.error(message: _error),
            const SizedBox(height: GoYoSpace.md),
          ],
          // Deliberately a real FilledButton, not SoftButton: the sign-up
          // tests read its onPressed by type. The theme gives it the primary
          // fill, the disabled fill and the radius.
          FilledButton(
            onPressed: (_canContinue && !_busy) ? _next : null,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              // Busy is disabled to the framework (no second tap), but it is
              // the button working, not one that can't be pressed. The
              // theme's disabled fill is the line colour, on which the
              // spinner, in the CTA's own ink, could not be seen.
              disabledBackgroundColor: _busy ? GoYo.ctaFill : null,
              disabledForegroundColor: _busy ? GoYo.onCta : null,
            ),
            child: _busy
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.2, color: GoYo.onCta),
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        last ? 'Create account' : 'Continue',
                        style: GoYoType.strong.inheritsColour,
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        last
                            ? Icons.check_circle_rounded
                            : Icons.arrow_forward_rounded,
                        size: GoYoIconSize.regular,
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
