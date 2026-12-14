import 'dart:async';
import 'dart:convert';
import 'package:app/model/conversation_model.dart';
import 'package:app/model/privacy_settings_model.dart';
import 'package:app/model/usser_model.dart';
import 'package:app/repo/notification_service.dart';
import 'package:app/view/login_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class AuthRepo {
  static final AuthRepo _instance = AuthRepo._internal();
  factory AuthRepo() => _instance;

  static const String apiBaseUrl = "https://veyra-chat-app.onrender.com";

  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
  final FlutterSecureStorage storage = const FlutterSecureStorage();
  late final Dio dio;
  UserModel? _cachedUser;
  UserSettingsModel? _cachedSettings;
  bool _isRedirectingToLogin = false;

  // Global user WebSocket (/ws/user) for presence, chat list updates & notifications
  WebSocketChannel? _userWsChannel;
  StreamSubscription? _userWsSub;
  Timer? _userWsPingTimer;
  Timer? _userWsReconnectTimer;
  bool _userWsConnected = false;
  bool _userWsShouldRun = false;
  int _userWsReconnectAttempts = 0;
  final StreamController<Map<String, dynamic>> _userEventController =
      StreamController<Map<String, dynamic>>.broadcast();

  Stream<Map<String, dynamic>> get userEvents => _userEventController.stream;

  String get wsBaseUrl {
    if (apiBaseUrl.startsWith("https://")) {
      return apiBaseUrl.replaceFirst("https://", "wss://");
    }
    return apiBaseUrl.replaceFirst("http://", "ws://");
  }

  String? resolveMediaUrl(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      return raw;
    }
    if (raw.startsWith('/')) {
      return '$apiBaseUrl$raw';
    }
    return '$apiBaseUrl/$raw';
  }

  AuthRepo._internal() {
    dio = Dio(
      BaseOptions(
        baseUrl: apiBaseUrl,
        connectTimeout: const Duration(seconds: 45),
        receiveTimeout: const Duration(seconds: 45),
        headers: {"Content-Type": "application/json"},
      ),
    )..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            final token = await storage.read(key: "access_token");
            if (token != null && token.isNotEmpty) {
              options.headers['Authorization'] = 'Bearer $token';
            }
            handler.next(options);
          },
          onError: (error, handler) async {
            final path = error.requestOptions.path;
            final isAuthEndpoint =
                path.contains('/users/login') ||
                path.contains('/users/signup') ||
                path.contains('/users/register/') ||
                path.contains('/users/forgot-password/');
            if (error.response?.statusCode == 401 && !isAuthEndpoint) {
              await disconnectUserSocket();
              await storage.delete(key: "access_token");
              _cachedUser = null;
              _cachedSettings = null;
              if (!_isRedirectingToLogin && navigatorKey.currentState != null) {
                _isRedirectingToLogin = true;
                navigatorKey.currentState!.pushAndRemoveUntil(
                  MaterialPageRoute(builder: (_) => const LoginScreen()),
                  (route) => false,
                );
                Future.delayed(const Duration(seconds: 1), () {
                  _isRedirectingToLogin = false;
                });
              }
            }
            handler.next(error);
          },
        ),
      );
  }

  Future<void> connectUserSocket() async {
    _userWsShouldRun = true;
    if (_userWsConnected) return;

    final token = await getToken();
    if (token == null || token.isEmpty) return;

    // Ensure cached user & settings exist so notifications can respect settings
    try {
      await getCurrent();
      await getSettings();
    } catch (_) {}

    _cleanupUserSocket(keepIntent: true);
    final wsUrl =
        "$wsBaseUrl/ws/user?token=${Uri.encodeQueryComponent(token)}";

    try {
      final channel = WebSocketChannel.connect(Uri.parse(wsUrl));
      _userWsChannel = channel;
      await channel.ready;
      if (!_userWsShouldRun) {
        channel.sink.close();
        return;
      }

      _userWsConnected = true;
      _userWsReconnectAttempts = 0;

      _userWsPingTimer?.cancel();
      _userWsPingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
        if (_userWsConnected && _userWsChannel != null) {
          try {
            _userWsChannel!.sink.add(jsonEncode({"type": "ping"}));
          } catch (_) {}
        }
      });

      _userWsSub = channel.stream.listen(
        (raw) {
          try {
            final event = Map<String, dynamic>.from(jsonDecode(raw.toString()));
            _userEventController.add(event);
            _maybeTriggerNotification(event);
          } catch (_) {}
        },
        onError: (_) => _scheduleUserSocketReconnect(),
        onDone: () => _scheduleUserSocketReconnect(),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleUserSocketReconnect();
    }
  }

  void _maybeTriggerNotification(Map<String, dynamic> event) {
    if (event['type'] != 'new_message' || event['message'] == null) return;
    final msgMap = Map<String, dynamic>.from(event['message']);
    final senderId = msgMap['sender_id'] as int?;
    final convId = msgMap['conversation_id'] as int?;
    final myId = _cachedUser?.id;
    if (senderId == null || convId == null || myId == null || senderId == myId) {
      return;
    }

    final settings = _cachedSettings;
    if (settings != null && !settings.notificationsEnabled) return;

    final senderName =
        (event['sender_name'] as String?)?.isNotEmpty == true
            ? event['sender_name'] as String
            : 'New message';
    final body = (msgMap['content'] ?? '').toString();
    NotificationService().showMessageNotification(
      conversationId: convId,
      senderName: senderName,
      body: body,
      playSound: settings?.soundEnabled ?? true,
    );
  }

  void _scheduleUserSocketReconnect() {
    _cleanupUserSocket(keepIntent: true);
    if (!_userWsShouldRun) return;
    _userWsReconnectTimer?.cancel();
    _userWsReconnectAttempts++;
    final delay = (_userWsReconnectAttempts * 2).clamp(2, 15);
    _userWsReconnectTimer = Timer(Duration(seconds: delay), () {
      if (_userWsShouldRun && !_userWsConnected) {
        connectUserSocket();
      }
    });
  }

  void _cleanupUserSocket({bool keepIntent = false}) {
    if (!keepIntent) {
      _userWsShouldRun = false;
    }
    _userWsConnected = false;
    _userWsPingTimer?.cancel();
    _userWsPingTimer = null;
    _userWsSub?.cancel();
    _userWsSub = null;
    try {
      _userWsChannel?.sink.close();
    } catch (_) {}
    _userWsChannel = null;
  }

  Future<void> disconnectUserSocket() async {
    _userWsReconnectTimer?.cancel();
    _userWsReconnectTimer = null;
    _cleanupUserSocket(keepIntent: false);
  }

  Future<String?> getToken() async {
    return storage.read(key: "access_token");
  }

  Future<Map<String, dynamic>> login({
    required String email,
    required String password,
  }) async {
    final response = await dio.post(
      "/users/login",
      data: {'email': email, 'password': password},
    );
    final token = response.data['access_token'];
    await storage.write(key: 'access_token', value: token);
    _cachedUser = null;
    _cachedSettings = null;
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> signup({
    required String fullName,
    required String email,
    required String password,
  }) async {
    return requestRegistrationOtp(
      fullName: fullName,
      email: email,
      password: password,
    );
  }

  Future<Map<String, dynamic>> requestRegistrationOtp({
    required String fullName,
    required String email,
    required String password,
  }) async {
    final response = await dio.post(
      "/users/register/request-otp",
      data: {
        "full_name": fullName,
        "email": email,
        "password": password,
      },
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> verifyRegistrationOtp({
    required String email,
    required String otp,
  }) async {
    final response = await dio.post(
      "/users/register/verify-otp",
      data: {"email": email, "otp": otp},
    );
    final data = Map<String, dynamic>.from(response.data);
    final token = data['access_token'];
    if (token != null && token.toString().isNotEmpty) {
      await storage.write(key: 'access_token', value: token.toString());
    }
    _cachedUser = null;
    _cachedSettings = null;
    return data;
  }

  Future<Map<String, dynamic>> resendRegistrationOtp({
    required String email,
  }) async {
    final response = await dio.post(
      "/users/register/resend-otp",
      data: {"email": email},
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> requestForgotPasswordOtp({
    required String email,
  }) async {
    final response = await dio.post(
      "/users/forgot-password/request-otp",
      data: {"email": email},
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> verifyForgotPasswordOtp({
    required String email,
    required String otp,
  }) async {
    final response = await dio.post(
      "/users/forgot-password/verify-otp",
      data: {"email": email, "otp": otp},
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> resendForgotPasswordOtp({
    required String email,
  }) async {
    final response = await dio.post(
      "/users/forgot-password/resend-otp",
      data: {"email": email},
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> resetPassword({
    required String email,
    required String resetToken,
    required String newPassword,
  }) async {
    final response = await dio.post(
      "/users/forgot-password/reset",
      data: {
        "email": email,
        "reset_token": resetToken,
        "new_password": newPassword,
      },
    );
    return Map<String, dynamic>.from(response.data);
  }

  String extractErrorMessage(
    DioException error, {
    String fallback = "Something went wrong. Please try again.",
  }) {
    final data = error.response?.data;
    if (data is Map) {
      final detail = data['detail'];
      if (detail is String && detail.isNotEmpty) {
        return detail;
      }
      if (detail is List && detail.isNotEmpty) {
        final first = detail.first;
        if (first is Map && first['msg'] != null) {
          return first['msg'].toString();
        }
      }
    }
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout) {
      return "Server connection timed out. Please try again.";
    }
    return fallback;
  }

  Future<UserModel> getCurrent({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedUser != null) {
      return _cachedUser!;
    }
    final response = await dio.get("/users/me");
    _cachedUser = UserModel.fromJson(Map<String, dynamic>.from(response.data));
    return _cachedUser!;
  }

  Future<UserModel> updateProfile({
    String? fullName,
    String? username,
    String? email,
    String? about,
  }) async {
    final payload = <String, dynamic>{};
    if (fullName != null) payload['full_name'] = fullName;
    if (username != null && username.trim().isNotEmpty) {
      payload['username'] = username.trim().toLowerCase();
    }
    if (email != null) payload['email'] = email;
    if (about != null) payload['about'] = about;

    final response = await dio.patch("/users/me", data: payload);
    _cachedUser = UserModel.fromJson(Map<String, dynamic>.from(response.data));
    return _cachedUser!;
  }

  Future<UserModel> uploadAvatar(XFile imageFile) async {
    final bytes = await imageFile.readAsBytes();
    final filename =
        imageFile.name.isNotEmpty ? imageFile.name : 'avatar.jpg';
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename),
    });
    final response = await dio.post(
      "/users/me/avatar",
      data: formData,
      options: Options(contentType: 'multipart/form-data'),
    );
    _cachedUser = UserModel.fromJson(Map<String, dynamic>.from(response.data));
    return _cachedUser!;
  }

  Future<UserModel> removeAvatar() async {
    final response = await dio.delete("/users/me/avatar");
    _cachedUser = UserModel.fromJson(Map<String, dynamic>.from(response.data));
    return _cachedUser!;
  }

  Future<UserModel> getUserById(int userId) async {
    final response = await dio.get("/users/$userId");
    return UserModel.fromJson(Map<String, dynamic>.from(response.data));
  }

  Future<List<UserModel>> getAllUsers() async {
    final response = await dio.get("/users/");
    final List<dynamic> data = response.data;

    return data
        .map((user) => UserModel.fromJson(Map<String, dynamic>.from(user)))
        .where(
          (user) =>
              user.email.toLowerCase() != 'testuser123@example.com' &&
              user.fullName.trim().toLowerCase() != 'test user',
        )
        .toList();
  }

  Future<UserSettingsModel> getSettings({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedSettings != null) {
      return _cachedSettings!;
    }
    final response = await dio.get("/users/settings");
    _cachedSettings = UserSettingsModel.fromJson(
      Map<String, dynamic>.from(response.data),
    );
    return _cachedSettings!;
  }

  Future<UserSettingsModel> updateSettings({
    String? lastSeenVisibility,
    String? onlineVisibility,
    bool? notificationsEnabled,
    bool? soundEnabled,
    bool? enterToSend,
  }) async {
    final payload = <String, dynamic>{
      if (lastSeenVisibility != null)
        'last_seen_visibility': lastSeenVisibility,
      if (onlineVisibility != null) 'online_visibility': onlineVisibility,
      if (notificationsEnabled != null)
        'notifications_enabled': notificationsEnabled,
      if (soundEnabled != null) 'sound_enabled': soundEnabled,
      if (enterToSend != null) 'enter_to_send': enterToSend,
    };
    final response = await dio.patch("/users/settings", data: payload);
    _cachedSettings = UserSettingsModel.fromJson(
      Map<String, dynamic>.from(response.data),
    );
    return _cachedSettings!;
  }

  Future<List<UserModel>> getBlockedUsers() async {
    final response = await dio.get("/users/blocked");
    final List<dynamic> data = response.data;
    return data
        .map((u) => UserModel.fromJson(Map<String, dynamic>.from(u)))
        .toList();
  }

  Future<void> blockUser(int targetUserId) async {
    await dio.post("/users/block/$targetUserId");
  }

  Future<void> unblockUser(int targetUserId) async {
    await dio.delete("/users/block/$targetUserId");
  }

  Future<void> registerDeviceToken(
    String token, {
    String platform = 'android',
  }) async {
    await dio.post(
      "/users/device-token",
      data: {"token": token, "platform": platform},
    );
  }

  Future<List<ConversationModel>> getConversations() async {
    final response = await dio.get("/conversations/");
    final List<dynamic> data = response.data;
    return data
        .map(
          (item) =>
              ConversationModel.fromJson(Map<String, dynamic>.from(item)),
        )
        .toList();
  }

  Future<Map<String, dynamic>> findConversationWith(int targetUserId) async {
    final response = await dio.get("/conversations/with/$targetUserId");
    return Map<String, dynamic>.from(response.data);
  }

  Future<int> createConversation(int targetUserId) async {
    final response = await dio.post(
      "/conversations/",
      queryParameters: {"target_user_id": targetUserId},
    );
    return response.data['conversation_id'];
  }

  Future<Map<String, dynamic>> sendFirstMessage(
    int targetUserId,
    String content, {
    String? clientMsgId,
  }) async {
    final response = await dio.post(
      "/conversations/send-first",
      data: {
        "target_user_id": targetUserId,
        "content": content,
        if (clientMsgId != null) "client_msg_id": clientMsgId,
      },
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<void> markConversationRead(
    int conversationId, {
    int? lastMessageId,
  }) async {
    await dio.post(
      "/conversations/$conversationId/read",
      data: {
        if (lastMessageId != null) "last_message_id": lastMessageId,
      },
    );
  }

  Future<Map<String, dynamic>> sendMessage(
    int conversationId,
    String content, {
    String? clientMsgId,
  }) async {
    final response = await dio.post(
      "/conversations/$conversationId/messages",
      data: {
        "content": content,
        if (clientMsgId != null) "client_msg_id": clientMsgId,
      },
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<List<dynamic>> getMessages(
    int conversationId, {
    int? afterId,
  }) async {
    final response = await dio.get(
      "/conversations/$conversationId/messages",
      queryParameters: afterId != null ? {"after_id": afterId} : null,
    );
    return response.data;
  }

  Future<Map<String, dynamic>> editMessage(
    int conversationId,
    int messageId,
    String content,
  ) async {
    final response = await dio.patch(
      "/conversations/$conversationId/messages/$messageId",
      data: {"content": content},
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<void> deleteMessage(
    int conversationId,
    int messageId, {
    String scope = 'everyone',
  }) async {
    await dio.delete(
      "/conversations/$conversationId/messages/$messageId",
      queryParameters: {"scope": scope},
    );
  }

  Future<void> logout() async {
    await disconnectUserSocket();
    await NotificationService().cancelAll();
    _cachedUser = null;
    _cachedSettings = null;
    await storage.delete(key: "access_token");
  }
}
