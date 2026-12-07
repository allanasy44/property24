import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../models/rental_models.dart';
import '../screens/admin_dashboard_screen.dart';
import '../screens/admin_support_screen.dart';
import '../screens/admin_users_screen.dart';
import '../screens/activity_screen.dart';
import '../screens/auth_screen.dart';
import '../screens/calls_screen.dart';
import '../screens/discover_screen.dart';
import '../screens/email_verification_screen.dart';
import '../screens/inbox_screen.dart';
import '../screens/home_screen.dart';
import '../screens/listings_screen.dart';
import '../screens/marketplace_screen.dart';
import '../screens/profile_screen.dart';
import '../screens/property_detail_screen.dart';
import '../screens/splash_screen.dart';
import '../state/property24_state.dart';
import '../widgets/app_scaffold.dart';

class AppRoutes {
  const AppRoutes._();

  static const String initial = '/';
  static const String homeName = 'home';
  static const String exploreName = 'explore';
  static const String callsName = 'calls';
  static const String chatName = 'chat';
  static const String listingsName = 'listings';
  static const String marketplaceComposerName = 'marketplace-composer';
  static const String inboxName = 'inbox';
  static const String activityName = 'activity';
  static const String profileName = 'profile';
  static const String propertyDetailName = 'property-detail';
  static const String authName = 'auth';

  static const String homeScreen = '/home';
  static const String exploreScreen = '/explore';
  static const String callsScreen = '/calls';
  static const String chatScreen = '/chat';
  static const String listingsScreen = '/listings';
  static const String marketplaceComposerScreen = '/marketplace/create/:market';
  static const String inboxScreen = '/inbox';
  static const String activityScreen = '/activity';
  static const String profileScreen = '/profile';
  static const String propertyDetailScreen = '/property-detail';
  static const String authScreen = '/auth/:role';
  static const String supportLoginScreen = '/support/login';
  static const String emailVerificationScreen = '/verify-email';
  static const String gettingStartedScreen = '/getting-started';
}

final GoRouter appRouter = GoRouter(
  initialLocation: AppRoutes.initial,
  routes: [
    GoRoute(
      path: AppRoutes.initial,
      pageBuilder: (context, state) =>
          _fadePage(state, const OnboardingScreen()),
    ),
    GoRoute(
      path: AppRoutes.authScreen,
      name: AppRoutes.authName,
      pageBuilder: (context, state) {
        final intent = state.pathParameters['role'] ?? 'explore';
        final isLegacyRole = intent == 'tenant' || intent == 'landlord';
        final role = isLegacyRole
            ? accountRoleFromJson(intent)
            : AccountRole.tenant;
        return _fadePage(state, AuthScreen(role: role, initialIntent: intent));
      },
    ),
    GoRoute(
      path: AppRoutes.gettingStartedScreen,
      pageBuilder: (context, state) =>
          _fadePage(state, const GettingStartedScreen()),
    ),
    GoRoute(
      path: AppRoutes.supportLoginScreen,
      pageBuilder: (context, state) =>
          _fadePage(state, const AuthScreen(role: AccountRole.admin)),
    ),
    GoRoute(
      path: AppRoutes.emailVerificationScreen,
      pageBuilder: (context, state) =>
          _fadePage(state, const EmailVerificationScreen()),
    ),
    StatefulShellRoute.indexedStack(
      builder: (context, state, navigationShell) => _EmailVerificationGate(
        child: AppScaffold(navigationShell: navigationShell),
      ),
      branches: [
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: AppRoutes.homeScreen,
              name: AppRoutes.homeName,
              pageBuilder: (context, state) =>
                  _fadePage(state, const _DashboardBranchScreen()),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: AppRoutes.exploreScreen,
              name: AppRoutes.exploreName,
              pageBuilder: (context, state) => _fadePage(
                state,
                _ExploreBranchScreen(
                  initialMarket: state.uri.queryParameters['market'],
                  initialView: state.uri.queryParameters['view'] ?? 'browse',
                  initialQuery: state.uri.queryParameters['q'],
                  createRequestId: state.uri.queryParameters['create'],
                ),
              ),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: AppRoutes.chatScreen,
              name: AppRoutes.chatName,
              pageBuilder: (context, state) =>
                  _fadePage(state, const _SupportBranchScreen()),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: AppRoutes.profileScreen,
              name: AppRoutes.profileName,
              pageBuilder: (context, state) =>
                  _fadePage(state, const ProfileScreen()),
            ),
          ],
        ),
      ],
    ),
    GoRoute(
      path: AppRoutes.callsScreen,
      name: AppRoutes.callsName,
      pageBuilder: (context, state) =>
          _fadePage(state, const SavedHomesScreen()),
    ),
    GoRoute(
      path: AppRoutes.listingsScreen,
      name: AppRoutes.listingsName,
      pageBuilder: (context, state) => _fadePage(
        state,
        _EmailVerificationGate(
          child: ListingsScreen(
            initialCategories: [
              state.uri.queryParameters['category'] ?? 'homes',
            ],
            initialPropertyType: state.uri.queryParameters['type'],
            openComposerOnOpen: state.uri.queryParameters['create'] != null,
          ),
        ),
      ),
    ),
    GoRoute(
      path: AppRoutes.marketplaceComposerScreen,
      name: AppRoutes.marketplaceComposerName,
      pageBuilder: (context, state) => _fadePage(
        state,
        _EmailVerificationGate(
          child: MarketplaceComposerPage(
            market: state.pathParameters['market'] ?? 'services',
          ),
        ),
      ),
    ),
    GoRoute(
      path: AppRoutes.activityScreen,
      name: AppRoutes.activityName,
      pageBuilder: (context, state) => _fadePage(state, const BookingsScreen()),
    ),
    GoRoute(
      path: AppRoutes.propertyDetailScreen,
      name: AppRoutes.propertyDetailName,
      pageBuilder: (context, state) {
        final property = state.extra is PropertyListing
            ? state.extra! as PropertyListing
            : null;
        return CustomTransitionPage<void>(
          key: state.pageKey,
          child: property == null
              ? const DiscoverScreen()
              : PropertyDetailScreen(property: property),
          transitionDuration: const Duration(milliseconds: 320),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            return SlideTransition(
              position:
                  Tween<Offset>(
                    begin: const Offset(0, 0.05),
                    end: Offset.zero,
                  ).animate(
                    CurvedAnimation(
                      parent: animation,
                      curve: Curves.easeOutCubic,
                    ),
                  ),
              child: FadeTransition(opacity: animation, child: child),
            );
          },
        );
      },
    ),
  ],
);

class _EmailVerificationGate extends StatelessWidget {
  const _EmailVerificationGate({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final user = context.watch<Property24State>().user;
    if (user != null && user.role != AccountRole.admin && !user.emailVerified) {
      return const EmailVerificationScreen();
    }
    return child;
  }
}

CustomTransitionPage<void> _fadePage(GoRouterState state, Widget child) {
  return CustomTransitionPage<void>(
    key: state.pageKey,
    child: child,
    transitionDuration: const Duration(milliseconds: 300),
    reverseTransitionDuration: const Duration(milliseconds: 260),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curvedAnimation = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curvedAnimation,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0.035, 0),
            end: Offset.zero,
          ).animate(curvedAnimation),
          child: child,
        ),
      );
    },
  );
}

class _DashboardBranchScreen extends StatelessWidget {
  const _DashboardBranchScreen();

  @override
  Widget build(BuildContext context) {
    return context.watch<Property24State>().user?.role == AccountRole.admin
        ? const AdminDashboardScreen()
        : const HomeScreen();
  }
}

class _ExploreBranchScreen extends StatelessWidget {
  const _ExploreBranchScreen({
    this.initialMarket,
    this.initialView = 'browse',
    this.initialQuery,
    this.createRequestId,
  });

  final String? initialMarket;
  final String initialView;
  final String? initialQuery;
  final String? createRequestId;

  @override
  Widget build(BuildContext context) {
    return context.watch<Property24State>().user?.role == AccountRole.admin
        ? const AdminUsersScreen()
        : DiscoverScreen(
            initialMarket: initialMarket,
            initialView: initialView,
            initialQuery: initialQuery,
            createRequestId: createRequestId,
          );
  }
}

class _SupportBranchScreen extends StatelessWidget {
  const _SupportBranchScreen();

  @override
  Widget build(BuildContext context) {
    return context.watch<Property24State>().user?.role == AccountRole.admin
        ? const AdminSupportScreen()
        : const InboxScreen();
  }
}
