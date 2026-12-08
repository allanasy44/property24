import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import '../core/config.dart';
import '../models/rental_models.dart';

class ApiException implements Exception {
  const ApiException(this.message, [this.statusCode]);

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

String userFacingError(Object error) {
  if (error is ApiException) {
    return switch (error.statusCode) {
      400 || 403 || 404 || 409 || 429 => error.message,
      401 => 'Your session has expired. Please sign in again.',
      503 => error.message,
      500 ||
      502 => 'The service is temporarily unavailable. Please try again later.',
      _ => 'Something went wrong. Please try again.',
    };
  }
  return 'Something went wrong. Please try again.';
}

String googleSignInError(Object error) {
  if (error is ApiException) return error.message;
  if (error is GoogleSignInException) {
    final detail = error.description?.trim();
    if (detail != null && detail.isNotEmpty) {
      return switch (error.code) {
        GoogleSignInExceptionCode.canceled => 'Google sign-in was cancelled.',
        _ => 'Google sign-in failed: $detail',
      };
    }
    return switch (error.code) {
      GoogleSignInExceptionCode.canceled => 'Google sign-in was cancelled.',
      GoogleSignInExceptionCode.clientConfigurationError =>
        'Google sign-in is not configured for this app. Check the OAuth client ID, Android package name, and signing fingerprint.',
      GoogleSignInExceptionCode.providerConfigurationError =>
        'Google sign-in could not start. Check Google Play services and the OAuth client configuration.',
      GoogleSignInExceptionCode.uiUnavailable =>
        'Google sign-in could not open. Close other dialogs and try again.',
      GoogleSignInExceptionCode.interrupted =>
        'Google sign-in was interrupted. Please try again.',
      GoogleSignInExceptionCode.userMismatch =>
        'The selected Google account does not match the active sign-in session.',
      _ =>
        'Google sign-in failed. Check the app OAuth configuration and try again.',
    };
  }
  if (error is TimeoutException) {
    return 'Google sign-in timed out while contacting the account service. Please try again.';
  }
  if (error is http.ClientException) {
    return 'Could not reach the account service. Check your connection and try again.';
  }
  final details = error.toString().trim();
  return details.isEmpty || details == 'Exception'
      ? 'Google sign-in failed. Please try again.'
      : 'Google sign-in failed: $details';
}

class AuthSession {
  const AuthSession({
    required this.token,
    required this.user,
    this.refreshToken,
    required this.account,
  });

  final String token;
  final AccountUser user;
  final AccountContext account;
  final String? refreshToken;
}

class ConversationMessagePage {
  const ConversationMessagePage({
    required this.messages,
    required this.hasMore,
    this.nextBeforeId,
  });

  final List<ChatMessageItem> messages;
  final bool hasMore;
  final String? nextBeforeId;
}

class ApiPage<T> {
  const ApiPage({required this.items, required this.hasMore});

  final List<T> items;
  final bool hasMore;
}

class PropertyDraft {
  const PropertyDraft({
    required this.title,
    required this.address,
    required this.city,
    required this.suburb,
    this.latitude,
    this.longitude,
    this.showExactLocation = false,
    this.listingIntent = 'rent',
    this.listingCategories = const ['homes'],
    this.listingDetails = const {},
    this.accommodationInstitution = '',
    this.sharedRoom = false,
    required this.monthlyRent,
    required this.depositRequired,
    required this.propertyType,
    this.ownerId,
    required this.bedrooms,
    required this.bathrooms,
    required this.description,
    this.waterAvailability = 'Available',
    this.parking = 'Parking available',
    this.furnished = false,
    this.solarPower = false,
    this.borehole = false,
    this.petFriendly = false,
    this.has360Tour = false,
    this.standReference = '',
    this.standsAvailable = 1,
    this.landSize = '',
    this.landSizeUnit = 'sqm',
    this.titleDeedStatus = 'not_provided',
    this.servicingStatus = 'not_serviced',
    this.zoning = '',
    this.roadAccess = '',
    this.electricityAvailable = false,
    this.landWaterAvailable = false,
  });

  final String title;
  final String address;
  final String city;
  final String suburb;
  final String? latitude;
  final String? longitude;
  final bool showExactLocation;
  final String listingIntent;
  final List<String> listingCategories;
  final Map<String, dynamic> listingDetails;
  final String accommodationInstitution;
  final bool sharedRoom;
  final String monthlyRent;
  final String depositRequired;
  final String propertyType;
  final String? ownerId;
  final int bedrooms;
  final num bathrooms;
  final String description;
  final String waterAvailability;
  final String parking;
  final bool furnished;
  final bool solarPower;
  final bool borehole;
  final bool petFriendly;
  final bool has360Tour;
  final String standReference;
  final int standsAvailable;
  final String landSize;
  final String landSizeUnit;
  final String titleDeedStatus;
  final String servicingStatus;
  final String zoning;
  final String roadAccess;
  final bool electricityAvailable;
  final bool landWaterAvailable;

  Map<String, dynamic> toJson() {
    return {
      'title': title,
      'address': address,
      'city': city,
      'suburb': suburb,
      if (latitude != null && latitude!.trim().isNotEmpty)
        'latitude': latitude!.trim(),
      if (longitude != null && longitude!.trim().isNotEmpty)
        'longitude': longitude!.trim(),
      'show_exact_location': showExactLocation,
      'listing_categories': listingCategories,
      'listing_details': listingDetails,
      'listing_intent': listingIntent,
      'accommodation_institution': accommodationInstitution.trim(),
      'shared_room': sharedRoom,
      'monthly_rent': monthlyRent.replaceAll(RegExp(r'[^0-9.]'), ''),
      'deposit_required': depositRequired.replaceAll(RegExp(r'[^0-9.]'), ''),
      'property_type': propertyType.toLowerCase().replaceAll(' ', '_'),
      if (ownerId != null && ownerId!.isNotEmpty) 'owner_id': ownerId,
      'bedrooms': bedrooms,
      'bathrooms': bathrooms,
      'description': description,
      'water_availability': waterAvailability,
      'parking': parking,
      'furnished': furnished,
      'solar_power': solarPower,
      'borehole': borehole,
      'pet_friendly': petFriendly,
      'has_360_tour': has360Tour,
      'stand_reference': standReference,
      'stands_available': standsAvailable,
      if (landSize.trim().isNotEmpty)
        'land_size': landSize.replaceAll(RegExp(r'[^0-9.]'), ''),
      'land_size_unit': landSizeUnit,
      'title_deed_status': titleDeedStatus,
      'servicing_status': servicingStatus,
      'zoning': zoning,
      'road_access': roadAccess,
      'electricity_available': electricityAvailable,
      'land_water_available': landWaterAvailable,
    };
  }
}

class Property24Api {
  Property24Api({http.Client? client}) : _client = client ?? http.Client();

  static Future<void>? _googleSignInInitialization;

  final http.Client _client;

  Future<void> initializeGoogleSignIn() async {
    final pending = _googleSignInInitialization;
    if (pending != null) {
      await pending;
      return;
    }

    final initialization = _initializeGoogleSignIn();
    _googleSignInInitialization = initialization;
    try {
      await initialization;
    } catch (_) {
      if (identical(_googleSignInInitialization, initialization)) {
        _googleSignInInitialization = null;
      }
      rethrow;
    }
  }

  Future<void> _initializeGoogleSignIn() async {
    // The backend validates ID tokens against its Web OAuth client ID. Native
    // clients must request their ID token for that server audience explicitly.
    final webClientId = await googleWebClientId();
    await GoogleSignIn.instance.initialize(
      clientId: kIsWeb ? webClientId : null,
      serverClientId: kIsWeb ? null : webClientId,
    );
  }

  Future<String> googleSignIn() async {
    await initializeGoogleSignIn();
    final googleSignIn = GoogleSignIn.instance;
    if (!googleSignIn.supportsAuthenticate()) {
      throw const ApiException(
        'Use the Google sign-in button to continue on this platform.',
      );
    }
    final account = await googleSignIn.authenticate();
    final authentication = account.authentication;
    final idToken = authentication.idToken;
    if (idToken == null || idToken.isEmpty) {
      throw const ApiException('Google did not return an ID token');
    }
    return idToken;
  }

  Future<String> googleWebClientId() async {
    final config = await _get('auth/google/config/');
    final clientId = config['client_id'];
    if (clientId is! String || clientId.isEmpty) {
      throw const ApiException(
        'Google sign-in is not configured on the server.',
      );
    }
    return clientId;
  }

  Future<AuthSession> login({
    required String username,
    required String password,
    AccountRole? role,
  }) async {
    final body = await _post(
      'auth/login/',
      body: {
        'username': username,
        'password': password,
        if (role != null) 'account_type': role.apiValue,
      },
    );
    return _authSessionFromBody(body);
  }

  Future<AuthSession> refresh(String refreshToken) async {
    final body = await _post('auth/refresh/', body: {'refresh': refreshToken});
    return _authSessionFromBody(body);
  }

  Future<Map<String, dynamic>> register({
    required AccountRole role,
    required String name,
    required String email,
    required String password,
    List<String> marketplaceCapabilities = const [],
  }) async {
    return _post(
      'auth/register/',
      body: {
        'account_type': role.apiValue,
        'name': name,
        'email': email,
        'username': email,
        'password': password,
        'marketplace_capabilities': marketplaceCapabilities,
      },
    );
  }

  Future<AuthSession> verifyRegistrationEmail({
    required String challengeId,
    required String code,
  }) async {
    final body = await _post(
      'auth/register/verify/',
      body: {'challenge_id': challengeId, 'code': code},
    );
    return _authSessionFromBody(body);
  }

  Future<String> resendRegistrationEmail(String challengeId) async {
    final body = await _post(
      'auth/register/resend/',
      body: {'challenge_id': challengeId},
    );
    return '${body['challenge_id']}';
  }

  Future<AuthSession> loginWithGoogle({
    required String idToken,
    AccountRole? role,
    List<String> marketplaceCapabilities = const [],
  }) async {
    final body = await _post(
      'auth/google/',
      body: {
        'id_token': idToken,
        if (role != null) 'account_type': role.apiValue,
        if (role != null) 'marketplace_capabilities': marketplaceCapabilities,
      },
    );
    return _authSessionFromBody(body);
  }

  Future<AuthSession> updateProfile({
    required String token,
    String? username,
    String? name,
    String? bio,
    String? profilePictureUrl,
    String? phone,
  }) async {
    final body = await _patch(
      'auth/profile/',
      token: token,
      body: {
        'username': ?username,
        'name': ?name,
        'bio': ?bio,
        'profile_picture_url': ?profilePictureUrl,
        'phone': ?phone,
      },
    );
    return AuthSession(
      token: token,
      user: AccountUser.fromJson(
        body['user'] as Map<String, dynamic>,
        body['account'] as Map<String, dynamic>?,
      ),
      account: AccountContext.fromJson(body['account'] as Map<String, dynamic>),
    );
  }

  Future<AuthSession> updateMarketplaceCapabilities({
    required String token,
    required List<String> capabilities,
  }) async {
    final body = await _patch(
      'auth/profile/',
      token: token,
      body: {'marketplace_capabilities': capabilities},
    );
    return AuthSession(
      token: token,
      user: AccountUser.fromJson(
        body['user'] as Map<String, dynamic>,
        body['account'] as Map<String, dynamic>?,
      ),
      account: AccountContext.fromJson(body['account'] as Map<String, dynamic>),
    );
  }

  Future<AuthSession> updateProfileMultipart({
    required String token,
    String? username,
    String? name,
    String? bio,
    String? phone,
    Uint8List? profilePictureBytes,
    String? profilePictureName,
    String? profilePictureMimeType,
    bool removeProfilePicture = false,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      AppConfig.apiUri('auth/profile/'),
    );
    request.headers.addAll(_multipartHeaders(token));
    void addField(String key, String? value) {
      if (value != null) request.fields[key] = value;
    }

    addField('username', username);
    addField('name', name);
    addField('bio', bio);
    addField('phone', phone);
    if (removeProfilePicture) {
      request.fields['remove_profile_picture'] = 'true';
    }
    if (profilePictureBytes != null && profilePictureBytes.isNotEmpty) {
      final filename = _safeFilename(profilePictureName, 'profile-picture.jpg');
      request.files.add(
        http.MultipartFile.fromBytes(
          'profile_picture',
          profilePictureBytes,
          filename: filename,
          contentType: _mediaTypeFor(profilePictureMimeType, filename),
        ),
      );
    }

    final response = await http.Response.fromStream(await request.send());
    final body = _decode(response);
    return AuthSession(
      token: token,
      user: AccountUser.fromJson(
        body['user'] as Map<String, dynamic>,
        body['account'] as Map<String, dynamic>?,
      ),
      account: AccountContext.fromJson(body['account'] as Map<String, dynamic>),
    );
  }

  Future<String> requestEmailVerification({
    required String token,
    required String email,
  }) async {
    final body = await _post(
      'verifications/email-otp/',
      token: token,
      body: {'email': email},
    );
    return '${body['challenge_id']}';
  }

  Future<AuthSession> verifyEmail({
    required String token,
    required String challengeId,
    required String code,
  }) async {
    final body = await _post(
      'verifications/email-otp/verify/',
      token: token,
      body: {'challenge_id': challengeId, 'code': code},
    );
    return AuthSession(
      token: token,
      user: AccountUser.fromJson(
        body['user'] as Map<String, dynamic>,
        body['account'] as Map<String, dynamic>?,
      ),
      account: AccountContext.fromJson(body['account'] as Map<String, dynamic>),
    );
  }

  Future<VerificationItem> submitIdentityVerification({
    required String token,
    required String role,
    required String name,
    required Uint8List idFrontBytes,
    required String idFrontName,
    required String idFrontMimeType,
    required Uint8List idBackBytes,
    required String idBackName,
    required String idBackMimeType,
    Uint8List? ownershipBytes,
    String? ownershipName,
    String? ownershipMimeType,
    String? estateAgencyRegistration,
    String? agencyName,
    String? contactDetails,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      AppConfig.apiUri('verifications/'),
    );
    request.headers.addAll(_multipartHeaders(token));
    request.fields.addAll({
      'role': role,
      'name': name,
      'document_type': 'identity_document',
      'privacy_notice_accepted': 'true',
      'declaration_accepted': 'true',
      if (estateAgencyRegistration?.trim().isNotEmpty == true)
        'estate_agency_registration': estateAgencyRegistration!.trim(),
      if (agencyName?.trim().isNotEmpty == true)
        'agency_name': agencyName!.trim(),
      if (contactDetails?.trim().isNotEmpty == true)
        'contact_details': contactDetails!.trim(),
    });
    request.files.add(
      http.MultipartFile.fromBytes(
        'id_front_document',
        idFrontBytes,
        filename: _safeFilename(idFrontName, 'id-front.jpg'),
        contentType: _mediaTypeFor(idFrontMimeType, idFrontName),
      ),
    );
    request.files.add(
      http.MultipartFile.fromBytes(
        'id_back_document',
        idBackBytes,
        filename: _safeFilename(idBackName, 'id-back.jpg'),
        contentType: _mediaTypeFor(idBackMimeType, idBackName),
      ),
    );
    if (ownershipBytes != null && ownershipBytes.isNotEmpty) {
      final filename = _safeFilename(ownershipName, 'ownership.jpg');
      request.files.add(
        http.MultipartFile.fromBytes(
          'ownership_or_authorization_document',
          ownershipBytes,
          filename: filename,
          contentType: _mediaTypeFor(ownershipMimeType, filename),
        ),
      );
    }
    final response = await http.Response.fromStream(await request.send());
    return VerificationItem.fromJson(_decode(response));
  }

  Future<AuthSession> me(String token) async {
    final body = await _get('auth/me/', token: token);
    return AuthSession(
      token: token,
      user: AccountUser.fromJson(
        body['user'] as Map<String, dynamic>,
        body['account'] as Map<String, dynamic>?,
      ),
      account: AccountContext.fromJson(body['account'] as Map<String, dynamic>),
    );
  }

  Future<PlatformSnapshot> snapshot({
    String? token,
    bool isAdmin = false,
  }) async {
    if (isAdmin) {
      final response = await _get('verifications/', token: token);
      return PlatformSnapshot.empty().copyWith(
        verifications: _results(
          response,
        ).map(VerificationItem.fromJson).toList(),
      );
    }

    final publicResponses = await Future.wait([
      _get('properties/', token: token),
      _get('services/', token: token),
      _get('jobs/', token: token),
    ]);
    final propertyPage = _page(publicResponses[0], PropertyListing.fromJson);
    final servicePage = _page(publicResponses[1], ServiceListing.fromJson);
    final jobPage = _page(publicResponses[2], JobPosting.fromJson);
    final properties = propertyPage.items;
    final services = servicePage.items;
    final jobs = jobPage.items;

    if (token == null || token.isEmpty) {
      return PlatformSnapshot.empty().copyWith(
        properties: properties,
        services: services,
        jobs: jobs,
        hasMoreProperties: propertyPage.hasMore,
        hasMoreServices: servicePage.hasMore,
        hasMoreJobs: jobPage.hasMore,
      );
    }

    final responses = await Future.wait([
      _get('applications/', token: token),
      _get('verifications/', token: token),
      _get('conversations/', token: token),
      _get('calls/', token: token),
      _get('viewings/', token: token),
      _get('saved-properties/', token: token),
      _get('notifications/', token: token),
      _get('tenant/comparisons/', token: token),
      _get('tenant/saved-searches/', token: token),
      _get('service-requests/', token: token),
      _get('job-applications/', token: token),
    ]);

    return PlatformSnapshot(
      properties: properties,
      applications: _results(
        responses[0],
      ).map(ApplicationItem.fromJson).toList(),
      verifications: _results(
        responses[1],
      ).map(VerificationItem.fromJson).toList(),
      conversations: _results(
        responses[2],
      ).map(ConversationItem.fromJson).toList(),
      calls: _results(responses[3]).map(CallLogItem.fromJson).toList(),
      viewings: _results(responses[4]).map(ViewingItem.fromJson).toList(),
      savedProperties: _results(
        responses[5],
      ).map(PropertyListing.fromJson).toList(),
      notifications: _results(
        responses[6],
      ).map(NotificationItem.fromJson).toList(),
      comparisonProperties: _results(
        responses[7],
      ).map(PropertyListing.fromJson).toList(),
      comparisonSuggestions:
          (responses[7]['suggestions'] as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>()
              .map(ComparisonSuggestion.fromJson)
              .toList(),
      savedSearches: _results(
        responses[8],
      ).map(SavedSearchItem.fromJson).toList(),
      services: services,
      serviceRequests: _results(
        responses[9],
      ).map(ServiceRequestItem.fromJson).toList(),
      jobs: jobs,
      jobApplications: _results(
        responses[10],
      ).map(JobApplicationItem.fromJson).toList(),
      hasMoreProperties: propertyPage.hasMore,
      hasMoreServices: servicePage.hasMore,
      hasMoreJobs: jobPage.hasMore,
    );
  }

  Future<ApiPage<PropertyListing>> nextPropertiesPage(
    String? token,
    String beforeId,
  ) async => _page(
    await _get(
      'properties/',
      token: token,
      query: {'limit': '50', 'before_id': beforeId},
    ),
    PropertyListing.fromJson,
  );

  Future<ApiPage<ServiceListing>> nextServicesPage(
    String? token,
    String beforeId,
  ) async => _page(
    await _get(
      'services/',
      token: token,
      query: {'limit': '50', 'before_id': beforeId},
    ),
    ServiceListing.fromJson,
  );

  Future<ApiPage<JobPosting>> nextJobsPage(
    String? token,
    String beforeId,
  ) async => _page(
    await _get(
      'jobs/',
      token: token,
      query: {'limit': '50', 'before_id': beforeId},
    ),
    JobPosting.fromJson,
  );

  Future<Map<String, dynamic>> adminDashboard(String token) =>
      _get('admin/dashboard/', token: token);

  Future<List<Map<String, dynamic>>> adminUsers(String token) async =>
      _results(await _get('users/', token: token));

  Future<void> deactivateAdminUser({
    required String token,
    required String userId,
  }) => _delete('users/$userId/', token: token);

  Future<void> setAdminUserActive({
    required String token,
    required String userId,
    required bool active,
  }) async {
    await _patch('users/$userId/', token: token, body: {'active': active});
  }

  Future<List<VerificationItem>> adminFailedLandlordVerifications(
    String token,
  ) async => _results(
    await _get('verifications/', token: token),
  ).map(VerificationItem.fromJson).toList();

  Future<Map<String, dynamic>> reviewAdminVerification({
    required String token,
    required String verificationId,
    required String status,
  }) => _post(
    'verifications/$verificationId/review/',
    token: token,
    body: {'status': status},
  );

  Future<Uint8List> adminVerificationDocument({
    required String token,
    required String verificationId,
    required String documentType,
  }) async {
    final response = await _client.get(
      AppConfig.apiUri(
        'verifications/$verificationId/documents/$documentType/',
      ),
      headers: _headers(token),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _decode(response);
    }
    return response.bodyBytes;
  }

  Future<PlatformSnapshot> comparisonsSnapshot(String token) async {
    final body = await _get('tenant/comparisons/', token: token);
    return PlatformSnapshot.empty().copyWith(
      comparisonProperties: _results(
        body,
      ).map(PropertyListing.fromJson).toList(),
      comparisonSuggestions: (body['suggestions'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ComparisonSuggestion.fromJson)
          .toList(),
    );
  }

  Future<List<SavedSearchItem>> savedSearchesSnapshot(String token) async =>
      _results(
        await _get('tenant/saved-searches/', token: token),
      ).map(SavedSearchItem.fromJson).toList(growable: false);

  Future<void> toggleComparison({
    required String token,
    required String propertyId,
  }) async {
    await _post(
      'tenant/comparisons/',
      token: token,
      body: {'property_id': propertyId},
    );
  }

  Future<void> clearComparisons({required String token}) {
    return _delete('tenant/comparisons/', token: token);
  }

  Future<SavedSearchItem> saveSearch({
    required String token,
    required String query,
    String? name,
    Map<String, dynamic>? criteria,
  }) async {
    final body = await _post(
      'tenant/saved-searches/',
      token: token,
      body: {'query': query, 'name': ?name, 'criteria': ?criteria},
    );
    return SavedSearchItem.fromJson(body);
  }

  Future<SavedSearchItem> updateSavedSearch({
    required String token,
    required String searchId,
    required bool isActive,
  }) async {
    final body = await _patch(
      'tenant/saved-searches/$searchId/',
      token: token,
      body: {'is_active': isActive},
    );
    return SavedSearchItem.fromJson(body);
  }

  Future<void> deleteSavedSearch({
    required String token,
    required String searchId,
  }) {
    return _delete('tenant/saved-searches/$searchId/', token: token);
  }

  Future<AffordabilityResult> propertyAffordability({
    required String token,
    required String propertyId,
    required String monthlyIncome,
    String monthlyCommitments = '0',
    String savingsAvailable = '0',
  }) async {
    final body = await _post(
      'properties/$propertyId/affordability/',
      token: token,
      body: {
        'monthly_income': monthlyIncome,
        'monthly_commitments': monthlyCommitments,
        'savings_available': savingsAvailable,
      },
    );
    return AffordabilityResult.fromJson(body);
  }

  Future<List<ComparisonSuggestion>> propertyComparisonSuggestions({
    required String token,
    required String propertyId,
  }) async {
    final body = await _get(
      'properties/$propertyId/comparison-suggestions/',
      token: token,
    );
    return (body['results'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(ComparisonSuggestion.fromJson)
        .toList(growable: false);
  }

  Future<List<ApplicationItem>> applicationsSnapshot(String token) async =>
      _results(
        await _get('applications/', token: token),
      ).map(ApplicationItem.fromJson).toList(growable: false);

  Future<List<ViewingItem>> viewingsSnapshot(String token) async => _results(
    await _get('viewings/', token: token),
  ).map(ViewingItem.fromJson).toList(growable: false);

  Future<List<ServiceRequestItem>> serviceRequestsSnapshot(
    String token,
  ) async => _results(
    await _get('service-requests/', token: token),
  ).map(ServiceRequestItem.fromJson).toList(growable: false);

  Future<List<JobApplicationItem>> jobApplicationsSnapshot(
    String token,
  ) async => _results(
    await _get('job-applications/', token: token),
  ).map(JobApplicationItem.fromJson).toList(growable: false);

  Future<void> markNotificationRead({
    required String token,
    required String notificationId,
  }) async {
    await _post(
      'notifications/$notificationId/read/',
      token: token,
      body: const {},
    );
  }

  Future<void> markAllNotificationsRead({required String token}) async {
    await _post('notifications/read-all/', token: token, body: const {});
  }

  Future<void> deleteNotification({
    required String token,
    required String notificationId,
  }) async {
    await _delete('notifications/$notificationId/', token: token);
  }

  Future<void> clearNotifications({required String token}) async {
    await _delete('notifications/', token: token);
  }

  Future<List<PropertyListing>> searchProperties({
    String? token,
    String? query,
    String? city,
    String? suburb,
    String? type,
  }) async => (await searchPropertiesPage(
    token: token,
    query: query,
    city: city,
    suburb: suburb,
    type: type,
  )).items;

  Future<ApiPage<PropertyListing>> searchPropertiesPage({
    String? token,
    String? query,
    String? city,
    String? suburb,
    String? type,
  }) async => _page(
    await _get(
      'properties/',
      token: token,
      query: {'search': query, 'city': city, 'suburb': suburb, 'type': type},
    ),
    PropertyListing.fromJson,
  );

  Future<List<Map<String, dynamic>>> searchLocations(String query) async {
    final response = await _get('locations/search/', query: {'q': query});
    return (response['results'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList(growable: false);
  }

  Future<AiSearchResponse> aiPropertySearch({
    String? token,
    required String query,
    String scope = 'discover',
    String? sessionId,
  }) async {
    final body = await _post(
      'ai/property-search/',
      token: token,
      body: {
        'query': query,
        'scope': scope,
        if (sessionId != null && sessionId.isNotEmpty) 'session_id': sessionId,
      },
    );
    return AiSearchResponse.fromJson(body);
  }

  Future<PropertyListing> createProperty(
    String token,
    PropertyDraft draft,
  ) async {
    final body = await _post('properties/', token: token, body: draft.toJson());
    return PropertyListing.fromJson(body);
  }

  Future<PropertyListing> updateProperty(
    String token,
    String propertyId,
    PropertyDraft draft,
  ) async {
    final body = await _patch(
      'properties/$propertyId/',
      token: token,
      body: draft.toJson(),
    );
    return PropertyListing.fromJson(body);
  }

  Future<PropertyListing> confirmPropertyAvailability(
    String token,
    String propertyId, {
    String action = 'available',
    DateTime? availableFrom,
  }) async {
    final body = await _post(
      'properties/$propertyId/availability/',
      token: token,
      body: {
        'action': action,
        if (availableFrom != null)
          'available_from': availableFrom.toIso8601String().split('T').first,
      },
    );
    return PropertyListing.fromJson(body);
  }

  Future<void> deleteProperty(String token, String propertyId) async {
    await _delete('properties/$propertyId/', token: token);
  }

  Future<ServiceListing> createService(
    String token,
    Map<String, dynamic> payload,
  ) async {
    final body = await _post('services/', token: token, body: payload);
    return ServiceListing.fromJson(body);
  }

  Future<ServiceListing> updateService(
    String token,
    String serviceId,
    Map<String, dynamic> payload,
  ) async {
    final body = await _patch(
      'services/$serviceId/',
      token: token,
      body: payload,
    );
    return ServiceListing.fromJson(body);
  }

  Future<void> deleteService(String token, String serviceId) async {
    await _delete('services/$serviceId/', token: token);
  }

  Future<ServiceRequestItem> requestService(
    String token,
    String serviceId,
    String message,
  ) async {
    final body = await _post(
      'services/$serviceId/requests/',
      token: token,
      body: {'message': message},
    );
    return ServiceRequestItem.fromJson(body);
  }

  Future<ServiceRequestItem> updateServiceRequest(
    String token,
    String requestId,
    String status,
  ) async {
    final body = await _patch(
      'service-requests/$requestId/',
      token: token,
      body: {'status': status},
    );
    return ServiceRequestItem.fromJson(body);
  }

  Future<JobPosting> createJob(
    String token,
    Map<String, dynamic> payload,
  ) async {
    final body = await _post('jobs/', token: token, body: payload);
    return JobPosting.fromJson(body);
  }

  Future<JobPosting> updateJob(
    String token,
    String jobId,
    Map<String, dynamic> payload,
  ) async {
    final body = await _patch('jobs/$jobId/', token: token, body: payload);
    return JobPosting.fromJson(body);
  }

  Future<void> deleteJob(String token, String jobId) async {
    await _delete('jobs/$jobId/', token: token);
  }

  Future<JobApplicationItem> applyToJob(
    String token,
    String jobId,
    String coverMessage,
  ) async {
    final body = await _post(
      'jobs/$jobId/applications/',
      token: token,
      body: {'cover_message': coverMessage},
    );
    return JobApplicationItem.fromJson(body);
  }

  Future<JobApplicationItem> updateJobApplication(
    String token,
    String applicationId,
    String status,
  ) async {
    final body = await _patch(
      'job-applications/$applicationId/',
      token: token,
      body: {'status': status},
    );
    return JobApplicationItem.fromJson(body);
  }

  Future<void> toggleSavedProperty(
    String token,
    String propertyId, {
    required bool saved,
  }) async {
    final path = 'properties/$propertyId/save/';
    if (saved) {
      await _post(path, token: token, body: const {});
    } else {
      await _delete(path, token: token);
    }
  }

  Future<int> recordPropertyView(String propertyId) async {
    final result = await _post('properties/$propertyId/view/', body: const {});
    return int.tryParse('${result['views_count'] ?? 0}') ?? 0;
  }

  Future<Map<String, dynamic>> togglePropertyLike(
    String token,
    String propertyId, {
    required bool liked,
  }) async {
    final path = 'properties/$propertyId/like/';
    if (liked) {
      return _post(path, token: token, body: const {});
    }
    final response = await _client.delete(
      AppConfig.apiUri(path),
      headers: _headers(token),
    );
    return _decode(response);
  }

  Future<Map<String, dynamic>> propertyLikeStatus(
    String token,
    String propertyId,
  ) async {
    return _get('properties/$propertyId/like/', token: token);
  }

  Future<List<PropertyCommentItem>> propertyComments(
    String token,
    String propertyId,
  ) async {
    final body = await _get('properties/$propertyId/comments/', token: token);
    return _results(body).map(PropertyCommentItem.fromJson).toList();
  }

  Future<PropertyCommentItem> createPropertyComment(
    String token,
    String propertyId,
    String body, {
    String? parentId,
  }) async {
    final response = await _post(
      'properties/$propertyId/comments/',
      token: token,
      body: {'body': body, 'parent_id': ?parentId},
    );
    return PropertyCommentItem.fromJson(response);
  }

  Future<PropertyCommentItem> editPropertyComment(
    String token,
    String propertyId,
    String commentId,
    String body,
  ) async {
    final response = await _patch(
      'properties/$propertyId/comments/$commentId/',
      token: token,
      body: {'body': body},
    );
    return PropertyCommentItem.fromJson(response);
  }

  Future<void> deletePropertyComment(
    String token,
    String propertyId,
    String commentId,
  ) async {
    await _delete('properties/$propertyId/comments/$commentId/', token: token);
  }

  Future<Map<String, dynamic>> toggleSupplierFollow(
    String token,
    String supplierId, {
    required bool following,
  }) async {
    final path = 'users/$supplierId/follow/';
    if (following) return _post(path, token: token, body: const {});
    final response = await _client.delete(
      AppConfig.apiUri(path),
      headers: _headers(token),
    );
    return _decode(response);
  }

  Future<Map<String, dynamic>> supplierFollowStatus(
    String token,
    String supplierId,
  ) async {
    return _get('users/$supplierId/follow/', token: token);
  }

  Future<List<PropertyListing>> followedProperties(String token) async {
    final body = await _get('followed-properties/', token: token);
    return _results(body).map(PropertyListing.fromJson).toList();
  }

  Future<ViewingItem> requestViewing(
    String token,
    String propertyId,
    DateTime scheduledFor,
  ) async {
    final body = await _post(
      'viewings/',
      token: token,
      body: {
        'property_id': propertyId,
        'scheduled_for': scheduledFor.toIso8601String(),
      },
    );
    return ViewingItem.fromJson(body);
  }

  Future<ViewingItem> updateViewingStatus(
    String token,
    String viewingId,
    String status,
  ) async {
    final body = await _patch(
      'viewings/$viewingId/',
      token: token,
      body: {'status': status},
    );
    return ViewingItem.fromJson(body);
  }

  Future<void> submitApplication(String token, String propertyId) async {
    await _post(
      'applications/',
      token: token,
      body: {
        'property_id': propertyId,
        'message': 'Tenant application submitted from the Flutter app.',
      },
    );
  }

  Future<ConversationItem> startConversation(
    String token,
    String propertyId,
  ) async {
    final body = await _post(
      'conversations/',
      token: token,
      body: {'property_id': propertyId},
    );
    return ConversationItem.fromJson(body);
  }

  Future<CallLogItem> startCall(
    String token,
    String conversationId, {
    required CallMode mode,
  }) async {
    final body = await _post(
      'conversations/$conversationId/calls/',
      token: token,
      body: {'mode': mode.name},
    );
    return CallLogItem.fromJson(body);
  }

  Future<CallLogItem> endCall(
    String token,
    String conversationId,
    String callId, {
    String status = 'ended',
  }) async {
    final body = await _patch(
      'conversations/$conversationId/calls/$callId/',
      token: token,
      body: {'status': status},
    );
    return CallLogItem.fromJson(body);
  }

  Future<ConversationItem> holdProperty(String token, String propertyId) async {
    final body = await _post(
      'properties/$propertyId/hold/',
      token: token,
      body: const {},
    );
    return ConversationItem.fromJson(
      body['conversation'] as Map<String, dynamic>,
    );
  }

  Future<PropertyListing> uploadPropertyPhoto({
    required String token,
    required String propertyId,
    required Uint8List bytes,
    required String filename,
    String? mimeType,
  }) async {
    final request =
        http.MultipartRequest(
            'POST',
            AppConfig.apiUri('properties/$propertyId/photos/'),
          )
          ..headers.addAll(_multipartHeaders(token))
          ..fields['caption'] = filename
          ..files.add(
            http.MultipartFile.fromBytes(
              'image',
              bytes,
              filename: filename,
              contentType: _mediaTypeFor(mimeType, filename),
            ),
          );
    final response = await http.Response.fromStream(await request.send());
    _decode(response);
    return PropertyListing.fromJson(
      await _get('properties/$propertyId/', token: token),
    );
  }

  Future<PropertyListing> uploadPropertyVideo({
    required String token,
    required String propertyId,
    required Uint8List bytes,
    required String filename,
    String? mimeType,
  }) async {
    final request =
        http.MultipartRequest(
            'POST',
            AppConfig.apiUri('properties/$propertyId/videos/'),
          )
          ..headers.addAll(_multipartHeaders(token))
          ..fields['caption'] = filename
          ..files.add(
            http.MultipartFile.fromBytes(
              'video',
              bytes,
              filename: filename,
              contentType: _mediaTypeFor(mimeType, filename),
            ),
          );
    final response = await http.Response.fromStream(await request.send());
    _decode(response);
    return PropertyListing.fromJson(
      await _get('properties/$propertyId/', token: token),
    );
  }

  Future<Map<String, dynamic>> sendMessageAttachment({
    required String token,
    required String conversationId,
    required Uint8List bytes,
    required String filename,
    required String attachmentType,
    String? mimeType,
    String body = '',
  }) async {
    final request =
        http.MultipartRequest(
            'POST',
            AppConfig.apiUri('conversations/$conversationId/messages/'),
          )
          ..headers.addAll(_multipartHeaders(token))
          ..fields['body'] = body
          ..fields['attachment_type'] = attachmentType
          ..fields['attachment_name'] = filename
          ..fields['client_message_id'] =
              'flutter-media-${DateTime.now().microsecondsSinceEpoch}'
          ..files.add(
            http.MultipartFile.fromBytes(
              'attachment',
              bytes,
              filename: filename,
              contentType: _mediaTypeFor(mimeType, filename),
            ),
          );
    final response = await http.Response.fromStream(await request.send());
    return _decode(response);
  }

  Future<ChatMessageItem> sendMessage(
    String token,
    String conversationId,
    String body,
  ) async {
    final message = await _post(
      'conversations/$conversationId/messages/',
      token: token,
      body: {
        'body': body,
        'client_message_id': 'flutter-${DateTime.now().microsecondsSinceEpoch}',
      },
    );
    return ChatMessageItem.fromJson(message);
  }

  Future<void> deleteConversationMessage(
    String token,
    String conversationId,
    String messageId,
  ) async {
    await _delete(
      'conversations/$conversationId/messages/$messageId/',
      token: token,
    );
  }

  Future<void> hideConversation(String token, String conversationId) async {
    await _delete('conversations/$conversationId/', token: token);
  }

  Future<void> editConversationMessage(
    String token,
    String conversationId,
    String messageId,
    String body,
  ) async {
    await _patch(
      'conversations/$conversationId/messages/$messageId/',
      token: token,
      body: {'body': body},
    );
  }

  Future<void> blockConversationUser(
    String token,
    String conversationId,
    String blockedUserId,
  ) async {
    await _post(
      'conversations/$conversationId/block/',
      token: token,
      body: {'blocked_user_id': blockedUserId},
    );
  }

  Future<void> reportConversationMessage(
    String token,
    String conversationId,
    String messageId, {
    String reason = 'inappropriate',
    String details = '',
  }) async {
    await _post(
      'conversations/$conversationId/report/',
      token: token,
      body: {'message_id': messageId, 'reason': reason, 'details': details},
    );
  }

  Future<Map<String, dynamic>> _get(
    String path, {
    String? token,
    Map<String, String?> query = const {},
  }) async {
    final response = await _client.get(
      AppConfig.apiUri(path, query),
      headers: _headers(token),
    );
    return _decode(response);
  }

  Future<ConversationMessagePage> conversationMessages(
    String token,
    String conversationId, {
    String? beforeId,
    int limit = 50,
  }) async {
    final body = await _get(
      'conversations/$conversationId/messages/',
      token: token,
      query: {'limit': '$limit', 'before_id': beforeId},
    );
    return ConversationMessagePage(
      messages: _results(body).map(ChatMessageItem.fromJson).toList(),
      hasMore: body['has_more'] == true,
      nextBeforeId: body['next_before_id']?.toString(),
    );
  }

  Future<ConversationItem> conversationDetail(
    String token,
    String conversationId,
  ) async => ConversationItem.fromJson(
    await _get('conversations/$conversationId/', token: token),
  );

  Future<Map<String, dynamic>> _post(
    String path, {
    String? token,
    required Map<String, dynamic> body,
  }) async {
    final response = await _client.post(
      AppConfig.apiUri(path),
      headers: _headers(token),
      body: jsonEncode(body),
    );
    return _decode(response);
  }

  Future<Map<String, dynamic>> _patch(
    String path, {
    required String token,
    required Map<String, dynamic> body,
  }) async {
    final response = await _client.patch(
      AppConfig.apiUri(path),
      headers: _headers(token),
      body: jsonEncode(body),
    );
    return _decode(response);
  }

  Future<void> _delete(String path, {required String token}) async {
    final response = await _client.delete(
      AppConfig.apiUri(path),
      headers: _headers(token),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _decode(response);
    }
  }

  Map<String, String> _headers(String? token) {
    return {
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  Map<String, String> _multipartHeaders(String token) {
    return {
      'Accept': 'application/json',
      if (token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  MediaType _mediaTypeFor(String? mimeType, String filename) {
    final cleanMime = (mimeType ?? '').split(';').first.trim().toLowerCase();
    if (cleanMime.contains('/')) {
      final parts = cleanMime.split('/');
      return MediaType(parts.first, parts.last);
    }
    final lowerName = filename.toLowerCase();
    if (lowerName.endsWith('.png')) return MediaType('image', 'png');
    if (lowerName.endsWith('.webp')) return MediaType('image', 'webp');
    if (lowerName.endsWith('.jpg') || lowerName.endsWith('.jpeg')) {
      return MediaType('image', 'jpeg');
    }
    return MediaType('image', 'jpeg');
  }

  String _safeFilename(String? value, String fallback) {
    final clean = (value?.trim().isNotEmpty == true ? value!.trim() : fallback)
        .replaceAll(RegExp(r'[/\\]'), '_');
    return clean.isEmpty ? fallback : clean;
  }

  Map<String, dynamic> _decode(http.Response response) {
    final text = response.body.trim();
    late final Map<String, dynamic> body;
    try {
      final decoded = text.isEmpty ? <String, dynamic>{} : jsonDecode(text);
      if (decoded is! Map) throw const FormatException();
      body = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw ApiException(
        response.statusCode >= 200 && response.statusCode < 300
            ? 'The server returned an invalid response. Please try again.'
            : 'The server returned an invalid error response (${response.statusCode}).',
        response.statusCode,
      );
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return body;
    }
    final errors = body['errors'];
    final message = errors is List && errors.isNotEmpty
        ? errors.join('\n')
        : '${body['error'] ?? 'API request failed'}';
    throw ApiException(message, response.statusCode);
  }

  AuthSession _authSessionFromBody(Map<String, dynamic> body) {
    final tokens = body['tokens'] as Map<String, dynamic>?;
    final token = '${tokens?['access'] ?? ''}';
    if (token.isEmpty) {
      throw const ApiException(
        'The account service did not return an access token.',
      );
    }
    return AuthSession(
      token: token,
      refreshToken: '${tokens?['refresh'] ?? ''}'.trim().isEmpty
          ? null
          : '${tokens?['refresh']}'.trim(),
      user: AccountUser.fromJson(
        body['user'] as Map<String, dynamic>,
        body['account'] as Map<String, dynamic>?,
      ),
      account: body['account'] is Map<String, dynamic>
          ? AccountContext.fromJson(body['account'] as Map<String, dynamic>)
          : AccountContext.guest(),
    );
  }

  List<Map<String, dynamic>> _results(Map<String, dynamic> response) {
    final rawResults = response['results'];
    if (rawResults is! List) return const [];
    return rawResults
        .whereType<Map>()
        .map((result) => Map<String, dynamic>.from(result))
        .toList();
  }

  ApiPage<T> _page<T>(
    Map<String, dynamic> response,
    T Function(Map<String, dynamic>) decode,
  ) => ApiPage<T>(
    items: _results(response).map(decode).toList(growable: false),
    hasMore: response['has_more'] == true,
  );
}
