import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../models/rental_models.dart';
import '../routes/app_routes.dart';
import '../services/property24_api.dart';
import '../state/property24_state.dart';
import '../theme/app_theme.dart';
import '../widgets/notification_button.dart';
import '../widgets/property_card.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  Widget build(BuildContext context) {
    final state = context.watch<Property24State>();
    final name = state.user?.name.trim().split(RegExp(r'\s+')).first ?? '';
    final profilePicture = state.user?.profilePicture ?? '';
    final properties = state.snapshot.properties
        .where((property) {
          if (property.owner?.id == state.user?.id ||
              property.agent?.id == state.user?.id) {
            return false;
          }
          return true;
        })
        .take(4)
        .toList();
    final services = state.snapshot.services
        .where(
          (service) =>
              service.status == 'active' && service.owner.id != state.user?.id,
        )
        .take(2)
        .toList(growable: false);
    final jobs = state.snapshot.jobs
        .where(
          (job) => job.status == 'active' && job.owner.id != state.user?.id,
        )
        .take(2)
        .toList(growable: false);

    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          onRefresh: state.refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 112),
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 22,
                    backgroundColor: const Color(0xff12285c),
                    foregroundColor: const Color(0xff9db8ff),
                    backgroundImage: profilePicture.isNotEmpty
                        ? NetworkImage(profilePicture)
                        : null,
                    child: profilePicture.isEmpty
                        ? Text(
                            name.isEmpty ? 'P' : name[0].toUpperCase(),
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          )
                        : null,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          greetingForTime(),
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w400,
                            letterSpacing: 0.2,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          name.isEmpty ? 'Welcome home' : name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'Bricolage Grotesque',
                            color: AppTheme.textPrimary,
                            fontSize: 18,
                            height: 1.1,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.6,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  NotificationButton(state: state),
                ],
              ),
              const SizedBox(height: 14),
              _HomeSearch(onOpen: () => _openExplore(context, 'properties')),
              const SizedBox(height: 14),
              Row(
                children: [
                  for (var index = 0; index < _homeActions.length; index++)
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: index == _homeActions.length - 1 ? 0 : 8,
                        ),
                        child: _ActionTile(
                          action: _homeActions[index],
                          onTap: () =>
                              _openExplore(context, _homeActions[index].market),
                        ),
                      ),
                    ),
                ],
              ),
              if (state.user != null &&
                  !state.user!.identityDocumentsSubmitted) ...[
                const SizedBox(height: 14),
                _VerifyIdentityCard(
                  onTap: () => context.go(AppRoutes.profileScreen),
                ),
              ],
              const SizedBox(height: 16),
              const _TrustHighlights(),
              const SizedBox(height: 28),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Recommended for you',
                      style: TextStyle(
                        fontFamily: 'Bricolage Grotesque',
                        color: AppTheme.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _openExplore(context, 'properties'),
                    child: const Text('See all'),
                  ),
                ],
              ),
              if (state.loading &&
                  properties.isEmpty &&
                  services.isEmpty &&
                  jobs.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(
                    child: CircularProgressIndicator(color: AppTheme.accent),
                  ),
                )
              else if (properties.isEmpty && services.isEmpty && jobs.isEmpty)
                _EmptyRecommendations(
                  onExplore: () => _openExplore(context, 'properties'),
                )
              else
                for (final property in properties)
                  PropertyCard(
                    property: property,
                    saved: state.savedPropertyIds.contains(property.id),
                    onTap: () => context.pushNamed(
                      AppRoutes.propertyDetailName,
                      extra: property,
                    ),
                    onSave: () async {
                      try {
                        await context.read<Property24State>().toggleSaved(
                          property,
                        );
                      } catch (exception) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(userFacingError(exception))),
                          );
                        }
                      }
                    },
                  ),
              for (final service in services)
                _MarketplaceRecommendationCard(
                  title: service.title,
                  category: service.category,
                  location: service.location,
                  price: service.price.isEmpty
                      ? 'Contact for pricing'
                      : service.price,
                  icon: CupertinoIcons.wrench,
                  onTap: () =>
                      _openExplore(context, 'services', query: service.title),
                ),
              for (final job in jobs)
                _MarketplaceRecommendationCard(
                  title: job.title,
                  category: job.category,
                  location: job.location,
                  price: job.compensation.isEmpty
                      ? job.employmentType.replaceAll('_', ' ')
                      : job.compensation,
                  icon: CupertinoIcons.briefcase,
                  onTap: () => _openExplore(context, 'jobs', query: job.title),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _openExplore(BuildContext context, String market, {String? query}) {
    context.go(
      Uri(
        path: AppRoutes.exploreScreen,
        queryParameters: {
          'market': market,
          if (query?.trim().isNotEmpty == true) 'q': query!.trim(),
        },
      ).toString(),
    );
  }
}

class _HomeSearch extends StatelessWidget {
  const _HomeSearch({required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.bgCard,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        onTap: onOpen,
        borderRadius: BorderRadius.circular(22),
        child: Container(
          height: 58,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: AppTheme.border.withValues(alpha: 0.5)),
            boxShadow: [
              BoxShadow(
                color: const Color(0xff0b1020).withValues(alpha: 0.08),
                blurRadius: 22,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          padding: const EdgeInsets.symmetric(horizontal: 9),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xffdce6ff),
                  borderRadius: BorderRadius.circular(15),
                ),
                alignment: Alignment.center,
                child: const Icon(
                  CupertinoIcons.search,
                  color: Color(0xff1e4fd8),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Search homes, stays, jobs',
                  style: TextStyle(
                    color: AppTheme.textMuted,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xff12285c),
                  borderRadius: BorderRadius.circular(15),
                ),
                alignment: Alignment.center,
                child: const Icon(
                  CupertinoIcons.slider_horizontal_3,
                  color: Colors.white,
                  size: 18,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MarketplaceRecommendationCard extends StatelessWidget {
  const _MarketplaceRecommendationCard({
    required this.title,
    required this.category,
    required this.location,
    required this.price,
    required this.icon,
    required this.onTap,
  });

  final String title;
  final String category;
  final String location;
  final String price;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 14),
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: 142,
              width: double.infinity,
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color(0xff12285c),
                    Color(0xff3b82f6),
                    Color(0xffbfdbfe),
                  ],
                ),
              ),
              child: Stack(
                children: [
                  Positioned(
                    right: -16,
                    bottom: -42,
                    child: Icon(
                      icon,
                      size: 150,
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                  Center(child: Icon(icon, size: 48, color: Colors.white)),
                  Positioned(
                    left: 12,
                    bottom: 12,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: Text(
                          category,
                          style: const TextStyle(
                            color: Color(0xff1e4fd8),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    location,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    price,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeAction {
  const _HomeAction({
    required this.label,
    required this.icon,
    required this.market,
  });

  final String label;
  final IconData icon;
  final String market;
}

const _homeActions = [
  _HomeAction(
    label: 'Homes',
    icon: CupertinoIcons.building_2_fill,
    market: 'properties',
  ),
  _HomeAction(
    label: 'Stays',
    icon: CupertinoIcons.bed_double_fill,
    market: 'stays',
  ),
  _HomeAction(label: 'Venues', icon: CupertinoIcons.star, market: 'venues'),
  _HomeAction(
    label: 'Services',
    icon: CupertinoIcons.pencil,
    market: 'services',
  ),
  _HomeAction(label: 'Jobs', icon: CupertinoIcons.briefcase, market: 'jobs'),
];

class _VerifyIdentityCard extends StatelessWidget {
  const _VerifyIdentityCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xff12285c),
      borderRadius: BorderRadius.circular(26),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(26),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xff0b1b47), Color(0xff1e4fd8)],
            ),
            borderRadius: BorderRadius.circular(26),
            boxShadow: [
              BoxShadow(
                color: const Color(0xff1e4fd8).withValues(alpha: 0.24),
                blurRadius: 28,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: const Text(
                  'TAKES 2 MINUTES',
                  style: TextStyle(
                    color: Color(0xff1e4fd8),
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Verify your ID',
                style: TextStyle(
                  fontFamily: 'Bricolage Grotesque',
                  color: Colors.white,
                  fontSize: 24,
                  height: 1.05,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Required before you can list homes, venues and jobs.',
                style: TextStyle(color: Color(0xffcfdbff), fontSize: 12),
              ),
              const SizedBox(height: 14),
              const Row(
                children: [
                  Expanded(child: _ProgressStamp(filled: true)),
                  SizedBox(width: 6),
                  Expanded(child: _ProgressStamp()),
                  SizedBox(width: 6),
                  Expanded(child: _ProgressStamp()),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProgressStamp extends StatelessWidget {
  const _ProgressStamp({this.filled = false});

  final bool filled;

  @override
  Widget build(BuildContext context) => Container(
    height: 6,
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: filled ? 1 : 0.25),
      borderRadius: BorderRadius.circular(99),
    ),
  );
}

class _TrustHighlights extends StatelessWidget {
  const _TrustHighlights();

  static const _items = [
    (CupertinoIcons.checkmark_shield, 'Verified hosts', 'ID checked'),
    (CupertinoIcons.lock, 'Private chat', 'Numbers hidden'),
    (CupertinoIcons.star, 'Trust score', 'On every listing'),
  ];

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
    decoration: BoxDecoration(
      color: AppTheme.bgCard.withValues(alpha: 0.82),
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: AppTheme.border),
    ),
    child: Row(
      children: [
        for (var index = 0; index < _items.length; index++) ...[
          if (index > 0)
            SizedBox(
              height: 48,
              child: VerticalDivider(width: 1, color: AppTheme.border),
            ),
          Expanded(
            child: Column(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  margin: const EdgeInsets.only(bottom: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xffdce6ff),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    _items[index].$1,
                    size: 18,
                    color: AppTheme.trustHigh,
                  ),
                ),
                Text(
                  _items[index].$2,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 11,
                    height: 1.15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _items[index].$3,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppTheme.textMuted, fontSize: 10),
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({required this.action, required this.onTap});

  final _HomeAction action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.bgCard,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(22),
        child: Container(
          height: 68,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppTheme.border),
          ),
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(action.icon, size: 22, color: AppTheme.accent),
              const SizedBox(height: 6),
              Text(
                action.label,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyRecommendations extends StatelessWidget {
  const _EmptyRecommendations({required this.onExplore});

  final VoidCallback onExplore;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.bgCard,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        children: [
          Icon(CupertinoIcons.house, color: AppTheme.textMuted, size: 30),
          const SizedBox(height: 8),
          Text(
            'New listings will show up here',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Explore available homes, stays, and venues.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: onExplore,
            child: const Text('Explore listings'),
          ),
        ],
      ),
    );
  }
}
