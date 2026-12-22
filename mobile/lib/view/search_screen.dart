import 'package:app/const/custom_color.dart';
import 'package:app/const/custom_fontweight.dart';
import 'package:app/const/custom_input.dart';
import 'package:app/const/custom_string.dart';
import 'package:app/const/responsive_layout.dart';
import 'package:app/const/user_avatar.dart';
import 'package:app/model/usser_model.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:app/view/message_screen.dart';
import 'package:flutter/material.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final AuthRepo authRepo = AuthRepo();
  late final TextEditingController searchController;
  late Future<List<UserModel>> _usersFuture;

  @override
  void initState() {
    super.initState();
    searchController = TextEditingController();
    _usersFuture = authRepo.getAllUsers();
  }

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  Future<void> _openConversationWithUser(UserModel user) async {
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final res = await authRepo.findConversationWith(user.id);
      if (!mounted) return;

      final convId = res['conversation_id'] as int?;
      final otherUser = res['other_user'] != null
          ? UserModel.fromJson(Map<String, dynamic>.from(res['other_user']))
          : user;
      final otherReadId = res['other_last_read_message_id'] as int?;

      final changed = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (context) => MessageScreen(
            userName: otherUser.fullName,
            conversationId: convId,
            targetUser: otherUser,
            otherLastReadMessageId: otherReadId,
          ),
        ),
      );
      if (mounted && canPopForRefresh() && changed == true) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Unable to open chat")),
      );
    }
  }

  bool canPopForRefresh() => Navigator.canPop(context);

  @override
  Widget build(BuildContext context) {
    final canPop = Navigator.canPop(context);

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
                      if (canPop) ...[
                        IconButton(
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          icon: const Icon(Icons.arrow_back_outlined),
                          onPressed: () => Navigator.pop(context),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(AppString.find, style: TextStyle(fontSize: 25)),
                          SizedBox(height: 5),
                          Text(
                            AppString.search,
                            style: TextStyle(color: AppColor.grey, fontSize: 10),
                          ),
                        ],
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
                      Expanded(
                        child: CustomInput(
                          autofocus: false,
                          controller: searchController,
                          hintText: "Search users by name or username",
                          prefixicon: Icons.search_rounded,
                          prefixIconColor: AppColor.blue,
                          obscureText: false,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 23),
                  child: Text(
                    AppString.suggested,
                    style: TextStyle(fontWeight: AppFontWeight.w500),
                  ),
                ),
                SizedBox(height: 15),
                Divider(height: 1),
                Expanded(
                  child: FutureBuilder<List<UserModel>>(
                    future: _usersFuture,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return Center(
                          child: TextButton(
                            onPressed: () {
                              setState(() {
                                _usersFuture = authRepo.getAllUsers();
                              });
                            },
                            child: Text("Unable to load users. Tap to retry"),
                          ),
                        );
                      }
                      final allUsers = snapshot.data ?? [];
                      return ValueListenableBuilder<TextEditingValue>(
                        valueListenable: searchController,
                        builder: (context, textValue, _) {
                          final query = textValue.text.trim().toLowerCase();

                          final filteredUsers = allUsers.where((user) {
                            if (query.isEmpty) return true;
                            final nameMatch =
                                user.fullName.toLowerCase().contains(query);
                            final usernameMatch = (user.username ?? '')
                                .toLowerCase()
                                .contains(query);
                            return nameMatch || usernameMatch;
                          }).toList();

                          if (filteredUsers.isEmpty) {
                            return Center(child: Text("No users found"));
                          }

                          return RefreshIndicator(
                            onRefresh: () async {
                              setState(() {
                                _usersFuture =
                                    authRepo.getAllUsers(forceRefresh: true);
                              });
                              await _usersFuture;
                            },
                            child: ListView.builder(
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              itemCount: filteredUsers.length,
                              itemBuilder: (context, index) {
                                final user = filteredUsers[index];
                                final subtitleText =
                                    (user.username != null &&
                                            user.username!.isNotEmpty)
                                        ? '@${user.username}'
                                        : user.about;

                                return ListTile(
                                  key: ValueKey(user.id),
                                  onTap: () => _openConversationWithUser(user),
                                  leading: UserAvatar(
                                    avatarUrl: user.avatarUrl,
                                    isOnline: user.isOnline,
                                  ),
                                  title: Text(user.fullName),
                                  subtitle: Text(
                                    subtitleText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: AppColor.grey,
                                      fontSize: 10,
                                    ),
                                  ),
                                  trailing: TextButton(
                                    onPressed: () =>
                                        _openConversationWithUser(user),
                                    child: Text("Message"),
                                  ),
                                );
                              },
                            ),
                          );
                        },
                      );
                    },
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
