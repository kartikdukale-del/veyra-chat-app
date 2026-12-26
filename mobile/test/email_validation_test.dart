import 'package:app/const/email_validator.dart';
import 'package:app/view/create_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('EmailValidationHelper normalizes, validates syntax, and detects typos', () {
    expect(
      EmailValidationHelper.normalize('  T122@Gmail.COM '),
      't122@gmail.com',
    );
    expect(
      EmailValidationHelper.validateRegistrationEmail('t122@gmail.com'),
      isNull,
    );
    expect(
      EmailValidationHelper.validateRegistrationEmail('t122@gmil.com'),
      'Did you mean t122@gmail.com?',
    );
    expect(
      EmailValidationHelper.validateRegistrationEmail('user@gmial.com'),
      'Did you mean user@gmail.com?',
    );
    expect(
      EmailValidationHelper.validateRegistrationEmail('user@yahoo.con'),
      'Did you mean user@yahoo.com?',
    );
    expect(
      EmailValidationHelper.validateRegistrationEmail('user@gmali.com'),
      'Did you mean user@gmail.com?',
    );
    expect(
      EmailValidationHelper.validateRegistrationEmail('user@hotmali.com'),
      'Did you mean user@hotmail.com?',
    );
    expect(
      EmailValidationHelper.validateRegistrationEmail('user@mail.com'),
      isNull,
    );
    expect(
      EmailValidationHelper.validateRegistrationEmail('bad..user@gmail.com'),
      isNotNull,
    );
    expect(
      EmailValidationHelper.validateRegistrationEmail('user@mailinator.com'),
      'Disposable or reserved email domains are not allowed',
    );
  });

  testWidgets('CreateScreen catches t122@gmil.com and offers Fix suggestion',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: CreateScreen()));

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Your name'),
      'Test User',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'you@example.com'),
      't122@gmil.com',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Create a password'),
      'Secret123',
    );

    final createBtn = find.text(' Create account');
    await tester.ensureVisible(createBtn);
    await tester.pumpAndSettle();
    await tester.tap(createBtn);
    await tester.pumpAndSettle();

    expect(find.text('Did you mean t122@gmail.com?'), findsWidgets);
    expect(find.text('Fix'), findsOneWidget);

    await tester.tap(find.text('Fix'));
    await tester.pumpAndSettle();

    expect(find.text('t122@gmail.com'), findsOneWidget);
  });
}
