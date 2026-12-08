import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:image_picker/image_picker.dart';

import '../models/rental_models.dart';
import '../routes/app_routes.dart';
import '../services/property24_api.dart';
import '../services/device_location.dart';
import '../state/property24_state.dart';
import '../theme/app_theme.dart';
import '../widgets/async_value_view.dart';
import '../widgets/market_navigation.dart';
import '../widgets/property_card.dart';
import 'marketplace_screen.dart';
import 'property_detail_screen.dart';

class ListingsScreen extends StatefulWidget {
  const ListingsScreen({
    this.initialCategories = const ['homes'],
    this.initialPropertyType,
    this.openComposerOnOpen = false,
    super.key,
  });

  final List<String> initialCategories;
  final String? initialPropertyType;
  final bool openComposerOnOpen;

  @override
  State<ListingsScreen> createState() => _ListingsScreenState();
}

class _ListingsScreenState extends State<ListingsScreen> {
  String _query = '';
  String _market = 'properties';
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _feedScrollController = ScrollController();
  bool _returnToOriginOnCancel = false;

  static Color get _searchFill => AppTheme.bgSurface;
  static Color get _textDark => AppTheme.textPrimary;
  static Color get _textMuted => AppTheme.textMuted;

  @override
  void initState() {
    super.initState();
    _feedScrollController.addListener(_onFeedScroll);
    if (widget.openComposerOnOpen) {
      _returnToOriginOnCancel = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openEditor(context);
      });
    }
  }

  void _onFeedScroll() {
    if (!_feedScrollController.hasClients ||
        _feedScrollController.position.extentAfter > 600) {
      return;
    }
    unawaited(context.read<Property24State>().loadMoreProperties());
  }

  @override
  void dispose() {
    _feedScrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _goBack() {
    if (context.canPop()) {
      context.pop();
      return;
    }
    context.go(AppRoutes.profileScreen);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<Property24State>();
    if (_market == 'services' || _market == 'jobs') {
      return MarketplaceScreen(
        key: ValueKey(_market),
        market: _market,
        initialView: 'mine',
        onSelectMarket: (market) => setState(() => _market = market),
      );
    }

    final hasSubmittedId = state.user?.identityDocumentsSubmitted ?? false;
    final accountListings = state.snapshot.properties.where(
      (property) =>
          property.owner?.id == state.user?.id ||
          property.agent?.id == state.user?.id,
    );
    final visibleListings = _market == 'properties'
        ? accountListings
        : accountListings.where(
            (property) => property.listingCategories.contains(_market),
          );
    final listings = visibleListings.where((property) {
      final haystack = [
        property.title,
        property.description,
        property.address,
        property.city,
        property.suburb,
        property.propertyType,
        ...property.listingCategories,
        ...property.roomTypes,
        ...property.listingAmenities,
        ...property.activities,
        ...property.venueFeatures,
        property.rentLabel,
        property.parking,
        property.waterAvailability,
        property.bedrooms.toString(),
        property.borehole ? 'borehole' : '',
        property.solarPower ? 'solar' : '',
      ].join(' ').toLowerCase();
      return _query.trim().isEmpty || haystack.contains(_query.toLowerCase());
    }).toList();

    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: LoadingOverlay(
        child: RefreshIndicator(
          onRefresh: state.refresh,
          child: CustomScrollView(
            controller: _feedScrollController,
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          IconButton(
                            tooltip: 'Back to profile',
                            onPressed: _goBack,
                            icon: const Icon(CupertinoIcons.chevron_left),
                            color: _textDark,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 40,
                              minHeight: 40,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'My listings',
                                  style: TextStyle(
                                    fontSize: 27,
                                    height: 1.15,
                                    color: _textDark,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.6,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      MarketNavigation(
                        selected: _market,
                        onSelected: (market) => setState(() {
                          _market = market;
                          _query = '';
                          _searchController.clear();
                        }),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Text(
                            '${visibleListings.length} ${visibleListings.length == 1 ? 'listing' : 'listings'}',
                            style: TextStyle(
                              fontSize: 13,
                              color: _textDark,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (_query.trim().isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Text(
                              '· ${listings.length} found',
                              style: TextStyle(
                                fontSize: 12,
                                color: _textMuted,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (visibleListings.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          height: 44,
                          decoration: BoxDecoration(
                            color: _searchFill,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: TextField(
                            controller: _searchController,
                            onChanged: (value) =>
                                setState(() => _query = value),
                            textInputAction: TextInputAction.search,
                            style: TextStyle(color: _textDark, fontSize: 13.5),
                            decoration: InputDecoration(
                              hintText: 'Search your listings',
                              hintStyle: TextStyle(
                                color: _textMuted,
                                fontSize: 13,
                              ),
                              prefixIcon: Icon(
                                CupertinoIcons.search,
                                color: _textMuted,
                                size: 20,
                              ),
                              suffixIcon: _query.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: 'Clear search',
                                      onPressed: () {
                                        _searchController.clear();
                                        setState(() => _query = '');
                                      },
                                      icon: Icon(
                                        CupertinoIcons.xmark_circle_fill,
                                        color: _textMuted,
                                        size: 18,
                                      ),
                                    ),
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 14,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                    ],
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: ErrorBanner()),
              if (!hasSubmittedId)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppTheme.bgCard,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: AppTheme.border),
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
                            child: const Icon(
                              CupertinoIcons.checkmark_shield,
                              color: AppTheme.accent,
                            ),
                          ),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Verify your ID to list',
                                  style: TextStyle(
                                    color: AppTheme.textPrimary,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  'Your existing listings stay visible while you verify.',
                                  style: TextStyle(
                                    color: AppTheme.textSecondary,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: () =>
                                context.go(AppRoutes.profileScreen),
                            child: const Text('Verify'),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else if (listings.isEmpty && visibleListings.isEmpty)
                const SliverFillRemaining(
                  child: EmptyState(
                    icon: CupertinoIcons.house,
                    title: 'No listings yet',
                    body:
                        'Create a sale or rental listing to start receiving enquiries.',
                  ),
                )
              else if (listings.isEmpty)
                const SliverFillRemaining(
                  child: EmptyState(
                    icon: CupertinoIcons.search,
                    title: 'No matching listings',
                    body: '',
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 120),
                  sliver: SliverList.builder(
                    itemCount: listings.length,
                    itemBuilder: (context, index) {
                      final property = listings[index];
                      return _LandlordListingTile(
                        property: property,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                PropertyDetailScreen(property: property),
                          ),
                        ),
                        onEdit: () => _openEditor(context, property),
                        onDelete: () => _delete(context, property),
                        onAvailabilityChange: (action) =>
                            _updateAvailability(context, property, action),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openEditor(
    BuildContext context, [
    PropertyListing? property,
  ]) async {
    if (!(context.read<Property24State>().user?.identityDocumentsSubmitted ??
        false)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Upload both sides of your ID before creating a property listing.',
          ),
        ),
      );
      context.go(AppRoutes.profileScreen);
      return;
    }
    final result = await Navigator.of(context).push<bool>(
      PageRouteBuilder<bool>(
        transitionDuration: const Duration(milliseconds: 300),
        reverseTransitionDuration: const Duration(milliseconds: 260),
        pageBuilder: (context, animation, secondaryAnimation) => PropertyEditor(
          property: property,
          initialCategories: widget.initialCategories,
          initialPropertyType: property == null
              ? widget.initialPropertyType
              : null,
        ),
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
                begin: const Offset(0.04, 0),
                end: Offset.zero,
              ).animate(curvedAnimation),
              child: child,
            ),
          );
        },
      ),
    );
    final returnToOriginOnCancel = _returnToOriginOnCancel;
    _returnToOriginOnCancel = false;
    if (returnToOriginOnCancel && result != true && context.mounted) {
      context.go(AppRoutes.exploreScreen);
    }
  }

  Future<void> _delete(BuildContext context, PropertyListing property) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: const Text('Delete listing?'),
        content: Text(property.title),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await context.read<Property24State>().deleteProperty(property.id);
  }

  Future<void> _updateAvailability(
    BuildContext context,
    PropertyListing property,
    String action,
  ) async {
    DateTime? availableFrom;
    if (action == 'available_from') {
      final today = DateTime.now();
      availableFrom = await showDatePicker(
        context: context,
        initialDate: today,
        firstDate: DateTime(today.year, today.month, today.day),
        lastDate: DateTime(2100),
      );
      if (availableFrom == null || !context.mounted) return;
    }
    try {
      await context.read<Property24State>().confirmPropertyAvailability(
        property,
        action: action,
        availableFrom: availableFrom,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              action == 'rented'
                  ? 'Listing marked as rented and removed from search.'
                  : 'Availability updated.',
            ),
          ),
        );
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(error))));
      }
    }
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final icon = switch (title) {
      'Listing purpose' => CupertinoIcons.tag,
      'Location' => CupertinoIcons.location,
      'Property details' => CupertinoIcons.house,
      'Land / stand details' => CupertinoIcons.square_stack_3d_up,
      'Features' => CupertinoIcons.slider_horizontal_3,
      'Photos & video' => CupertinoIcons.photo_on_rectangle,
      _ => CupertinoIcons.doc_text,
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      decoration: BoxDecoration(
        color: AppTheme.bgCard,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: AppTheme.accent),
              const SizedBox(width: 9),
              Text(
                title,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

class _PurposeChoice extends StatelessWidget {
  const _PurposeChoice({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? AppTheme.accent : AppTheme.bgSurface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected ? AppTheme.accent : AppTheme.border,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 17,
                  color: selected ? Colors.white : AppTheme.textMuted,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? Colors.white : AppTheme.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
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
}

class _LandlordListingTile extends StatelessWidget {
  const _LandlordListingTile({
    required this.property,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
    required this.onAvailabilityChange,
  });

  final PropertyListing property;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final ValueChanged<String> onAvailabilityChange;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isSale = property.listingIntent == 'sale';
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 14),
      color: AppTheme.bgCard,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: AppTheme.border),
      ),
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  property.photos.isEmpty
                      ? DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [AppTheme.bgSurface, AppTheme.borderMid],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                          ),
                          child: Icon(
                            CupertinoIcons.building_2_fill,
                            size: 46,
                            color: theme.colorScheme.secondary,
                          ),
                        )
                      : Image.network(
                          property.photos.first,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => DecoratedBox(
                            decoration: BoxDecoration(
                              color: AppTheme.bgSurface,
                            ),
                            child: Icon(
                              CupertinoIcons.building_2_fill,
                              size: 46,
                              color: theme.colorScheme.secondary,
                            ),
                          ),
                        ),
                  Positioned(
                    left: 12,
                    top: 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surface.withValues(
                          alpha: 0.94,
                        ),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        isSale ? 'For sale' : 'For rent',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurface,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 10,
                    top: 10,
                    child: Material(
                      color: theme.colorScheme.surface.withValues(alpha: 0.94),
                      shape: const CircleBorder(),
                      child: PopupMenuButton<String>(
                        tooltip: 'Listing actions',
                        onSelected: (value) =>
                            value == 'edit' ? onEdit() : onDelete(),
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'edit',
                            child: Text('Edit listing'),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Text('Delete listing'),
                          ),
                        ],
                        icon: Icon(
                          CupertinoIcons.ellipsis,
                          color: theme.colorScheme.onSurface,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 15, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          property.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        property.rentLabel,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: AppTheme.accent,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    property.heroLocation,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 14,
                    runSpacing: 6,
                    children: [
                      _ListingMetric(
                        icon: CupertinoIcons.eye,
                        value: '${property.listingViews} views',
                      ),
                      _ListingMetric(
                        icon: CupertinoIcons.person_2,
                        value: '${property.applicationsCount} applications',
                      ),
                      AvailabilityIndicator(
                        label: property.availabilityLabel,
                        state: property.availabilityState,
                      ),
                      AvailabilityActionMenu(onSelected: onAvailabilityChange),
                    ],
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

class _ListingMetric extends StatelessWidget {
  const _ListingMetric({required this.icon, required this.value});

  final IconData icon;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: AppTheme.textMuted),
        const SizedBox(width: 4),
        Text(value, style: Theme.of(context).textTheme.labelSmall),
      ],
    );
  }
}

class PropertyEditor extends StatefulWidget {
  const PropertyEditor({
    this.property,
    this.initialCategories = const ['homes'],
    this.initialPropertyType,
    super.key,
  });

  final PropertyListing? property;
  final List<String> initialCategories;
  final String? initialPropertyType;

  @override
  State<PropertyEditor> createState() => _PropertyEditorState();
}

class _PropertyEditorState extends State<PropertyEditor> {
  static const _defaultMapCenter = LatLng(-17.8252, 31.0335);
  static const _primary = AppTheme.accent;
  static Color get _searchFill => AppTheme.bgSurface;
  static Color get _textDark => AppTheme.textPrimary;
  static Color get _textMuted => AppTheme.textMuted;

  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _address;
  late final TextEditingController _city;
  late final TextEditingController _suburb;
  late final TextEditingController _latitude;
  late final TextEditingController _longitude;
  late final TextEditingController _rent;
  late final TextEditingController _deposit;
  late final TextEditingController _beds;
  late final TextEditingController _baths;
  late final TextEditingController _description;
  late final TextEditingController _water;
  late final TextEditingController _parking;
  late final TextEditingController _images;
  late final TextEditingController _videos;
  late final TextEditingController _audio;
  late final TextEditingController _standReference;
  late final TextEditingController _stands;
  String _landSizeUnit = 'sqm';
  String _titleDeedStatus = 'not_provided';
  String _servicingStatus = 'not_serviced';
  bool _electricityAvailable = false;
  bool _landWaterAvailable = false;
  late final TextEditingController _landSize;
  late final TextEditingController _zoning;
  late final TextEditingController _roadAccess;
  late final TextEditingController _accommodationInstitution;
  late final TextEditingController _nightlyRate;
  late final TextEditingController _eventRate;
  late final TextEditingController _roomTypes;
  late final TextEditingController _listingAmenities;
  late final TextEditingController _activities;
  late final TextEditingController _venueFeatures;
  late final TextEditingController _maxGuests;
  late final TextEditingController _weddingCapacity;
  late final TextEditingController _conferenceCapacity;
  String _intent = 'Rent';
  String _type = 'house';
  Set<String> _listingCategories = {'homes'};
  bool _sharedRoom = false;
  bool _furnished = false;
  bool _solar = false;
  bool _borehole = false;
  bool _pets = false;
  bool _tour = false;
  bool _showExactLocation = false;
  bool _cateringAvailable = false;
  bool _guestAccommodation = false;
  final ImagePicker _picker = ImagePicker();
  final List<XFile> _newImages = <XFile>[];
  Timer? _locationSearchDebounce;
  int _locationSearchRequest = 0;
  XFile? _newVideo;
  late final Future<List<Map<String, dynamic>>> _adminLandlords;
  String? _ownerId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_restoreLostMedia());
    });
    final state = context.read<Property24State>();
    final token = state.token;
    _adminLandlords = state.user?.role == AccountRole.admin && token != null
        ? Property24Api()
              .adminUsers(token)
              .then(
                (users) => users
                    .where(
                      (user) =>
                          user['role'] == 'landlord' && user['active'] == true,
                    )
                    .toList(growable: false),
              )
        : Future.value(const <Map<String, dynamic>>[]);
    final property = widget.property;
    _title = TextEditingController(text: property?.title ?? '');
    _address = TextEditingController(text: property?.address ?? '');
    _city = TextEditingController(text: property?.city ?? 'Harare');
    _suburb = TextEditingController(text: property?.suburb ?? '');
    _latitude = TextEditingController(text: '${property?.latitude ?? ''}');
    _longitude = TextEditingController(text: '${property?.longitude ?? ''}');
    _rent = TextEditingController(text: property?.monthlyRent ?? '');
    _standReference = TextEditingController(
      text: property?.standReference ?? '',
    );
    _stands = TextEditingController(text: '${property?.standsAvailable ?? 1}');
    _landSize = TextEditingController(text: property?.landSize ?? '');
    _zoning = TextEditingController(text: property?.zoning ?? '');
    _roadAccess = TextEditingController(text: property?.roadAccess ?? '');
    _accommodationInstitution = TextEditingController(
      text: property?.accommodationInstitution ?? '',
    );
    final listingDetails = property?.listingDetails ?? const {};
    _nightlyRate = TextEditingController(
      text: '${listingDetails['nightly_rate'] ?? ''}',
    );
    _eventRate = TextEditingController(
      text: '${listingDetails['event_rate'] ?? ''}',
    );
    _roomTypes = TextEditingController(
      text: property?.roomTypes.join('\n') ?? '',
    );
    _listingAmenities = TextEditingController(
      text: property?.listingAmenities.join(', ') ?? '',
    );
    _activities = TextEditingController(
      text: property?.activities.join(', ') ?? '',
    );
    _venueFeatures = TextEditingController(
      text: property?.venueFeatures.join(', ') ?? '',
    );
    _maxGuests = TextEditingController(text: '${property?.maxGuests ?? ''}');
    _weddingCapacity = TextEditingController(
      text: '${property?.weddingCapacity ?? ''}',
    );
    _conferenceCapacity = TextEditingController(
      text: '${property?.conferenceCapacity ?? ''}',
    );
    _deposit = TextEditingController(text: property?.depositRequired ?? '');
    _beds = TextEditingController(text: '${property?.bedrooms ?? ''}');
    _baths = TextEditingController(text: '${property?.bathrooms ?? ''}');
    _landSizeUnit = property?.landSizeUnit ?? 'sqm';
    _titleDeedStatus = property?.titleDeedStatus ?? 'not_provided';
    _servicingStatus = property?.servicingStatus ?? 'not_serviced';
    _electricityAvailable = property?.electricityAvailable ?? false;
    _landWaterAvailable = property?.landWaterAvailable ?? false;
    _description = TextEditingController(text: property?.description ?? '');
    _water = TextEditingController(
      text: property?.waterAvailability ?? 'Available',
    );
    _parking = TextEditingController(
      text: property?.parking ?? 'Parking available',
    );
    _images = TextEditingController(text: property?.photos.join('\n') ?? '');
    _videos = TextEditingController(text: property?.videos.join('\n') ?? '');
    _audio = TextEditingController();
    _type =
        property?.propertyType.toLowerCase().replaceAll(' ', '_') ??
        widget.initialPropertyType ??
        (widget.initialCategories.contains('stays')
            ? 'student_accommodation'
            : widget.initialCategories.contains('venues')
            ? 'function_hall'
            : 'house');
    _intent =
        property?.listingIntent == 'sale' ||
            (property == null && _type == 'land')
        ? 'Sale'
        : 'Rent';
    _furnished = property?.furnished ?? false;
    _solar = property?.solarPower ?? false;
    _borehole = property?.borehole ?? false;
    _pets = property?.petFriendly ?? false;
    _tour = property?.has360Tour ?? false;
    _showExactLocation = property?.showExactLocation ?? false;
    _sharedRoom = property?.sharedRoom ?? false;
    _listingCategories = property == null
        ? widget.initialCategories.toSet()
        : {...property.listingCategories};
    if (_listingCategories.isEmpty) _listingCategories = {'homes'};
    if (_listingCategories.contains('stays') ||
        _listingCategories.contains('venues')) {
      _intent = 'Rent';
    }
    _cateringAvailable = property?.cateringAvailable ?? false;
    _guestAccommodation = property?.guestAccommodation ?? false;
  }

  @override
  void dispose() {
    _title.dispose();
    _address.dispose();
    _city.dispose();
    _suburb.dispose();
    _latitude.dispose();
    _longitude.dispose();
    _rent.dispose();
    _deposit.dispose();
    _beds.dispose();
    _baths.dispose();
    _description.dispose();
    _water.dispose();
    _parking.dispose();
    _images.dispose();
    _videos.dispose();
    _audio.dispose();
    _standReference.dispose();
    _stands.dispose();
    _landSize.dispose();
    _zoning.dispose();
    _roadAccess.dispose();
    _accommodationInstitution.dispose();
    _nightlyRate.dispose();
    _eventRate.dispose();
    _roomTypes.dispose();
    _listingAmenities.dispose();
    _activities.dispose();
    _venueFeatures.dispose();
    _maxGuests.dispose();
    _weddingCapacity.dispose();
    _conferenceCapacity.dispose();
    _locationSearchDebounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final isLand = _type == 'land';
    final isCommercialProperty = _type == 'office' || _type == 'shop';
    final hasHomes = _listingCategories.contains('homes');
    final hasStays = _listingCategories.contains('stays');
    final hasVenues = _listingCategories.contains('venues');
    final isNewFixedCategory =
        widget.property == null && _listingCategories.length == 1;
    final categoryLabel = hasVenues
        ? 'Event venue'
        : hasStays && !hasHomes
        ? 'Accommodation'
        : 'Property';
    final categoryDescription = hasVenues
        ? 'List an event space for weddings, conferences, parties, or other gatherings.'
        : hasStays && !hasHomes
        ? 'List short-stay or student accommodation. Student rooms and residences also appear in Student stays.'
        : 'List a home, apartment, commercial property, or land for sale or long-term rent.';
    final typeOptions = <(String, String)>{
      if (!isNewFixedCategory ||
          hasHomes ||
          (!hasStays && !hasVenues)) ...const [
        ('house', 'House'),
        ('flat', 'Apartment / flat'),
        ('cottage', 'Cottage'),
        ('room', 'Room'),
        ('office', 'Office'),
        ('shop', 'Shop'),
        ('commercial_property', 'Commercial property'),
        ('land', 'Land / stand'),
      ],
      if (!isNewFixedCategory || hasStays) ...const [
        ('student_accommodation', 'Student accommodation'),
        ('room', 'Room'),
        ('flat', 'Apartment / flat'),
        ('house', 'House'),
        ('cottage', 'Cottage'),
        ('lodge', 'Lodge'),
        ('guest_house', 'Guest house'),
        ('hotel', 'Hotel'),
        ('holiday_home', 'Holiday home'),
        ('resort', 'Resort'),
        ('self_catering_apartment', 'Self-catering apartment'),
        ('camping_glamping', 'Camping / glamping'),
      ],
      if (!isNewFixedCategory || hasVenues) ...const [
        ('wedding_venue', 'Wedding venue'),
        ('conference_venue', 'Conference venue'),
        ('party_venue', 'Party venue'),
        ('garden', 'Garden'),
        ('function_hall', 'Function hall'),
        ('corporate_event_space', 'Corporate event space'),
      ],
    }.toList(growable: false);
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        title: Text(
          isLand
              ? widget.property == null
                    ? 'Create land listing'
                    : 'Edit land listing'
              : widget.property == null
              ? 'Create ${categoryLabel.toLowerCase()} listing'
              : 'Edit ${categoryLabel.toLowerCase()} listing',
        ),
        centerTitle: true,
        automaticallyImplyLeading: false,
        actions: [
          IconButton(
            tooltip: 'Close',
            onPressed: () => Navigator.pop(context, false),
            icon: const Icon(CupertinoIcons.xmark),
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: EdgeInsets.fromLTRB(16, 8, 16, inset + 96),
          children: [
            Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    AppTheme.accent.withValues(alpha: 0.16),
                    AppTheme.trustHigh.withValues(alpha: 0.12),
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: AppTheme.accent.withValues(alpha: 0.22),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: AppTheme.bgCard.withValues(alpha: 0.82),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      CupertinoIcons.sparkles,
                      color: AppTheme.accent,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.property == null
                              ? 'Create a listing people can trust'
                              : 'Keep your listing up to date',
                          style: TextStyle(
                            color: _textDark,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          'Add clear details, a useful location and great photos. You can save at any time.',
                          style: TextStyle(
                            color: _textMuted,
                            fontSize: 12,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (!hasStays && !hasVenues)
              _Section(
                title: 'Listing purpose',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        'Choose whether buyers can purchase this property or tenants can rent it long term.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    Builder(
                      builder: (context) {
                        final colors = Theme.of(context).colorScheme;
                        if (isLand) {
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            decoration: BoxDecoration(
                              color: colors.surface,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: colors.outlineVariant),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  CupertinoIcons.tag_fill,
                                  color: colors.primary,
                                  size: 20,
                                ),
                                const SizedBox(width: 12),
                                Text(
                                  'For sale',
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleMedium,
                                ),
                                const Spacer(),
                                Icon(
                                  CupertinoIcons.checkmark_circle_fill,
                                  color: colors.primary,
                                  size: 20,
                                ),
                              ],
                            ),
                          );
                        }
                        return Row(
                          children: [
                            Expanded(
                              child: _PurposeChoice(
                                label: 'For sale',
                                icon: CupertinoIcons.tag,
                                selected: _intent == 'Sale',
                                onTap: () => setState(() => _intent = 'Sale'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _PurposeChoice(
                                label: 'For rent',
                                icon: CupertinoIcons.calendar,
                                selected: _intent == 'Rent',
                                onTap: () => setState(() => _intent = 'Rent'),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            _Section(
              title: 'Property details',
              child: Column(
                children: [
                  if (context.read<Property24State>().user?.role ==
                          AccountRole.admin &&
                      widget.property == null)
                    FutureBuilder<List<Map<String, dynamic>>>(
                      future: _adminLandlords,
                      builder: (context, snapshot) {
                        if (snapshot.hasError) {
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Text(
                              userFacingError(snapshot.error!),
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          );
                        }
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: DropdownButtonFormField<String>(
                            initialValue: _ownerId,
                            decoration: _inputDeco('Listing owner'),
                            items: [
                              for (final landlord in snapshot.data ?? const [])
                                DropdownMenuItem(
                                  value: '${landlord['id']}',
                                  child: Text(
                                    '${landlord['name'] ?? landlord['email']}',
                                  ),
                                ),
                            ],
                            validator: (value) => value == null
                                ? 'Select the landlord who owns this listing'
                                : null,
                            onChanged: (value) =>
                                setState(() => _ownerId = value),
                          ),
                        );
                      },
                    ),
                  if (isNewFixedCategory)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Theme.of(
                          context,
                        ).colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: Theme.of(
                            context,
                          ).colorScheme.outlineVariant.withAlpha(110),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            hasVenues
                                ? Icons.celebration_outlined
                                : hasStays
                                ? CupertinoIcons.bed_double
                                : _intent == 'Sale'
                                ? CupertinoIcons.tag_fill
                                : CupertinoIcons.calendar,
                            color: AppTheme.accent,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  hasVenues
                                      ? 'Event venue'
                                      : hasStays
                                      ? 'Accommodation'
                                      : _intent == 'Sale'
                                      ? 'For sale'
                                      : 'For rent',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  hasVenues
                                      ? categoryDescription
                                      : hasStays
                                      ? categoryDescription
                                      : _intent == 'Sale'
                                      ? 'List a home, apartment, commercial property, or land for sale.'
                                      : 'List a home, apartment, or commercial property for long-term rent.',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Choose where this listing should appear. Property type describes the place itself.',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              for (final category in const {
                                'homes': 'Homes',
                                'stays': 'Stays',
                                'venues': 'Venues',
                              }.entries)
                                FilterChip(
                                  label: Text(category.value),
                                  selected: _listingCategories.contains(
                                    category.key,
                                  ),
                                  onSelected: (selected) {
                                    setState(() {
                                      if (selected) {
                                        _listingCategories.add(category.key);
                                        if (category.key != 'homes') {
                                          if (_type == 'land') _type = 'house';
                                          _intent = 'Rent';
                                        }
                                      } else if (_listingCategories.length >
                                          1) {
                                        _listingCategories.remove(category.key);
                                      }
                                    });
                                  },
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  _field(_title, 'Listing title'),
                  _field(_description, 'Description', maxLines: 4),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: DropdownButtonFormField<String>(
                      initialValue: _type,
                      decoration: _inputDeco('Property type').copyWith(
                        helperText: hasStays
                            ? 'Choose the accommodation type. Student rooms and residences are included.'
                            : hasVenues
                            ? 'Choose the kind of event space you are offering.'
                            : 'Choose the physical property type; Homes listings can be sold or rented.',
                      ),
                      items: [
                        for (final option in typeOptions)
                          DropdownMenuItem(
                            value: option.$1,
                            child: Text(option.$2),
                          ),
                      ],
                      onChanged: (value) {
                        final next = value ?? 'house';
                        setState(() {
                          _type = next;
                          if (next == 'land') {
                            _intent = 'Sale';
                            _listingCategories = {'homes'};
                          }
                          if ({
                            'lodge',
                            'guest_house',
                            'hotel',
                            'holiday_home',
                            'resort',
                            'self_catering_apartment',
                            'camping_glamping',
                            'student_accommodation',
                          }.contains(next)) {
                            _intent = 'Rent';
                            if (_listingCategories.length == 1 &&
                                _listingCategories.contains('homes')) {
                              _listingCategories.remove('homes');
                            }
                            _listingCategories.add('stays');
                          } else if ({
                            'wedding_venue',
                            'conference_venue',
                            'party_venue',
                            'garden',
                            'function_hall',
                            'corporate_event_space',
                          }.contains(next)) {
                            _intent = 'Rent';
                            if (_listingCategories.length == 1 &&
                                _listingCategories.contains('homes')) {
                              _listingCategories.remove('homes');
                            }
                            _listingCategories.add('venues');
                          }
                        });
                      },
                    ),
                  ),
                  if (_type == 'student_accommodation')
                    _field(
                      _accommodationInstitution,
                      'University, college or polytechnic (e.g. UZ or Harare Polytechnic)',
                    ),
                  if (_type == 'room' || _type == 'student_accommodation')
                    _switch(
                      'Shared room',
                      _sharedRoom,
                      (value) => setState(() => _sharedRoom = value),
                    ),
                ],
              ),
            ),
            _Section(
              title: 'Location',
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(child: _field(_city, 'City')),
                      const SizedBox(width: 10),
                      Expanded(child: _field(_suburb, 'Suburb')),
                    ],
                  ),
                  _locationAutocomplete(
                    label: isLand
                        ? 'Stand location / address'
                        : isCommercialProperty
                        ? 'Office / shop address'
                        : 'Property address',
                  ),
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppTheme.bgSurface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppTheme.border),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: AppTheme.accent.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            CupertinoIcons.map,
                            color: AppTheme.accent,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _savedLocation == null
                                    ? 'Add exact map location'
                                    : 'Exact map location added',
                                style: TextStyle(
                                  color: _textDark,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                _savedLocation == null
                                    ? 'Help users find the property accurately.'
                                    : '${_latitude.text}, ${_longitude.text}',
                                style: TextStyle(
                                  color: _textMuted,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        OutlinedButton(
                          onPressed: _openLocationPicker,
                          child: Text(
                            _savedLocation == null ? 'Set map' : 'Change',
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_savedLocation != null)
                    Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.accent.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            CupertinoIcons.checkmark_seal_fill,
                            color: AppTheme.accent,
                            size: 17,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Coordinates synced for map directions',
                              style: TextStyle(
                                color: _textDark,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: _field(
                          _latitude,
                          'Latitude',
                          keyboardType: const TextInputType.numberWithOptions(
                            signed: true,
                            decimal: true,
                          ),
                          requiredField: false,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _field(
                          _longitude,
                          'Longitude',
                          keyboardType: const TextInputType.numberWithOptions(
                            signed: true,
                            decimal: true,
                          ),
                          requiredField: false,
                        ),
                      ),
                    ],
                  ),
                  _switch(
                    'Show exact map location publicly',
                    _showExactLocation,
                    (v) => setState(() => _showExactLocation = v),
                  ),
                ],
              ),
            ),
            _Section(
              title: isLand
                  ? 'Asking price'
                  : hasStays || hasVenues
                  ? 'Rates and capacity'
                  : isCommercialProperty
                  ? _intent == 'Sale'
                        ? 'Sale details'
                        : 'Rental details'
                  : _intent == 'Sale'
                  ? 'Sale price and rooms'
                  : 'Rent and rooms',
              child: Column(
                children: [
                  if (!isLand && !hasStays && !hasVenues)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          _intent == 'Sale'
                              ? 'This listing will appear to buyers looking to purchase.'
                              : 'This listing will appear to tenants looking for a rental.',
                          style: TextStyle(
                            color: _textMuted,
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ),
                  if (hasHomes || (!hasStays && !hasVenues))
                    Row(
                      children: [
                        Expanded(
                          child: _field(
                            _rent,
                            isLand
                                ? 'Asking price'
                                : _intent == 'Sale'
                                ? 'Price'
                                : 'Monthly rent',
                            keyboardType: TextInputType.number,
                          ),
                        ),
                        if (!isLand && _intent == 'Rent') ...[
                          const SizedBox(width: 10),
                          Expanded(
                            child: _field(
                              _deposit,
                              'Deposit',
                              keyboardType: TextInputType.number,
                            ),
                          ),
                        ],
                      ],
                    ),
                  if (hasStays)
                    _field(
                      _nightlyRate,
                      'From price per night (USD)',
                      keyboardType: TextInputType.number,
                    ),
                  if (hasVenues)
                    _field(
                      _eventRate,
                      'From price per event (USD)',
                      keyboardType: TextInputType.number,
                    ),
                  if (!isLand &&
                      (!isCommercialProperty || hasStays) &&
                      (hasHomes || hasStays || (!hasHomes && !hasVenues)))
                    Row(
                      children: [
                        Expanded(
                          child: _field(
                            _beds,
                            'Bedrooms',
                            keyboardType: TextInputType.number,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _field(
                            _baths,
                            'Bathrooms',
                            keyboardType: TextInputType.number,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            if (hasStays || hasVenues)
              _Section(
                title: hasStays && hasVenues
                    ? 'Accommodation and venue details'
                    : hasStays
                    ? 'Accommodation details'
                    : 'Event details',
                child: Column(
                  children: [
                    if (hasStays) ...[
                      _field(
                        _maxGuests,
                        'Maximum guests',
                        keyboardType: TextInputType.number,
                        requiredField: false,
                      ),
                      _field(
                        _roomTypes,
                        'Rooms / accommodation types (one per line)',
                        maxLines: 3,
                        requiredField: false,
                      ),
                      _field(
                        _listingAmenities,
                        'Amenities (comma separated)',
                        maxLines: 2,
                        requiredField: false,
                      ),
                      _field(
                        _activities,
                        'Activities (comma separated)',
                        maxLines: 2,
                        requiredField: false,
                      ),
                    ],
                    if (hasVenues) ...[
                      Row(
                        children: [
                          Expanded(
                            child: _field(
                              _weddingCapacity,
                              'Wedding capacity',
                              keyboardType: TextInputType.number,
                              requiredField: false,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _field(
                              _conferenceCapacity,
                              'Conference capacity',
                              keyboardType: TextInputType.number,
                              requiredField: false,
                            ),
                          ),
                        ],
                      ),
                      _field(
                        _venueFeatures,
                        'Venue features (comma separated)',
                        maxLines: 2,
                        requiredField: false,
                      ),
                      _switch(
                        'Catering available',
                        _cateringAvailable,
                        (value) => setState(() => _cateringAvailable = value),
                      ),
                      _switch(
                        'Guest accommodation available',
                        _guestAccommodation,
                        (value) => setState(() => _guestAccommodation = value),
                      ),
                    ],
                  ],
                ),
              ),
            if (isLand)
              _Section(
                title: 'Land / stand details',
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: _field(_landSize, 'Plot size')),
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: _landSizeUnit,
                            decoration: _inputDeco('Unit'),
                            items: const [
                              DropdownMenuItem(value: 'sqm', child: Text('m²')),
                              DropdownMenuItem(
                                value: 'hectares',
                                child: Text('Hectares'),
                              ),
                              DropdownMenuItem(
                                value: 'acres',
                                child: Text('Acres'),
                              ),
                            ],
                            onChanged: (value) =>
                                setState(() => _landSizeUnit = value ?? 'sqm'),
                          ),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: _field(
                            _stands,
                            'Stands available',
                            keyboardType: TextInputType.number,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _field(
                            _standReference,
                            'Stand / scheme reference',
                            requiredField: false,
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: DropdownButtonFormField<String>(
                        initialValue: _titleDeedStatus,
                        decoration: _inputDeco('Ownership document status'),
                        items: const [
                          DropdownMenuItem(
                            value: 'title_deed',
                            child: Text('Title deed'),
                          ),
                          DropdownMenuItem(
                            value: 'cession',
                            child: Text('Cession'),
                          ),
                          DropdownMenuItem(
                            value: 'offer_allocation_letter',
                            child: Text('Offer / allocation letter'),
                          ),
                          DropdownMenuItem(
                            value: 'council_approved',
                            child: Text('Council approved'),
                          ),
                          DropdownMenuItem(
                            value: 'not_provided',
                            child: Text('Not provided'),
                          ),
                        ],
                        onChanged: (value) => setState(
                          () => _titleDeedStatus = value ?? 'not_provided',
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: DropdownButtonFormField<String>(
                        initialValue: _servicingStatus,
                        decoration: _inputDeco('Servicing status'),
                        items: const [
                          DropdownMenuItem(
                            value: 'serviced',
                            child: Text('Serviced'),
                          ),
                          DropdownMenuItem(
                            value: 'partially_serviced',
                            child: Text('Partly serviced'),
                          ),
                          DropdownMenuItem(
                            value: 'not_serviced',
                            child: Text('Not serviced'),
                          ),
                        ],
                        onChanged: (value) => setState(
                          () => _servicingStatus = value ?? 'not_serviced',
                        ),
                      ),
                    ),
                    _field(_zoning, 'Zoning / permitted use'),
                    _field(_roadAccess, 'Road access', requiredField: false),
                    _switch(
                      'Electricity available',
                      _electricityAvailable,
                      (value) => setState(() => _electricityAvailable = value),
                    ),
                    _switch(
                      'Water available',
                      _landWaterAvailable,
                      (value) => setState(() => _landWaterAvailable = value),
                    ),
                    _switch(
                      'Borehole on site',
                      _borehole,
                      (value) => setState(() => _borehole = value),
                    ),
                  ],
                ),
              ),
            if (!isLand)
              _Section(
                title: 'Features',
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: _field(_water, 'Water availability')),
                        const SizedBox(width: 10),
                        Expanded(child: _field(_parking, 'Parking')),
                      ],
                    ),
                    _switch(
                      'Furnished',
                      _furnished,
                      (v) => setState(() => _furnished = v),
                    ),
                    _switch(
                      'Solar power',
                      _solar,
                      (v) => setState(() => _solar = v),
                    ),
                    _switch(
                      'Borehole',
                      _borehole,
                      (v) => setState(() => _borehole = v),
                    ),
                    _switch(
                      'Pet friendly',
                      _pets,
                      (v) => setState(() => _pets = v),
                    ),
                    _switch(
                      '360 tour / video walkthrough ready',
                      _tour,
                      (v) => setState(() => _tour = v),
                    ),
                  ],
                ),
              ),
            _Section(
              title: 'Photos & video',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _pickPhoto(camera: true),
                        icon: const Icon(CupertinoIcons.camera, size: 18),
                        label: const Text('Camera'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _pickPhoto,
                        icon: const Icon(
                          CupertinoIcons.photo_on_rectangle,
                          size: 18,
                        ),
                        label: const Text('Photos'),
                      ),
                    ],
                  ),
                  if (widget.property?.photos.isNotEmpty == true) ...[
                    const SizedBox(height: 14),
                    Text(
                      'Current photos',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 86,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: widget.property!.photos.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (_, index) => ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.network(
                            widget.property!.photos[index],
                            width: 112,
                            height: 86,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => Container(
                              width: 112,
                              height: 86,
                              color: AppTheme.bgSurface,
                              alignment: Alignment.center,
                              child: const Icon(CupertinoIcons.photo),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (_newImages.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      'Selected photos',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    const SizedBox(height: 6),
                    for (final file in _newImages)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        leading: const Icon(
                          CupertinoIcons.photo,
                          color: AppTheme.accent,
                        ),
                        title: Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: IconButton(
                          tooltip: 'Remove photo',
                          onPressed: () =>
                              setState(() => _newImages.remove(file)),
                          icon: const Icon(CupertinoIcons.xmark_circle),
                        ),
                      ),
                  ],
                  const Divider(height: 28),
                  Text(
                    isLand ? 'Site video' : 'Video walkthrough',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _pickVideo(camera: true),
                        icon: const Icon(CupertinoIcons.videocam, size: 18),
                        label: Text(isLand ? 'Record site' : 'Record'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _pickVideo,
                        icon: const Icon(CupertinoIcons.film, size: 18),
                        label: Text(isLand ? 'Site video' : 'Video'),
                      ),
                    ],
                  ),
                  if (_newVideo != null)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: const Icon(
                        CupertinoIcons.film,
                        color: AppTheme.accent,
                      ),
                      title: Text(
                        _newVideo!.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        tooltip: 'Remove video',
                        onPressed: () => setState(() => _newVideo = null),
                        icon: const Icon(CupertinoIcons.xmark_circle),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
          child: FilledButton(
            onPressed: _submit,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            child: Text(widget.property == null ? 'Continue' : 'Save changes'),
          ),
        ),
      ),
    );
  }

  // ─── Helpers ───
  InputDecoration _inputDeco(String label) => InputDecoration(
    labelText: label,
    filled: true,
    fillColor: _searchFill,
    labelStyle: TextStyle(color: _textMuted, fontWeight: FontWeight.w500),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: AppTheme.border),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: AppTheme.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: _primary, width: 1.4),
    ),
    contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 15),
  );

  Widget _field(
    TextEditingController controller,
    String label, {
    TextInputType? keyboardType,
    int maxLines = 1,
    bool requiredField = true,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextFormField(
        controller: controller,
        decoration: _inputDeco(label),
        keyboardType: keyboardType,
        maxLines: maxLines,
        style: TextStyle(color: _textDark),
        validator: (value) =>
            requiredField && (value == null || value.trim().isEmpty)
            ? 'Required'
            : null,
      ),
    );
  }

  Widget _locationAutocomplete({required String label}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Autocomplete<Map<String, dynamic>>(
        displayStringForOption: (option) => '${option['display_name'] ?? ''}',
        optionsBuilder: (value) async {
          final query = value.text.trim();
          if (query.length < 3) return const [];
          await Future<void>.delayed(const Duration(milliseconds: 250));
          if (query != value.text.trim()) return const [];
          try {
            return await Property24Api().searchLocations(query);
          } catch (_) {
            return const [];
          }
        },
        onSelected: _applyLocationPlace,
        fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
          if (controller.text != _address.text) {
            controller.value = _address.value;
          }
          return TextFormField(
            controller: controller,
            focusNode: focusNode,
            decoration: _inputDeco(label).copyWith(
              prefixIcon: const Icon(CupertinoIcons.search),
              helperText:
                  'Start typing an address or place and choose a suggestion.',
            ),
            style: TextStyle(color: _textDark),
            validator: (value) =>
                value == null || value.trim().isEmpty ? 'Required' : null,
            onChanged: (value) {
              _address.text = value;
              _locationSearchDebounce?.cancel();
              _latitude.clear();
              _longitude.clear();
              final query = value.trim();
              if (query.length < 3) return;
              final requestId = ++_locationSearchRequest;
              _locationSearchDebounce = Timer(
                const Duration(milliseconds: 650),
                () async {
                  try {
                    final places = await Property24Api().searchLocations(query);
                    if (!mounted ||
                        requestId != _locationSearchRequest ||
                        _address.text.trim() != query ||
                        places.isEmpty) {
                      return;
                    }
                    _applyLocationPlace(places.first);
                  } catch (_) {
                    // Suggestions remain available if automatic lookup fails.
                  }
                },
              );
            },
            onFieldSubmitted: (_) => onFieldSubmitted(),
          );
        },
        optionsViewBuilder: (context, onSelected, options) {
          return Align(
            alignment: Alignment.topLeft,
            child: Material(
              color: AppTheme.bgCard,
              elevation: 8,
              borderRadius: BorderRadius.circular(14),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  shrinkWrap: true,
                  itemCount: options.length,
                  itemBuilder: (context, index) {
                    final option = options.elementAt(index);
                    return ListTile(
                      leading: const Icon(
                        CupertinoIcons.location_solid,
                        color: AppTheme.accent,
                      ),
                      title: Text(
                        '${option['display_name'] ?? ''}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => onSelected(option),
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _applyLocationPlace(Map<String, dynamic> place) {
    final displayName = '${place['display_name'] ?? ''}'.trim();
    final latitude = place['latitude'];
    final longitude = place['longitude'];
    if (displayName.isEmpty || latitude == null || longitude == null) return;
    setState(() {
      _address.text = displayName;
      if ('${place['city'] ?? ''}'.trim().isNotEmpty) {
        _city.text = '${place['city']}';
      }
      if ('${place['suburb'] ?? ''}'.trim().isNotEmpty) {
        _suburb.text = '${place['suburb']}';
      }
      _latitude.text = '$latitude';
      _longitude.text = '$longitude';
    });
  }

  Widget _switch(String label, bool value, ValueChanged<bool> onChanged) {
    return SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      tileColor: AppTheme.bgSurface,
      activeThumbColor: _primary,
      title: Text(
        label,
        style: TextStyle(fontWeight: FontWeight.w500, color: _textDark),
      ),
      value: value,
      onChanged: onChanged,
    );
  }

  Future<void> _pickPhoto({bool camera = false}) async {
    try {
      if (camera) {
        final file = await _picker.pickImage(
          source: ImageSource.camera,
          preferredCameraDevice: CameraDevice.rear,
          imageQuality: 100,
        );
        if (file != null && mounted) setState(() => _newImages.add(file));
        return;
      }
      final files = await _picker.pickMultiImage(imageQuality: 100);
      if (mounted && files.isNotEmpty) setState(() => _newImages.addAll(files));
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    }
  }

  Future<void> _restoreLostMedia() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final response = await _picker.retrieveLostData();
      if (response.exception != null) throw response.exception!;
      final files =
          response.files ??
          (response.file == null ? const <XFile>[] : [response.file!]);
      if (!mounted || files.isEmpty) return;
      setState(() {
        for (final file in files) {
          final extension = file.path.split('.').last.toLowerCase();
          if ({'mp4', 'mov', '3gp', 'mkv', 'webm'}.contains(extension)) {
            _newVideo = file;
          } else {
            _newImages.add(file);
          }
        }
      });
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    }
  }

  Future<void> _pickVideo({bool camera = false}) async {
    try {
      final file = await _picker.pickVideo(
        source: camera ? ImageSource.camera : ImageSource.gallery,
        preferredCameraDevice: CameraDevice.rear,
        maxDuration: const Duration(minutes: 2),
      );
      if (file != null && mounted) setState(() => _newVideo = file);
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    }
  }

  LatLng? get _savedLocation {
    final latitude = double.tryParse(_latitude.text.trim());
    final longitude = double.tryParse(_longitude.text.trim());
    if (latitude == null || longitude == null) return null;
    if (latitude < -90 ||
        latitude > 90 ||
        longitude < -180 ||
        longitude > 180) {
      return null;
    }
    return LatLng(latitude, longitude);
  }

  Future<void> _openLocationPicker() async {
    var selected = _savedLocation ?? _defaultMapCenter;
    var usingCurrentLocation = false;
    final result = await showModalBottomSheet<LatLng>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppTheme.bgCard,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.78,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Pin exact property location',
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Tap the map where the property is located, or use your current position.',
                  style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                ),
                const SizedBox(height: 14),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: FlutterMap(
                      options: MapOptions(
                        initialCenter: selected,
                        initialZoom: 14,
                        onTap: (_, point) {
                          setSheetState(() {
                            selected = point;
                            usingCurrentLocation = false;
                          });
                        },
                      ),
                      children: [
                        TileLayer(
                          urlTemplate:
                              'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                          userAgentPackageName: 'com.property24.zimbabwe',
                        ),
                        MarkerLayer(
                          markers: [
                            Marker(
                              point: selected,
                              width: 52,
                              height: 52,
                              child: const Icon(
                                CupertinoIcons.location_solid,
                                color: AppTheme.accent,
                                size: 42,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          try {
                            final location = await getCurrentDeviceLocation();
                            if (!context.mounted) return;
                            setSheetState(() {
                              selected = location;
                              usingCurrentLocation = true;
                            });
                          } catch (exception) {
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(userFacingError(exception)),
                              ),
                            );
                          }
                        },
                        icon: const Icon(CupertinoIcons.location),
                        label: Text(
                          usingCurrentLocation
                              ? 'Current location selected'
                              : 'Use my location',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      onPressed: () => Navigator.of(sheetContext).pop(selected),
                      child: const Text('Use this pin'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || result == null) return;
    setState(() {
      _latitude.text = result.latitude.toStringAsFixed(6);
      _longitude.text = result.longitude.toStringAsFixed(6);
    });
  }

  List<String> _splitDetailList(String value, {bool linesOnly = false}) {
    final parts = value.split(linesOnly ? '\n' : RegExp(r'[,\n]'));
    return parts
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final isLandListing = _type == 'land';
    final isCommercialProperty = _type == 'office' || _type == 'shop';
    final hasHomes = _listingCategories.contains('homes');
    final hasStays = _listingCategories.contains('stays');
    final hasVenues = _listingCategories.contains('venues');
    final hasLatitude = _latitude.text.trim().isNotEmpty;
    final hasLongitude = _longitude.text.trim().isNotEmpty;
    if (hasLatitude != hasLongitude) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter both latitude and longitude.')),
      );
      return;
    }
    final draft = PropertyDraft(
      title: _title.text.trim(),
      address: _address.text.trim(),
      city: _city.text.trim(),
      suburb: _suburb.text.trim(),
      latitude: _latitude.text.trim(),
      longitude: _longitude.text.trim(),
      showExactLocation: _showExactLocation,
      listingIntent: _intent.toLowerCase(),
      listingCategories: _listingCategories.toList(growable: false),
      listingDetails: {
        'nightly_rate': hasStays ? _nightlyRate.text.trim() : '',
        'event_rate': hasVenues ? _eventRate.text.trim() : '',
        'room_types': hasStays
            ? _splitDetailList(_roomTypes.text, linesOnly: true)
            : <String>[],
        'amenities': hasStays
            ? _splitDetailList(_listingAmenities.text)
            : <String>[],
        'activities': hasStays
            ? _splitDetailList(_activities.text)
            : <String>[],
        'venue_features': hasVenues
            ? _splitDetailList(_venueFeatures.text)
            : <String>[],
        'max_guests': hasStays ? _maxGuests.text.trim() : '',
        'wedding_capacity': hasVenues ? _weddingCapacity.text.trim() : '',
        'conference_capacity': hasVenues ? _conferenceCapacity.text.trim() : '',
        'catering_available': hasVenues && _cateringAvailable,
        'guest_accommodation': hasVenues && _guestAccommodation,
      },
      accommodationInstitution: _accommodationInstitution.text.trim(),
      sharedRoom:
          _sharedRoom && (_type == 'room' || _type == 'student_accommodation'),
      monthlyRent: hasHomes || (!hasStays && !hasVenues)
          ? _rent.text.trim()
          : hasStays
          ? _nightlyRate.text.trim()
          : _eventRate.text.trim(),
      depositRequired: isLandListing || !hasHomes || _intent == 'Sale'
          ? ''
          : _deposit.text.trim(),
      propertyType: _type,
      ownerId: _ownerId,
      bedrooms:
          isLandListing ||
              (isCommercialProperty && !hasStays) ||
              (!hasHomes && !hasStays)
          ? 0
          : int.tryParse(_beds.text) ?? 0,
      bathrooms:
          isLandListing ||
              (isCommercialProperty && !hasStays) ||
              (!hasHomes && !hasStays)
          ? 0
          : num.tryParse(_baths.text) ?? 1,
      description: _description.text.trim(),
      waterAvailability: isLandListing ? '' : _water.text.trim(),
      parking: isLandListing ? '' : _parking.text.trim(),
      furnished: !isLandListing && _furnished,
      solarPower: !isLandListing && _solar,
      borehole: _borehole,
      petFriendly: !isLandListing && _pets,
      has360Tour: !isLandListing && _tour,
      standReference: isLandListing ? _standReference.text.trim() : '',
      standsAvailable: isLandListing ? int.tryParse(_stands.text) ?? 1 : 1,
      landSize: isLandListing ? _landSize.text.trim() : '',
      landSizeUnit: isLandListing ? _landSizeUnit : 'sqm',
      titleDeedStatus: isLandListing ? _titleDeedStatus : 'not_provided',
      servicingStatus: isLandListing ? _servicingStatus : 'not_serviced',
      zoning: isLandListing ? _zoning.text.trim() : '',
      roadAccess: isLandListing ? _roadAccess.text.trim() : '',
      electricityAvailable: isLandListing && _electricityAvailable,
      landWaterAvailable: isLandListing && _landWaterAvailable,
    );

    try {
      final state = context.read<Property24State>();
      final saved = await state.saveProperty(
        draft,
        propertyId: widget.property?.id,
      );
      for (final file in _newImages) {
        await state.uploadPropertyPhoto(saved.id, file);
      }
      if (_newVideo != null) {
        await state.uploadPropertyVideo(saved.id, _newVideo!);
      }
      await state.refresh();
      if (!mounted) return;
      await _showSuccessScreen();
      if (mounted) Navigator.pop(context, true);
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    }
  }

  Future<void> _showSuccessScreen() {
    final message = widget.property != null
        ? 'Your listing was updated successfully.'
        : _listingCategories.contains('stays')
        ? 'Your accommodation listing is now live. People nearby can now find and message you.'
        : _listingCategories.contains('venues')
        ? 'Your event venue listing is now live. People nearby can now find and message you.'
        : 'Your listing is live. People nearby can now find and message you.';
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => _ListingSuccessScreen(
          title: widget.property == null
              ? 'Your listing is live'
              : 'Listing updated',
          message: message,
        ),
      ),
    );
  }
}

class _ListingSuccessScreen extends StatelessWidget {
  const _ListingSuccessScreen({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    const confettiColors = [
      Color(0xff2f6bff),
      Color(0xff12285c),
      Color(0xff9db8ff),
      Colors.white,
    ];
    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 190,
                        width: 280,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            for (var index = 0; index < 22; index++)
                              Positioned(
                                left: 18.0 + ((index * 47) % 244),
                                top: 12.0 + ((index * 61) % 160),
                                child: Transform.rotate(
                                  angle: (index % 7) * 0.52,
                                  child: Container(
                                    width: 6 + index % 4,
                                    height: 10 + index % 6,
                                    decoration: BoxDecoration(
                                      color:
                                          confettiColors[index %
                                              confettiColors.length],
                                      border: Border.all(
                                        color: AppTheme.accent,
                                        width: 0.6,
                                      ),
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                ),
                              ),
                            Container(
                              width: 86,
                              height: 86,
                              decoration: BoxDecoration(
                                color: AppTheme.accentTeal,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: AppTheme.accentTeal.withValues(
                                      alpha: 0.2,
                                    ),
                                    blurRadius: 24,
                                    spreadRadius: 8,
                                  ),
                                ],
                              ),
                              child: const Icon(
                                CupertinoIcons.checkmark,
                                color: Colors.white,
                                size: 44,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        message,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 14,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Done'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
