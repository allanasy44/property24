import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../models/rental_models.dart';
import '../routes/app_routes.dart';
import '../services/property24_api.dart';
import '../state/property24_state.dart';
import '../theme/app_theme.dart';
import '../widgets/inprop_brand.dart';
import 'auth_screen.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  bool _homeRedirectScheduled = false;
  bool _introFinished = false;

  void _redirectSignedInUser() {
    if (_homeRedirectScheduled) return;
    _homeRedirectScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = context.read<Property24State>();
      if (state.signedIn) {
        final user = state.user;
        final needsEmailVerification =
            user != null &&
            user.role != AccountRole.admin &&
            !user.emailVerified;
        context.go(
          needsEmailVerification
              ? AppRoutes.emailVerificationScreen
              : AppRoutes.homeScreen,
        );
      } else {
        _homeRedirectScheduled = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<Property24State>();
    if (state.signedIn) {
      _redirectSignedInUser();
      return const _SessionGateView();
    }

    if (!_introFinished) {
      return _BrandLaunchScreen(
        onFinished: () {
          if (mounted) {
            setState(() {
              _introFinished = true;
            });
          }
        },
      );
    }
    if (state.loading) return const _SessionGateView();
    return const AuthScreen(role: AccountRole.tenant);
  }
}

class GettingStartedScreen extends StatefulWidget {
  const GettingStartedScreen({super.key});

  @override
  State<GettingStartedScreen> createState() => _GettingStartedScreenState();
}

class _GettingStartedScreenState extends State<GettingStartedScreen> {
  bool _submitting = false;

  Future<void> _continue(String intent) async {
    if (_submitting) return;
    setState(() => _submitting = true);
    final state = context.read<Property24State>();
    try {
      if (intent == 'list-property' && !state.canManageListings) {
        await state.enablePropertyListings();
      }
      if (!mounted) return;
      final user = state.user;
      context.go(
        user != null && user.role != AccountRole.admin && !user.emailVerified
            ? AppRoutes.emailVerificationScreen
            : AppRoutes.homeScreen,
      );
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      _GettingStartedView(submitting: _submitting, onIntentSelected: _continue);
}

class _BrandLaunchScreen extends StatefulWidget {
  const _BrandLaunchScreen({required this.onFinished});

  final VoidCallback onFinished;

  @override
  State<_BrandLaunchScreen> createState() => _BrandLaunchScreenState();
}

class _BrandLaunchScreenState extends State<_BrandLaunchScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _logoOpacity;
  late final Animation<double> _logoScale;

  @override
  void initState() {
    super.initState();
    _controller =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 1500),
        )..addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            widget.onFinished();
          }
        });

    _logoOpacity = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0, 0.14, curve: Curves.easeOutCubic),
    );
    _logoScale = Tween<double>(begin: 0.78, end: 1).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0, 0.2, curve: Curves.easeOutCubic),
      ),
    );
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: ColoredBox(
        color: AppTheme.bg,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: _CenteredLaunchLogo(
              opacity: _logoOpacity,
              scale: _logoScale,
            ),
          ),
        ),
      ),
    );
  }
}

class _CenteredLaunchLogo extends StatelessWidget {
  const _CenteredLaunchLogo({required this.opacity, required this.scale});

  final Animation<double> opacity;
  final Animation<double> scale;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const logoAspectRatio = 1360 / 420;
        final widthLimitedHeight = constraints.maxWidth / logoAspectRatio;
        final heightLimitedSize = constraints.maxHeight;
        final logoHeight =
            (heightLimitedSize < widthLimitedHeight
                    ? heightLimitedSize
                    : widthLimitedHeight)
                .clamp(0.0, 180.0);
        return FadeTransition(
          opacity: opacity,
          child: ScaleTransition(
            scale: scale,
            child: InPropBrand(size: logoHeight),
          ),
        );
      },
    );
  }
}

class _GettingStartedView extends StatefulWidget {
  final Future<void> Function(String) onIntentSelected;
  final bool submitting;

  const _GettingStartedView({
    required this.onIntentSelected,
    required this.submitting,
  });

  @override
  State<_GettingStartedView> createState() => _GettingStartedViewState();
}

class _GettingStartedViewState extends State<_GettingStartedView>
    with SingleTickerProviderStateMixin {
  String _selectedIntent = 'explore';

  late AnimationController _animController;
  late Animation<double> _fadeAnim;
  late Animation<Offset> _slideAnim;

  @override
  void initState() {
    super.initState();

    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );

    _fadeAnim = CurvedAnimation(parent: _animController, curve: Curves.easeOut);

    _slideAnim = Tween<Offset>(begin: const Offset(0, 0.1), end: Offset.zero)
        .animate(
          CurvedAnimation(parent: _animController, curve: Curves.easeOutCubic),
        );

    _animController.forward();
  }

  @override
  void dispose() {
    _animController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: FadeTransition(
                opacity: _fadeAnim,
                child: SlideTransition(
                  position: _slideAnim,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 32, 20, 20),
                    children: [
                      Text(
                        'What would you like to do first?',
                        style: TextStyle(
                          fontFamily: 'Bricolage Grotesque',
                          color: AppTheme.textPrimary,
                          fontSize: 24,
                          height: 1.15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Pick a starting point. You can explore everything later.',
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 14,
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(height: 14),
                      _IntentCard(
                        title: 'Find a place, stay, service or job',
                        subtitle: 'Explore everything on offer',
                        icon: CupertinoIcons.search,
                        isSelected: _selectedIntent == 'explore',
                        onTap: () =>
                            setState(() => _selectedIntent = 'explore'),
                      ),
                      _IntentCard(
                        title: 'List a property, stay or venue',
                        subtitle: 'Reach people looking for it',
                        icon: CupertinoIcons.building_2_fill,
                        isSelected: _selectedIntent == 'list-property',
                        onTap: () =>
                            setState(() => _selectedIntent = 'list-property'),
                      ),
                      _IntentCard(
                        title: 'Offer a service or post a job',
                        subtitle: 'Share what you offer',
                        icon: CupertinoIcons.briefcase,
                        isSelected: _selectedIntent == 'offer-service',
                        onTap: () =>
                            setState(() => _selectedIntent = 'offer-service'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: widget.submitting
                            ? null
                            : () => widget.onIntentSelected(_selectedIntent),
                        child: widget.submitting
                            ? const CupertinoActivityIndicator(
                                color: Colors.white,
                              )
                            : const Text('Continue'),
                      ),
                    ),
                    TextButton(
                      onPressed: widget.submitting
                          ? null
                          : () => widget.onIntentSelected('explore'),
                      child: const Text('Skip for now'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IntentCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final bool isSelected;
  final VoidCallback onTap;

  const _IntentCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppTheme.bgCard,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: isSelected ? AppTheme.accent : AppTheme.border,
              width: isSelected ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: const Color(0xffdce6ff),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, color: AppTheme.accent, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (isSelected)
                const Icon(
                  CupertinoIcons.checkmark,
                  color: AppTheme.accent,
                  size: 20,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SessionGateView extends StatelessWidget {
  const _SessionGateView();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: const SafeArea(child: Center(child: InPropBrand())),
    );
  }
}
