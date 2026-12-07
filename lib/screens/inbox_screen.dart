import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:provider/provider.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../models/rental_models.dart';
import 'property_detail_screen.dart';
import '../services/property24_api.dart';
import '../state/property24_state.dart';
import '../theme/app_theme.dart';
import '../widgets/async_value_view.dart';
import 'live_call_screen.dart';

class InboxScreen extends StatefulWidget {
  const InboxScreen({super.key});

  @override
  State<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends State<InboxScreen> {
  String _query = '';
  String _filter = 'All';
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<Property24State>();
    final conversations =
        state.snapshot.conversations.where((conversation) {
          final property = _propertyFor(state, conversation);
          final haystack = [
            conversation.title,
            conversation.preview,
            property?.title ?? '',
            property?.heroLocation ?? '',
          ].join(' ').toLowerCase();
          final matchesQuery =
              _query.trim().isEmpty || haystack.contains(_query.toLowerCase());
          final matchesFilter =
              _filter == 'All' ||
              (_filter == 'Unread' && conversation.unreadCount > 0);
          return matchesQuery && matchesFilter;
        }).toList()..sort((first, second) {
          final firstDate = first.updatedAtDate;
          final secondDate = second.updatedAtDate;
          if (firstDate == null) return secondDate == null ? 0 : 1;
          if (secondDate == null) return -1;
          return secondDate.compareTo(firstDate);
        });

    return SafeArea(
      bottom: false,
      child: LoadingOverlay(
        child: RefreshIndicator(
          onRefresh: state.refresh,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 120),
            children: [
              Text(
                'Chats',
                style: TextStyle(
                  fontFamily: 'Bricolage Grotesque',
                  color: AppTheme.textPrimary,
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.6,
                ),
              ),
              const SizedBox(height: 14),
              Container(
                height: 42,
                decoration: BoxDecoration(
                  color: AppTheme.bgSurface,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: TextField(
                  controller: _searchController,
                  onChanged: (value) => setState(() => _query = value),
                  textInputAction: TextInputAction.search,
                  style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'Search conversations',
                    hintStyle: TextStyle(
                      color: AppTheme.textMuted,
                      fontSize: 13,
                    ),
                    prefixIcon: Icon(
                      CupertinoIcons.search,
                      color: AppTheme.textMuted,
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
                              color: AppTheme.textMuted,
                              size: 18,
                            ),
                          ),
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Container(
                height: 38,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: AppTheme.bgSurface,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    for (final filter in const ['All', 'Unread'])
                      Expanded(
                        child: _ChatFilter(
                          label: filter,
                          selected: _filter == filter,
                          onTap: () => setState(() => _filter = filter),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              const ErrorBanner(),
              if (conversations.isEmpty)
                const EmptyState(
                  icon: CupertinoIcons.chat_bubble_2,
                  title: 'No conversations yet',
                  body:
                      'Messages about your property enquiries will appear here.',
                )
              else
                for (var index = 0; index < conversations.length; index++) ...[
                  _ConversationTile(
                    conversation: conversations[index],
                    currentUserId: state.user?.id,
                    state: state,
                    property: _propertyFor(state, conversations[index]),
                    onHide: () =>
                        _hideConversation(state, conversations[index]),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ConversationScreen(
                          conversation: conversations[index],
                          property: _propertyFor(state, conversations[index]),
                        ),
                      ),
                    ),
                  ),
                  if (index != conversations.length - 1)
                    Padding(
                      padding: const EdgeInsets.only(left: 68),
                      child: Divider(height: 1, color: AppTheme.border),
                    ),
                ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _hideConversation(
    Property24State state,
    ConversationItem conversation,
  ) async {
    try {
      await state.hideConversation(conversation.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Chat hidden from your inbox')),
        );
      }
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    }
  }

  PropertyListing? _propertyFor(
    Property24State state,
    ConversationItem conversation,
  ) {
    for (final property in state.snapshot.properties) {
      if (property.id == conversation.propertyId) {
        return state.currentProperty(property);
      }
    }
    for (final property in state.snapshot.savedProperties) {
      if (property.id == conversation.propertyId) {
        return state.currentProperty(property);
      }
    }
    return null;
  }
}

AccountUser? _otherParticipant(
  ConversationItem conversation,
  String? currentUserId,
) {
  for (final participant in conversation.participants) {
    if (participant.id != currentUserId) return participant;
  }
  return conversation.participants.isEmpty
      ? null
      : conversation.participants.first;
}

class _ChatFilter extends StatelessWidget {
  const _ChatFilter({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppTheme.bgCard : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 5,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({
    required this.conversation,
    required this.currentUserId,
    required this.state,
    required this.property,
    required this.onHide,
    required this.onTap,
  });

  final ConversationItem conversation;
  final String? currentUserId;
  final Property24State state;
  final PropertyListing? property;
  final VoidCallback onHide;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final participant = _otherParticipant(conversation, currentUserId);
    final isOnline =
        participant != null &&
        state.isUserOnline(
          participant.id,
          fallback: participant.isCurrentlyOnline,
        );
    final typingPreview = state.typingUserForConversation(conversation.id);
    final contactName = participant?.name.isNotEmpty == true
        ? participant!.name
        : conversation.title;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              _ChatAvatar(participant: participant, online: isOnline),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            contactName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 14,
                              fontWeight: conversation.unreadCount > 0
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                            ),
                          ),
                        ),
                        Text(
                          conversation.updatedAt,
                          style: TextStyle(
                            color: conversation.unreadCount > 0
                                ? AppTheme.accentTeal
                                : AppTheme.textMuted,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            typingPreview ?? conversation.preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: typingPreview != null
                                  ? AppTheme.accentTeal
                                  : conversation.unreadCount > 0
                                  ? AppTheme.textPrimary
                                  : AppTheme.textMuted,
                              fontSize: 12,
                              fontWeight: conversation.unreadCount > 0
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                        if (conversation.unreadCount > 0) ...[
                          const SizedBox(width: 8),
                          _UnreadCountBadge(count: conversation.unreadCount),
                        ],
                      ],
                    ),
                    if (property?.title.isNotEmpty == true) ...[
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Icon(
                            CupertinoIcons.house,
                            size: 11,
                            color: AppTheme.textMuted,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              property!.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppTheme.textMuted,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Conversation actions',
                onSelected: (value) {
                  if (value == 'hide') onHide();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'hide', child: Text('Hide chat')),
                ],
                icon: Icon(
                  CupertinoIcons.ellipsis,
                  color: AppTheme.textMuted,
                  size: 19,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UnreadCountBadge extends StatelessWidget {
  const _UnreadCountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary,
        borderRadius: BorderRadius.circular(count > 99 ? 12 : 20),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: TextStyle(
          color: Theme.of(context).colorScheme.onPrimary,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class ConversationScreen extends StatefulWidget {
  const ConversationScreen({
    required this.conversation,
    required this.property,
    super.key,
  });

  final ConversationItem conversation;
  final PropertyListing? property;

  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen> {
  final _message = TextEditingController();
  final _messagesScrollController = ScrollController();
  final ImagePicker _picker = ImagePicker();
  final AudioRecorder _audioRecorder = AudioRecorder();
  List<ChatMessageItem> _messages = <ChatMessageItem>[];
  bool _loading = false;
  bool _loadingOlder = false;
  bool _hasOlderMessages = false;
  bool _hasLoadedOlderPage = false;
  String? _olderMessagesCursor;
  bool _recording = false;
  bool _uploading = false;
  bool _reloadPending = false;
  bool _sending = false;
  bool _typingSent = false;
  Timer? _typingTimer;
  DateTime? _lastTypingAt;
  int _revision = -1;
  Property24State? _observedState;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadMessages());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = context.read<Property24State>();
    if (_observedState != state) {
      _observedState?.removeListener(_onStateChanged);
      _typingTimer?.cancel();
      state.joinConversation(widget.conversation.id);
      if (_typingSent) {
        _observedState?.sendLiveEvent(
          'typing',
          widget.conversation.id,
          payload: const {'is_typing': false},
        );
        _typingSent = false;
      }
      _lastTypingAt = null;
      _observedState = state..addListener(_onStateChanged);
    }
    final next = context.read<Property24State>().conversationRevision(
      widget.conversation.id,
    );
    if (next != _revision) {
      _revision = next;
      _loadMessages();
    }
  }

  @override
  void dispose() {
    _observedState?.removeListener(_onStateChanged);
    _typingTimer?.cancel();
    if (_typingSent) {
      _observedState?.sendLiveEvent(
        'typing',
        widget.conversation.id,
        payload: const {'is_typing': false},
      );
    }
    _message.dispose();
    _messagesScrollController.dispose();
    _audioRecorder.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    final state = _observedState;
    if (!mounted || state == null) return;
    final next = state.conversationRevision(widget.conversation.id);
    if (next != _revision) {
      _revision = next;
      _loadMessages();
    }
  }

  Future<void> _loadMessages() async {
    final state = context.read<Property24State>();
    if (!state.signedIn) return;
    if (_loading) {
      _reloadPending = true;
      return;
    }
    final wasNearLatest =
        !_messagesScrollController.hasClients ||
        _messagesScrollController.position.maxScrollExtent -
                _messagesScrollController.position.pixels <
            160;
    final preserveHistory = _hasLoadedOlderPage;
    final previousCursor = _olderMessagesCursor;
    final previousHasMore = _hasOlderMessages;
    if (mounted) setState(() => _loading = true);
    try {
      final page = await state.loadConversationMessages(widget.conversation.id);
      state.sendLiveEvent('delivered', widget.conversation.id);
      state.sendLiveEvent('read', widget.conversation.id);
      if (mounted) {
        setState(() {
          if (preserveHistory) {
            final merged = <String, ChatMessageItem>{
              for (final message in _messages) message.id: message,
            };
            for (final message in page.messages) {
              merged[message.id] = message;
            }
            _messages = merged.values.toList()
              ..sort((a, b) {
                final aTime =
                    a.createdAtDate ?? DateTime.fromMillisecondsSinceEpoch(0);
                final bTime =
                    b.createdAtDate ?? DateTime.fromMillisecondsSinceEpoch(0);
                final byTime = aTime.compareTo(bTime);
                return byTime != 0
                    ? byTime
                    : (int.tryParse(a.id) ?? 0).compareTo(
                        int.tryParse(b.id) ?? 0,
                      );
              });
            _hasOlderMessages = previousHasMore;
            _olderMessagesCursor = previousCursor;
          } else {
            _messages = page.messages;
            _hasOlderMessages = page.hasMore;
            _olderMessagesCursor = page.nextBeforeId;
          }
        });
        if (wasNearLatest) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_messagesScrollController.hasClients) return;
            _messagesScrollController.animateTo(
              _messagesScrollController.position.maxScrollExtent,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
            );
          });
        }
      }
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
      if (_reloadPending && mounted) {
        _reloadPending = false;
        unawaited(_loadMessages());
      }
    }
  }

  Future<void> _loadOlderMessages() async {
    final cursor = _olderMessagesCursor;
    if (_loadingOlder || !_hasOlderMessages || cursor == null) return;
    final state = context.read<Property24State>();
    if (!state.signedIn) return;
    final oldPixels = _messagesScrollController.hasClients
        ? _messagesScrollController.position.pixels
        : 0.0;
    final oldMaxExtent = _messagesScrollController.hasClients
        ? _messagesScrollController.position.maxScrollExtent
        : 0.0;
    setState(() => _loadingOlder = true);
    try {
      final page = await state.loadConversationMessages(
        widget.conversation.id,
        beforeId: cursor,
      );
      if (!mounted) return;
      setState(() {
        _messages = [...page.messages, ..._messages];
        _hasOlderMessages = page.hasMore;
        _olderMessagesCursor = page.nextBeforeId;
        _hasLoadedOlderPage = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_messagesScrollController.hasClients) return;
        final extentAdded =
            _messagesScrollController.position.maxScrollExtent - oldMaxExtent;
        final target = (oldPixels + extentAdded)
            .clamp(
              _messagesScrollController.position.minScrollExtent,
              _messagesScrollController.position.maxScrollExtent,
            )
            .toDouble();
        _messagesScrollController.jumpTo(target);
      });
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<Property24State>();
    final conversation = state.snapshot.conversations.firstWhere(
      (item) => item.id == widget.conversation.id,
      orElse: () => widget.conversation,
    );
    final property = _currentProperty(state);
    final canShareLocation =
        property?.hasCoordinates == true && property?.showExactLocation == true;
    final participant = _participant(state);
    final contactName = participant?.name.isNotEmpty == true
        ? participant!.name
        : conversation.title;
    final isOnline =
        participant != null &&
        state.isUserOnline(
          participant.id,
          fallback: participant.isCurrentlyOnline,
        );
    final typingText = state.typingUserForConversation(conversation.id);
    final activeCall = state.activeCallForConversation(conversation.id);
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            _ChatAvatar(participant: participant, online: isOnline),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    contactName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    typingText ?? (isOnline ? 'online' : 'offline'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: typingText != null || isOnline
                          ? AppTheme.accentTeal
                          : AppTheme.textMuted,
                      fontSize: 11,
                      fontWeight: isOnline || typingText != null
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Voice call',
            onPressed: () => _startCall(CallMode.voice),
            icon: const Icon(CupertinoIcons.phone, size: 22),
          ),
          IconButton(
            tooltip: 'Video call',
            onPressed: () => _startCall(CallMode.video),
            icon: const Icon(CupertinoIcons.videocam, size: 23),
          ),
          PopupMenuButton<String>(
            tooltip: 'Chat options',
            onSelected: _handleChatOption,
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'contact', child: Text('Contact info')),
              PopupMenuItem(value: 'block', child: Text('Block contact')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (activeCall != null)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AppTheme.accent.withAlpha(24),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppTheme.accent.withAlpha(90)),
              ),
              child: Row(
                children: [
                  Icon(
                    activeCall.mode == CallMode.video
                        ? CupertinoIcons.videocam_fill
                        : CupertinoIcons.phone_fill,
                    color: AppTheme.accent,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      activeCall.status.toLowerCase() == 'ringing'
                          ? activeCall.initiatorId == state.user?.id
                                ? 'Calling…'
                                : 'Incoming call'
                          : '${activeCall.mode == CallMode.video ? 'Video' : 'Voice'} call active',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton(
                    onPressed: activeCall.id.isEmpty
                        ? null
                        : () => _endCall(activeCall.id),
                    child: const Text('End'),
                  ),
                ],
              ),
            ),
          if (property != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
              child: Material(
                color: AppTheme.bgCard,
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PropertyDetailScreen(property: property),
                    ),
                  ),
                  borderRadius: BorderRadius.circular(14),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                property.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppTheme.textPrimary,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                              Text(
                                property.rentLabel,
                                style: TextStyle(
                                  color: AppTheme.textSecondary,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  PropertyDetailScreen(property: property),
                            ),
                          ),
                          child: const Text('View'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            child: ListView(
              controller: _messagesScrollController,
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
              children: [
                if (_hasOlderMessages)
                  Center(
                    child: TextButton.icon(
                      onPressed: _loadingOlder ? null : _loadOlderMessages,
                      icon: _loadingOlder
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(CupertinoIcons.arrow_up),
                      label: Text(
                        _loadingOlder
                            ? 'Loading earlier messages'
                            : 'Load earlier messages',
                      ),
                    ),
                  ),
                if (_loading && _messages.isEmpty)
                  const Center(child: CircularProgressIndicator()),
                if (!_loading && _messages.isEmpty) ...[
                  const SizedBox(height: 86),
                  if (!isOnline)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 18),
                      child: Text(
                        '$contactName is offline. They will see your message when they are back.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 12,
                          height: 1.4,
                        ),
                      ),
                    ),
                  Center(
                    child: Text(
                      'Say hello to $contactName.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (conversation.phoneNumbersRevealed)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Center(
                        child: Text(
                          'Contact details shared',
                          style: TextStyle(
                            color: AppTheme.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    )
                  else ...[
                    const SizedBox(height: 5),
                    Center(
                      child: Text(
                        'Phone numbers remain hidden.',
                        style: TextStyle(
                          color: AppTheme.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                  if (property != null) ...[
                    const SizedBox(height: 18),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      children: [
                        for (final reply in const [
                          'Is it still available?',
                          'Can I view it?',
                        ])
                          ActionChip(
                            label: Text(reply),
                            onPressed: () {
                              _message.text = reply;
                              _message.selection = TextSelection.collapsed(
                                offset: reply.length,
                              );
                            },
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 36),
                ],
                for (var index = 0; index < _messages.length; index++) ...[
                  if (_messages[index].createdAtDate != null &&
                      (index == 0 ||
                          _messages[index - 1].createdAtDate == null ||
                          !isSameLocalDay(
                            _messages[index].createdAtDate!,
                            _messages[index - 1].createdAtDate!,
                          )))
                    _MessageDateDivider(
                      label: chatDateLabel(_messages[index].createdAtDate),
                    ),
                  _PersistedMessageBubble(
                    item: _messages[index],
                    mine: _messages[index].senderId == state.user?.id,
                    onLongPress: () => _showMessageActions(_messages[index]),
                  ),
                ],
              ],
            ),
          ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              decoration: BoxDecoration(
                color: AppTheme.bgCard,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: AppTheme.border),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withAlpha(14),
                    blurRadius: 16,
                    offset: const Offset(0, 5),
                  ),
                ],
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Add photo or video',
                    onPressed: _uploading ? null : _showAttachmentSheet,
                    icon: const Icon(CupertinoIcons.add),
                    color: AppTheme.textSecondary,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 44,
                      height: 46,
                    ),
                    iconSize: 23,
                  ),
                  if (canShareLocation)
                    IconButton(
                      tooltip: 'Share location',
                      onPressed: _uploading || _sending
                          ? null
                          : () async {
                              await state.shareLocation(
                                widget.conversation.id,
                                property: property!,
                              );
                              await _loadMessages();
                            },
                      icon: const Icon(CupertinoIcons.location),
                      color: AppTheme.textSecondary,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 42,
                        height: 46,
                      ),
                      iconSize: 21,
                    ),
                  Expanded(
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 46),
                      decoration: BoxDecoration(
                        color: AppTheme.bgSurface,
                        borderRadius: BorderRadius.circular(22),
                      ),
                      child: TextField(
                        controller: _message,
                        minLines: 1,
                        maxLines: 3,
                        onChanged: _sendTypingStatus,
                        textCapitalization: TextCapitalization.sentences,
                        textInputAction: TextInputAction.newline,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: 14,
                          height: 1.25,
                        ),
                        decoration: InputDecoration(
                          hintText: _recording
                              ? 'Recording voice message…'
                              : 'Message',
                          border: InputBorder.none,
                          prefixIcon: IconButton(
                            tooltip: 'Emoji',
                            onPressed: _showEmojiPicker,
                            icon: const Icon(CupertinoIcons.smiley),
                            color: AppTheme.textSecondary,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(
                              width: 40,
                              height: 44,
                            ),
                            iconSize: 21,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _message,
                    builder: (context, value, child) {
                      final hasText = value.text.trim().isNotEmpty;
                      return Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: hasText
                              ? AppTheme.accent
                              : _recording
                              ? const Color(0xffd92d45)
                              : AppTheme.accent,
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          tooltip: hasText
                              ? 'Send'
                              : (_recording
                                    ? 'Stop recording'
                                    : 'Record audio'),
                          onPressed: _uploading || _sending
                              ? null
                              : hasText
                              ? _send
                              : _toggleRecording,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 46,
                            height: 46,
                          ),
                          icon: Icon(
                            hasText
                                ? CupertinoIcons.arrow_up
                                : (_recording
                                      ? CupertinoIcons.stop_fill
                                      : CupertinoIcons.mic),
                            size: 23,
                            color: Colors.white,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _sendTypingStatus(String value) {
    final state = _observedState;
    if (state == null) return;
    if (value.trim().isEmpty) {
      _typingTimer?.cancel();
      _lastTypingAt = null;
      if (_typingSent) {
        state.sendLiveEvent(
          'typing',
          widget.conversation.id,
          payload: const {'is_typing': false},
        );
        _typingSent = false;
      }
      return;
    }
    _lastTypingAt = DateTime.now();
    if (!_typingSent) {
      state.sendLiveEvent(
        'typing',
        widget.conversation.id,
        payload: const {'is_typing': true},
      );
      _typingSent = true;
      _scheduleTypingRefresh();
    }
  }

  void _scheduleTypingRefresh() {
    _typingTimer?.cancel();
    _typingTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted || !_typingSent) return;
      final lastTypingAt = _lastTypingAt;
      if (lastTypingAt == null ||
          DateTime.now().difference(lastTypingAt) >=
              const Duration(seconds: 3)) {
        _observedState?.sendLiveEvent(
          'typing',
          widget.conversation.id,
          payload: const {'is_typing': false},
        );
        _typingSent = false;
        return;
      }
      _observedState?.sendLiveEvent(
        'typing',
        widget.conversation.id,
        payload: const {'is_typing': true},
      );
      _scheduleTypingRefresh();
    });
  }

  AccountUser? _participant(Property24State state) {
    final conversation = state.snapshot.conversations.firstWhere(
      (item) => item.id == widget.conversation.id,
      orElse: () => widget.conversation,
    );
    for (final participant in conversation.participants) {
      if (participant.id != state.user?.id) return participant;
    }
    return conversation.participants.isEmpty
        ? null
        : conversation.participants.first;
  }

  Future<void> _showMessageActions(ChatMessageItem item) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            if (item.senderId == context.read<Property24State>().user?.id &&
                !item.deleted)
              ListTile(
                leading: const Icon(CupertinoIcons.pencil),
                title: const Text('Edit message'),
                onTap: () => Navigator.pop(context, 'edit'),
              ),
            if (item.senderId == context.read<Property24State>().user?.id &&
                !item.deleted)
              ListTile(
                leading: const Icon(CupertinoIcons.delete),
                title: const Text('Delete message'),
                onTap: () => Navigator.pop(context, 'delete'),
              ),
            if (item.senderId != context.read<Property24State>().user?.id)
              ListTile(
                leading: const Icon(CupertinoIcons.exclamationmark_triangle),
                title: const Text('Report message'),
                onTap: () => Navigator.pop(context, 'report'),
              ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    final state = context.read<Property24State>();
    try {
      if (action == 'delete') {
        await state.deleteConversationMessage(widget.conversation.id, item.id);
      } else if (action == 'report') {
        await state.reportConversationMessage(widget.conversation.id, item.id);
      } else if (action == 'edit') {
        final controller = TextEditingController(text: item.body);
        final body = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Edit message'),
            content: TextField(controller: controller, autofocus: true),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, controller.text.trim()),
                child: const Text('Save'),
              ),
            ],
          ),
        );
        controller.dispose();
        if (body != null && body.isNotEmpty) {
          await state.editConversationMessage(
            widget.conversation.id,
            item.id,
            body,
          );
        }
      }
      await _loadMessages();
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    }
  }

  Future<void> _startCall(CallMode mode) async {
    try {
      await LiveCallScreen.startOutgoing(
        context,
        conversation: widget.conversation,
        mode: mode,
        peerName:
            _participant(context.read<Property24State>())?.name ??
            widget.conversation.title,
      );
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              exception is CallSetupException
                  ? exception.message
                  : userFacingError(exception),
            ),
          ),
        );
      }
    }
  }

  Future<void> _endCall(String callId) async {
    try {
      await context.read<Property24State>().endCall(
        widget.conversation.id,
        callId,
      );
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    }
  }

  Future<void> _handleChatOption(String option) async {
    if (option == 'contact') {
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ChatAvatar(
                  participant: _participant(context.read<Property24State>()),
                  large: true,
                ),
                const SizedBox(height: 10),
                Text(
                  _conversationTitle(context),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (widget.property != null)
                  Text(
                    _currentProperty(context.read<Property24State>())?.title ??
                        widget.property!.title,
                    style: TextStyle(color: AppTheme.textMuted),
                  ),
              ],
            ),
          ),
        ),
      );
    } else if (option == 'block') {
      final participant = _participant(context.read<Property24State>());
      if (participant == null) return;
      try {
        await context.read<Property24State>().blockConversationUser(
          widget.conversation.id,
          participant.id,
        );
        if (mounted) Navigator.of(context).pop();
      } catch (exception) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
        }
      }
    }
  }

  String _conversationTitle(BuildContext context) {
    final state = context.read<Property24State>();
    final conversation = state.snapshot.conversations.firstWhere(
      (item) => item.id == widget.conversation.id,
      orElse: () => widget.conversation,
    );
    return conversation.title;
  }

  PropertyListing? _currentProperty(Property24State state) {
    final conversation = state.snapshot.conversations.firstWhere(
      (item) => item.id == widget.conversation.id,
      orElse: () => widget.conversation,
    );
    for (final property in state.snapshot.properties) {
      if (property.id == conversation.propertyId) {
        return state.currentProperty(property);
      }
    }
    for (final property in state.snapshot.savedProperties) {
      if (property.id == conversation.propertyId) {
        return state.currentProperty(property);
      }
    }
    final fallback = widget.property;
    return fallback == null ? null : state.currentProperty(fallback);
  }

  Future<void> _showEmojiPicker() async {
    const emojis = [
      '😀',
      '😂',
      '😍',
      '🥹',
      '😊',
      '😉',
      '👍',
      '🙏',
      '❤️',
      '🔥',
      '🎉',
      '🏠',
      '📍',
      '✨',
      '👏',
      '🤝',
      '😅',
      '🤔',
      '😮',
      '😢',
    ];
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final emoji in emojis)
                IconButton(
                  tooltip: emoji,
                  onPressed: () {
                    final value = _message.value;
                    final selection = value.selection.isValid
                        ? value.selection
                        : TextSelection.collapsed(offset: value.text.length);
                    final nextText = value.text.replaceRange(
                      selection.start,
                      selection.end,
                      emoji,
                    );
                    _message.value = value.copyWith(
                      text: nextText,
                      selection: TextSelection.collapsed(
                        offset: selection.start + emoji.length,
                      ),
                    );
                    Navigator.pop(context);
                  },
                  icon: Text(emoji, style: const TextStyle(fontSize: 25)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAttachmentSheet() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(CupertinoIcons.photo),
                title: const Text('Photo Library'),
                onTap: () => Navigator.pop(sheetContext, 'library'),
              ),
              ListTile(
                leading: const Icon(CupertinoIcons.camera),
                title: const Text('Take Photo'),
                onTap: () => Navigator.pop(sheetContext, 'camera'),
              ),
              ListTile(
                leading: const Icon(CupertinoIcons.videocam),
                title: const Text('Video'),
                onTap: () => Navigator.pop(sheetContext, 'video'),
              ),
              ListTile(
                leading: const Icon(CupertinoIcons.doc),
                title: const Text('Document'),
                onTap: () => Navigator.pop(sheetContext, 'document'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(sheetContext),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ),
      ),
    );
    if (action == 'library') {
      try {
        final file = await _picker.pickImage(
          source: ImageSource.gallery,
          imageQuality: 100,
        );
        if (file != null) await _sendAttachment(file, 'image');
      } catch (exception) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
        }
      }
    } else if (action == 'camera') {
      await _captureChatMedia(video: false);
    } else if (action == 'video') {
      await _captureChatMedia(video: true);
    } else if (action == 'document' && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Document sharing is not available yet.')),
      );
    }
  }

  Future<void> _captureChatMedia({required bool video}) async {
    try {
      final file = video
          ? await _picker.pickVideo(
              source: ImageSource.camera,
              preferredCameraDevice: CameraDevice.rear,
              maxDuration: const Duration(minutes: 2),
            )
          : await _picker.pickImage(
              source: ImageSource.camera,
              preferredCameraDevice: CameraDevice.rear,
              imageQuality: 100,
            );
      if (file != null) await _sendAttachment(file, video ? 'video' : 'image');
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    }
  }

  Future<void> _toggleRecording() async {
    try {
      if (_recording) {
        final path = await _audioRecorder.stop();
        if (mounted) setState(() => _recording = false);
        if (path != null) {
          await _sendAttachment(XFile(path, mimeType: 'audio/mp4'), 'audio');
        }
        return;
      }
      if (!await _audioRecorder.hasPermission()) {
        throw StateError('Microphone permission is required to record audio.');
      }
      final directory = await getTemporaryDirectory();
      await _audioRecorder.start(
        const RecordConfig(),
        path:
            '${directory.path}/property24-${DateTime.now().millisecondsSinceEpoch}.m4a',
      );
      if (mounted) setState(() => _recording = true);
    } catch (exception) {
      if (mounted) {
        setState(() => _recording = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    }
  }

  Future<void> _sendAttachment(XFile file, String type) async {
    if (mounted) setState(() => _uploading = true);
    try {
      await context.read<Property24State>().sendMessageAttachment(
        widget.conversation.id,
        file,
        type,
      );
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _send() async {
    final body = _message.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() => _sending = true);
    _message.clear();
    _sendTypingStatus('');
    try {
      await context.read<Property24State>().sendMessage(
        widget.conversation.id,
        body,
      );
    } catch (exception) {
      if (mounted) {
        if (_message.text.isEmpty) _message.text = body;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }
}

class _MessageDateDivider extends StatelessWidget {
  const _MessageDateDivider({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: AppTheme.bgSurface,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: AppTheme.textMuted,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _ChatAvatar extends StatelessWidget {
  const _ChatAvatar({
    required this.participant,
    this.large = false,
    this.online = false,
  });

  final AccountUser? participant;
  final bool large;
  final bool online;

  @override
  Widget build(BuildContext context) {
    final radius = large ? 38.0 : 19.0;
    return SizedBox(
      width: radius * 2,
      height: radius * 2,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          CircleAvatar(
            radius: radius,
            backgroundColor: AppTheme.bgSurface,
            backgroundImage: participant?.profilePicture.isNotEmpty == true
                ? NetworkImage(participant!.profilePicture)
                : null,
            child: participant?.profilePicture.isNotEmpty == true
                ? null
                : Icon(
                    CupertinoIcons.person_fill,
                    size: large ? 32 : 17,
                    color: AppTheme.textMuted,
                  ),
          ),
          if (online)
            Positioned(
              right: 0,
              bottom: 0,
              child: Container(
                width: large ? 15 : 13,
                height: large ? 15 : 13,
                decoration: BoxDecoration(
                  color: AppTheme.accentTeal,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppTheme.bg, width: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PersistedMessageBubble extends StatelessWidget {
  const _PersistedMessageBubble({
    required this.item,
    required this.mine,
    required this.onLongPress,
  });

  final ChatMessageItem item;
  final bool mine;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onLongPress: onLongPress,
      child: _MessageBubble(item: item, mine: mine),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.item, required this.mine});

  final ChatMessageItem item;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final attachmentType = item.attachmentType.toLowerCase();
    final hasAttachment = item.attachmentUrl.isNotEmpty;
    final isLocation =
        item.body.startsWith('Location:') ||
        item.body.startsWith('Live location:');
    final foreground = mine ? Colors.white : AppTheme.textPrimary;
    final muted = mine ? Colors.white70 : AppTheme.textMuted;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.74,
        ),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: mine ? AppTheme.accent : AppTheme.bgCard,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(mine ? 16 : 4),
            bottomRight: Radius.circular(mine ? 4 : 16),
          ),
        ),
        child: Column(
          crossAxisAlignment: mine
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            if (isLocation)
              _LocationMessage(
                text: item.body,
                foreground: foreground,
                muted: muted,
              )
            else if (hasAttachment && attachmentType == 'image')
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.network(
                  item.attachmentUrl,
                  width: 220,
                  height: 180,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => _AttachmentTile(
                    icon: CupertinoIcons.photo,
                    label: item.attachmentName.isEmpty
                        ? 'Photo unavailable'
                        : item.attachmentName,
                    foreground: foreground,
                  ),
                ),
              )
            else if (hasAttachment)
              _AttachmentTile(
                icon: attachmentType == 'video'
                    ? CupertinoIcons.play_circle_fill
                    : attachmentType == 'audio'
                    ? CupertinoIcons.waveform
                    : CupertinoIcons.doc,
                label: item.attachmentName.isEmpty
                    ? 'Shared $attachmentType'
                    : item.attachmentName,
                foreground: foreground,
              ),
            if (item.body.isNotEmpty && !isLocation) ...[
              if (hasAttachment) const SizedBox(height: 6),
              Text(
                item.body,
                style: TextStyle(color: foreground, fontSize: 13, height: 1.3),
              ),
            ],
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.createdAt,
                  style: TextStyle(color: muted, fontSize: 9),
                ),
                if (mine) ...[
                  const SizedBox(width: 4),
                  _DeliveryTicks(status: item.deliveryStatus),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DeliveryTicks extends StatelessWidget {
  const _DeliveryTicks({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final read = status.toLowerCase() == 'read';
    final delivered = read || status.toLowerCase() == 'delivered';
    final color = read ? const Color(0xff53bdeb) : const Color(0xffaeb7c2);
    if (!delivered) {
      return Icon(CupertinoIcons.checkmark, size: 14, color: color);
    }
    return SizedBox(
      width: 18,
      height: 15,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            child: Icon(CupertinoIcons.checkmark_alt, size: 14, color: color),
          ),
          Positioned(
            left: 5,
            child: Icon(CupertinoIcons.checkmark_alt, size: 14, color: color),
          ),
        ],
      ),
    );
  }
}

class _AttachmentTile extends StatelessWidget {
  const _AttachmentTile({
    required this.icon,
    required this.label,
    required this.foreground,
  });

  final IconData icon;
  final String label;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: foreground, size: 25),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: foreground, fontSize: 12),
          ),
        ),
      ],
    );
  }
}

class _LocationMessage extends StatelessWidget {
  const _LocationMessage({
    required this.text,
    required this.foreground,
    required this.muted,
  });

  final String text;
  final Color foreground;
  final Color muted;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(CupertinoIcons.location_solid, color: foreground, size: 24),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            text,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: foreground, fontSize: 12),
          ),
        ),
      ],
    );
  }
}
