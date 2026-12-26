import 'dart:async';
import 'package:app/const/custom_color.dart';
import 'package:app/const/custom_fontweight.dart';
import 'package:app/const/custom_input.dart';
import 'package:app/const/custom_string.dart';
import 'package:app/const/responsive_layout.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:app/utiles/routing_bottomNavigation.dart';
import 'package:app/view/reset_password_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum OtpPurpose { registration, passwordReset }

class OtpVerificationScreen extends StatefulWidget {
  final String email;
  final OtpPurpose purpose;
  final int initialExpirySeconds;
  final int initialResendCooldownSeconds;

  const OtpVerificationScreen({
    super.key,
    required this.email,
    required this.purpose,
    this.initialExpirySeconds = 60,
    this.initialResendCooldownSeconds = 60,
  });

  @override
  State<OtpVerificationScreen> createState() => _OtpVerificationScreenState();
}

class _OtpVerificationScreenState extends State<OtpVerificationScreen> {
  final _formKey = GlobalKey<FormState>();
  final otpController = TextEditingController();
  final AuthRepo authRepo = AuthRepo();

  bool isLoading = false;
  bool isResending = false;
  late int _expiryRemaining;
  late int _resendCooldown;
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    _expiryRemaining = widget.initialExpirySeconds;
    _resendCooldown = widget.initialResendCooldownSeconds;
    _startTimers();
  }

  void _startTimers() {
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_expiryRemaining <= 0 && _resendCooldown <= 0) {
        _countdownTimer?.cancel();
        return;
      }
      setState(() {
        if (_expiryRemaining > 0) _expiryRemaining--;
        if (_resendCooldown > 0) _resendCooldown--;
      });
    });
  }

  String _formatDuration(int totalSeconds) {
    final mins = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final secs = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  Future<void> _verifyOtp() async {
    if (isLoading) return;
    if (!_formKey.currentState!.validate()) return;
    if (_expiryRemaining <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("Verification code expired. Please resend OTP."),
        ),
      );
      return;
    }

    setState(() {
      isLoading = true;
    });

    try {
      final otp = otpController.text.trim();
      if (widget.purpose == OtpPurpose.registration) {
        final result = await authRepo.verifyRegistrationOtp(
          email: widget.email,
          otp: otp,
        );
        final token = result['access_token'];
        if (token == null || token.toString().isEmpty) {
          throw Exception('Access token not received');
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Email verified successfully")),
        );
        Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(builder: (_) => const RoutingBottomnavigation()),
          (route) => false,
        );
      } else {
        final result = await authRepo.verifyForgotPasswordOtp(
          email: widget.email,
          otp: otp,
        );
        final resetToken = result['reset_token']?.toString() ?? '';
        if (resetToken.isEmpty) {
          throw Exception('Reset token not received');
        }
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => ResetPasswordScreen(
              email: widget.email,
              resetToken: resetToken,
            ),
          ),
        );
      }
    } on DioException catch (e) {
      if (!mounted) return;
      final message = authRepo.extractErrorMessage(
        e,
        fallback: "OTP verification failed",
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Verification failed: $e")),
      );
    } finally {
      if (mounted) {
        setState(() {
          isLoading = false;
        });
      }
    }
  }

  Future<void> _resendOtp() async {
    if (_resendCooldown > 0 || isResending) return;

    setState(() {
      isResending = true;
    });

    try {
      final res = widget.purpose == OtpPurpose.registration
          ? await authRepo.resendRegistrationOtp(email: widget.email)
          : await authRepo.resendForgotPasswordOtp(email: widget.email);

      if (!mounted) return;
      otpController.clear();
      setState(() {
        _expiryRemaining = (res['expires_in_seconds'] as int?) ?? 60;
        _resendCooldown = (res['resend_cooldown_seconds'] as int?) ?? 60;
      });
      _startTimers();

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res['message']?.toString() ?? "Verification code resent",
          ),
        ),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      final message = authRepo.extractErrorMessage(
        e,
        fallback: "Failed to resend OTP",
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } finally {
      if (mounted) {
        setState(() {
          isResending = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    otpController.dispose();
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
                Text("Verify Your Email", style: TextStyle(fontSize: 30)),
                SizedBox(height: 6),
                Text(
                  "If this email address is valid, enter the 6-digit verification code dispatched to:",
                  style: TextStyle(color: AppColor.grey, fontSize: 13),
                ),
                SizedBox(height: 4),
                Text(
                  widget.email,
                  style: TextStyle(
                    color: AppColor.blue,
                    fontSize: 13,
                    fontWeight: AppFontWeight.w600,
                  ),
                ),
                SizedBox(height: 24),
                Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "Verification Code",
                        style: TextStyle(
                          fontWeight: AppFontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      SizedBox(height: 8),
                      CustomInput(
                        controller: otpController,
                        hintText: "Enter 6-digit OTP",
                        prefixicon: Icons.mark_email_read_outlined,
                        obscureText: false,
                        keyboardType: TextInputType.number,
                        maxLength: 6,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        validator: (value) {
                          final trimmed = value?.trim() ?? '';
                          if (trimmed.isEmpty) {
                            return "Verification code is required";
                          }
                          if (!RegExp(r'^\d{6}$').hasMatch(trimmed)) {
                            return "Enter the 6-digit verification code";
                          }
                          return null;
                        },
                      ),
                      SizedBox(height: 12),
                      Align(
                        alignment: AlignmentGeometry.centerRight,
                        child: Text(
                          _expiryRemaining > 0
                              ? "Code expires in ${_formatDuration(_expiryRemaining)}"
                              : "Code expired after 60 seconds. Please resend OTP.",
                          style: TextStyle(
                            color: _expiryRemaining > 0
                                ? AppColor.grey
                                : AppColor.red,
                            fontSize: 12,
                            fontWeight: AppFontWeight.w500,
                          ),
                        ),
                      ),
                      SizedBox(height: 24),
                      ElevatedButton(
                        onPressed: isLoading ? null : _verifyOtp,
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
                                "Verify Email",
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
                      "Didn't receive the code? ",
                      style: TextStyle(
                        color: AppColor.hintcolor,
                        fontWeight: AppFontWeight.w400,
                        fontSize: 13,
                      ),
                    ),
                    GestureDetector(
                      onTap: (_resendCooldown == 0 && !isResending && !isLoading)
                          ? _resendOtp
                          : null,
                      child: Text(
                        isResending
                            ? "Sending..."
                            : (_resendCooldown > 0
                                ? "Resend in ${_resendCooldown}s"
                                : "Resend OTP"),
                        style: TextStyle(
                          color: (_resendCooldown == 0 &&
                                  !isResending &&
                                  !isLoading)
                              ? AppColor.blue
                              : AppColor.grey,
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
