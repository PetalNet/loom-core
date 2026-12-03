import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:loom_spike/main.dart';

void main() {
  testWidgets('Sign-in starts by requesting an email code', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginPage()));
    expect(find.byKey(const Key('email')), findsOneWidget);
    expect(find.byKey(const Key('code')), findsNothing);
    expect(find.text('Email me a code'), findsOneWidget);
  });
}
