import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_web/web_only.dart' as google_web;

import '../services/property24_api.dart';

class GoogleWebSignInButton extends StatefulWidget {
  const GoogleWebSignInButton({
    required this.onCredential,
    this.isRegistration = false,
    super.key,
  });

  final ValueChanged<String> onCredential;
  final bool isRegistration;

  @override
  State<GoogleWebSignInButton> createState() => _GoogleWebSignInButtonState();
}

class _GoogleWebSignInButtonState extends State<GoogleWebSignInButton> {
  StreamSubscription<GoogleSignInAuthenticationEvent>? _subscription;
  String? _error;
  bool _initialized = false;
  bool _timedOut = false;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    if (mounted) {
      setState(() {
        _error = null;
        _initialized = false;
        _timedOut = false;
      });
    }
    try {
      await _subscription?.cancel();
      _subscription = null;
      await Property24Api().initializeGoogleSignIn().timeout(
        const Duration(seconds: 8),
        onTimeout: () => throw TimeoutException(
          'Google sign-in configuration took too long',
        ),
      );
      _subscription = GoogleSignIn.instance.authenticationEvents.listen(
        (event) {
          if (event case GoogleSignInAuthenticationEventSignIn(:final user)) {
            final idToken = user.authentication.idToken;
            if (idToken != null && idToken.isNotEmpty) {
              widget.onCredential(idToken);
            }
          }
        },
        onError: (Object exception) {
          if (mounted) {
            setState(() => _error = googleSignInError(exception));
          }
        },
      );
      if (mounted) setState(() => _initialized = true);
    } catch (exception) {
      if (mounted) {
        setState(() {
          if (exception is TimeoutException) {
            _timedOut = true;
          } else {
            _error = googleSignInError(exception);
          }
        });
      }
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_timedOut) {
      return SizedBox(
        height: 48,
        child: Center(
          child: TextButton.icon(
            onPressed: _initialize,
            icon: const Icon(Icons.refresh),
            label: const Text('Google sign-in is taking longer — retry'),
          ),
        ),
      );
    }
    if (_error != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_error!, textAlign: TextAlign.center),
          TextButton.icon(
            onPressed: _initialize,
            icon: const Icon(Icons.refresh),
            label: const Text('Retry Google sign-in'),
          ),
        ],
      );
    }
    if (!_initialized) {
      return const SizedBox(
        height: 48,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 320.0;
        final buttonWidth = availableWidth / 2;
        return Center(
          child: SizedBox(
            height: 48,
            width: buttonWidth,
            child: google_web.renderButton(
              configuration: google_web.GSIButtonConfiguration(
                theme: google_web.GSIButtonTheme.outline,
                size: google_web.GSIButtonSize.large,
                shape: google_web.GSIButtonShape.rectangular,
                logoAlignment: google_web.GSIButtonLogoAlignment.left,
                text: widget.isRegistration
                    ? google_web.GSIButtonText.signupWith
                    : google_web.GSIButtonText.continueWith,
                minimumWidth: buttonWidth,
              ),
            ),
          ),
        );
      },
    );
  }
}
