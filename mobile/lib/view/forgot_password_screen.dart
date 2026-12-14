import 'package:app/const/custom_color.dart';
import 'package:app/const/custom_fontweight.dart';
import 'package:app/const/custom_input.dart';
import 'package:app/const/custom_string.dart';
import 'package:app/const/responsive_layout.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:app/view/otp_verification_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  final _formKey = GlobalKey<FormState>();
  final emailController = TextEditingController();
  final AuthRepo authRepo = AuthRepo();
  bool isLoading = false;

  @override
  void dispose() {
    emailController.dispose();
    super.dispose();
  }

  Future<void> _sendOtp() async {
    if (isLoading) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      isLoading = true;
    });

    try {
      final email = emailController.text.trim();
      final res = await authRepo.requestForgotPasswordOtp(email: email);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res['message']?.toString() ??
                "If this email is registered, a verification code has been sent.",
          ),
        ),
      );
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => OtpVerificationScreen(
            email: email,
            purpose: OtpPurpose.passwordReset,
            initialExpirySeconds: (res['expires_in_seconds'] as int?) ?? 300,
            initialResendCooldownSeconds:
                (res['resend_cooldown_seconds'] as int?) ?? 60,
          ),
        ),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      final message = authRepo.extractErrorMessage(
        e,
        fallback: "Failed to send verification code",
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Request failed: $e")),
      );
    } finally {
      if (mounted) {
        setState(() {
          isLoading = false;
        });
      }
    }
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
                Text("Forgot Password?", style: TextStyle(fontSize: 30)),
                SizedBox(height: 6),
                Text(
                  "Enter your registered email address to reset your password.",
                  style: TextStyle(color: AppColor.grey, fontSize: 13),
                ),
                SizedBox(height: 24),
                Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        AppString.email,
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
                        keyboardType: TextInputType.emailAddress,
                        validator: (value) {
                          final trimmed = value?.trim() ?? '';
                          if (trimmed.isEmpty) {
                            return "Email is Required";
                          }
                          if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                              .hasMatch(trimmed)) {
                            return "Enter a Valid Email";
                          }
                          return null;
                        },
                      ),
                      SizedBox(height: 24),
                      ElevatedButton(
                        onPressed: isLoading ? null : _sendOtp,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColor.blue,
                          minimumSize: Size(double.infinity, 55),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadiusGeometry.circular(12),
                          ),
                        ),
                        child: isLoading
                            ? SizedBox(
                                height: 24,
                                width: 24,
                                child: CircularProgressIndicator(
                                  color: AppColor.white,
                                  strokeWidth: 2.5,
                                ),
                              )
                            : Text(
                                "Send OTP",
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
                SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      "Remember your password? ",
                      style: TextStyle(
                        color: AppColor.hintcolor,
                        fontWeight: AppFontWeight.w400,
                        fontSize: 13,
                      ),
                    ),
                    GestureDetector(
                      onTap: () => Navigator.pop(context),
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
