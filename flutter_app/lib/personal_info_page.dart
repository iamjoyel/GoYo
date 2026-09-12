import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'services/secure_http.dart'
    show NoMarkupInputFormatter, UsernameInputFormatter, InputSanitizer;
import 'services/settings_service.dart';
import 'dart:convert';
import 'api_config.dart';
import 'services/field_limits.dart';

class PersonalInfoPage extends StatefulWidget {
  const PersonalInfoPage({super.key});

  @override
  State<PersonalInfoPage> createState() => _PersonalInfoPageState();
}

class _PersonalInfoPageState extends State<PersonalInfoPage> {
  // Data State
  String _firstName = 'User';
  String _lastName = '';
  String _userName = '';
  // Username can be changed once every 30 days.
  bool _canChangeUsername = true;
  String? _usernameNextChange;
  String _phoneNumber = '';
  String _email = 'user@example.com';
  String _address = '';
  String _dob = '';
  String _gender = '';
  static const List<String> _countryCodes = [
    '+1', '+44', '+91', '+61', '+81', '+49', '+33', '+86', '+7', '+55', '+39', '+34', '+65', '+971', '+64'
  ];
  String _selectedCountryCode = '+44';

  @override
  void initState() {
    super.initState();
    _loadUserData();
  }

  void _parsePhone(String phone) {
    if (phone.isEmpty) {
      _selectedCountryCode = '+44';
      _phoneController.text = '';
      return;
    }
    for (final code in _countryCodes) {
      if (phone.startsWith(code)) {
        _selectedCountryCode = code;
        _phoneController.text = phone.substring(code.length);
        return;
      }
    }
    if (phone.startsWith('+')) {
      final match = RegExp(r'^\+(\d+)').firstMatch(phone);
      if (match != null) {
        final code = match.group(0)!;
        _selectedCountryCode = code;
        _phoneController.text = phone.substring(code.length);
        return;
      }
    }
    _selectedCountryCode = '+44';
    _phoneController.text = phone;
  }

  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email') ?? '';
    if (email.isEmpty) return;

    // This page is pushed from Account settings, so Back can dispose it while
    // any of these awaits is still in flight.
    if (!mounted) return;
    setState(() {
      _email = email;
    });

    try {
      final response = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/app/user/$email'))
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 200 && mounted) {
        final data = jsonDecode(response.body);
        setState(() {
          _firstName = data['first_name'] ?? _firstName;
          _lastName = data['last_name'] ?? _lastName;
          _userName = data['user_name'] ?? _userName;
          _phoneNumber = data['phone_no'] ?? _phoneNumber;
          _address = data['address'] ?? _address;
          _dob = data['dob'] ?? '';
          _gender = data['gender'] ?? '';
        });
      }
    } catch (e) {
      // ignore
    }
    // Username-change eligibility (once every 30 days).
    final status = await SettingsService.instance.usernameStatus();
    if (status != null && mounted) {
      setState(() {
        _userName = (status['user_name'] ?? _userName).toString();
        _canChangeUsername = status['can_change'] == true;
        _usernameNextChange = status['next_change_allowed_at']?.toString();
      });
    }
  }

  /// True when the server accepted the change.
  ///
  /// This used to discard the response and swallow every exception, and all
  /// five callers then setState the new value unconditionally. Offline or on a
  /// 500 the traveller's legal name, phone, date of birth, gender and address
  /// all appeared saved, with a green-path UI and no message, and silently
  /// reverted the next time the page was opened.
  Future<bool> _saveUserData(Map<String, dynamic> data) async {
    if (_email.isEmpty) return false;
    try {
      final res = await http
          .put(
            Uri.parse('${ApiConfig.baseUrl}/api/app/user/$_email'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(data),
          )
          .timeout(const Duration(seconds: 20));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Keep the editor open and say so, rather than closing on a change that
  /// was never stored.
  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text("Couldn't save that — check your connection and try again"),
    ));
  }

  // Editing State
  bool _isEditingName = false;
  bool _isEditingUserName = false;
  bool _savingUserName = false;
  /// One in-flight guard for the five profile editors. Each Save button
  /// had none, on a PUT with no timeout -- so a slow save invited the
  /// second tap that sent it twice.
  bool _savingField = false;
  bool _isEditingPhone = false;
  bool _isEditingAddress = false;
  bool _isEditingDob = false;
  bool _isEditingGender = false;

  void _closeAllEditors() {
    _isEditingName = false;
    _isEditingUserName = false;
    _isEditingPhone = false;
    _isEditingAddress = false;
    _isEditingDob = false;
    _isEditingGender = false;
  }

  // Address State fields
  String _addressCountry = 'United Kingdom';

  // Controllers
  final TextEditingController _firstNameController = TextEditingController();
  final TextEditingController _lastNameController = TextEditingController();
  final TextEditingController _userNameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();

  final TextEditingController _addressFlatController = TextEditingController();
  final TextEditingController _addressStreetController =
      TextEditingController();
  final TextEditingController _addressDistrictController =
      TextEditingController();
  final TextEditingController _addressCityController = TextEditingController();
  final TextEditingController _addressStateController = TextEditingController();
  final TextEditingController _addressPostCodeController =
      TextEditingController();

  String _maskEmail(String email) {
    if (!email.contains('@')) return email;
    final parts = email.split('@');
    final name = parts[0];
    final domain = parts[1];

    String maskPart(String part) {
      if (part.length <= 2) return part;
      return '${part[0]}***${part[part.length - 1]}';
    }

    return '${maskPart(name)}@${maskPart(domain)}';
  }

  String _maskPhone(String phone) {
    if (phone.length <= 2) return phone;
    return '${phone[0]}${'*' * (phone.length - 2)}${phone[phone.length - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.bg,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20.0),
          children: [
            // Header
            Row(
              children: [
                Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: GoYo.card,
                  ),
                  child: IconButton(
                    icon: Icon(Icons.arrow_back, color: GoYo.ink),
                    onPressed: () => Navigator.pop(context),
                  ),
                ),
                const SizedBox(width: 15),
                Text(
                  'Personal info',
                  style: GoYoType.display,
                ),
              ],
            ),
            const SizedBox(height: 30),

            // Name (Mandatory)
            _buildNameSection(),
            Divider(color: GoYo.line, thickness: 1, height: 30),

            // Username (changeable once a month)
            _buildUsernameSection(),
            Divider(color: GoYo.line, thickness: 1, height: 30),

            // Phone Number (Optional)
            _buildPhoneSection(),
            Divider(color: GoYo.line, thickness: 1, height: 30),

            // Email (Mandatory, no edit button as per request)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Email address',
                        style: TextStyle(fontSize: 16, color: GoYo.ink),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        _maskEmail(_email),
                        style: TextStyle(
                          fontSize: 14,
                          color: GoYo.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Divider(color: GoYo.line, thickness: 1, height: 30),

            // Date of Birth
            _buildDobSection(),
            Divider(color: GoYo.line, thickness: 1, height: 30),

            // Gender
            _buildGenderSection(),
            Divider(color: GoYo.line, thickness: 1, height: 30),

            // Address (Mandatory)
            _buildAddressSection(),
            Divider(color: GoYo.line, thickness: 1, height: 30),

            // "Emergency contact" used to sit here. Its Save button only
            // called setState: there was no _saveUserData call, _loadUserData
            // read no such field, and the backend has no column for one -- so
            // a traveller typed a next-of-kin number, watched it confirm on
            // screen, and lost it the moment they left the page.
            //
            // Removed rather than wired up, deliberately. It would be new
            // collection of a THIRD PARTY's personal data, which needs a line
            // in the privacy policy and the Play Data safety form before a
            // single field appears in the UI, not after.
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }

  Widget _buildNameSection() {
    if (_isEditingName) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Legal name',
            style: TextStyle(fontSize: 16, color: GoYo.ink),
          ),
          const SizedBox(height: 15),
          TextField(
            controller: _firstNameController,
            inputFormatters: [
              NoMarkupInputFormatter(),
              // Was 50 with no character filter, so it disagreed with the
              // server's 40 and accepted "J0hn!!!".
              nameCharacters,
              LengthLimitingTextInputFormatter(FieldLimits.name),
            ],
            decoration: const InputDecoration(
              labelText: 'First name',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 15),
          TextField(
            controller: _lastNameController,
            inputFormatters: [
              NoMarkupInputFormatter(),
              nameCharacters,
              LengthLimitingTextInputFormatter(FieldLimits.name),
            ],
            decoration: const InputDecoration(
              labelText: 'Last name',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 15),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => setState(() => _isEditingName = false),
                child: Text(
                  'Cancel',
                  style: TextStyle(color: GoYo.textMuted),
                ),
              ),
              const SizedBox(width: 10),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: GoYo.ctaFill,
                  foregroundColor: GoYo.onCta,
                ),
                onPressed: _savingField
                    ? null
                    : () async {
                        final newFirst = _firstNameController.text.trim();
                        final newLast = _lastNameController.text.trim();
                        // An empty trimmed name was accepted and PUT as "",
                        // so a traveller could blank out their own legal name
                        // and the app would confirm it.
                        if (newFirst.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                                content: Text('Your first name cannot be '
                                    'empty')),
                          );
                          return;
                        }
                        setState(() => _savingField = true);
                        final ok = await _saveUserData({
                          'first_name': newFirst,
                          'last_name': newLast,
                        });
                        if (!mounted) return;
                        setState(() => _savingField = false);
                        if (!ok) return _saveFailed();
                        setState(() {
                          _firstName = newFirst;
                          _lastName = newLast;
                          _isEditingName = false;
                        });
                      },
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      );
    }

    String fullName = '$_firstName $_lastName'.trim();
    if (fullName.isEmpty) fullName = 'Not provided';

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Legal name',
                style: TextStyle(fontSize: 16, color: GoYo.ink),
              ),
              const SizedBox(height: 5),
              Text(
                fullName,
                style: TextStyle(fontSize: 14, color: GoYo.textMuted),
              ),
            ],
          ),
        ),
        GestureDetector(
          onTap: () {
            _firstNameController.text = _firstName;
            _lastNameController.text = _lastName;
            setState(() {
              _closeAllEditors();
              _isEditingName = true;
            });
          },
          child: Text(
            fullName == 'Not provided' ? 'Add' : 'Edit',
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPhoneSection() {
    if (_isEditingPhone) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Phone number',
            style: TextStyle(fontSize: 16, color: GoYo.ink),
          ),
          const SizedBox(height: 15),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 90,
                decoration: BoxDecoration(
                  border: Border.all(color: GoYo.line),
                  borderRadius: BorderRadius.circular(GoYoRadius.control),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: _selectedCountryCode,
                    dropdownColor: GoYo.card,
                    style: TextStyle(color: GoYo.ink, fontSize: 15),
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => _selectedCountryCode = v);
                      }
                    },
                    items: _countryCodes.map((code) => DropdownMenuItem(
                      value: code,
                      child: Text(code),
                    )).toList(),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  // Same gap as the traveller card: the phone keyboard is a
                  // hint, not a filter, and a paste ignores it entirely.
                  inputFormatters: [digitsOnly],
                  maxLength: FieldLimits.phoneDigitsMax,
                  buildCounter: (context,
                          {required currentLength,
                          required isFocused,
                          required maxLength}) =>
                      null,
                  style: TextStyle(color: GoYo.ink, fontSize: 15),
                  decoration: const InputDecoration(
                    labelText: 'Phone number',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 15),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => setState(() => _isEditingPhone = false),
                child: Text(
                  'Cancel',
                  style: TextStyle(color: GoYo.textMuted),
                ),
              ),
              const SizedBox(width: 10),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: GoYo.ctaFill,
                  foregroundColor: GoYo.onCta,
                ),
                onPressed: _savingField
                    ? null
                    : () async {
                        final phoneError =
                            validatePhoneDigits(_phoneController.text);
                        if (phoneError != null) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(phoneError)));
                          return;
                        }
                        final newPhone = _phoneController.text.trim().isEmpty
                            ? ''
                            : '$_selectedCountryCode${_phoneController.text.trim()}';
                        setState(() => _savingField = true);
                        final ok = await _saveUserData({'phone_no': newPhone});
                        if (!mounted) return;
                        setState(() => _savingField = false);
                        if (!ok) return _saveFailed();
                        setState(() {
                          _phoneNumber = newPhone;
                          _isEditingPhone = false;
                        });
                      },
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Phone number',
                style: TextStyle(fontSize: 16, color: GoYo.ink),
              ),
              const SizedBox(height: 5),
              Text(
                _phoneNumber.isEmpty ? 'Not provided' : _maskPhone(_phoneNumber),
                style: TextStyle(fontSize: 14, color: GoYo.textMuted),
              ),
            ],
          ),
        ),
        GestureDetector(
          onTap: () {
            _parsePhone(_phoneNumber);
            setState(() {
              _closeAllEditors();
              _isEditingPhone = true;
            });
          },
          child: Text(
            _phoneNumber.isEmpty ? 'Add' : 'Edit',
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDobSection() {
    if (_isEditingDob) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Date of Birth',
            style: TextStyle(fontSize: 16, color: GoYo.ink),
          ),
          const SizedBox(height: 15),
          GestureDetector(
            onTap: () async {
              DateTime initialDate = DateTime.now().subtract(const Duration(days: 18 * 365));
              if (_dob.isNotEmpty) {
                initialDate = DateTime.tryParse(_dob) ?? initialDate;
              }
              final date = await showDatePicker(
                context: context,
                initialDate: initialDate,
                firstDate: DateTime.now().subtract(const Duration(days: 100 * 365)),
                lastDate: DateTime.now(),
              );
              if (date != null) {
                setState(() {
                  _dob = "${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";
                });
              }
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
              decoration: BoxDecoration(
                border: Border.all(color: GoYo.line),
                borderRadius: BorderRadius.circular(GoYoRadius.control),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _dob.isNotEmpty ? _dob : 'Select Date of Birth',
                    style: TextStyle(
                      color: _dob.isNotEmpty ? GoYo.ink : GoYo.textMuted,
                      fontSize: 15,
                    ),
                  ),
                  Icon(Icons.calendar_today_rounded, size: 18, color: GoYo.textMuted),
                ],
              ),
            ),
          ),
          const SizedBox(height: 15),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => setState(() => _isEditingDob = false),
                child: Text(
                  'Cancel',
                  style: TextStyle(color: GoYo.textMuted),
                ),
              ),
              const SizedBox(width: 10),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: GoYo.ctaFill,
                  foregroundColor: GoYo.onCta,
                ),
                onPressed: _savingField
                    ? null
                    : () async {
                        setState(() => _savingField = true);
                        final ok = await _saveUserData({'dob': _dob});
                        if (!mounted) return;
                        setState(() => _savingField = false);
                        if (!ok) return _saveFailed();
                        setState(() {
                          _isEditingDob = false;
                        });
                      },
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Date of Birth',
                style: TextStyle(fontSize: 16, color: GoYo.ink),
              ),
              const SizedBox(height: 5),
              Text(
                _dob.isEmpty ? 'Not provided' : _dob,
                style: TextStyle(fontSize: 14, color: GoYo.textMuted),
              ),
            ],
          ),
        ),
        GestureDetector(
          onTap: () {
            setState(() {
              _closeAllEditors();
              _isEditingDob = true;
            });
          },
          child: Text(
            _dob.isEmpty ? 'Add' : 'Edit',
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildGenderSection() {
    if (_isEditingGender) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Gender',
            style: TextStyle(fontSize: 16, color: GoYo.ink),
          ),
          const SizedBox(height: 15),
          DropdownButtonFormField<String>(
            initialValue: _gender.isEmpty ? null : _gender,
            dropdownColor: GoYo.card,
            decoration: const InputDecoration(
              hintText: 'Select gender',
              border: OutlineInputBorder(),
            ),
            style: TextStyle(color: GoYo.ink, fontSize: 15),
            onChanged: (v) {
              if (v != null) {
                setState(() => _gender = v);
              }
            },
            items: ['male', 'female', 'other']
                .map((g) => DropdownMenuItem(
                      value: g,
                      child: Text(g[0].toUpperCase() + g.substring(1)),
                    ))
                .toList(),
          ),
          const SizedBox(height: 15),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => setState(() => _isEditingGender = false),
                child: Text(
                  'Cancel',
                  style: TextStyle(color: GoYo.textMuted),
                ),
              ),
              const SizedBox(width: 10),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: GoYo.ctaFill,
                  foregroundColor: GoYo.onCta,
                ),
                onPressed: _savingField
                    ? null
                    : () async {
                        setState(() => _savingField = true);
                        final ok = await _saveUserData({'gender': _gender});
                        if (!mounted) return;
                        setState(() => _savingField = false);
                        if (!ok) return _saveFailed();
                        setState(() {
                          _isEditingGender = false;
                        });
                      },
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      );
    }

    String displayGender = 'Not provided';
    if (_gender.isNotEmpty) {
      displayGender = _gender[0].toUpperCase() + _gender.substring(1);
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Gender',
                style: TextStyle(fontSize: 16, color: GoYo.ink),
              ),
              const SizedBox(height: 5),
              Text(
                displayGender,
                style: TextStyle(fontSize: 14, color: GoYo.textMuted),
              ),
            ],
          ),
        ),
        GestureDetector(
          onTap: () {
            setState(() {
              _closeAllEditors();
              _isEditingGender = true;
            });
          },
          child: Text(
            _gender.isEmpty ? 'Add' : 'Edit',
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAddressSection() {
    if (_isEditingAddress) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Address',
            style: TextStyle(fontSize: 16, color: GoYo.ink),
          ),
          const SizedBox(height: 15),
          DropdownButtonFormField<String>(
            initialValue: _addressCountry,
            decoration: const InputDecoration(
              hintText: 'Country/region',
              border: OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(value: 'India', child: Text('India')),
              DropdownMenuItem(
                value: 'United Kingdom',
                child: Text('United Kingdom'),
              ),
            ],
            onChanged: (val) {
              if (val != null) setState(() => _addressCountry = val);
            },
          ),
          const SizedBox(height: 15),
          TextField(
            controller: _addressFlatController,
            decoration: const InputDecoration(
              hintText: 'Flat, house',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 15),
          TextField(
            controller: _addressStreetController,
            decoration: const InputDecoration(
              hintText: 'Street address',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 15),
          TextField(
            controller: _addressDistrictController,
            decoration: const InputDecoration(
              hintText: 'District if applicable',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 15),
          TextField(
            controller: _addressCityController,
            decoration: const InputDecoration(
              hintText: 'City/town',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 15),
          TextField(
            controller: _addressStateController,
            decoration: const InputDecoration(
              hintText: 'State/union territory',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 15),
          TextField(
            controller: _addressPostCodeController,
            decoration: const InputDecoration(
              hintText: 'Post code',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 15),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => setState(() => _isEditingAddress = false),
                child: Text(
                  'Cancel',
                  style: TextStyle(color: GoYo.textMuted),
                ),
              ),
              const SizedBox(width: 10),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: GoYo.ctaFill,
                  foregroundColor: GoYo.onCta,
                ),
                onPressed: _savingField
                    ? null
                    : () async {
                        final parts = [
                          _addressFlatController.text,
                          _addressStreetController.text,
                          _addressDistrictController.text,
                          _addressCityController.text,
                          _addressStateController.text,
                          _addressPostCodeController.text,
                          _addressCountry,
                        ].where((s) => s.trim().isNotEmpty).join(', ');
                        setState(() => _savingField = true);
                        final ok = await _saveUserData({'address': parts});
                        if (!mounted) return;
                        setState(() => _savingField = false);
                        if (!ok) return _saveFailed();
                        setState(() {
                          _address = parts;
                          _isEditingAddress = false;
                        });
                      },
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Address',
                style: TextStyle(fontSize: 16, color: GoYo.ink),
              ),
              const SizedBox(height: 5),
              Text(
                _address.isEmpty ? 'Not provided' : _address,
                style: TextStyle(fontSize: 14, color: GoYo.textMuted),
              ),
            ],
          ),
        ),
        GestureDetector(
          onTap: () {
            setState(() {
              _closeAllEditors();
              _isEditingAddress = true;
            });
          },
          child: Text(
            _address.isEmpty ? 'Add' : 'Edit',
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _saveUsername() async {
    final newName = _userNameController.text.trim();
    if (newName == _userName) {
      setState(() => _isEditingUserName = false);
      return;
    }
    if (!InputSanitizer.isValidUsername(newName)) {
      _snack('Username may only contain letters, numbers and _ (3–30 chars)');
      return;
    }
    setState(() => _savingUserName = true);
    final (ok, message) = await SettingsService.instance.changeUsername(newName);
    if (!mounted) return;
    setState(() => _savingUserName = false);
    _snack(message);
    if (ok) {
      setState(() {
        _userName = newName;
        _isEditingUserName = false;
      });
      // Refresh the 30-day lock window.
      final status = await SettingsService.instance.usernameStatus();
      if (status != null && mounted) {
        setState(() {
          _canChangeUsername = status['can_change'] == true;
          _usernameNextChange = status['next_change_allowed_at']?.toString();
        });
      }
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  Widget _buildUsernameSection() {
    if (_isEditingUserName) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Username', style: TextStyle(fontSize: 16, color: GoYo.ink)),
          const SizedBox(height: 6),
          Text(
            'Letters, numbers and _ only. You can change this once a month.',
            style: TextStyle(fontSize: 12.5, color: GoYo.textMuted),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _userNameController,
            inputFormatters: [
              UsernameInputFormatter(),
              LengthLimitingTextInputFormatter(30),
            ],
            decoration: const InputDecoration(
              labelText: 'Username',
              prefixText: '@',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 15),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _savingUserName
                    ? null
                    : () => setState(() => _isEditingUserName = false),
                child: Text('Cancel', style: TextStyle(color: GoYo.textMuted)),
              ),
              const SizedBox(width: 10),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: GoYo.ctaFill,
                  foregroundColor: GoYo.onCta,
                ),
                onPressed: _savingUserName ? null : _saveUsername,
                child: _savingUserName
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: GoYo.onCta))
                    : const Text('Save'),
              ),
            ],
          ),
        ],
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Username', style: TextStyle(fontSize: 16, color: GoYo.ink)),
              const SizedBox(height: 5),
              Text(
                _userName.isEmpty ? 'Not set' : '@$_userName',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: GoYo.textMuted),
              ),
              const SizedBox(height: 3),
              Text(
                _canChangeUsername
                    ? 'Can be changed once a month'
                    : 'Next change available ${_usernameNextChange ?? 'in ~30 days'}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: _canChangeUsername ? GoYo.accent : GoYo.textMuted,
                ),
              ),
            ],
          ),
        ),
        if (_canChangeUsername)
          GestureDetector(
            onTap: () {
              _userNameController.text = _userName;
              setState(() {
                _closeAllEditors();
                _isEditingUserName = true;
              });
            },
            child: const Text(
              'Edit',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                decoration: TextDecoration.underline,
              ),
            ),
          )
        else
          Icon(Icons.lock_clock_rounded, size: 18, color: GoYo.textMuted),
      ],
    );
  }

  @override
  void dispose() {
    _firstNameController.dispose();
    _lastNameController.dispose();
    _userNameController.dispose();
    _phoneController.dispose();
    _addressFlatController.dispose();
    _addressStreetController.dispose();
    _addressDistrictController.dispose();
    _addressCityController.dispose();
    _addressStateController.dispose();
    _addressPostCodeController.dispose();
    super.dispose();
  }
}
