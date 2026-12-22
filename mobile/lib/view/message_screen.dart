import 'dart:async';
import 'package:app/const/custom_color.dart';
import 'package:app/const/custom_fontweight.dart';
import 'package:app/const/custom_messgae.dart';
import 'package:app/const/custom_string.dart';
import 'package:app/const/responsive_layout.dart';
import 'package:app/const/user_avatar.dart';
import 'package:app/model/message_model.dart';
import 'package:app/model/usser_model.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:app/repo/notification_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

class MessageScreen extends StatefulWidget {
  final String userName;
  final int? conversationId;
  final UserModel? targetUser;
  final int? otherLastReadMessageId;

  const MessageScreen({
    super.key,
    required this.userName,
    this.conversationId,
    this.targetUser,
    this.otherLastReadMessageId,
  });

  @override
  State<MessageScreen> createState() => _MessageScreenState();
}

class _MessageScreenState extends State<MessageScreen>
    with WidgetsBindingObserver {
  final AuthRepo authRepo = AuthRepo();
  final TextEditingController messagecontroller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _inputFocusNode = FocusNode();

  static const int _pageSize = 50;

  List<Message> messages = [];
  bool isLoading = true;
  bool _isLoadingOlder = false;
  bool _hasMoreOlder = true;
  int? _currentUserId;
  int? _conversationId;
  UserModel? _otherUser;
  int? _otherLastReadMessageId;
  bool _enterToSend = true;
  bool _didMutateOutsideWs = false;

  StreamSubscription? _userEventSub;
  Timer? _fallbackSyncTimer;
  Timer? _typingStopTimer;
  Timer? _otherTypingClearTimer;
  final Map<String, Timer> _pendingAckTimers = {};

  bool _isDisposed = false;
  bool _isSyncing = false;
  bool _isOtherTyping = false;
  bool _isSendingTyping = false;
  DateTime? _lastTypingSentAt;
  DateTime? _lastSyncAt;
  double _lastBottomInset = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onScroll);
    authRepo.userSocketConnected.addListener(_onSocketStatusChanged);
    _conversationId = widget.conversationId;
    _otherUser = widget.targetUser;
    _otherLastReadMessageId = widget.otherLastReadMessageId;
    if (_conversationId != null) {
      NotificationService().activeConversationId = _conversationId;
      NotificationService().cancelForConversation(_conversationId!);
    }
    _userEventSub = authRepo.userEvents.listen(_handleGlobalUserEvent);
    _initChat();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted || _isDisposed) return;
    final view = View.maybeOf(context);
    final bottomInset = view?.viewInsets.bottom ?? 0;
    if (bottomInset > _lastBottomInset) {
      _scrollToBottom();
    }
    _lastBottomInset = bottomInset;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isDisposed) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _sendTypingStop();
      _fallbackSyncTimer?.cancel();
      _fallbackSyncTimer = null;
    } else if (state == AppLifecycleState.resumed) {
      _onSocketStatusChanged();
      if (_conversationId != null) {
        _syncMissedMessages();
      }
    }
  }

  void _onSocketStatusChanged() {
    if (_isDisposed || _conversationId == null) return;
    if (authRepo.isUserSocketConnected) {
      _fallbackSyncTimer?.cancel();
      _fallbackSyncTimer = null;
    } else {
      _startFallbackSyncTimer();
    }
  }

  void _onScroll() {
    if (_isDisposed ||
        !_hasMoreOlder ||
        _isLoadingOlder ||
        isLoading ||
        _conversationId == null ||
        !_scrollController.hasClients) {
      return;
    }
    if (_scrollController.position.pixels <= 120) {
      _loadOlderMessages();
    }
  }

  Future<void> _initChat() async {
    unawaited(authRepo.connectUserSocket());

    final settingsFuture = authRepo
        .getSettings()
        .then((s) {
          _enterToSend = s.enterToSend;
        })
        .catchError((_) {});

    final profileFuture = _otherUser != null
        ? authRepo
            .getUserById(_otherUser!.id)
            .then((fresh) {
              if (mounted && !_isDisposed) {
                setState(() {
                  _otherUser = fresh;
                });
              }
            })
            .catchError((_) {})
        : Future.value();

    if (_conversationId != null) {
      await Future.wait([settingsFuture, loadMessages(), profileFuture]);
      if (!_isDisposed && !authRepo.isUserSocketConnected) {
        _startFallbackSyncTimer();
      }
    } else {
      final userFuture = authRepo
          .getCurrent()
          .then((me) {
            _currentUserId = me.id;
          })
          .catchError((_) {});
      await Future.wait([settingsFuture, userFuture, profileFuture]);
      if (mounted && !_isDisposed) {
        setState(() {
          isLoading = false;
        });
      }
    }
  }

  void _scrollToBottom({bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isDisposed || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (jump) {
        _scrollController.jumpTo(target);
      } else {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  int? get _lastServerMessageId {
    int? maxId;
    for (final msg in messages) {
      if (msg.id != null && (maxId == null || msg.id! > maxId)) {
        maxId = msg.id;
      }
    }
    return maxId;
  }

  int? get _oldestServerMessageId {
    int? minId;
    for (final msg in messages) {
      if (msg.id != null && (minId == null || msg.id! < minId)) {
        minId = msg.id;
      }
    }
    return minId;
  }

  Future<void> _markAsRead({int? upToId}) async {
    final convId = _conversationId;
    if (convId == null || _isDisposed) return;
    if (authRepo.sendUserSocketEvent({
      "type": "mark_read",
      "conversation_id": convId,
      "last_message_id": ?upToId,
    })) {
      await NotificationService().cancelForConversation(convId);
      return;
    }
    try {
      await authRepo.markConversationRead(convId, lastMessageId: upToId);
      await NotificationService().cancelForConversation(convId);
    } catch (_) {}
  }

  Future<void> loadMessages() async {
    final convId = _conversationId;
    if (convId == null) return;
    try {
      final results = await Future.wait([
        authRepo.getCurrent(),
        authRepo.getMessages(convId, limit: _pageSize),
      ]);
      final currentUser = results[0] as UserModel;
      final response = results[1] as List<dynamic>;
      _currentUserId = currentUser.id;

      final loaded = response
          .map(
            (item) => Message.fromJson(
              Map<String, dynamic>.from(item),
              currentUser.id,
            ),
          )
          .toList();

      if (!mounted || _isDisposed) return;

      _lastSyncAt = DateTime.now().toUtc();
      setState(() {
        messages = loaded;
        _hasMoreOlder = loaded.length >= _pageSize;
        isLoading = false;
      });
      _scrollToBottom(jump: true);
      if (loaded.isNotEmpty) {
        _markAsRead(upToId: loaded.last.id);
      }
    } catch (e) {
      debugPrint("Load messages error : $e");
      if (!mounted || _isDisposed) return;
      setState(() {
        isLoading = false;
      });
    }
  }

  Future<void> _loadOlderMessages() async {
    final convId = _conversationId;
    final oldestId = _oldestServerMessageId;
    if (convId == null ||
        oldestId == null ||
        _isLoadingOlder ||
        !_hasMoreOlder ||
        _currentUserId == null) {
      return;
    }

    _isLoadingOlder = true;
    final prevMaxExtent = _scrollController.hasClients
        ? _scrollController.position.maxScrollExtent
        : 0.0;
    final prevOffset =
        _scrollController.hasClients ? _scrollController.position.pixels : 0.0;

    try {
      final response = await authRepo.getMessages(
        convId,
        beforeId: oldestId,
        limit: _pageSize,
      );
      if (_isDisposed || !mounted) return;
      final older = response
          .map(
            (item) => Message.fromJson(
              Map<String, dynamic>.from(item),
              _currentUserId!,
            ),
          )
          .where((o) => o.id == null || !messages.any((m) => m.id == o.id))
          .toList();

      setState(() {
        messages.insertAll(0, older);
        _hasMoreOlder = response.length >= _pageSize;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_isDisposed || !_scrollController.hasClients) return;
        final newMaxExtent = _scrollController.position.maxScrollExtent;
        final delta = newMaxExtent - prevMaxExtent;
        if (delta > 0) {
          _scrollController.jumpTo(prevOffset + delta);
        }
      });
    } catch (e) {
      debugPrint("Load older messages error: $e");
    } finally {
      _isLoadingOlder = false;
    }
  }

  Future<void> _syncMissedMessages() async {
    final convId = _conversationId;
    if (convId == null || _isDisposed || _isSyncing || _currentUserId == null) {
      return;
    }
    _isSyncing = true;
    final syncStart = DateTime.now().toUtc();
    try {
      final response = await authRepo.getMessages(
        convId,
        afterId: _lastServerMessageId,
        updatedSince: _lastSyncAt,
      );
      if (_isDisposed || !mounted) return;
      _lastSyncAt = syncStart;
      if (response.isEmpty) return;

      bool addedNew = false;
      bool mutatedExisting = false;
      int? latestIncomingId;

      setState(() {
        for (final item in response) {
          final incoming = Message.fromJson(
            Map<String, dynamic>.from(item),
            _currentUserId!,
          );
          if (incoming.id == null) continue;

          final existingIdx = messages.indexWhere((m) => m.id == incoming.id);
          if (existingIdx != -1) {
            messages[existingIdx] = incoming;
            mutatedExisting = true;
            continue;
          }

          if (incoming.clientMsgId != null) {
            _pendingAckTimers.remove(incoming.clientMsgId)?.cancel();
            final pendingIdx = messages.indexWhere(
              (m) => m.clientMsgId == incoming.clientMsgId,
            );
            if (pendingIdx != -1) {
              messages[pendingIdx] = incoming;
              mutatedExisting = true;
              continue;
            }
          }

          messages.add(incoming);
          addedNew = true;
          if (!incoming.isMe) {
            latestIncomingId = incoming.id;
          }
        }
      });

      if (addedNew || mutatedExisting) {
        if (addedNew) {
          _scrollToBottom();
        }
        if (latestIncomingId != null) {
          _markAsRead(upToId: latestIncomingId);
        }
      }
    } catch (e) {
      debugPrint("Sync missed messages error: $e");
    } finally {
      _isSyncing = false;
    }
  }

  void _handleGlobalUserEvent(Map<String, dynamic> event) {
    if (_isDisposed || !mounted) return;
    final type = event['type'];

    if (type == '_ws_connected') {
      if (_conversationId != null) {
        _syncMissedMessages();
      }
      return;
    }

    if (type == 'presence_update' && _otherUser != null) {
      if (event['user_id'] == _otherUser!.id) {
        final isOnline = event['is_online'] == true;
        final lastSeen = event['last_seen'] != null
            ? DateTime.tryParse(event['last_seen'].toString())?.toLocal()
            : null;
        setState(() {
          _otherUser = _otherUser!.copyWith(
            isOnline: isOnline,
            lastSeen: lastSeen,
            clearLastSeen: lastSeen == null,
          );
        });
      }
      return;
    }

    if (_conversationId == null) {
      if (type == 'new_message' &&
          _otherUser != null &&
          event['message'] != null) {
        final msgMap = Map<String, dynamic>.from(event['message']);
        if (msgMap['sender_id'] == _otherUser!.id &&
            msgMap['conversation_id'] != null) {
          final convId = msgMap['conversation_id'] as int;
          _conversationId = convId;
          NotificationService().activeConversationId = convId;
          loadMessages();
          _onSocketStatusChanged();
        }
      }
      return;
    }

    if (_currentUserId == null) return;

    if (type == 'new_message' && event['message'] != null) {
      final msgMap = Map<String, dynamic>.from(event['message']);
      if (msgMap['conversation_id'] != _conversationId) return;

      final incoming = Message.fromJson(msgMap, _currentUserId!);
      final clientMsgId =
          (event['client_msg_id'] as String?) ?? incoming.clientMsgId;
      if (clientMsgId != null) {
        _pendingAckTimers.remove(clientMsgId)?.cancel();
      }
      _lastSyncAt = DateTime.now().toUtc();

      setState(() {
        if (!incoming.isMe) {
          _isOtherTyping = false;
        }
        if (clientMsgId != null) {
          final pendingIdx = messages.indexWhere(
            (m) => m.clientMsgId == clientMsgId,
          );
          if (pendingIdx != -1) {
            messages[pendingIdx] = incoming;
            return;
          }
        }
        if (incoming.id != null && messages.any((m) => m.id == incoming.id)) {
          return;
        }
        messages.add(incoming);
      });
      _scrollToBottom();
      if (!incoming.isMe && incoming.id != null) {
        _markAsRead(upToId: incoming.id);
      }
    } else if (type == 'message_updated' && event['message'] != null) {
      final msgMap = Map<String, dynamic>.from(event['message']);
      if (msgMap['conversation_id'] != _conversationId) return;
      final updated = Message.fromJson(msgMap, _currentUserId!);
      _lastSyncAt = DateTime.now().toUtc();
      setState(() {
        final idx = messages.indexWhere((m) => m.id == updated.id);
        if (idx != -1) {
          messages[idx] = updated;
        }
      });
    } else if (type == 'message_deleted') {
      if (event['conversation_id'] != _conversationId) return;
      final deletedId = event['message_id'] as int?;
      final scope = event['scope'] as String?;
      if (deletedId == null) return;
      _lastSyncAt = DateTime.now().toUtc();

      if (scope == 'me') {
        setState(() {
          messages.removeWhere((m) => m.id == deletedId);
        });
      } else if (event['message'] != null) {
        final deletedMsg = Message.fromJson(
          Map<String, dynamic>.from(event['message']),
          _currentUserId!,
        );
        setState(() {
          final idx = messages.indexWhere((m) => m.id == deletedId);
          if (idx != -1) {
            messages[idx] = deletedMsg;
          }
        });
      } else {
        setState(() {
          messages.removeWhere((m) => m.id == deletedId);
        });
      }
    } else if (type == 'typing') {
      if (event['conversation_id'] != _conversationId) return;
      final uid = event['user_id'] as int?;
      final isTyping = event['is_typing'] == true;
      if (uid == null || uid == _currentUserId) return;
      _otherTypingClearTimer?.cancel();
      setState(() {
        _isOtherTyping = isTyping;
      });
      if (isTyping) {
        _otherTypingClearTimer = Timer(const Duration(seconds: 4), () {
          if (mounted && !_isDisposed) {
            setState(() {
              _isOtherTyping = false;
            });
          }
        });
      }
    } else if (type == 'messages_read') {
      if (event['conversation_id'] != _conversationId) return;
      final readerId = event['reader_id'] as int?;
      final readId = event['last_read_message_id'] as int?;
      if (readerId != null && readerId != _currentUserId && readId != null) {
        setState(() {
          if (_otherLastReadMessageId == null ||
              readId > _otherLastReadMessageId!) {
            _otherLastReadMessageId = readId;
          }
        });
      }
    } else if (type == 'error' && event['detail'] != null) {
      if (event['conversation_id'] != null &&
          event['conversation_id'] != _conversationId) {
        return;
      }
      final clientMsgId = event['client_msg_id'] as String?;
      if (clientMsgId != null) {
        _pendingAckTimers.remove(clientMsgId)?.cancel();
        setState(() {
          messages.removeWhere((m) => m.clientMsgId == clientMsgId);
        });
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(event['detail'].toString())),
      );
    }
  }

  void _onComposerChanged(String value) {
    final convId = _conversationId;
    if (!authRepo.isUserSocketConnected || convId == null) return;
    if (value.trim().isEmpty) {
      _sendTypingStop();
      return;
    }

    final now = DateTime.now();
    if (!_isSendingTyping ||
        _lastTypingSentAt == null ||
        now.difference(_lastTypingSentAt!).inMilliseconds > 1500) {
      _isSendingTyping = true;
      _lastTypingSentAt = now;
      authRepo.sendUserSocketEvent({
        "type": "typing_start",
        "conversation_id": convId,
      });
    }

    _typingStopTimer?.cancel();
    _typingStopTimer = Timer(const Duration(seconds: 2), _sendTypingStop);
  }

  void _sendTypingStop() {
    _typingStopTimer?.cancel();
    if (!_isSendingTyping) return;
    _isSendingTyping = false;
    final convId = _conversationId;
    if (convId != null && authRepo.isUserSocketConnected) {
      authRepo.sendUserSocketEvent({
        "type": "typing_stop",
        "conversation_id": convId,
      });
    }
  }

  void _startFallbackSyncTimer() {
    _fallbackSyncTimer?.cancel();
    _fallbackSyncTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (!_isDisposed &&
          !authRepo.isUserSocketConnected &&
          _conversationId != null) {
        _syncMissedMessages();
      }
    });
  }

  Future<void> _sendViaRestFallback(
    int convId,
    String content,
    String clientMsgId,
    int uid,
  ) async {
    if (_isDisposed || !messages.any((m) => m.clientMsgId == clientMsgId && m.isPending)) {
      return;
    }
    try {
      final savedJson = await authRepo.sendMessage(
        convId,
        content,
        clientMsgId: clientMsgId,
      );
      if (!mounted || _isDisposed) return;
      final confirmed = Message.fromJson(savedJson, uid);
      _lastSyncAt = DateTime.now().toUtc();
      setState(() {
        final idx = messages.indexWhere((m) => m.clientMsgId == clientMsgId);
        if (idx != -1) {
          messages[idx] = confirmed;
        } else if (!messages.any((m) => m.id == confirmed.id)) {
          messages.add(confirmed);
        }
      });
    } on DioException catch (e) {
      if (!mounted || _isDisposed) return;
      setState(() {
        messages.removeWhere((m) => m.clientMsgId == clientMsgId);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            authRepo.extractErrorMessage(e, fallback: "Failed to send message"),
          ),
        ),
      );
    } catch (_) {
      if (!mounted || _isDisposed) return;
      setState(() {
        messages.removeWhere((m) => m.clientMsgId == clientMsgId);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Failed to send message")),
      );
    }
  }

  Future<void> handleSendMessage() async {
    final content = messagecontroller.text.trim();
    if (content.isEmpty) return;

    _sendTypingStop();

    final uid = _currentUserId ?? (await authRepo.getCurrent()).id;
    _currentUserId = uid;

    final clientMsgId = '${DateTime.now().microsecondsSinceEpoch}_$uid';
    final optimistic = Message(
      text: content,
      isMe: true,
      senderId: uid,
      conversationId: _conversationId,
      createdAt: DateTime.now(),
      clientMsgId: clientMsgId,
      isPending: true,
    );

    setState(() {
      messages.add(optimistic);
    });
    messagecontroller.clear();
    _scrollToBottom();

    // Deferred conversation creation on first message
    if (_conversationId == null) {
      final target = _otherUser;
      if (target == null) return;
      try {
        final res = await authRepo.sendFirstMessage(
          target.id,
          content,
          clientMsgId: clientMsgId,
        );
        if (!mounted || _isDisposed) return;
        final newConvId = res['conversation_id'] as int;
        final confirmed = Message.fromJson(
          Map<String, dynamic>.from(res['message']),
          uid,
        );
        _didMutateOutsideWs = true;
        _lastSyncAt = DateTime.now().toUtc();
        setState(() {
          _conversationId = newConvId;
          final idx = messages.indexWhere((m) => m.clientMsgId == clientMsgId);
          if (idx != -1) {
            messages[idx] = confirmed;
          }
        });
        NotificationService().activeConversationId = newConvId;
        _onSocketStatusChanged();
      } on DioException catch (e) {
        if (!mounted || _isDisposed) return;
        setState(() {
          messages.removeWhere((m) => m.clientMsgId == clientMsgId);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              authRepo.extractErrorMessage(e, fallback: "Failed to send message"),
            ),
          ),
        );
      } catch (_) {
        if (!mounted || _isDisposed) return;
        setState(() {
          messages.removeWhere((m) => m.clientMsgId == clientMsgId);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Failed to send message")),
        );
      }
      return;
    }

    final convId = _conversationId!;
    if (authRepo.sendUserSocketEvent({
      "type": "send_message",
      "conversation_id": convId,
      "content": content,
      "client_msg_id": clientMsgId,
    })) {
      _pendingAckTimers[clientMsgId] = Timer(const Duration(seconds: 6), () {
        _pendingAckTimers.remove(clientMsgId);
        _sendViaRestFallback(convId, content, clientMsgId, uid);
      });
      return;
    }

    await _sendViaRestFallback(convId, content, clientMsgId, uid);
  }

  Future<void> _handleEditMessage(Message currentMessage, String newText) async {
    final convId = _conversationId;
    if (convId == null || currentMessage.id == null) return;
    try {
      final updatedJson = await authRepo.editMessage(
        convId,
        currentMessage.id!,
        newText,
      );
      if (!mounted || _isDisposed || _currentUserId == null) return;
      final updated = Message.fromJson(updatedJson, _currentUserId!);
      setState(() {
        final idx = messages.indexWhere((m) => m.id == updated.id);
        if (idx != -1) {
          messages[idx] = updated;
        }
      });
    } on DioException catch (e) {
      if (!mounted || _isDisposed) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            authRepo.extractErrorMessage(e, fallback: "Failed to edit message"),
          ),
        ),
      );
    }
  }

  void _showDeleteOptions(Message currentMessage) {
    final canDeleteForEveryone =
        currentMessage.isMe && !currentMessage.isDeletedForEveryone;

    showDialog(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: AppColor.white,
          title: const Text('Delete message?'),
          content: const Text('Choose how you want to delete this message.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _performDeleteMessage(currentMessage, scope: 'me');
              },
              child: const Text('Delete for me'),
            ),
            if (canDeleteForEveryone)
              TextButton(
                onPressed: () {
                  Navigator.pop(dialogContext);
                  _performDeleteMessage(currentMessage, scope: 'everyone');
                },
                child: const Text(
                  'Delete for everyone',
                  style: TextStyle(color: Colors.red),
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _performDeleteMessage(
    Message currentMessage, {
    required String scope,
  }) async {
    final convId = _conversationId;
    if (convId == null || currentMessage.id == null) return;
    try {
      await authRepo.deleteMessage(convId, currentMessage.id!, scope: scope);
      if (scope == 'me') {
        _didMutateOutsideWs = true;
      }
      if (!mounted || _isDisposed) return;
      setState(() {
        if (scope == 'me') {
          messages.removeWhere((m) => m.id == currentMessage.id);
        } else {
          final idx = messages.indexWhere((m) => m.id == currentMessage.id);
          if (idx != -1) {
            messages[idx] = Message(
              id: currentMessage.id,
              conversationId: currentMessage.conversationId,
              senderId: currentMessage.senderId,
              text: 'This message was deleted',
              isMe: currentMessage.isMe,
              createdAt: currentMessage.createdAt,
              updatedAt: currentMessage.updatedAt,
              isDeletedForEveryone: true,
              deletedAt: DateTime.now(),
            );
          }
        }
      });
    } on DioException catch (e) {
      if (!mounted || _isDisposed) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            authRepo.extractErrorMessage(
              e,
              fallback: "Failed to delete message",
            ),
          ),
        ),
      );
    }
  }

  Future<void> _toggleBlockUser() async {
    final target = _otherUser;
    if (target == null) return;

    try {
      if (target.isBlockedByMe) {
        await authRepo.unblockUser(target.id);
      } else {
        await authRepo.blockUser(target.id);
      }
      final updated = await authRepo.getUserById(target.id);
      _didMutateOutsideWs = true;
      if (!mounted || _isDisposed) return;
      setState(() {
        _otherUser = updated;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            updated.isBlockedByMe
                ? '${updated.fullName} blocked'
                : '${updated.fullName} unblocked',
          ),
        ),
      );
    } catch (_) {
      if (!mounted || _isDisposed) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Action failed. Please try again.')),
      );
    }
  }

  void _showUserProfileSheet() {
    final user = _otherUser;
    if (user == null) return;

    showModalBottomSheet(
      context: context,
      backgroundColor: AppColor.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetCtx) {
        return Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              UserAvatar(
                avatarUrl: user.avatarUrl,
                radius: 38,
                isOnline: user.isOnline,
              ),
              const SizedBox(height: 12),
              Text(
                user.fullName,
                style: TextStyle(fontSize: 20, fontWeight: AppFontWeight.w700),
              ),
              if (user.username != null && user.username!.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  '@${user.username}',
                  style: TextStyle(color: AppColor.blue, fontSize: 12),
                ),
              ],
              const SizedBox(height: 6),
              Text(
                formatPresenceText(user.isOnline, user.lastSeen),
                style: TextStyle(
                  color: user.isOnline ? AppColor.blue : AppColor.grey,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 16),
              const Divider(height: 1),
              ListTile(
                leading: Icon(Icons.chat_bubble_outline, color: AppColor.blue),
                title: const Text('About', style: TextStyle(fontSize: 12)),
                subtitle: Text(user.about),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _isDisposed = true;
    if (_conversationId != null &&
        NotificationService().activeConversationId == _conversationId) {
      NotificationService().activeConversationId = null;
    }
    _sendTypingStop();
    authRepo.userSocketConnected.removeListener(_onSocketStatusChanged);
    WidgetsBinding.instance.removeObserver(this);
    _userEventSub?.cancel();
    _fallbackSyncTimer?.cancel();
    _typingStopTimer?.cancel();
    _otherTypingClearTimer?.cancel();
    for (final timer in _pendingAckTimers.values) {
      timer.cancel();
    }
    _pendingAckTimers.clear();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _inputFocusNode.dispose();
    messagecontroller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isBlockedByMe = _otherUser?.isBlockedByMe == true;
    final hasBlockedMe = _otherUser?.hasBlockedMe == true;
    final isBlocked = isBlockedByMe || hasBlockedMe;

    String statusSubtitle;
    Color statusColor;
    if (_isOtherTyping && !isBlocked) {
      statusSubtitle = 'typing...';
      statusColor = AppColor.blue;
    } else if (_otherUser?.isOnline == true && !isBlocked) {
      statusSubtitle = AppString.online;
      statusColor = AppColor.blue;
    } else if (_otherUser != null) {
      statusSubtitle = formatPresenceText(false, _otherUser!.lastSeen);
      statusColor = AppColor.grey;
    } else {
      statusSubtitle = AppString.online;
      statusColor = AppColor.blue;
    }

    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: AppColor.lightgrey,
      appBar: AppBar(
        backgroundColor: AppColor.white,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_outlined),
          onPressed: () {
            FocusManager.instance.primaryFocus?.unfocus();
            Navigator.pop(context, _didMutateOutsideWs);
          },
        ),
        title: GestureDetector(
          onTap: _otherUser != null ? _showUserProfileSheet : null,
          child: Row(
            children: [
              UserAvatar(
                avatarUrl: _otherUser?.avatarUrl,
                radius: 18,
                isOnline: (_otherUser?.isOnline ?? false) && !isBlocked,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.userName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: AppFontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      statusSubtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: statusColor, fontSize: 10),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (_otherUser != null)
            PopupMenuButton<String>(
              color: AppColor.white,
              icon: const Icon(Icons.more_horiz),
              onSelected: (value) {
                if (value == 'profile') {
                  _showUserProfileSheet();
                } else if (value == 'block') {
                  _toggleBlockUser();
                }
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: 'profile',
                  child: Text('View profile'),
                ),
                PopupMenuItem(
                  value: 'block',
                  child: Text(
                    isBlockedByMe ? 'Unblock user' : 'Block user',
                    style: TextStyle(
                      color: isBlockedByMe ? AppColor.blue : Colors.red,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
      body: ResponsiveContainer(
        maxWidth: 800,
        child: Column(
          children: [
            Expanded(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      AppString.today,
                      style: TextStyle(color: AppColor.grey, fontSize: 10),
                    ),
                  ),
                  Expanded(
                    child: isLoading
                        ? const Center(child: CircularProgressIndicator())
                        : messages.isEmpty
                            ? Center(
                                child: Text(
                                  "Say hello to ${widget.userName}",
                                  style: TextStyle(
                                    color: AppColor.grey,
                                    fontSize: 12,
                                  ),
                                ),
                              )
                            : ListView.builder(
                                controller: _scrollController,
                                keyboardDismissBehavior:
                                    ScrollViewKeyboardDismissBehavior.onDrag,
                                itemCount: messages.length,
                                itemBuilder: (context, index) {
                                  final currentMessage = messages[index];
                                  final isRead = currentMessage.isMe &&
                                      currentMessage.id != null &&
                                      _otherLastReadMessageId != null &&
                                      currentMessage.id! <=
                                          _otherLastReadMessageId!;

                                  return MessageBubble(
                                    key: ValueKey(
                                      currentMessage.id ??
                                          currentMessage.clientMsgId ??
                                          index,
                                    ),
                                    message: currentMessage,
                                    isRead: isRead,
                                    onDelete: () =>
                                        _showDeleteOptions(currentMessage),
                                    onEdit: () {
                                      final controller = TextEditingController(
                                        text: currentMessage.text,
                                      );

                                      showDialog(
                                        context: context,
                                        builder: (dialogContext) {
                                          return AlertDialog(
                                            backgroundColor: AppColor.white,
                                            content: TextField(
                                              controller: controller,
                                              autofocus: true,
                                            ),
                                            actions: [
                                              TextButton(
                                                onPressed: () =>
                                                    Navigator.pop(dialogContext),
                                                child: const Text("Cancel"),
                                              ),
                                              TextButton(
                                                onPressed: () {
                                                  final updateText =
                                                      controller.text.trim();
                                                  if (updateText.isNotEmpty) {
                                                    Navigator.pop(dialogContext);
                                                    _handleEditMessage(
                                                      currentMessage,
                                                      updateText,
                                                    );
                                                  }
                                                },
                                                child: const Text("Save"),
                                              ),
                                            ],
                                          );
                                        },
                                      ).then((_) => controller.dispose());
                                    },
                                  );
                                },
                              ),
                  ),
                ],
              ),
            ),
            SafeArea(
              top: false,
              child: isBlocked
                  ? Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      color: AppColor.white,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              isBlockedByMe
                                  ? 'You blocked this user.'
                                  : 'You cannot send messages to this user.',
                              style: TextStyle(
                                color: AppColor.grey,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          if (isBlockedByMe) ...[
                            const SizedBox(width: 8),
                            TextButton(
                              onPressed: _toggleBlockUser,
                              child: const Text('Unblock'),
                            ),
                          ],
                        ],
                      ),
                    )
                  : Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      color: AppColor.white,
                      child: Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: messagecontroller,
                              focusNode: _inputFocusNode,
                              onChanged: _onComposerChanged,
                              textInputAction: _enterToSend
                                  ? TextInputAction.send
                                  : TextInputAction.newline,
                              maxLines: 4,
                              minLines: 1,
                              onFieldSubmitted: _enterToSend
                                  ? (_) => handleSendMessage()
                                  : null,
                              decoration: InputDecoration(
                                hintText: "Message...",
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(25),
                                  borderSide: BorderSide.none,
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 15,
                                  vertical: 10,
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: handleSendMessage,
                            icon: Icon(Icons.send_rounded, color: AppColor.blue),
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
