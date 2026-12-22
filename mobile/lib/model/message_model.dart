class Message {
  final int? id;
  final int? conversationId;
  final int? senderId;
  String text;
  final bool isMe;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final bool isDeletedForEveryone;
  final DateTime? deletedAt;
  final String? clientMsgId;
  final bool isPending;

  Message({
    this.id,
    this.conversationId,
    this.senderId,
    required this.text,
    required this.isMe,
    this.createdAt,
    this.updatedAt,
    this.isDeletedForEveryone = false,
    this.deletedAt,
    this.clientMsgId,
    this.isPending = false,
  });

  factory Message.fromJson(Map<String, dynamic> json, int currentUserId) {
    final senderId = json['sender_id'] as int?;
    final isDeleted = json['is_deleted_for_everyone'] == true;
    return Message(
      id: json['id'] as int?,
      conversationId: json['conversation_id'] as int?,
      senderId: senderId,
      text: isDeleted
          ? 'This message was deleted'
          : (json['content'] ?? '').toString(),
      isMe: senderId == currentUserId,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())?.toLocal()
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())?.toLocal()
          : null,
      isDeletedForEveryone: isDeleted,
      deletedAt: json['deleted_at'] != null
          ? DateTime.tryParse(json['deleted_at'].toString())?.toLocal()
          : null,
      clientMsgId: json['client_msg_id'] as String?,
      isPending: false,
    );
  }
}
