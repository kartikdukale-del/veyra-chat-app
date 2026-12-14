class UserSettingsModel {
  final String lastSeenVisibility;
  final String onlineVisibility;
  final bool notificationsEnabled;
  final bool soundEnabled;
  final bool enterToSend;

  UserSettingsModel({
    this.lastSeenVisibility = 'everyone',
    this.onlineVisibility = 'everyone',
    this.notificationsEnabled = true,
    this.soundEnabled = true,
    this.enterToSend = true,
  });

  UserSettingsModel copyWith({
    String? lastSeenVisibility,
    String? onlineVisibility,
    bool? notificationsEnabled,
    bool? soundEnabled,
    bool? enterToSend,
  }) {
    return UserSettingsModel(
      lastSeenVisibility: lastSeenVisibility ?? this.lastSeenVisibility,
      onlineVisibility: onlineVisibility ?? this.onlineVisibility,
      notificationsEnabled: notificationsEnabled ?? this.notificationsEnabled,
      soundEnabled: soundEnabled ?? this.soundEnabled,
      enterToSend: enterToSend ?? this.enterToSend,
    );
  }

  factory UserSettingsModel.fromJson(Map<String, dynamic> json) {
    return UserSettingsModel(
      lastSeenVisibility:
          (json['last_seen_visibility'] as String?) ?? 'everyone',
      onlineVisibility: (json['online_visibility'] as String?) ?? 'everyone',
      notificationsEnabled: json['notifications_enabled'] != false,
      soundEnabled: json['sound_enabled'] != false,
      enterToSend: json['enter_to_send'] != false,
    );
  }
}
