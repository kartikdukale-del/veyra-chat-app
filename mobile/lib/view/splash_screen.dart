import 'dart:async';
import 'package:app/const/custom_color.dart';
import 'package:app/const/custom_string.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:app/utiles/routing_bottomNavigation.dart';
import 'package:app/view/login_screen.dart';
import 'package:flutter/material.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});
  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  final AuthRepo _authRepo = AuthRepo();

  @override
  void initState() {
    super.initState();
    _checkSession();
  }

  Future<void> _checkSession() async {
    final token = await _authRepo.getToken();
    if (!mounted) return;

    if (token != null &&
        token.isNotEmpty &&
        !_authRepo.isTokenLocallyExpired(token)) {
      // Warm cached user in background; 401 interceptor handles revoked tokens safely
      unawaited(
        _authRepo.getCurrent().then<void>((_) {}, onError: (_) {}),
      );
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (context) => const RoutingBottomnavigation(),
        ),
      );
      return;
    }

    if (token != null && token.isNotEmpty) {
      await _authRepo.logout();
      if (!mounted) return;
    }

    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (context) => const LoginScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColor.white,
      body: SafeArea(
        child: SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Spacer(),
              Column(
                children: [
                  Image.asset("assets/icon/logo.png", height: 80, width: 80),
                  Text(AppString.verya, style: TextStyle(fontSize: 30)),
                  Text(
                    AppString.closer,
                    style: TextStyle(color: AppColor.grey, fontSize: 12),
                  ),
                ],
              ),
              Spacer(),
              Padding(
                padding: const EdgeInsets.only(bottom: 25),
                child: Column(
                  children: [
                    SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(color: AppColor.blue),
                    ),
                    SizedBox(height: 6),
                    Text(
                      AppString.simple,
                      style: TextStyle(color: AppColor.grey, fontSize: 9),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
