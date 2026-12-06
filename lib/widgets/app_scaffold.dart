import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../models/rental_models.dart';
import '../screens/live_call_screen.dart';
import '../routes/app_routes.dart';
import '../screens/marketplace_screen.dart';
import '../services/property24_api.dart';
import '../state/property24_state.dart';
import '../theme/app_theme.dart';

class AppScaffold extends StatefulWidget {
  const AppScaffold({required this.navigationShell, super.key});

  final StatefulNavigationShell navigationShell;

  @override
  State<AppScaffold> createState() => _AppScaffoldState();
}

class _AppScaffoldState extends State<AppScaffold> {
  StreamSubscription<Map<String, dynamic>>? _callSubscription;
  final Set<String> _promptedCallIds = <String>{};
  final Set<String> _endedCallIds = <String>{};
  String? _showingIncomingCallId;
  String? _answeringIncomingCallId;
  Property24State? _observedState;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = context.read<Property24State>();
    if (_observedState == state) return;
    _callSubscription?.cancel();
    _observedState = state;
    _callSubscription = state.callEvents.listen(_handleCallEvent);
  }

  @override
  void dispose() {
    _callSubscription?.cancel();
    super.dispose();
  }

  Future<void> _handleCallEvent(Map<String, dynamic> event) async {
    final rawPayload = event['payload'];
    if (rawPayload is! Map<String, dynamic>) return;
    final eventType = '${event['type'] ?? ''}';
    final callId = '${rawPayload['call_id'] ?? rawPayload['id'] ?? ''}';
    if (eventType == 'call.ended') {
      if (_showingIncomingCallId == callId && mounted) {
        _endedCallIds.add(callId);
        Navigator.of(context, rootNavigator: true).pop(false);
      }
      return;
    }
    if (eventType != 'call.started') return;
    final state = _observedState;
    if (state == null || !mounted) return;
    final call = CallLogItem.fromJson(rawPayload);
    if (call.id.isEmpty ||
        call.initiatorId == state.user?.id ||
        _promptedCallIds.contains(call.id)) {
      return;
    }
    ConversationItem? conversation;
    for (final item in state.snapshot.conversations) {
      if (item.id == call.conversationId) {
        conversation = item;
        break;
      }
    }
    if (conversation == null) {
      await state.refresh(silent: true);
      for (final item in state.snapshot.conversations) {
        if (item.id == call.conversationId) {
          conversation = item;
          break;
        }
      }
    }
    final targetConversation = conversation;
    if (targetConversation == null) return;
    if (!_promptedCallIds.add(call.id)) return;
    if (state.hasLocalActiveCall ||
        _showingIncomingCallId != null ||
        _answeringIncomingCallId != null) {
      _sendCallDisposition(state, targetConversation, call, 'busy');
      try {
        await state.endCall(targetConversation.id, call.id, status: 'missed');
      } catch (exception) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(exception.toString())));
        }
      }
      return;
    }
    _showingIncomingCallId = call.id;
    unawaited(_showIncomingCall(call, targetConversation));
  }

  Future<void> _showIncomingCall(
    CallLogItem call,
    ConversationItem conversation,
  ) async {
    final state = _observedState;
    if (state == null || !mounted) return;
    AccountUser? caller;
    for (final participant in conversation.participants) {
      if (participant.id == call.initiatorId) {
        caller = participant;
        break;
      }
    }
    final callerName = caller?.name.isNotEmpty == true
        ? caller!.name
        : conversation.title;
    var timedOut = false;
    final timeout = Timer(const Duration(seconds: 60), () {
      if (mounted && _showingIncomingCallId == call.id) {
        timedOut = true;
        Navigator.of(context, rootNavigator: true).pop(false);
      }
    });
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Text(
          'Incoming ${call.mode == CallMode.video ? 'video' : 'voice'} call',
        ),
        content: Row(
          children: [
            const CircleAvatar(child: Icon(Icons.person)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    callerName,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    conversation.propertyId.isEmpty
                        ? 'Property24 chat'
                        : conversation.title,
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Decline'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: Icon(
              call.mode == CallMode.video ? Icons.videocam : Icons.call,
            ),
            label: const Text('Answer'),
          ),
        ],
      ),
    );
    timeout.cancel();
    if (_showingIncomingCallId == call.id) _showingIncomingCallId = null;
    if (!mounted) return;
    if (_endedCallIds.remove(call.id)) return;
    if (accepted == true) {
      _answeringIncomingCallId = call.id;
      try {
        await LiveCallScreen.answerIncoming(
          context,
          conversation: conversation,
          call: call,
          peerId: call.initiatorId,
          peerName: callerName,
        );
      } catch (exception) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(exception.toString())));
        }
        try {
          await state.endCall(conversation.id, call.id, status: 'missed');
        } catch (endException) {
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(endException.toString())));
          }
        }
      } finally {
        if (_answeringIncomingCallId == call.id) {
          _answeringIncomingCallId = null;
        }
      }
    } else {
      if (!timedOut) {
        _sendCallDisposition(state, conversation, call, 'reject');
      }
      try {
        await state.endCall(conversation.id, call.id, status: 'missed');
      } catch (exception) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(exception.toString())));
        }
      }
    }
  }

  void _sendCallDisposition(
    Property24State state,
    ConversationItem conversation,
    CallLogItem call,
    String signalType,
  ) {
    state.sendLiveEvent(
      'call.signal',
      conversation.id,
      payload: {
        'call_id': call.id,
        'target_user_id': call.initiatorId,
        'signal_type': signalType,
        'signal': const <String, dynamic>{},
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<Property24State>();
    return Scaffold(
      backgroundColor: AppTheme.bg,
      extendBody: true,
      body: widget.navigationShell,
      bottomNavigationBar: _BottomNav(
        currentIndex: widget.navigationShell.currentIndex,
        onTap: (index) {
          widget.navigationShell.goBranch(
            index,
            initialLocation: index == widget.navigationShell.currentIndex,
          );
        },
        isAdmin: state.user?.role == AccountRole.admin,
        unreadMessages: state.unreadMessageCount,
        unreadNotifications: state.unreadNotificationCount,
      ),
    );
  }
}

class _BottomNav extends StatelessWidget {
  const _BottomNav({
    required this.currentIndex,
    required this.onTap,
    required this.isAdmin,
    required this.unreadMessages,
    required this.unreadNotifications,
  });

  final int currentIndex;
  final ValueChanged<int> onTap;
  final bool isAdmin;
  final int unreadMessages;
  final int unreadNotifications;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final items = isAdmin
        ? const [
            _NavItem(
              icon: CupertinoIcons.house,
              label: 'Dashboard',
              branchIndex: 0,
            ),
            _NavItem(
              icon: CupertinoIcons.person_2,
              label: 'Accounts',
              branchIndex: 1,
            ),
            _NavItem(
              icon: CupertinoIcons.checkmark_shield,
              label: 'Verify',
              branchIndex: 2,
            ),
            _NavItem(
              icon: CupertinoIcons.person_circle,
              label: 'Profile',
              branchIndex: 3,
            ),
          ]
        : [
            const _NavItem(
              icon: CupertinoIcons.house,
              label: 'Home',
              branchIndex: 0,
            ),
            _NavItem(
              icon: CupertinoIcons.search,
              label: 'Explore',
              branchIndex: 1,
              badgeCount: unreadNotifications,
            ),
            const _NavItem(
              icon: CupertinoIcons.add,
              label: 'Create',
              isCreate: true,
            ),
            _NavItem(
              icon: CupertinoIcons.chat_bubble,
              label: 'Messages',
              branchIndex: 2,
              badgeCount: unreadMessages,
            ),
            const _NavItem(
              icon: CupertinoIcons.person_circle,
              label: 'You',
              branchIndex: 3,
            ),
          ];

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      child: Container(
        height: 72,
        decoration: BoxDecoration(
          color: colorScheme.surface,
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: colorScheme.outlineVariant.withAlpha(80)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withAlpha(22),
              blurRadius: 30,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            children: List.generate(items.length, (index) {
              final item = items[index];
              final selected = item.branchIndex == currentIndex;

              return Expanded(
                child: _BottomNavItem(
                  item: item,
                  selected: selected,
                  onTap: item.isCreate
                      ? () => _showCreateActions(context)
                      : () => onTap(item.branchIndex!),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}

class _BottomNavItem extends StatelessWidget {
  const _BottomNavItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    if (item.isCreate) {
      return Semantics(
        button: true,
        label: item.label,
        child: Transform.translate(
          offset: const Offset(0, -11),
          child: IconButton.filled(
            tooltip: item.label,
            onPressed: onTap,
            style: IconButton.styleFrom(
              backgroundColor: const Color(0xff12285c),
              foregroundColor: Colors.white,
              fixedSize: const Size(52, 52),
              side: BorderSide(color: AppTheme.bg, width: 4),
            ),
            icon: const Icon(CupertinoIcons.add, size: 24),
          ),
        ),
      );
    }

    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? null : Colors.transparent,
            gradient: selected
                ? const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xff4f86ff), Color(0xff2f6bff)],
                  )
                : null,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Center(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) {
                return FadeTransition(
                  opacity: animation,
                  child: ScaleTransition(
                    scale: Tween<double>(
                      begin: 0.90,
                      end: 1.0,
                    ).animate(animation),
                    child: child,
                  ),
                );
              },
              child: Column(
                key: ValueKey('${item.label}-$selected'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  Badge(
                    isLabelVisible: item.badgeCount > 0,
                    label: Text(
                      item.badgeCount > 99 ? '99+' : '${item.badgeCount}',
                      style: const TextStyle(fontSize: 9),
                    ),
                    child: Icon(
                      item.icon,
                      size: selected ? 22 : 21,
                      color: selected
                          ? Colors.white
                          : colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 10,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected
                          ? Colors.white
                          : colorScheme.onSurfaceVariant,
                      height: 1.0,
                      letterSpacing: 0,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem {
  const _NavItem({
    required this.icon,
    required this.label,
    this.branchIndex,
    this.badgeCount = 0,
    this.isCreate = false,
  });

  final IconData icon;
  final String label;
  final int? branchIndex;
  final int badgeCount;
  final bool isCreate;
}

Future<void> _showCreateActions(BuildContext context) async {
  final originContext = context;
  final state = context.read<Property24State>();
  final actions = [
    const _CreateAction(
      icon: CupertinoIcons.house,
      label: 'Home',
      category: 'homes',
      requiresPropertyCapability: true,
    ),
    const _CreateAction(
      icon: CupertinoIcons.bed_double,
      label: 'Lodge / stay',
      category: 'stays',
      propertyType: 'lodge',
      requiresPropertyCapability: true,
    ),
    const _CreateAction(
      icon: Icons.celebration,
      label: 'Event venue',
      category: 'venues',
      requiresPropertyCapability: true,
    ),
    const _CreateAction(
      icon: CupertinoIcons.bed_double,
      label: 'Student accommodation',
      category: 'stays',
      propertyType: 'student_accommodation',
      requiresPropertyCapability: true,
    ),
    const _CreateAction(
      icon: CupertinoIcons.map,
      label: 'Land / stand',
      category: 'homes',
      propertyType: 'land',
      requiresPropertyCapability: true,
    ),
    const _CreateAction(
      icon: CupertinoIcons.wrench,
      label: 'Post a service',
      market: 'services',
      opensComposer: true,
    ),
    const _CreateAction(
      icon: CupertinoIcons.briefcase,
      label: 'Post a job',
      market: 'jobs',
      opensComposer: true,
    ),
    const _CreateAction(
      icon: CupertinoIcons.doc_text,
      label: 'Request a service',
      market: 'services',
    ),
  ];
  final action = await showGeneralDialog<_CreateAction>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close create menu',
    barrierColor: Colors.black.withAlpha(48),
    transitionDuration: const Duration(milliseconds: 240),
    pageBuilder: (dialogContext, animation, secondaryAnimation) {
      final bottomInset = MediaQuery.paddingOf(dialogContext).bottom;
      return SafeArea(
        child: Stack(
          children: [
            Positioned(
              left: 16,
              right: 16,
              bottom: bottomInset + 96,
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 380,
                    maxHeight:
                        MediaQuery.sizeOf(dialogContext).height -
                        MediaQuery.paddingOf(dialogContext).vertical -
                        120,
                  ),
                  child: Material(
                    color: Colors.transparent,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                      decoration: BoxDecoration(
                        color: AppTheme.bgCard,
                        borderRadius: BorderRadius.circular(26),
                        border: Border.all(color: AppTheme.border),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withAlpha(48),
                            blurRadius: 36,
                            offset: const Offset(0, 16),
                          ),
                          BoxShadow(
                            color: AppTheme.accent.withAlpha(22),
                            blurRadius: 28,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            height: 48,
                            width: double.infinity,
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                Text(
                                  'Create',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: AppTheme.textPrimary,
                                    fontSize: 19,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Positioned(
                                  right: 0,
                                  child: IconButton(
                                    tooltip: 'Close',
                                    onPressed: () =>
                                        Navigator.of(dialogContext).pop(),
                                    icon: Icon(
                                      CupertinoIcons.xmark_circle_fill,
                                      color: AppTheme.textMuted,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),
                          const _CreateSectionLabel('LIST'),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 4,
                            runSpacing: 8,
                            children: [
                              for (final action in actions.where(
                                (action) => action.category != null,
                              ))
                                SizedBox(
                                  width: 100,
                                  child: _CreateActionBubble(
                                    action: action,
                                    onTap: () => Navigator.of(
                                      dialogContext,
                                      rootNavigator: true,
                                    ).pop(action),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          const _CreateSectionLabel('OFFER OR HIRE'),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 4,
                            runSpacing: 8,
                            children: [
                              for (final action in actions.where(
                                (action) => action.category == null,
                              ))
                                SizedBox(
                                  width: 100,
                                  child: _CreateActionBubble(
                                    action: action,
                                    onTap: () => Navigator.of(
                                      dialogContext,
                                      rootNavigator: true,
                                    ).pop(action),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      final curvedAnimation = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutBack,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.86, end: 1).animate(curvedAnimation),
          alignment: const Alignment(0, 0.75),
          child: child,
        ),
      );
    },
  );
  if (action == null || !originContext.mounted) return;
  if (action.opensComposer && action.market != null) {
    await MarketplaceScreen.openComposer(originContext, market: action.market!);
    return;
  }
  if (action.label == 'Request a service') {
    originContext.go(
      Uri(
        path: AppRoutes.exploreScreen,
        queryParameters: const {'market': 'services'},
      ).toString(),
    );
    return;
  }
  if (!state.signedIn && action.requiresPropertyCapability) {
    originContext.pushNamed(
      AppRoutes.authName,
      pathParameters: const {'role': 'list-property'},
    );
    return;
  }
  await _runCreateAction(originContext, state, action);
}

class _CreateActionBubble extends StatelessWidget {
  const _CreateActionBubble({required this.action, required this.onTap});

  final _CreateAction action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: action.label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: AppTheme.accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Icon(action.icon, color: AppTheme.accent, size: 22),
              ),
              const SizedBox(height: 7),
              Text(
                action.label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 11,
                  height: 1.15,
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

class _CreateSectionLabel extends StatelessWidget {
  const _CreateSectionLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 4),
      child: Text(
        label,
        style: TextStyle(
          color: AppTheme.textMuted,
          fontSize: 10,
          letterSpacing: 0.8,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

class _CreateAction {
  const _CreateAction({
    required this.icon,
    required this.label,
    this.category,
    this.market,
    this.propertyType,
    this.requiresPropertyCapability = false,
    this.opensComposer = false,
  });

  final IconData icon;
  final String label;
  final String? category;
  final String? market;
  final String? propertyType;
  final bool requiresPropertyCapability;
  final bool opensComposer;
}

Future<void> _runCreateAction(
  BuildContext context,
  Property24State state,
  _CreateAction action,
) async {
  try {
    if (action.requiresPropertyCapability && !state.canManageListings) {
      await state.enablePropertyListings();
    }
    if (!context.mounted) return;
    if (action.category != null) {
      await context.push<void>(
        Uri(
          path: AppRoutes.listingsScreen,
          queryParameters: {
            'category': action.category!,
            if (action.propertyType != null) 'type': action.propertyType!,
            'create': DateTime.now().microsecondsSinceEpoch.toString(),
          },
        ).toString(),
      );
      return;
    }
    context.go(
      Uri(
        path: AppRoutes.exploreScreen,
        queryParameters: {
          'market': action.market!,
          if (action.opensComposer)
            'create': DateTime.now().microsecondsSinceEpoch.toString(),
        },
      ).toString(),
    );
  } catch (exception) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(userFacingError(exception))));
  }
}
