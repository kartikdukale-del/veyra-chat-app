import 'dart:async';
import 'dart:convert';
import 'package:app/repo/auth_repo.dart';
import 'package:app/view/profile_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeProfileHttpAdapter implements HttpClientAdapter {
  String currentAbout = 'Available';
  Completer<void>? patchGate;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path == '/users/me' && options.method == 'PATCH') {
      if (patchGate != null) {
        await patchGate!.future;
      }
      final body = options.data;
      if (body is Map && body['about'] != null) {
        currentAbout = body['about'].toString();
      }
    }

    final payload = jsonEncode({
      'id': 1,
      'full_name': 'Alex Morgan',
      'username': 'alex_morgan',
      'email': 'alex.morgan@gmail.com',
      'about': currentAbout,
      'avatar_url': null,
      'is_verified': true,
    });
    return ResponseBody.fromString(
      payload,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel secureStorageChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  late HttpClientAdapter originalAdapter;
  late _FakeProfileHttpAdapter fakeAdapter;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (MethodCall call) async {
      if (call.method == 'read') {
        return 'test-jwt-token';
      }
      return null;
    });

    final repo = AuthRepo();
    originalAdapter = repo.dio.httpClientAdapter;
    fakeAdapter = _FakeProfileHttpAdapter();
    repo.dio.httpClientAdapter = fakeAdapter;
  });

  tearDown(() {
    AuthRepo().dio.httpClientAdapter = originalAdapter;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
  });

  testWidgets(
      'Updating About in ProfileScreen does not throw controller/dependent/build-scope errors',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
          child: child ?? const SizedBox.shrink(),
        ),
        home: const ProfileScreen(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Available'), findsOneWidget);

    await tester.ensureVisible(find.text('Edit profile'));
    await tester.tap(find.text('Edit profile'));
    await tester.pumpAndSettle();

    final aboutField = find.widgetWithText(TextFormField, 'About');
    expect(aboutField, findsOneWidget);
    await tester.enterText(aboutField, 'Building fast chat apps');
    await tester.pump();

    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));

    // Step through dialog exit transition frames to ensure controllers and dependents
    // remain valid until DialogRoute finishes unmounting.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    expect(find.text('Building fast chat apps'), findsOneWidget);
    expect(find.text('Profile updated'), findsOneWidget);
  });

  testWidgets(
      'Disposing ProfileScreen while About update API request is in-flight is safe',
      (WidgetTester tester) async {
    fakeAdapter.patchGate = Completer<void>();

    await tester.pumpWidget(
      const MaterialApp(home: ProfileScreen()),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Edit profile'));
    await tester.tap(find.text('Edit profile'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextFormField, 'About'),
      'Updated while unmounting',
    );
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    // Unmount ProfileScreen before updateProfile completes
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();

    fakeAdapter.patchGate!.complete();
    await tester.pumpAndSettle();
  });
}
