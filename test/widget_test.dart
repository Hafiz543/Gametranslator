import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator/main.dart';

void main() {
  testWidgets('Aplikasi terbuka di Langkah 1 (Pilih File)',
      (WidgetTester tester) async {
    await tester.pumpWidget(const GameTranslatorApp());

    expect(find.text('Terjemah Game'), findsOneWidget);
    expect(find.text('Langkah 1 — Pilih file game'), findsOneWidget);
    expect(find.text('Pilih File / ZIP'), findsOneWidget);
  });
}
