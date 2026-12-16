import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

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
    with TickerProviderStateMixin {
  static const Color _background = Color(0xFF020805);
  // ignore: unused_field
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
  late final AnimationController _dustAnimation;

  bool _registering = false;
  bool _loading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  bool _rememberMe = false;
  bool _googleInitialized = false;

  String? _error;


  @override
  void initState() {
    super.initState();

    _lampAnimation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);

    _dustAnimation = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 9),
    )..repeat();

    _loadRememberedAccount();
  }

  @override
  void dispose() {
    _lampAnimation.dispose();
    _dustAnimation.dispose();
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
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 12,
      ),
      fillColor: const Color(0xFF07150D).withValues(alpha: 0.82),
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
      resizeToAvoidBottomInset: true,
      body: Stack(
        children: [
          Positioned.fill(
            child: AnimatedBuilder(
              animation: Listenable.merge([
                _lampAnimation,
                _dustAnimation,
              ]),
              builder: (context, child) {
                return CustomPaint(
                  painter: _GreenGlassOrbPainter(
                    phase: _dustAnimation.value,
                    pulse: _lampAnimation.value,
                  ),
                );
              },
            ),
          ),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 24,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight - 48,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: 430,
                        ),
                        child: _buildLoginPanel(),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoginPanel() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(19),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 19, sigmaY: 19),
        child: Container(
          padding: const EdgeInsets.fromLTRB(22, 27, 22, 19),
          decoration: BoxDecoration(
            color: const Color(0xC9081B10),
            borderRadius: BorderRadius.circular(19),
            border: Border.all(
              color: _mint.withValues(alpha: 0.25),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: _neon.withValues(alpha: 0.09),
                blurRadius: 35,
                spreadRadius: 1,
              ),
              const BoxShadow(
                color: Colors.black54,
                blurRadius: 28,
                offset: Offset(0, 15),
              ),
            ],
          ),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _registering ? 'CREATE ACCOUNT' : 'LOGIN',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFFF4F7F3),
                    fontSize: 25,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 3.2,
                  ),
                ),
                const SizedBox(height: 27),
                const Text(
                  'Email address',
                  style: TextStyle(
                    color: Color(0xFFE3EEE6),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.email],
                  style: const TextStyle(color: Colors.white),
                  decoration: _inputDecoration(
                    label: 'Enter your email address',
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
                const SizedBox(height: 19),
                const Text(
                  'Password',
                  style: TextStyle(
                    color: Color(0xFFE3EEE6),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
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
                    label: 'Enter your password',
                    icon: Icons.lock_outline,
                    suffix: IconButton(
                      onPressed: () {
                        setState(() {
                          _obscurePassword = !_obscurePassword;
                        });
                      },
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        color: _mint,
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
                  const SizedBox(height: 19),
                  const Text(
                    'Confirm password',
                    style: TextStyle(
                      color: Color(0xFFE3EEE6),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: _confirmPassword,
                    obscureText: _obscureConfirmPassword,
                    style: const TextStyle(color: Colors.white),
                    decoration: _inputDecoration(
                      label: 'Confirm your password',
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
                          color: _mint,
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
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: Colors.redAccent.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Colors.redAccent.withValues(alpha: 0.28),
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
                const SizedBox(height: 22),
                SizedBox(
                  height: 49,
                  child: FilledButton(
                    onPressed: _loading ? null : _submit,
                    style: FilledButton.styleFrom(
                      backgroundColor: _neon,
                      foregroundColor: _background,
                      disabledBackgroundColor:
                          _neon.withValues(alpha: 0.4),
                      shape: const StadiumBorder(),
                      elevation: 8,
                      shadowColor: _neon.withValues(alpha: 0.30),
                    ),
                    child: _loading
                        ? const SizedBox(
                            width: 21,
                            height: 21,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: _background,
                            ),
                          )
                        : Text(
                            _registering ? 'CREATE ACCOUNT' : 'SIGN IN',
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.8,
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 19),
                _buildDivider(),
                const SizedBox(height: 13),
                _buildSocialButtons(),
                const SizedBox(height: 8),
                Center(
                  child: TextButton(
                    onPressed: _loading
                        ? null
                        : () => _changeMode(!_registering),
                    child: Text(
                      _registering
                          ? 'Already have an account? Sign in'
                          : 'Create an account',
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




class _GreenGlassOrbPainter extends CustomPainter {
  const _GreenGlassOrbPainter({
    required this.phase,
    required this.pulse,
  });

  final double phase;
  final double pulse;

  void _drawOrb(
    Canvas canvas,
    Offset center,
    double radius,
    double shimmer,
  ) {
    final rect = Rect.fromCircle(center: center, radius: radius);

    canvas.drawCircle(
      center.translate(0, radius * 0.12),
      radius * 1.12,
      Paint()
        ..color = const Color(0xFF75FF3D).withValues(alpha: 0.12)
        ..maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          radius * 0.42,
        ),
    );

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.38, -0.48),
          radius: 0.95,
          colors: [
            const Color(0xFFF0FFF0).withValues(alpha: 0.96),
            Color.lerp(
              const Color(0xFFB7FF35),
              const Color(0xFFE2FFE9),
              shimmer,
            )!,
            const Color(0xFF42E878),
            const Color(0xFF087B3B),
            const Color(0xFF031B0D),
          ],
          stops: const [0.0, 0.13, 0.38, 0.72, 1.0],
        ).createShader(rect),
    );

    canvas.drawCircle(
      center.translate(-radius * 0.30, -radius * 0.38),
      radius * 0.19,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.62)
        ..maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          radius * 0.12,
        ),
    );

    canvas.drawArc(
      Rect.fromCenter(
        center: center.translate(0, -radius * 0.02),
        width: radius * 1.72,
        height: radius * 1.55,
      ),
      math.pi * 1.08,
      math.pi * 0.72,
      false,
      Paint()
        ..color = const Color(0xFFD9FFE2).withValues(alpha: 0.30)
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.0, radius * 0.035).toDouble(),
    );

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = const Color(0xFFB7FF35).withValues(alpha: 0.34)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final unit = math.min(size.width, size.height).toDouble();
    final movement = math.sin(phase * math.pi * 2) * unit * 0.008;
    final breathing = 0.97 + pulse * 0.03;

    final spheres = [
      (Offset(size.width * 0.10, size.height * 0.19), unit * 0.105),
      (Offset(size.width * 0.88, size.height * 0.22), unit * 0.145),
      (Offset(size.width * 0.13, size.height * 0.72), unit * 0.115),
      (Offset(size.width * 0.91, size.height * 0.73), unit * 0.095),
      (Offset(size.width * 0.53, size.height * 0.94), unit * 0.14),
    ];

    for (var i = 0; i < spheres.length; i++) {
      final item = spheres[i];
      final direction = i.isEven ? 1.0 : -1.0;
      final center = item.$1.translate(
        movement * direction,
        movement * (i % 3 - 1),
      );
      _drawOrb(
        canvas,
        center,
        item.$2 * breathing,
        0.5 + 0.5 * math.sin(phase * math.pi * 2 + i),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _GreenGlassOrbPainter oldDelegate) {
    return oldDelegate.phase != phase || oldDelegate.pulse != pulse;
  }
}
