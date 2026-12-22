import 'package:app/view/create_screen.dart';
import 'package:app/view/forgot_password_screen.dart';
import 'package:app/view/login_screen.dart';
import 'package:app/view/reset_password_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Login password hidden by default and toggles without clearing text',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));

    final passwordField = find.widgetWithText(TextFormField, 'Enter your password');
    expect(passwordField, findsOneWidget);

    EditableText editable() => tester.widget<EditableText>(
          find.descendant(of: passwordField, matching: find.byType(EditableText)),
        );

    await tester.enterText(passwordField, 'Secret123');
    await tester.pump();

    expect(editable().obscureText, isTrue);
    expect(editable().controller.text, 'Secret123');
    expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);

    await tester.tap(find.byIcon(Icons.visibility_off_outlined));
    await tester.pump();

    expect(editable().obscureText, isFalse);
    expect(editable().controller.text, 'Secret123');
    expect(find.byIcon(Icons.visibility_outlined), findsOneWidget);

    await tester.tap(find.byIcon(Icons.visibility_outlined));
    await tester.pump();

    expect(editable().obscureText, isTrue);
    expect(editable().controller.text, 'Secret123');
  });

  testWidgets('Registration password toggles visibility cleanly',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: CreateScreen()));

    final passwordField = find.widgetWithText(TextFormField, 'Create a password');
    expect(passwordField, findsOneWidget);

    await tester.enterText(passwordField, 'RegPass99');
    await tester.pump();

    EditableText editable() => tester.widget<EditableText>(
          find.descendant(of: passwordField, matching: find.byType(EditableText)),
        );

    expect(editable().obscureText, isTrue);
    await tester.tap(find.byIcon(Icons.visibility_off_outlined));
    await tester.pump();
    expect(editable().obscureText, isFalse);
    expect(editable().controller.text, 'RegPass99');
  });

  testWidgets('Reset password & confirm password toggle independently',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ResetPasswordScreen(
          email: 'user@example.com',
          resetToken: 'token1234567890123456',
        ),
      ),
    );

    final newPwdField = find.widgetWithText(TextFormField, 'Enter new password');
    final confirmPwdField = find.widgetWithText(TextFormField, 'Confirm new password');

    await tester.enterText(newPwdField, 'NewPass123');
    await tester.enterText(confirmPwdField, 'NewPass123');
    await tester.pump();

    EditableText newEditable() => tester.widget<EditableText>(
          find.descendant(of: newPwdField, matching: find.byType(EditableText)),
        );
    EditableText confirmEditable() => tester.widget<EditableText>(
          find.descendant(of: confirmPwdField, matching: find.byType(EditableText)),
        );

    expect(newEditable().obscureText, isTrue);
    expect(confirmEditable().obscureText, isTrue);

    final toggles = find.byIcon(Icons.visibility_off_outlined);
    expect(toggles, findsNWidgets(2));

    await tester.tap(toggles.first);
    await tester.pump();

    expect(newEditable().obscureText, isFalse);
    expect(confirmEditable().obscureText, isTrue);
    expect(newEditable().controller.text, 'NewPass123');
    expect(confirmEditable().controller.text, 'NewPass123');
  });

  testWidgets('Forgot password rejects invalid email format client-side',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: ForgotPasswordScreen()));

    await tester.enterText(find.byType(TextFormField), 'not-an-email');
    await tester.tap(find.text('Send OTP'));
    await tester.pump();

    expect(find.text('Enter a Valid Email'), findsOneWidget);
  });
}
