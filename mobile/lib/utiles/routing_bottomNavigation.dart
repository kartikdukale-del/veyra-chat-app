import 'package:app/const/custom_navigation.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:app/repo/notification_service.dart';
import 'package:app/view/chat_screen.dart';
import 'package:app/view/profile_screen.dart';
import 'package:app/view/search_screen.dart';
import 'package:app/view/setting_screen.dart';
import 'package:flutter/material.dart';

class RoutingBottomnavigation extends StatefulWidget {
  final int initialIndex;
  const RoutingBottomnavigation({super.key, this.initialIndex = 0});

  static bool switchTab(BuildContext context, int index) {
    final state =
        context.findAncestorStateOfType<_RoutingBottomnavigationState>();
    if (state == null) return false;
    state.setTabIndex(index);
    return true;
  }

  @override
  State<RoutingBottomnavigation> createState() =>
      _RoutingBottomnavigationState();
}

class _RoutingBottomnavigationState extends State<RoutingBottomnavigation>
    with WidgetsBindingObserver {
  final AuthRepo _authRepo = AuthRepo();
  late int currentIndex;

  final List<Widget> screens = const [
    ChatScreen(),
    SearchScreen(),
    ProfileScreen(),
    SettingScreen(),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    currentIndex = widget.initialIndex;
    NotificationService().init();
    _authRepo.connectUserSocket();
  }

  void setTabIndex(int index) {
    if (!mounted || index == currentIndex) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      currentIndex = index;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _authRepo.connectUserSocket();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _authRepo.disconnectUserSocket();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: currentIndex,
        children: screens,
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          border: Border(
            top: BorderSide(
              color: Colors.grey,
              width: 1,
            ),
          ),
        ),
        child: CustomNavigation(
          currentIndex: currentIndex,
          onTap: setTabIndex,
        ),
      ),
    );
  }
}
