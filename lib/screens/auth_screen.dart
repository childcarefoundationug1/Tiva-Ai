
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen>
    with SingleTickerProviderStateMixin {
  static const Color _background = Color(0xFF020805);
  static const Color _surface = Color(0xFF0A1710);
  static const Color _neon = Color(0xFFB7FF35);
  static const Color _mint = Color(0xFF8FFFD0);
  static const Color _muted = Color(0xFF929B94);

  static const String _rememberEmailKey = 'tiva_remembered_email_v1';
  static const String _rememberEnabledKey = 'tiva_remember_enabled_v1';

  static const String _googleServerClientId =
      String.fromEnvironment('GOOGLE_SERVER_CLIENT_ID');

  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirmPassword = TextEditingController();

  late final AnimationController _lampAnimation;

  final List<Color> _lampColors = const [
    Color(0xFFFFC46B),
    Color(0xFF66E6FF),
    Color(0xFFFF80C8),
    Color(0xFFB7FF35),
    Color(0xFFFFFFFF),
    Color(0xFF26352B),
  ];

  int _lampIndex = 0;
  bool _registering = false;
  bool _loading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  bool _rememberMe = false;
  bool _googleInitialized = false;

  String? _error;

  Color get _lampColor => _lampColors[_lampIndex];

  @override
  void initState() {
    super.initState();

    _lampAnimation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);

    _loadRememberedAccount();
  }

  @override
  void dispose() {
    _lampAnimation.dispose();
    _email.dispose();
    _password.dispose();
    _confirmPassword.dispose();
    super.dispose();
  }

  Future<void> _loadRememberedAccount() async {
    final prefs = await SharedPreferences.getInstance();

    if (!mounted) return;

    final enabled = prefs.getBool(_rememberEnabledKey) ?? false;
    final savedEmail = prefs.getString(_rememberEmailKey) ?? '';

    setState(() {
      _rememberMe = enabled;
      if (enabled) _email.text = savedEmail;
    });
  }

  void _cycleLamp() {
    setState(() {
      _lampIndex = (_lampIndex + 1) % _lampColors.length;
    });
  }

  Future<void> _saveRememberedAccount() async {
    final prefs = await SharedPreferences.getInstance();

    await prefs.setBool(_rememberEnabledKey, _rememberMe);

    if (_rememberMe) {
      await prefs.setString(_rememberEmailKey, _email.text.trim());
    } else {
      await prefs.remove(_rememberEmailKey);
    }
  }

  Future<void> _submit() async {
    if (_loading || !_formKey.currentState!.validate()) return;

    FocusScope.of(context).unfocus();

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      await _saveRememberedAccount();

      final auth = FirebaseAuth.instance;
      final email = _email.text.trim();
      final password = _password.text;

      if (_registering) {
        await auth.createUserWithEmailAndPassword(
          email: email,
          password: password,
        );
      } else {
        await auth.signInWithEmailAndPassword(
          email: email,
          password: password,
        );
      }
    } on FirebaseAuthException catch (e) {
      if (mounted) setState(() => _error = _messageFor(e.code));
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _messageFor(String code) {
    switch (code) {
      case 'invalid-email':
        return 'Please enter a valid email address.';
      case 'user-not-found':
      case 'wrong-password':
      case 'invalid-credential':
        return 'Incorrect email or password.';
      case 'email-already-in-use':
        return 'An account already exists with this email.';
      case 'weak-password':
        return 'Choose a stronger password.';
      case 'too-many-requests':
        return 'Too many attempts. Please try again later.';
      case 'network-request-failed':
        return 'Network error. Check your internet connection.';
      case 'operation-not-allowed':
        return 'This sign-in method is not enabled in Firebase.';
      case 'account-exists-with-different-credential':
        return 'An account already exists with another sign-in method.';
      default:
        return 'Authentication failed. Please try again.';
    }
  }

  Future<void> _resetPassword() async {
    final email = _email.text.trim();

    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = 'Enter your email address first.');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      await FirebaseAuth.instance.sendPasswordResetEmail(email: email);

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Password reset email requested. Check your inbox.'),
        ),
      );
    } on FirebaseAuthException catch (e) {
      if (mounted) setState(() => _error = _messageFor(e.code));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _signInWithGoogle() async {
    if (_loading) return;

    if (_googleServerClientId.isEmpty) {
      setState(() {
        _error =
            'Google sign-in needs a configured Google Web OAuth client ID.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final google = GoogleSignIn.instance;

      if (!_googleInitialized) {
        await google.initialize(
          serverClientId: _googleServerClientId,
        );
        _googleInitialized = true;
      }

      final account = await google.authenticate();
      final idToken = account.authentication.idToken;

      if (idToken == null || idToken.isEmpty) {
        throw FirebaseAuthException(
          code: 'missing-google-token',
          message: 'Google did not return an ID token.',
        );
      }

      final credential = GoogleAuthProvider.credential(
        idToken: idToken,
      );

      await FirebaseAuth.instance.signInWithCredential(credential);
    } on FirebaseAuthException catch (e) {
      if (mounted) setState(() => _error = _messageFor(e.code));
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Google sign-in failed. Check your Google configuration.';
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _signInWithApple() async {
    if (_loading) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final provider = AppleAuthProvider()
        ..addScope('email')
        ..addScope('name');

      await FirebaseAuth.instance.signInWithProvider(provider);
    } on FirebaseAuthException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.code == 'operation-not-allowed'
              ? 'Apple sign-in is not enabled in Firebase yet.'
              : _messageFor(e.code);
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Apple sign-in failed. Check your provider configuration.';
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _changeMode(bool registering) {
    if (_loading) return;

    setState(() {
      _registering = registering;
      _error = null;
    });
  }

  InputDecoration _inputDecoration({
    required String label,
    required IconData icon,
    Widget? suffix,
  }) {
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon, color: _muted),
      suffixIcon: suffix,
      filled: true,
      fillColor: Colors.black.withValues(alpha: 0.25),
      labelStyle: const TextStyle(color: _muted),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.09)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: const BorderSide(color: _neon, width: 1.3),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: const BorderSide(color: Colors.redAccent),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: const BorderSide(color: Colors.redAccent),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _background,
      body: AnimatedContainer(
        duration: const Duration(milliseconds: 600),
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -0.5),
            radius: 1.2,
            colors: [
              _lampColor.withValues(alpha: _lampIndex == 5 ? 0.015 : 0.12),
              _background,
            ],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                horizontal: 22,
                vertical: 24,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 470),
                child: Column(
                  children: [
                    _buildBrand(),
                    const SizedBox(height: 8),
                    _buildLamp(),
                    const SizedBox(height: 12),
                    _buildLoginPanel(),
                    const SizedBox(height: 24),
                    const Text(
                      'TIVA AI  •  YOUR AI COMPANION',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: _muted,
                        fontSize: 10,
                        letterSpacing: 2,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBrand() {
    return Column(
      children: [
        const Text(
          'TIVA AI',
          style: TextStyle(
            color: Colors.white,
            fontSize: 31,
            fontWeight: FontWeight.w900,
            letterSpacing: 7,
          ),
        ),
        const SizedBox(height: 7),
        Text(
          _registering
              ? 'A brighter space starts with you.'
              : 'Welcome back. Let there be light.',
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: _muted,
            fontSize: 13,
            letterSpacing: 0.5,
          ),
        ),
      ],
    );
  }

  Widget _buildLamp() {
    return GestureDetector(
      onTap: _cycleLamp,
      child: SizedBox(
        width: 220,
        height: 190,
        child: AnimatedBuilder(
          animation: _lampAnimation,
          builder: (context, child) {
            final glow = 0.65 + (_lampAnimation.value * 0.35);

            return Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 160,
                  height: 125,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: _lampColor.withValues(
                          alpha: glow * (_lampIndex == 5 ? 0.015 : 0.19),
                        ),
                        blurRadius: 65,
                        spreadRadius: 15,
                      ),
                    ],
                  ),
                ),
                CustomPaint(
                  size: const Size(190, 175),
                  painter: _LampPainter(
                    light: _lampColor,
                    glow: glow,
                    isOff: _lampIndex == 5,
                  ),
                ),
                Positioned(
                  bottom: 1,
                  child: Text(
                    'TAP THE LAMP TO CHANGE ITS LIGHT',
                    style: TextStyle(
                      color: _muted.withValues(alpha: 0.8),
                      fontSize: 8,
                      letterSpacing: 1.5,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildLoginPanel() {
    return Container(
      padding: const EdgeInsets.all(23),
      decoration: BoxDecoration(
        color: _surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(23),
        border: Border.all(
          color: _lampColor.withValues(alpha: 0.22),
        ),
        boxShadow: [
          BoxShadow(
            color: _lampColor.withValues(alpha: 0.07),
            blurRadius: 35,
            spreadRadius: 1,
          ),
          const BoxShadow(
            color: Colors.black54,
            blurRadius: 25,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildTabs(),
            const SizedBox(height: 24),
            Text(
              _registering ? 'Create your account' : 'Sign in to TIVA AI',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 21,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Your space. Your conversations. Your AI.',
              style: TextStyle(color: _muted, fontSize: 12),
            ),
            const SizedBox(height: 23),
            TextFormField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.email],
              style: const TextStyle(color: Colors.white),
              decoration: _inputDecoration(
                label: 'Email address',
                icon: Icons.email_outlined,
              ),
              validator: (value) {
                if (value == null ||
                    !RegExp(r'^[^@]+@[^@]+\.[^@]+$')
                        .hasMatch(value.trim())) {
                  return 'Enter a valid email address.';
                }
                return null;
              },
            ),
            const SizedBox(height: 15),
            TextFormField(
              controller: _password,
              obscureText: _obscurePassword,
              textInputAction:
                  _registering ? TextInputAction.next : TextInputAction.done,
              autofillHints: [
                _registering
                    ? AutofillHints.newPassword
                    : AutofillHints.password,
              ],
              style: const TextStyle(color: Colors.white),
              onFieldSubmitted: (_) {
                if (!_registering) _submit();
              },
              decoration: _inputDecoration(
                label: 'Password',
                icon: Icons.lock_outline,
                suffix: IconButton(
                  onPressed: () {
                    setState(() => _obscurePassword = !_obscurePassword);
                  },
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    color: _muted,
                  ),
                ),
              ),
              validator: (value) {
                if (value == null || value.length < 6) {
                  return 'Password must contain at least 6 characters.';
                }
                return null;
              },
            ),
            if (_registering) ...[
              const SizedBox(height: 15),
              TextFormField(
                controller: _confirmPassword,
                obscureText: _obscureConfirmPassword,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDecoration(
                  label: 'Confirm password',
                  icon: Icons.lock_reset_outlined,
                  suffix: IconButton(
                    onPressed: () {
                      setState(() {
                        _obscureConfirmPassword =
                            !_obscureConfirmPassword;
                      });
                    },
                    icon: Icon(
                      _obscureConfirmPassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      color: _muted,
                    ),
                  ),
                ),
                validator: (value) {
                  if (value != _password.text) {
                    return 'Passwords do not match.';
                  }
                  return null;
                },
              ),
            ],
            if (!_registering) _buildRememberAndForgot(),
            if (_error != null) ...[
              const SizedBox(height: 15),
              Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: Colors.redAccent.withValues(alpha: 0.09),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: Colors.redAccent.withValues(alpha: 0.25),
                  ),
                ),
                child: Text(
                  _error!,
                  style: const TextStyle(
                    color: Color(0xFFFF8B8B),
                    fontSize: 12,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 21),
            SizedBox(
              height: 51,
              child: FilledButton(
                onPressed: _loading ? null : _submit,
                style: FilledButton.styleFrom(
                  backgroundColor: _neon,
                  foregroundColor: Colors.black,
                  disabledBackgroundColor: _neon.withValues(alpha: 0.4),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                child: _loading
                    ? const SizedBox(
                        width: 21,
                        height: 21,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.black,
                        ),
                      )
                    : Text(
                        _registering ? 'CREATE ACCOUNT' : 'SIGN IN',
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.4,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 21),
            _buildDivider(),
            const SizedBox(height: 17),
            _buildSocialButtons(),
            const SizedBox(height: 19),
            Center(
              child: TextButton(
                onPressed: _loading
                    ? null
                    : () => _changeMode(!_registering),
                child: Text(
                  _registering
                      ? 'Already have an account? Sign in'
                      : 'New to TIVA AI? Create an account',
                  style: const TextStyle(
                    color: _mint,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabs() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          _tab('SIGN IN', false),
          _tab('SIGN UP', true),
        ],
      ),
    );
  }

  Widget _tab(String label, bool registering) {
    final selected = _registering == registering;

    return Expanded(
      child: GestureDetector(
        onTap: () => _changeMode(registering),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: selected ? _neon : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: selected ? Colors.black : _muted,
              fontSize: 11,
              fontWeight: FontWeight.w900,
              letterSpacing: 1,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRememberAndForgot() {
    return Padding(
      padding: const EdgeInsets.only(top: 7),
      child: Row(
        children: [
          SizedBox(
            height: 38,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Checkbox(
                  value: _rememberMe,
                  onChanged: _loading
                      ? null
                      : (value) {
                          setState(() => _rememberMe = value ?? false);
                        },
                  activeColor: _neon,
                  checkColor: Colors.black,
                  side: const BorderSide(color: _muted),
                  visualDensity: VisualDensity.compact,
                ),
                const Text(
                  'Remember me',
                  style: TextStyle(color: _muted, fontSize: 11),
                ),
              ],
            ),
          ),
          const Spacer(),
          TextButton(
            onPressed: _loading ? null : _resetPassword,
            child: const Text(
              'Forgot password?',
              style: TextStyle(color: _mint, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDivider() {
    return Row(
      children: [
        Expanded(child: Divider(color: Colors.white.withValues(alpha: 0.12))),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 13),
          child: Text(
            'OR CONTINUE WITH',
            style: TextStyle(
              color: _muted,
              fontSize: 9,
              letterSpacing: 1.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Expanded(child: Divider(color: Colors.white.withValues(alpha: 0.12))),
      ],
    );
  }

  Widget _buildSocialButtons() {
    return Row(
      children: [
        Expanded(
          child: _socialButton(
            label: 'Google',
            icon: Icons.g_mobiledata_rounded,
            onPressed: _signInWithGoogle,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _socialButton(
            label: 'Apple',
            icon: Icons.apple,
            onPressed: _signInWithApple,
          ),
        ),
      ],
    );
  }

  Widget _socialButton({
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    return OutlinedButton.icon(
      onPressed: _loading ? null : onPressed,
      icon: Icon(icon, size: 23),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.white,
        side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
        padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
    );
  }
}

class _LampPainter extends CustomPainter {
  const _LampPainter({
    required this.light,
    required this.glow,
    required this.isOff,
  });

  final Color light;
  final double glow;
  final bool isOff;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 190;

    canvas.save();
    canvas.scale(scale);

    final metal = Paint()
      ..color = const Color(0xFF68746D)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;

    final darkMetal = Paint()
      ..color = const Color(0xFF29372E)
      ..style = PaintingStyle.fill;

    final base = RRect.fromRectAndRadius(
      const Rect.fromLTWH(65, 155, 65, 10),
      const Radius.circular(5),
    );

    canvas.drawRRect(base, darkMetal);

    final stand = Path()
      ..moveTo(96, 155)
      ..lineTo(96, 128)
      ..lineTo(80, 105)
      ..lineTo(96, 78);

    canvas.drawPath(stand, metal);

    final joint = Paint()..color = const Color(0xFF85938A);
    canvas.drawCircle(const Offset(96, 105), 5, joint);

    final shade = Path()
      ..moveTo(54, 53)
      ..quadraticBezierTo(96, 38, 138, 53)
      ..lineTo(119, 88)
      ..quadraticBezierTo(96, 96, 73, 88)
      ..close();

    final shadePaint = Paint()
      ..shader = const LinearGradient(
        colors: [
          Color(0xFF87938A),
          Color(0xFF35443A),
          Color(0xFF1D2B22),
        ],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(const Rect.fromLTWH(54, 38, 84, 58));

    canvas.drawPath(shade, shadePaint);

    final bulb = Paint()
      ..color = isOff ? const Color(0xFF526056) : light
      ..maskFilter = isOff ? null : MaskFilter.blur(BlurStyle.normal, 13 * glow);

    canvas.drawCircle(const Offset(96, 89), 8, bulb);

    if (!isOff) {
      final lightBeam = Path()
        ..moveTo(76, 91)
        ..lineTo(116, 91)
        ..lineTo(151, 148)
        ..lineTo(41, 148)
        ..close();

      canvas.drawPath(
        lightBeam,
        Paint()
          ..color = light.withValues(alpha: 0.045 * glow)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
      );
    }

    final chainPaint = Paint()
      ..color = const Color(0xFFADB8AF)
      ..strokeWidth = 1.5;

    canvas.drawLine(
      const Offset(119, 78),
      const Offset(132, 116),
      chainPaint,
    );

    canvas.drawCircle(
      const Offset(132, 119),
      3.2,
      Paint()..color = light,
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LampPainter oldDelegate) {
    return oldDelegate.light != light ||
        oldDelegate.glow != glow ||
        oldDelegate.isOff != isOff;
  }
}
