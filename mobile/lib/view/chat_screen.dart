import 'dart:async';
import 'package:app/const/custom_color.dart';
import 'package:app/const/custom_fontweight.dart';
import 'package:app/const/custom_string.dart';
import 'package:app/const/responsive_layout.dart';
import 'package:app/const/user_avatar.dart';
import 'package:app/model/conversation_model.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:app/utiles/routing_bottomNavigation.dart';
import 'package:app/view/message_screen.dart';
import 'package:app/view/search_screen.dart';
import 'package:flutter/material.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final AuthRepo authRepo = AuthRepo();

  List<ConversationModel> _conversations = [];
  bool _isLoading = true;
  String? _errorMessage;
  int? _currentUserId;
  StreamSubscription? _eventSub;
  final Map<int, Timer> _typingTimers = {};
  final Set<int> _typingConversations = {};

  @override
  void initState() {
    super.initState();
    final cached = authRepo.cachedConversations;
    if (cached != null) {
      _conversations = List<ConversationModel>.from(cached);
      _isLoading = false;
    }
    _loadInitial();
    _eventSub = authRepo.userEvents.listen(_handleUserEvent);
  }

  Future<void> _loadInitial() async {
    try {
      final results = await Future.wait([
        authRepo.getCurrent(),
        authRepo.getConversations(forceRefresh: true),
      ]);
      final me = results[0] as dynamic;
      final list = results[1] as List<ConversationModel>;
      _currentUserId = me.id as int?;
      if (!mounted) return;
      setState(() {
        _conversations = list;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        if (_conversations.isEmpty) {
          _errorMessage = 'Unable to load conversations. Tap to retry';
        }
      });
    }
  }

  Future<void> _refreshConversations() async {
    try {
      final list = await authRepo.getConversations(forceRefresh: true);
      if (!mounted) return;
      setState(() {
        _conversations = list;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        if (_conversations.isEmpty) {
          _errorMessage = 'Unable to load conversations. Tap to retry';
        }
      });
    }
  }

  void _handleUserEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    final type = event['type'];

    if (type == 'new_message' && event['message'] != null) {
      final msg = Map<String, dynamic>.from(event['message']);
      final convId = msg['conversation_id'] as int?;
      final senderId = msg['sender_id'] as int?;
      final content = (msg['content'] ?? '').toString();
      final createdAt = msg['created_at'] != null
          ? DateTime.tryParse(msg['created_at'].toString())?.toLocal()
          : DateTime.now();
      final unreadCount = event['unread_count'] as int?;

      if (convId == null) return;
      final idx = _conversations.indexWhere((c) => c.conversationId == convId);
      if (idx == -1) {
        _refreshConversations();
        return;
      }

      setState(() {
        final existing = _conversations[idx];
        final isMine = senderId != null && senderId == _currentUserId;
        final updated = existing.copyWith(
          lastMessage: content,
          lastMessageAt: createdAt,
          lastMessageSenderId: senderId,
          lastMessageIsDeleted: msg['is_deleted_for_everyone'] == true,
          unreadCount: unreadCount ??
              (isMine ? existing.unreadCount : existing.unreadCount + 1),
        );
        _conversations.removeAt(idx);
        _conversations.insert(0, updated);
        _typingConversations.remove(convId);
      });
      authRepo.cacheConversations(_conversations);
    } else if (type == '_ws_connected') {
      _refreshConversations();
    } else if (type == 'unread_update') {
      final convId = event['conversation_id'] as int?;
      final unreadCount = (event['unread_count'] as int?) ?? 0;
      if (convId == null) return;
      final idx = _conversations.indexWhere((c) => c.conversationId == convId);
      if (idx != -1 && _conversations[idx].unreadCount != unreadCount) {
        setState(() {
          _conversations[idx] =
              _conversations[idx].copyWith(unreadCount: unreadCount);
        });
        authRepo.cacheConversations(_conversations);
      }
    } else if (type == 'messages_read') {
      final convId = event['conversation_id'] as int?;
      final readerId = event['reader_id'] as int?;
      final readId = event['last_read_message_id'] as int?;
      if (convId == null || readerId == _currentUserId) return;
      final idx = _conversations.indexWhere((c) => c.conversationId == convId);
      if (idx != -1 && readId != null) {
        setState(() {
          _conversations[idx] = _conversations[idx].copyWith(
            otherLastReadMessageId: readId,
          );
        });
        authRepo.cacheConversations(_conversations);
      }
    } else if (type == 'message_updated') {
      final msgRaw = event['message'];
      if (msgRaw == null) return;
      final msg = Map<String, dynamic>.from(msgRaw);
      final convId = msg['conversation_id'] as int?;
      if (convId == null) return;
      final idx = _conversations.indexWhere((c) => c.conversationId == convId);
      if (idx == -1) return;
      final msgCreated = msg['created_at'] != null
          ? DateTime.tryParse(msg['created_at'].toString())?.toLocal()
          : null;
      final existingAt = _conversations[idx].lastMessageAt;
      if (msgCreated != null && existingAt != null && msgCreated == existingAt) {
        setState(() {
          _conversations[idx] = _conversations[idx].copyWith(
            lastMessage: (msg['content'] ?? '').toString(),
          );
        });
        authRepo.cacheConversations(_conversations);
      }
    } else if (type == 'message_deleted') {
      final scope = event['scope'] as String?;
      final convId = event['conversation_id'] as int?;
      if (scope == 'everyone' && event['message'] != null && convId != null) {
        final msg = Map<String, dynamic>.from(event['message']);
        final idx = _conversations.indexWhere((c) => c.conversationId == convId);
        final msgCreated = msg['created_at'] != null
            ? DateTime.tryParse(msg['created_at'].toString())?.toLocal()
            : null;
        if (idx != -1 &&
            msgCreated != null &&
            _conversations[idx].lastMessageAt == msgCreated) {
          setState(() {
            _conversations[idx] = _conversations[idx].copyWith(
              lastMessage: 'This message was deleted',
              lastMessageIsDeleted: true,
            );
          });
          authRepo.cacheConversations(_conversations);
          return;
        }
        return;
      }
      _refreshConversations();
    } else if (type == 'presence_update') {
      final uid = event['user_id'] as int?;
      if (uid == null) return;
      final isOnline = event['is_online'] == true;
      final lastSeen = event['last_seen'] != null
          ? DateTime.tryParse(event['last_seen'].toString())?.toLocal()
          : null;
      bool changed = false;
      final next = _conversations.map((c) {
        if (c.otherUser.id == uid) {
          changed = true;
          return c.copyWith(
            otherUser: c.otherUser.copyWith(
              isOnline: isOnline,
              lastSeen: lastSeen,
              clearLastSeen: lastSeen == null,
            ),
          );
        }
        return c;
      }).toList();
      if (changed) {
        setState(() {
          _conversations = next;
        });
        authRepo.cacheConversations(next);
      }
    } else if (type == 'typing') {
      final convId = event['conversation_id'] as int?;
      final uid = event['user_id'] as int?;
      final isTyping = event['is_typing'] == true;
      if (convId == null || uid == _currentUserId) return;
      _typingTimers[convId]?.cancel();
      setState(() {
        if (isTyping) {
          _typingConversations.add(convId);
          _typingTimers[convId] = Timer(const Duration(seconds: 4), () {
            if (mounted) {
              setState(() {
                _typingConversations.remove(convId);
              });
            }
          });
        } else {
          _typingConversations.remove(convId);
        }
      });
    }
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    for (final t in _typingTimers.values) {
      t.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final convCountLabel =
        '${_conversations.length} conversation${_conversations.length == 1 ? '' : 's'}';

    return Scaffold(
      backgroundColor: AppColor.white,
      body: SafeArea(
        child: ResponsiveContainer(
          maxWidth: 800,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 30),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 23),
                  child: Row(
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            AppString.good,
                            style: TextStyle(color: AppColor.grey, fontSize: 10),
                          ),
                          SizedBox(height: 5),
                          Text(AppString.verya, style: TextStyle(fontSize: 25)),
                        ],
                      ),
                      Spacer(),
                      IconButton(
                        tooltip: 'New message',
                        style: IconButton.styleFrom(
                          backgroundColor: AppColor.buttonBack,
                        ),
                        onPressed: () async {
                          final changed = await Navigator.push<bool>(
                            context,
                            MaterialPageRoute(
                              builder: (context) => const SearchScreen(),
                            ),
                          );
                          if (mounted && changed == true) {
                            _refreshConversations();
                          }
                        },
                        icon: Icon(Icons.edit_outlined, color: AppColor.blue),
                      ),
                      SizedBox(width: 8),
                      IconButton(
                        tooltip: 'Search',
                        style: IconButton.styleFrom(
                          backgroundColor: AppColor.buttonBack,
                        ),
                        onPressed: () {
                          if (!RoutingBottomnavigation.switchTab(context, 1)) {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (context) =>
                                    const RoutingBottomnavigation(initialIndex: 1),
                              ),
                            );
                          }
                        },
                        icon: Icon(Icons.search, color: AppColor.blue),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 15),
                Divider(height: 1),
                SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 23),
                  child: Row(
                    children: [
                      Text(
                        AppString.message,
                        style: TextStyle(fontWeight: AppFontWeight.w500),
                      ),
                      Spacer(),
                      Text(
                        convCountLabel,
                        style: TextStyle(color: AppColor.grey, fontSize: 10),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 15),
                Divider(height: 1),
                Expanded(
                  child: _isLoading
                      ? Center(child: CircularProgressIndicator())
                      : _errorMessage != null
                          ? Center(
                              child: TextButton(
                                onPressed: () {
                                  setState(() {
                                    _isLoading = true;
                                    _errorMessage = null;
                                  });
                                  _loadInitial();
                                },
                                child: Text(_errorMessage!),
                              ),
                            )
                          : _conversations.isEmpty
                              ? Center(
                                  child: Text(
                                    "No conversations yet. Tap the new message icon to start chatting.",
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: AppColor.grey,
                                      fontSize: 12,
                                    ),
                                  ),
                                )
                              : RefreshIndicator(
                                  onRefresh: _refreshConversations,
                                  child: ListView.builder(
                                    itemCount: _conversations.length,
                                    itemBuilder: (context, index) {
                                      final conv = _conversations[index];
                                      final isTyping = _typingConversations
                                          .contains(conv.conversationId);
                                      final preview = isTyping
                                          ? 'typing...'
                                          : ((conv.lastMessage != null &&
                                                  conv.lastMessage!.isNotEmpty)
                                              ? conv.lastMessage!
                                              : 'Start a conversation');
                                      final timeLabel =
                                          formatChatListTime(conv.lastMessageAt);

                                      return Column(
                                        key: ValueKey(conv.conversationId),
                                        children: [
                                          ListTile(
                                            onTap: () async {
                                              final changed =
                                                  await Navigator.push<bool>(
                                                context,
                                                MaterialPageRoute(
                                                  builder: (context) =>
                                                      MessageScreen(
                                                    userName:
                                                        conv.otherUser.fullName,
                                                    conversationId:
                                                        conv.conversationId,
                                                    targetUser: conv.otherUser,
                                                    otherLastReadMessageId: conv
                                                        .otherLastReadMessageId,
                                                  ),
                                                ),
                                              );
                                              if (mounted && changed == true) {
                                                _refreshConversations();
                                              }
                                            },
                                            leading: UserAvatar(
                                              avatarUrl:
                                                  conv.otherUser.avatarUrl,
                                              isOnline: conv.otherUser.isOnline,
                                            ),
                                            title: Text(
                                              conv.otherUser.fullName,
                                              style: TextStyle(
                                                fontWeight: AppFontWeight.w700,
                                              ),
                                            ),
                                            subtitle: Text(
                                              preview,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: isTyping
                                                    ? AppColor.blue
                                                    : (conv.unreadCount > 0
                                                        ? const Color(0xFF172033)
                                                        : AppColor.grey),
                                                fontWeight: conv.unreadCount > 0
                                                    ? AppFontWeight.w600
                                                    : AppFontWeight.w400,
                                                fontStyle:
                                                    conv.lastMessageIsDeleted &&
                                                            !isTyping
                                                        ? FontStyle.italic
                                                        : FontStyle.normal,
                                                fontSize: 10,
                                              ),
                                            ),
                                            trailing: Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.end,
                                              children: [
                                                if (timeLabel.isNotEmpty)
                                                  Text(
                                                    timeLabel,
                                                    style: TextStyle(
                                                      color: conv.unreadCount > 0
                                                          ? AppColor.blue
                                                          : AppColor.grey,
                                                      fontSize: 10,
                                                      fontWeight:
                                                          conv.unreadCount > 0
                                                              ? AppFontWeight.w600
                                                              : AppFontWeight.w400,
                                                    ),
                                                  ),
                                                if (conv.unreadCount > 0) ...[
                                                  const SizedBox(height: 4),
                                                  Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 6,
                                                      vertical: 2,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: AppColor.blue,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              10),
                                                    ),
                                                    child: Text(
                                                      conv.unreadCount > 99
                                                          ? '99+'
                                                          : '${conv.unreadCount}',
                                                      style: const TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                          Divider(
                                            height: 1,
                                            thickness: 0.5,
                                            color: AppColor.grey,
                                          ),
                                        ],
                                      );
                                    },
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
