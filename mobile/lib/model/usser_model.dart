class UserModel {
  final int id;
  final String fullName;
  final String? username;
  final String email;
  final String about;
  final String? avatarUrl;
  final bool isOnline;
  final DateTime? lastSeen;
  final bool isBlockedByMe;
  final bool hasBlockedMe;

  UserModel({
    required this.id,
    required this.fullName,
    this.username,
    required this.email,
    this.about = 'Available',
    this.avatarUrl,
    this.isOnline = false,
    this.lastSeen,
    this.isBlockedByMe = false,
    this.hasBlockedMe = false,
  });

  UserModel copyWith({
    String? fullName,
    String? username,
    String? email,
    String? about,
    String? avatarUrl,
    bool? isOnline,
    DateTime? lastSeen,
    bool clearLastSeen = false,
    bool? isBlockedByMe,
    bool? hasBlockedMe,
  }) {
    return UserModel(
      id: id,
      fullName: fullName ?? this.fullName,
      username: username ?? this.username,
      email: email ?? this.email,
      about: about ?? this.about,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      isOnline: isOnline ?? this.isOnline,
      lastSeen: clearLastSeen ? null : (lastSeen ?? this.lastSeen),
      isBlockedByMe: isBlockedByMe ?? this.isBlockedByMe,
      hasBlockedMe: hasBlockedMe ?? this.hasBlockedMe,
    );
  }

  factory UserModel.fromJson(Map<String, dynamic> json) {
    return UserModel(
      id: json['id'],
      fullName: json['full_name'] ?? '',
      username: json['username'] as String?,
      email: json['email'] ?? '',
      about: (json['about'] as String?)?.isNotEmpty == true
          ? json['about']
          : 'Available',
      avatarUrl: json['avatar_url'] as String?,
      isOnline: json['is_online'] == true,
      lastSeen: json['last_seen'] != null
          ? DateTime.tryParse(json['last_seen'].toString())?.toLocal()
          : null,
      isBlockedByMe: json['is_blocked_by_me'] == true,
      hasBlockedMe: json['has_blocked_me'] == true,
    );
  }
}
