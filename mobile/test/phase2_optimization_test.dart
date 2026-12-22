import 'dart:convert';
import 'package:app/const/user_avatar.dart';
import 'package:app/model/message_model.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

String _makeJwtWithExp(int expEpochSeconds) {
  final header = base64Url.encode(utf8.encode(jsonEncode({'alg': 'HS256'})));
  final payload = base64Url.encode(
    utf8.encode(jsonEncode({'sub': '1', 'exp': expEpochSeconds})),
  );
  return '$header.$payload.sig';
}

void main() {
  test('AuthRepo.isTokenLocallyExpired detects valid vs expired JWTs', () {
    final repo = AuthRepo();
    final futureExp =
        DateTime.now().toUtc().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
            1000;
    final pastExp =
        DateTime.now().toUtc().subtract(const Duration(minutes: 5)).millisecondsSinceEpoch ~/
            1000;

    expect(repo.isTokenLocallyExpired(_makeJwtWithExp(futureExp)), isFalse);
    expect(repo.isTokenLocallyExpired(_makeJwtWithExp(pastExp)), isTrue);
    expect(repo.isTokenLocallyExpired('invalid-jwt'), isTrue);
  });

  test('Message.fromJson preserves client_msg_id and deleted preview', () {
    final msg = Message.fromJson(
      {
        'id': 42,
        'conversation_id': 7,
        'sender_id': 9,
        'content': 'hello',
        'client_msg_id': 'cm_99',
        'is_deleted_for_everyone': false,
      },
      9,
    );
    expect(msg.id, 42);
    expect(msg.isMe, isTrue);
    expect(msg.clientMsgId, 'cm_99');
    expect(msg.isPending, isFalse);

    final deleted = Message.fromJson(
      {
        'id': 43,
        'conversation_id': 7,
        'sender_id': 10,
        'content': 'secret',
        'is_deleted_for_everyone': true,
      },
      9,
    );
    expect(deleted.text, 'This message was deleted');
    expect(deleted.isDeletedForEveryone, isTrue);
  });

  testWidgets('UserAvatar uses ResizeImage for bounded avatar decode',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: UserAvatar(
            avatarUrl: 'https://example.com/avatar.jpg',
            radius: 20,
            isOnline: true,
          ),
        ),
      ),
    );

    final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
    expect(avatar.backgroundImage, isA<ResizeImage>());
    final resized = avatar.backgroundImage as ResizeImage;
    expect(resized.width, isNotNull);
    expect(resized.width! <= 512, isTrue);
  });
}
