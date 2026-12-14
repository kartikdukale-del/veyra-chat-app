import 'package:app/const/custom_color.dart';
import 'package:app/const/custom_fontweight.dart';
import 'package:app/const/custom_input.dart';
import 'package:app/const/custom_string.dart';
import 'package:app/const/responsive_layout.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:app/view/login_screen.dart';
import 'package:app/view/otp_verification_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

class CreateScreen extends StatefulWidget {
  const CreateScreen({super.key});
  @override
  State<CreateScreen> createState() => _CreateScreenState();
}

class _CreateScreenState extends State<CreateScreen> {
  final _formKey = GlobalKey<FormState>();
  final nameController = TextEditingController();
  final emailController = TextEditingController();
  final passwordController = TextEditingController();
  final AuthRepo authRepo = AuthRepo();
  bool isLoading = false;
  
  Future<void> signup() async {
    if (isLoading) return;
    if (!_formKey.currentState!.validate()) {
      return;
    }
    setState(() {
      isLoading = true;
    });
    try {
      final email = emailController.text.trim();
      final response = await authRepo.requestRegistrationOtp(
        fullName: nameController.text.trim(),
        email: email,
        password: passwordController.text,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            response['message']?.toString() ??
                "Verification code sent to your email",
          ),
        ),
      );
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (contex) => OtpVerificationScreen(
            email: email,
            purpose: OtpPurpose.registration,
            initialExpirySeconds:
                (response['expires_in_seconds'] as int?) ?? 300,
            initialResendCooldownSeconds:
                (response['resend_cooldown_seconds'] as int?) ?? 60,
          ),
        ),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      final message = authRepo.extractErrorMessage(
        e,
        fallback: "Signup failed",
      );
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if(mounted) {
        setState(() {
          isLoading =false;
        });
      }
    }
  }
  @override

  void dispose() {
    nameController.dispose();
    emailController.dispose();
    passwordController.dispose();
    super.dispose();
  }
@override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColor.white,
      body: SafeArea(
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: ResponsiveContainer(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 23, vertical: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Image.asset("assets/icon/logo.png"),
                  SizedBox(width: 10),
                  Text(
                    AppString.verya,
                    style: TextStyle(
                      fontWeight: AppFontWeight.bold,
                      fontSize: 30,
                    ),
                  ),
                ],
              ),
              SizedBox(height: 36),
              Text(AppString.createacc, style: TextStyle(fontSize: 30)),
              SizedBox(height: 6),
              Text(
                AppString.join,
                style: TextStyle(color: AppColor.grey, fontSize: 13),
              ),
              SizedBox(height: 24),
              Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      AppString.full,
                      style: TextStyle(
                        fontWeight: AppFontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    SizedBox(height: 8),
                    CustomInput(
                      controller: nameController,

                      prefixicon: Icons.account_circle_outlined,
                      obscureText: false,
                      hintText: "Your name",
                      validator: (value) {
                        final trimmed = value?.trim() ?? '';
                        if (trimmed.isEmpty) {
                          return "Full name is required";
                        }
                        if (trimmed.length < 2) {
                          return "Full name must be at least 2 characters";
                        }
                        return null;
                      },
                    ),
                    SizedBox(height: 15),
                    Text(
                      AppString.emailAdd,
                      style: TextStyle(
                        fontWeight: AppFontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    SizedBox(height: 8),
                    CustomInput(
                      controller: emailController,

                      prefixicon: Icons.mail_outline_rounded,
                      obscureText: false,
                      validator: (value) {
                        final trimmed = value?.trim() ?? '';
                        if (trimmed.isEmpty) {
                          return "Email is required";
                        }
                        if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                            .hasMatch(trimmed)) {
                          return "Enter a valid email";
                        }
                        return null;
                      },
                    ),
                    SizedBox(height: 15),
                    Text(
                      AppString.password,
                      style: TextStyle(
                        fontWeight: AppFontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    SizedBox(height: 8),
                    CustomInput(
                      controller: passwordController,

                      hintText: "Create a password",
                      prefixicon: Icons.lock_outline_rounded,
                      obscureText: true,
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return "Password is requird";
                        }
                        if (value.length < 6) {
                          return "Password must at least 6 characters";
                        }
                        if (value.length > 72) {
                          return "Password must not exceed 72 characters";
                        }
                        return null;
                      },
                    ),
                    SizedBox(height: 6),
                    Text(
                      AppString.use,
                      style: TextStyle(color: AppColor.grey, fontSize: 10),
                    ),
                    SizedBox(height: 20),
                    ElevatedButton(
                      onPressed: isLoading ? null: signup,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColor.blue,
                        minimumSize: Size(double.infinity, 55),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadiusGeometry.circular(12),
                        ),
                      ),
                      child: isLoading?CircularProgressIndicator(
                        color: AppColor.white
                      )
                      :Text(
                        AppString.create,
                        style: TextStyle(
                          color: AppColor.white,
                          fontSize: 16,
                          fontWeight: AppFontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    AppString.already,
                    style: TextStyle(
                      color: AppColor.hintcolor,
                      fontWeight: AppFontWeight.w400,
                      fontSize: 13,
                    ),
                  ),
                  GestureDetector(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(builder: (context) => LoginScreen()),
                      );
                    },
                    child: Text(
                      AppString.log,
                      style: TextStyle(
                        color: AppColor.blue,
                        fontSize: 13,
                        fontWeight: AppFontWeight.w600,
                      ),
                    ),
                  ),
                ],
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
