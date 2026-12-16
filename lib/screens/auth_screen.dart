import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:audioplayers/audioplayers.dart';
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
  late final AnimationController _chainReturnAnimation;
  late final AnimationController _dustAnimation;
  final AudioPlayer _lampAudioPlayer = AudioPlayer();

  double _chainPull = 0;
  static const double _chainTriggerDistance = 22;

  // Original Lamplight sequence: OFF, amber, cyan, pink, green, cool white.
  final List<Color> _lampColors = const [
    Color(0xFF26352B),
    Color(0xFFFFC46B),
    Color(0xFF18C9DE),
    Color(0xFFFF3D7F),
    Color(0xFF1FCF6A),
    Color(0xFFC8D4FF),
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

    _chainReturnAnimation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );

    _dustAnimation = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 9),
    )..repeat();

    _loadRememberedAccount();
  }

  @override
  void dispose() {
    _lampAnimation.dispose();
    _chainReturnAnimation.dispose();
    _dustAnimation.dispose();
    _email.dispose();
    _password.dispose();
    _confirmPassword.dispose();
    unawaited(_lampAudioPlayer.dispose());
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


  Uint8List _createLampSound(bool turningOn) {
    const sampleRate = 22050;
    final duration = turningOn ? 0.40 : 0.06;
    final sampleCount = (sampleRate * duration).round();
    final data = ByteData(44 + sampleCount * 2);

    void writeText(int offset, String value) {
      for (var i = 0; i < value.length; i++) {
        data.setUint8(offset + i, value.codeUnitAt(i));
      }
    }

    writeText(0, 'RIFF');
    data.setUint32(4, 36 + sampleCount * 2, Endian.little);
    writeText(8, 'WAVE');
    writeText(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 1, Endian.little);
    data.setUint32(24, sampleRate, Endian.little);
    data.setUint32(28, sampleRate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    writeText(36, 'data');
    data.setUint32(40, sampleCount * 2, Endian.little);

    for (var i = 0; i < sampleCount; i++) {
      final t = i / sampleRate;

      // Short electrical click with a descending frequency.
      final clickDuration = 0.05;
      var click = 0.0;
      if (t < clickDuration) {
        final progress = t / clickDuration;
        final frequency = 1400 * math.pow(380 / 1400, progress);
        final envelope = math.exp(-progress * 7);
        click = math.sin(2 * math.pi * frequency * t) *
            envelope * 0.22;
      }

      // Quiet 120 Hz hum, only when switching the lamp on.
      var hum = 0.0;
      if (turningOn && t >= 0.05 && t < 0.38) {
        final progress = (t - 0.05) / 0.33;
        final envelope = progress < 0.25
            ? progress / 0.25
            : math.exp(-(progress - 0.25) * 5);
        hum = math.sin(2 * math.pi * 120 * (t - 0.05)) *
            envelope * 0.045;
      }

      final sample = ((click + hum).clamp(-1.0, 1.0) * 32767).round();
      data.setInt16(44 + i * 2, sample, Endian.little);
    }

    return data.buffer.asUint8List();
  }

  Future<void> _playLampSound(bool turningOn) async {
    try {
      await _lampAudioPlayer.play(
        BytesSource(_createLampSound(turningOn)),
      );
    } catch (_) {
      // Sound must never interrupt the authentication experience.
    }
  }

  void _cycleLamp() {
    final nextIndex = (_lampIndex + 1) % _lampColors.length;
    setState(() {
      _lampIndex = nextIndex;
    });
    unawaited(_playLampSound(nextIndex != 0));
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
              _lampColor.withValues(alpha: _lampIndex == 0 ? 0.015 : 0.12),
              _background,
            ],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= 760;
              final lampOff = _lampIndex == 0;

              final loginPanel = AnimatedOpacity(
                opacity: lampOff ? 0 : 1,
                duration: const Duration(milliseconds: 600),
                curve: Curves.easeInOut,
                child: AnimatedSlide(
                  offset: lampOff ? const Offset(0, 0.06) : Offset.zero,
                  duration: const Duration(milliseconds: 600),
                  curve: Curves.easeOutCubic,
                  child: AnimatedScale(
                    scale: lampOff ? 0.96 : 1,
                    duration: const Duration(milliseconds: 600),
                    curve: Curves.easeOutCubic,
                    child: IgnorePointer(
                      ignoring: lampOff,
                      child: _buildLoginPanel(),
                    ),
                  ),
                ),
              );

              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: isWide ? 1000 : 420,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildBrand(),
                        SizedBox(height: isWide ? 30 : 8),
                        if (isWide)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 300,
                                child: Center(child: _buildLamp()),
                              ),
                              const SizedBox(width: 36),
                              Expanded(child: loginPanel),
                            ],
                          )
                        else ...[
                          _buildLamp(),
                          const SizedBox(height: 12),
                          loginPanel,
                        ],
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
              );
            },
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
    return SizedBox(
      width: 220,
      height: 330,
      child: AnimatedBuilder(
        animation: Listenable.merge([
          _lampAnimation,
          _chainReturnAnimation,
          _dustAnimation,
        ]),
        builder: (context, child) {
          final glow = 0.65 + (_lampAnimation.value * 0.35);
          final returnProgress =
              Curves.elasticOut.transform(_chainReturnAnimation.value);
          final visiblePull = _chainPull * (1 - returnProgress);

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
                        alpha: glow * (_lampIndex == 0 ? 0.015 : 0.19),
                      ),
                      blurRadius: 65,
                      spreadRadius: 15,
                    ),
                  ],
                ),
              ),
              CustomPaint(
                size: const Size(190, 292),
                painter: _LampPainter(
                  light: _lampColor,
                  glow: glow,
                  isOff: _lampIndex == 0,
                  chainPull: visiblePull,
                ),
              ),
              CustomPaint(
                size: const Size(190, 292),
                painter: _DustPainter(
                  light: _lampColor,
                  progress: _dustAnimation.value,
                  isOff: _lampIndex == 0,
                ),
              ),

              // Covers the visible chain and knob, allowing a genuine
              // downward pull rather than requiring a precise tap.
              Positioned(
                left: 98,
                top: 104,
                width: 64,
                height: 120,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _cycleLamp,
                  onVerticalDragStart: (_) {
                    _chainReturnAnimation.stop();
                    setState(() {
                      _chainPull = 0;
                    });
                  },
                  onVerticalDragUpdate: (details) {
                    setState(() {
                      _chainPull = (_chainPull + details.delta.dy)
                          .clamp(0.0, 48.0)
                          .toDouble();
                    });
                  },
                  onVerticalDragEnd: (_) {
                    final pulled = _chainPull >= _chainTriggerDistance;

                    if (pulled) {
                      _cycleLamp();
                    }

                    _chainReturnAnimation.forward(from: 0);
                  },
                  child: const SizedBox.expand(),
                ),
              ),

              Positioned(
                bottom: 1,
                child: Text(
                  'PULL THE CHAIN TO CHANGE THE LIGHT',
                  style: TextStyle(
                    color: _muted.withValues(alpha: 0.8),
                    fontSize: 8,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildLoginPanel() {
    return Container(
      padding: const EdgeInsets.all(16),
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
            const SizedBox(height: 14),
            Text(
              _registering ? 'Create your account' : 'Sign in to TIVA AI',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Your space. Your conversations. Your AI.',
              style: TextStyle(color: _muted, fontSize: 12),
            ),
            const SizedBox(height: 14),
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
            const SizedBox(height: 10),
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
              const SizedBox(height: 10),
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
              const SizedBox(height: 10),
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
            const SizedBox(height: 14),
            SizedBox(
              height: 46,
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
            const SizedBox(height: 14),
            _buildDivider(),
            const SizedBox(height: 12),
            _buildSocialButtons(),
            const SizedBox(height: 13),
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
          padding: const EdgeInsets.symmetric(vertical: 9),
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


class _DustPainter extends CustomPainter {
  const _DustPainter({
    required this.light,
    required this.progress,
    required this.isOff,
  });

  final Color light;
  final double progress;
  final bool isOff;

  @override
  void paint(Canvas canvas, Size size) {
    if (isOff) return;

    canvas.save();
    canvas.scale(size.width / 190);

    for (int i = 0; i < 46; i++) {
      final seed = (i * 37) % 101 / 101.0;
      final phase = (i * 61 % 97) / 97.0;

      final travel = (progress + phase) % 1.0;
      final y = 96.0 + seed * 48.0 - travel * 5.0;

      final beamWidth = 40.0 + ((y - 91.0) / 57.0) * 70.0;
      final centerX = 96.0;
      final x = centerX +
          (seed - 0.5) * beamWidth +
          math.sin((progress * 2 + phase) * math.pi * 2) * 2.5;

      final shimmer = 0.25 + 0.65 *
          (0.5 + 0.5 *
              math.sin((progress + phase) * math.pi * 2));

      final radius = 0.45 + (i % 4) * 0.28;

      canvas.drawCircle(
        Offset(x, y),
        radius,
        Paint()
          ..color = light.withValues(alpha: shimmer * 0.72)
          ..maskFilter = MaskFilter.blur(
            BlurStyle.normal,
            radius * 1.4,
          ),
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DustPainter oldDelegate) {
    return oldDelegate.light != light ||
        oldDelegate.progress != progress ||
        oldDelegate.isOff != isOff;
  }
}


class _LampPainter extends CustomPainter {
  const _LampPainter({
    required this.light,
    required this.glow,
    required this.isOff,
    required this.chainPull,
  });

  final Color light;
  final double glow;
  final bool isOff;
  final double chainPull;

  static const Color _metalDark = Color(0xFF202722);
  static const Color _metalMid = Color(0xFF59635D);
  static const Color _gold = Color(0xFFC69A55);
  static const Color _goldLight = Color(0xFFE4C17F);

  @override
  void paint(Canvas canvas, Size size) {
    const scale = 190.0 / 260.0;
    final pull = chainPull / scale;

    canvas.save();
    canvas.scale(scale);

    // Light cone behind the lamp.
    if (!isOff) {
      final beam = Path()
        ..moveTo(112, 138)
        ..lineTo(226, 118)
        ..lineTo(380, 420)
        ..lineTo(70, 420)
        ..close();

      canvas.drawPath(
        beam,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              light.withValues(alpha: 0.13 * glow),
              light.withValues(alpha: 0.045 * glow),
              light.withValues(alpha: 0.008),
            ],
          ).createShader(const Rect.fromLTWH(55, 120, 330, 300)),
      );
    }

    // Ground shadow.
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(100, 378),
        width: 132,
        height: 22,
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.45),
    );

    // Heavy circular base.
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(100, 369),
        width: 116,
        height: 20,
      ),
      Paint()
        ..shader = const LinearGradient(
          colors: [
            Color(0xFF89928B),
            Color(0xFF343C36),
            Color(0xFF171D19),
          ],
        ).createShader(const Rect.fromLTWH(42, 358, 116, 22)),
    );

    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(100, 366),
        width: 116,
        height: 18,
      ),
      Paint()..color = const Color(0xFF68736B),
    );

    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(100, 364),
        width: 104,
        height: 13,
      ),
      Paint()
        ..shader = const LinearGradient(
          colors: [
            Color(0xFF9AA39A),
            Color(0xFF48534A),
            Color(0xFF222A24),
          ],
        ).createShader(const Rect.fromLTWH(48, 357, 104, 14)),
    );

    // Main articulated arms.
    final armShadow = Paint()
      ..color = _metalDark
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round;

    final armHighlight = Paint()
      ..color = _metalMid
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(
      const Offset(100, 358),
      const Offset(60, 244),
      armShadow,
    );

    canvas.drawLine(
      const Offset(60, 244),
      const Offset(118, 140),
      armShadow,
    );

    canvas.drawLine(
      const Offset(100, 358),
      const Offset(60, 244),
      armHighlight,
    );

    canvas.drawLine(
      const Offset(60, 244),
      const Offset(118, 140),
      armHighlight,
    );

    // Metal highlights on the arms.
    final fineHighlight = Paint()
      ..color = const Color(0xFFB1BAB1).withValues(alpha: 0.45)
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(
      const Offset(97, 350),
      const Offset(61, 247),
      fineHighlight,
    );

    canvas.drawLine(
      const Offset(62, 239),
      const Offset(116, 143),
      fineHighlight,
    );

    // Gold articulated joints.
    for (final point in const [
      Offset(100, 358),
      Offset(60, 244),
      Offset(118, 140),
    ]) {
      canvas.drawCircle(
        point,
        10,
        Paint()..color = const Color(0xFF171D19),
      );

      canvas.drawCircle(
        point,
        8,
        Paint()
          ..shader = const RadialGradient(
            colors: [
              _goldLight,
              _gold,
              Color(0xFF76502B),
            ],
          ).createShader(
            Rect.fromCircle(center: point, radius: 8),
          ),
      );

      canvas.drawCircle(
        point,
        3,
        Paint()..color = const Color(0xFF33291D),
      );
    }

    // Shade: rotated around its upper mounting point.
    canvas.save();
    canvas.translate(160, 110);
    canvas.rotate(10 * math.pi / 180);
    canvas.translate(-160, -110);

    final shade = Path()
      ..moveTo(96, 124)
      ..cubicTo(96, 62, 122, 36, 160, 36)
      ..cubicTo(198, 36, 224, 62, 224, 124)
      ..close();

    canvas.drawPath(
      shade,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF89948A),
            Color(0xFF48544B),
            Color(0xFF202A23),
          ],
        ).createShader(const Rect.fromLTWH(96, 36, 128, 88)),
    );

    // Interior of the shade.
    final interior = Path()
      ..moveTo(105, 119)
      ..quadraticBezierTo(160, 107, 215, 119)
      ..lineTo(204, 125)
      ..quadraticBezierTo(160, 117, 116, 125)
      ..close();

    canvas.drawPath(
      interior,
      Paint()
        ..color = isOff
            ? const Color(0xFF111914)
            : light.withValues(alpha: 0.65 * glow),
    );

    // Gold edge around the shade.
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(160, 124),
        width: 128,
        height: 26,
      ),
      Paint()
        ..color = _gold
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );

    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(160, 123),
        width: 125,
        height: 23,
      ),
      Paint()
        ..color = _goldLight.withValues(alpha: 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );

    // Bulb and its illumination.
    if (!isOff) {
      canvas.drawCircle(
        const Offset(160, 116),
        24,
        Paint()
          ..color = light.withValues(alpha: 0.5 * glow)
          ..maskFilter = MaskFilter.blur(
            BlurStyle.normal,
            17 * glow,
          ),
      );
    }

    canvas.drawCircle(
      const Offset(160, 116),
      10,
      Paint()
        ..color = isOff
            ? const Color(0xFF667168)
            : light.withValues(alpha: 0.95),
    );

    canvas.drawCircle(
      const Offset(157, 113),
      3,
      Paint()..color = Colors.white.withValues(
        alpha: isOff ? 0.12 : 0.75,
      ),
    );

    canvas.restore();

    // Chain and pull knob.
    final chainStart = const Offset(156, 128);
    final chainEnd = Offset(156, 226 + pull);

    final chainPaint = Paint()
      ..color = _goldLight
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;

    // Small separated chain links.
    final chainLength = chainEnd.dy - chainStart.dy;
    for (double y = 0; y < chainLength; y += 9) {
      final progress = y / chainLength;
      final nextY = math.min(y + 5, chainLength).toDouble();
      canvas.drawLine(
        Offset(
          chainStart.dx + math.sin(progress * 12) * 1.2,
          chainStart.dy + y,
        ),
        Offset(
          chainStart.dx + math.sin((nextY / chainLength) * 12) * 1.2,
          chainStart.dy + nextY,
        ),
        chainPaint,
      );
    }

    final knob = Offset(156, 232 + pull);

    canvas.drawOval(
      Rect.fromCenter(
        center: knob,
        width: 12,
        height: 18,
      ),
      Paint()
        ..shader = const LinearGradient(
          colors: [
            _goldLight,
            _gold,
            Color(0xFF80572F),
          ],
        ).createShader(
          Rect.fromCenter(center: knob, width: 12, height: 18),
        ),
    );

    canvas.drawOval(
      Rect.fromCenter(
        center: knob.translate(-2, -3),
        width: 3,
        height: 7,
      ),
      Paint()..color = Colors.white.withValues(alpha: 0.35),
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LampPainter oldDelegate) {
    return oldDelegate.light != light ||
        oldDelegate.glow != glow ||
        oldDelegate.isOff != isOff ||
        oldDelegate.chainPull != chainPull;
  }
}
