import 'package:app/const/custom_color.dart';
import 'package:app/const/custom_fontweight.dart';
import 'package:app/const/custom_string.dart';
import 'package:app/const/responsive_layout.dart';
import 'package:app/const/user_avatar.dart';
import 'package:app/model/privacy_settings_model.dart';
import 'package:app/model/usser_model.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:app/utiles/routing_bottomNavigation.dart';
import 'package:app/view/forgot_password_screen.dart';
import 'package:app/view/login_screen.dart';
import 'package:flutter/material.dart';

class SettingScreen extends StatefulWidget {
  const SettingScreen({super.key});

  @override
  State<SettingScreen> createState() => _SettingScreenState();
}

class _SettingScreenState extends State<SettingScreen> {
  final AuthRepo authRepo = AuthRepo();

  Future<void> handleLogout() async {
    await authRepo.logout();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (context) => const LoginScreen()),
      (route) => false,
    );
  }

  Future<void> _openAccountDialog() async {
    try {
      final user = await authRepo.getCurrent();
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppColor.white,
          title: const Text('Account Settings'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Name: ${user.fullName}'),
              const SizedBox(height: 6),
              Text(
                'Username: ${user.username != null && user.username!.isNotEmpty ? "@${user.username}" : "Not set"}',
              ),
              const SizedBox(height: 6),
              Text('Email: ${user.email}'),
              const SizedBox(height: 6),
              const Text('Status: Verified'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const ForgotPasswordScreen(),
                  ),
                );
              },
              child: const Text('Change Password'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to load account details')),
      );
    }
  }

  Future<void> _openPrivacySheet() async {
    try {
      var settings = await authRepo.getSettings();
      if (!mounted) return;

      String lastSeen = settings.lastSeenVisibility;
      String onlineStatus = settings.onlineVisibility;
      bool saving = false;

      await showModalBottomSheet(
        context: context,
        backgroundColor: AppColor.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        builder: (sheetCtx) {
          return StatefulBuilder(
            builder: (ctx, setSheetState) {
              Future<void> savePrivacy(
                String newLastSeen,
                String newOnline,
              ) async {
                setSheetState(() {
                  lastSeen = newLastSeen;
                  onlineStatus = newOnline;
                  saving = true;
                });
                try {
                  await authRepo.updateSettings(
                    lastSeenVisibility: newLastSeen,
                    onlineVisibility: newOnline,
                  );
                } finally {
                  if (ctx.mounted) {
                    setSheetState(() {
                      saving = false;
                    });
                  }
                }
              }

              return Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text(
                          'Privacy Settings',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const Spacer(),
                        if (saving)
                          const SizedBox(
                            height: 16,
                            width: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Who can see my Last Seen?',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    DropdownButton<String>(
                      value: lastSeen,
                      isExpanded: true,
                      items: const [
                        DropdownMenuItem(
                          value: 'everyone',
                          child: Text('Everyone'),
                        ),
                        DropdownMenuItem(
                          value: 'contacts',
                          child: Text('My Contacts'),
                        ),
                        DropdownMenuItem(
                          value: 'nobody',
                          child: Text('Nobody'),
                        ),
                      ],
                      onChanged: (val) {
                        if (val != null) savePrivacy(val, onlineStatus);
                      },
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Who can see my Online Status?',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    DropdownButton<String>(
                      value: onlineStatus,
                      isExpanded: true,
                      items: const [
                        DropdownMenuItem(
                          value: 'everyone',
                          child: Text('Everyone'),
                        ),
                        DropdownMenuItem(
                          value: 'contacts',
                          child: Text('My Contacts'),
                        ),
                        DropdownMenuItem(
                          value: 'nobody',
                          child: Text('Nobody'),
                        ),
                      ],
                      onChanged: (val) {
                        if (val != null) savePrivacy(lastSeen, val);
                      },
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to load privacy settings')),
      );
    }
  }

  Future<void> _openNotificationsSheet() async {
    try {
      final UserSettingsModel settings = await authRepo.getSettings();
      if (!mounted) return;
      bool notifEnabled = settings.notificationsEnabled;
      bool soundEnabled = settings.soundEnabled;

      await showModalBottomSheet(
        context: context,
        backgroundColor: AppColor.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        builder: (sheetCtx) {
          return StatefulBuilder(
            builder: (ctx, setSheetState) {
              return Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Notification Settings',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      activeThumbColor: AppColor.blue,
                      title: const Text('Message Notifications'),
                      subtitle: const Text(
                        'Show alerts for new messages when not viewing the chat',
                      ),
                      value: notifEnabled,
                      onChanged: (val) async {
                        setSheetState(() => notifEnabled = val);
                        await authRepo.updateSettings(
                          notificationsEnabled: val,
                        );
                      },
                    ),
                    SwitchListTile(
                      activeThumbColor: AppColor.blue,
                      title: const Text('Notification Sound'),
                      subtitle: const Text('Play sound for incoming alerts'),
                      value: soundEnabled,
                      onChanged: notifEnabled
                          ? (val) async {
                              setSheetState(() => soundEnabled = val);
                              await authRepo.updateSettings(soundEnabled: val);
                            }
                          : null,
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to load notification settings')),
      );
    }
  }

  Future<void> _openChatSettingsSheet() async {
    try {
      final settings = await authRepo.getSettings();
      if (!mounted) return;
      bool enterToSend = settings.enterToSend;

      await showModalBottomSheet(
        context: context,
        backgroundColor: AppColor.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        builder: (sheetCtx) {
          return StatefulBuilder(
            builder: (ctx, setSheetState) {
              return Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Chat Settings',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      activeThumbColor: AppColor.blue,
                      title: const Text('Enter is send'),
                      subtitle: const Text(
                        'Pressing Enter key sends your message',
                      ),
                      value: enterToSend,
                      onChanged: (val) async {
                        setSheetState(() => enterToSend = val);
                        await authRepo.updateSettings(enterToSend: val);
                      },
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to load chat settings')),
      );
    }
  }

  Future<void> _openBlockedUsersSheet() async {
    try {
      List<UserModel> blocked = await authRepo.getBlockedUsers();
      if (!mounted) return;

      await showModalBottomSheet(
        context: context,
        backgroundColor: AppColor.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        builder: (sheetCtx) {
          return StatefulBuilder(
            builder: (ctx, setSheetState) {
              return Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Blocked Users',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (blocked.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        child: Center(
                          child: Text(
                            'No blocked users',
                            style: TextStyle(color: AppColor.grey),
                          ),
                        ),
                      )
                    else
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: blocked.length,
                          itemBuilder: (context, index) {
                            final user = blocked[index];
                            return ListTile(
                              leading: UserAvatar(
                                avatarUrl: user.avatarUrl,
                                showOnlineBadge: false,
                              ),
                              title: Text(user.fullName),
                              subtitle: Text(
                                user.username != null &&
                                        user.username!.isNotEmpty
                                    ? '@${user.username}'
                                    : user.email,
                              ),
                              trailing: TextButton(
                                onPressed: () async {
                                  await authRepo.unblockUser(user.id);
                                  setSheetState(() {
                                    blocked.removeWhere((u) => u.id == user.id);
                                  });
                                },
                                child: const Text('Unblock'),
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              );
            },
          );
        },
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to load blocked users')),
      );
    }
  }

  void _openAboutDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColor.white,
        title: const Text('About Veyra'),
        content: const Text(
          'Veyra Chat App\nVersion 1.0.0\nSimple. Private. Connected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Container(
              height: 40,
              width: 40,
              decoration: BoxDecoration(
                color: AppColor.buttonBack,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: AppColor.blue),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: AppFontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 9,
                      color: AppColor.grey,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: AppColor.grey),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColor.white,
      body: SafeArea(
        child: SingleChildScrollView(
          child: ResponsiveContainer(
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
                              AppString.settings,
                              style: TextStyle(fontSize: 25),
                            ),
                            SizedBox(height: 15),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 23,
                      vertical: 15,
                    ),
                    child: Column(
                      children: [
                        Divider(height: 1),
                        SizedBox(height: 11),
                        _buildSettingRow(
                          icon: Icons.edit_outlined,
                          title: 'Edit Profile',
                          subtitle: 'Photo, name, username and bio',
                          onTap: () {
                            if (!RoutingBottomnavigation.switchTab(context, 2)) {
                              Navigator.pushReplacement(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => const RoutingBottomnavigation(
                                    initialIndex: 2,
                                  ),
                                ),
                              );
                            }
                          },
                        ),
                        SizedBox(height: 11),
                        Divider(height: 1),
                        SizedBox(height: 11),
                        _buildSettingRow(
                          icon: Icons.person,
                          title: AppString.account,
                          subtitle: AppString.personal,
                          onTap: _openAccountDialog,
                        ),
                        SizedBox(height: 11),
                        Divider(height: 1),
                        SizedBox(height: 11),
                        _buildSettingRow(
                          icon: Icons.lock_outlined,
                          title: AppString.privacy,
                          subtitle: 'Last seen and online status',
                          onTap: _openPrivacySheet,
                        ),
                        SizedBox(height: 11),
                        Divider(height: 1),
                        SizedBox(height: 11),
                        _buildSettingRow(
                          icon: Icons.notifications_none_rounded,
                          title: AppString.notifications,
                          subtitle: AppString.sound,
                          onTap: _openNotificationsSheet,
                        ),
                        SizedBox(height: 11),
                        Divider(height: 1),
                        SizedBox(height: 11),
                        _buildSettingRow(
                          icon: Icons.chat_bubble_outline_rounded,
                          title: 'Chat Settings',
                          subtitle: 'Enter key send preference',
                          onTap: _openChatSettingsSheet,
                        ),
                        SizedBox(height: 11),
                        Divider(height: 1),
                        SizedBox(height: 11),
                        _buildSettingRow(
                          icon: Icons.block_outlined,
                          title: 'Blocked Users',
                          subtitle: 'Manage blocked accounts',
                          onTap: _openBlockedUsersSheet,
                        ),
                        SizedBox(height: 11),
                        Divider(height: 1),
                        SizedBox(height: 11),
                        _buildSettingRow(
                          icon: Icons.help_outline_outlined,
                          title: 'About Veyra',
                          subtitle: AppString.support,
                          onTap: _openAboutDialog,
                        ),
                        SizedBox(height: 11),
                        Divider(height: 1),
                        SizedBox(height: 20),
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: Size(double.infinity, 55),
                            foregroundColor: AppColor.red,
                            backgroundColor: AppColor.logoutback,
                            side: BorderSide(color: AppColor.logoutside),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadiusGeometry.circular(8),
                            ),
                            padding: EdgeInsets.symmetric(horizontal: 12),
                          ),
                          onPressed: handleLogout,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.logout, size: 16, weight: 600),
                              SizedBox(width: 8),
                              Text(
                                AppString.logout,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: AppFontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: 20),
                        Align(
                          alignment: AlignmentGeometry.bottomCenter,
                          child: Text(
                            AppString.version,
                            style: TextStyle(fontSize: 9, color: AppColor.grey),
                          ),
                        ),
                      ],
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
