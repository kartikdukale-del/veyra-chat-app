import 'package:app/model/usser_model.dart';

class ConversationModel {
  final int conversationId;
  final UserModel otherUser;
  final String? lastMessage;
  final DateTime? lastMessageAt;
  final int? lastMessageSenderId;
  final bool lastMessageIsDeleted;
  final int unreadCount;
  final int? otherLastReadMessageId;

  ConversationModel({
    required this.conversationId,
    required this.otherUser,
    this.lastMessage,
    this.lastMessageAt,
    this.lastMessageSenderId,
    this.lastMessageIsDeleted = false,
    this.unreadCount = 0,
    this.otherLastReadMessageId,
  });

  ConversationModel copyWith({
    UserModel? otherUser,
    String? lastMessage,
    DateTime? lastMessageAt,
    int? lastMessageSenderId,
    bool? lastMessageIsDeleted,
    int? unreadCount,
    int? otherLastReadMessageId,
  }) {
    return ConversationModel(
      conversationId: conversationId,
      otherUser: otherUser ?? this.otherUser,
      lastMessage: lastMessage ?? this.lastMessage,
      lastMessageAt: lastMessageAt ?? this.lastMessageAt,
      lastMessageSenderId: lastMessageSenderId ?? this.lastMessageSenderId,
      lastMessageIsDeleted: lastMessageIsDeleted ?? this.lastMessageIsDeleted,
      unreadCount: unreadCount ?? this.unreadCount,
      otherLastReadMessageId:
          otherLastReadMessageId ?? this.otherLastReadMessageId,
    );
  }

  factory ConversationModel.fromJson(Map<String, dynamic> json) {
    return ConversationModel(
      conversationId: json['conversation_id'],
      otherUser: UserModel.fromJson(
        Map<String, dynamic>.from(json['other_user']),
      ),
      lastMessage: json['last_message'] as String?,
      lastMessageAt: json['last_message_at'] != null
          ? DateTime.tryParse(json['last_message_at'].toString())?.toLocal()
          : null,
      lastMessageSenderId: json['last_message_sender_id'] as int?,
      lastMessageIsDeleted: json['last_message_is_deleted'] == true,
      unreadCount: (json['unread_count'] as int?) ?? 0,
      otherLastReadMessageId: json['other_last_read_message_id'] as int?,
    );
  }
}
