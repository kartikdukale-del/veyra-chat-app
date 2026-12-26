import 'dart:async';
import 'dart:convert';
import 'package:app/const/email_validator.dart';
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

  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: "https://veyra-chat-app.onrender.com",
  );

  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
  final FlutterSecureStorage storage = const FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
  );
  late final Dio dio;
  UserModel? _cachedUser;
  UserSettingsModel? _cachedSettings;
  List<ConversationModel>? _cachedConversations;
  DateTime? _conversationsFetchedAt;
  List<UserModel>? _cachedUsers;
  bool _isRedirectingToLogin = false;

  // Shared user WebSocket (/ws/user) for chat events, presence, unread & notifications
  WebSocketChannel? _userWsChannel;
  StreamSubscription? _userWsSub;
  Timer? _userWsPingTimer;
  Timer? _userWsReconnectTimer;
  bool _userWsConnected = false;
  bool _isConnectingUserWs = false;
  bool _userWsShouldRun = false;
  int _userWsReconnectAttempts = 0;
  DateTime? _lastWsActivityAt;
  final ValueNotifier<bool> userSocketConnected = ValueNotifier<bool>(false);
  final StreamController<Map<String, dynamic>> _userEventController =
      StreamController<Map<String, dynamic>>.broadcast();

  Stream<Map<String, dynamic>> get userEvents => _userEventController.stream;
  bool get isUserSocketConnected => _userWsConnected;
  List<ConversationModel>? get cachedConversations => _cachedConversations;
  List<UserModel>? get cachedUsers => _cachedUsers;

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
              _clearAllCaches();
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

  void _clearAllCaches() {
    _cachedUser = null;
    _cachedSettings = null;
    _cachedConversations = null;
    _conversationsFetchedAt = null;
    _cachedUsers = null;
  }

  void cacheConversations(List<ConversationModel> list) {
    _cachedConversations = List<ConversationModel>.from(list);
    _conversationsFetchedAt = DateTime.now();
  }

  bool isTokenLocallyExpired(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return true;
      final normalized = base64Url.normalize(parts[1]);
      final payload = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (payload is! Map || payload['exp'] == null) return false;
      final expSeconds = (payload['exp'] as num).toInt();
      final expiry = DateTime.fromMillisecondsSinceEpoch(
        expSeconds * 1000,
        isUtc: true,
      );
      return DateTime.now().toUtc().isAfter(
        expiry.subtract(const Duration(seconds: 5)),
      );
    } catch (_) {
      return false;
    }
  }

  bool sendUserSocketEvent(Map<String, dynamic> payload) {
    if (!_userWsConnected || _userWsChannel == null) return false;
    try {
      _userWsChannel!.sink.add(jsonEncode(payload));
      return true;
    } catch (_) {
      _scheduleUserSocketReconnect();
      return false;
    }
  }

  Future<void> connectUserSocket() async {
    _userWsShouldRun = true;
    if (_userWsConnected || _isConnectingUserWs) return;
    _isConnectingUserWs = true;

    try {
      final token = await getToken();
      if (token == null || token.isEmpty || !_userWsShouldRun) return;

      // Warm user & settings cache in background without delaying WS handshake
      if (_cachedUser == null) {
        unawaited(getCurrent().catchError((_) => UserModel(id: 0, fullName: '', email: '')));
      }
      if (_cachedSettings == null) {
        unawaited(getSettings().catchError((_) => UserSettingsModel()));
      }

      _cleanupUserSocket(keepIntent: true);
      final wsUrl =
          "$wsBaseUrl/ws/user?token=${Uri.encodeQueryComponent(token)}";

      final channel = WebSocketChannel.connect(Uri.parse(wsUrl));
      _userWsChannel = channel;
      await channel.ready;
      if (!_userWsShouldRun) {
        channel.sink.close();
        return;
      }

      final wasReconnect = _userWsReconnectAttempts > 0;
      _userWsConnected = true;
      userSocketConnected.value = true;
      _userWsReconnectAttempts = 0;
      _lastWsActivityAt = DateTime.now();

      _userWsPingTimer?.cancel();
      _userWsPingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
        if (!_userWsConnected || _userWsChannel == null) return;
        final lastAct = _lastWsActivityAt;
        if (lastAct != null &&
            DateTime.now().difference(lastAct).inSeconds >= 65) {
          _scheduleUserSocketReconnect();
          return;
        }
        try {
          _userWsChannel!.sink.add(jsonEncode({"type": "ping"}));
        } catch (_) {
          _scheduleUserSocketReconnect();
        }
      });

      _userWsSub = channel.stream.listen(
        (raw) {
          _lastWsActivityAt = DateTime.now();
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

      if (wasReconnect) {
        _userEventController.add({"type": "_ws_connected"});
      }
    } catch (_) {
      _scheduleUserSocketReconnect();
    } finally {
      _isConnectingUserWs = false;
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
    final delay = (2 * (1 << (_userWsReconnectAttempts - 1).clamp(0, 4)))
        .clamp(2, 30);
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
    userSocketConnected.value = false;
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
    final normalizedEmail = EmailValidationHelper.normalize(email);
    final response = await dio.post(
      "/users/login",
      data: {'email': normalizedEmail, 'password': password},
    );
    final token = response.data['access_token'];
    await storage.write(key: 'access_token', value: token);
    _clearAllCaches();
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
    final normalizedEmail = EmailValidationHelper.normalize(email);
    final response = await dio.post(
      "/users/register/request-otp",
      data: {
        "full_name": fullName.trim(),
        "email": normalizedEmail,
        "password": password,
      },
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> verifyRegistrationOtp({
    required String email,
    required String otp,
  }) async {
    final normalizedEmail = EmailValidationHelper.normalize(email);
    final response = await dio.post(
      "/users/register/verify-otp",
      data: {"email": normalizedEmail, "otp": otp.trim()},
    );
    final data = Map<String, dynamic>.from(response.data);
    final token = data['access_token'];
    if (token != null && token.toString().isNotEmpty) {
      await storage.write(key: 'access_token', value: token.toString());
    }
    _clearAllCaches();
    return data;
  }

  Future<Map<String, dynamic>> resendRegistrationOtp({
    required String email,
  }) async {
    final normalizedEmail = EmailValidationHelper.normalize(email);
    final response = await dio.post(
      "/users/register/resend-otp",
      data: {"email": normalizedEmail},
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> requestForgotPasswordOtp({
    required String email,
  }) async {
    final normalizedEmail = EmailValidationHelper.normalize(email);
    final response = await dio.post(
      "/users/forgot-password/request-otp",
      data: {"email": normalizedEmail},
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> verifyForgotPasswordOtp({
    required String email,
    required String otp,
  }) async {
    final normalizedEmail = EmailValidationHelper.normalize(email);
    final response = await dio.post(
      "/users/forgot-password/verify-otp",
      data: {"email": normalizedEmail, "otp": otp.trim()},
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> resendForgotPasswordOtp({
    required String email,
  }) async {
    final normalizedEmail = EmailValidationHelper.normalize(email);
    final response = await dio.post(
      "/users/forgot-password/resend-otp",
      data: {"email": normalizedEmail},
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> resetPassword({
    required String email,
    required String resetToken,
    required String newPassword,
  }) async {
    final normalizedEmail = EmailValidationHelper.normalize(email);
    final response = await dio.post(
      "/users/forgot-password/reset",
      data: {
        "email": normalizedEmail,
        "reset_token": resetToken,
        "new_password": newPassword,
      },
    );
    return Map<String, dynamic>.from(response.data);
  }

  String? extractSuggestedEmail(DioException error) {
    final headerVal = error.response?.headers.value('x-suggested-email');
    if (headerVal != null && headerVal.trim().isNotEmpty) {
      return EmailValidationHelper.normalize(headerVal);
    }
    return null;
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
    if (email != null) payload['email'] = EmailValidationHelper.normalize(email);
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

  Future<List<UserModel>> getAllUsers({
    bool forceRefresh = false,
    String? query,
    int? limit,
    int? offset,
  }) async {
    final isFullFetch =
        (query == null || query.isEmpty) && limit == null && offset == null;
    if (isFullFetch && !forceRefresh && _cachedUsers != null) {
      return _cachedUsers!;
    }
    final response = await dio.get(
      "/users/",
      queryParameters: {
        if (query != null && query.isNotEmpty) "q": query,
        "limit": ?limit,
        "offset": ?offset,
      },
    );
    final List<dynamic> data = response.data;

    final list = data
        .map((user) => UserModel.fromJson(Map<String, dynamic>.from(user)))
        .where(
          (user) =>
              user.email.toLowerCase() != 'testuser123@example.com' &&
              user.fullName.trim().toLowerCase() != 'test user',
        )
        .toList();
    if (isFullFetch) {
      _cachedUsers = list;
    }
    return list;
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
      "last_seen_visibility": ?lastSeenVisibility,
      "online_visibility": ?onlineVisibility,
      "notifications_enabled": ?notificationsEnabled,
      "sound_enabled": ?soundEnabled,
      "enter_to_send": ?enterToSend,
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

  Future<List<ConversationModel>> getConversations({
    bool forceRefresh = true,
  }) async {
    final freshEnough =
        _cachedConversations != null &&
        _conversationsFetchedAt != null &&
        DateTime.now().difference(_conversationsFetchedAt!).inSeconds < 10;
    if (!forceRefresh && freshEnough) {
      return _cachedConversations!;
    }
    final response = await dio.get("/conversations/");
    final List<dynamic> data = response.data;
    final parsed = data
        .map(
          (item) =>
              ConversationModel.fromJson(Map<String, dynamic>.from(item)),
        )
        .toList();
    cacheConversations(parsed);
    return parsed;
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
        "client_msg_id": ?clientMsgId,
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
        "last_message_id": ?lastMessageId,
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
        "client_msg_id": ?clientMsgId,
      },
    );
    return Map<String, dynamic>.from(response.data);
  }

  Future<List<dynamic>> getMessages(
    int conversationId, {
    int? afterId,
    int? beforeId,
    int? limit,
    DateTime? updatedSince,
  }) async {
    final query = <String, dynamic>{
      "after_id": ?afterId,
      "before_id": ?beforeId,
      "limit": ?limit,
      if (updatedSince != null)
        "updated_since": updatedSince.toUtc().toIso8601String(),
    };
    final response = await dio.get(
      "/conversations/$conversationId/messages",
      queryParameters: query.isEmpty ? null : query,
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
    _clearAllCaches();
    await storage.delete(key: "access_token");
  }
}
