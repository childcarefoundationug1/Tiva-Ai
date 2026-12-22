import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tiva_ai/app.dart';

void main() {
  testWidgets('TIVA AI application launches', (WidgetTester tester) async {
    await tester.pumpWidget(TivaApp(authStateChanges: Stream<User?>.empty()));

    expect(find.byType(MaterialApp), findsOneWidget);
  });
}
