import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:konsum/ui/recurring_icon.dart';
import 'package:konsum/ui/theme.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('Farbe und Größe aus dem IconTheme ($brightness)', (
      tester,
    ) async {
      final theme = buildTheme(Colors.green, brightness);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: const Scaffold(
            body: Row(
              children: [
                RecurringIcon(),
                RecurringIcon(off: true),
                IconTheme(
                  data: IconThemeData(color: Colors.red, size: 14),
                  child: RecurringIcon(key: Key('rot')),
                ),
              ],
            ),
          ),
        ),
      );
      final expected =
          theme.iconTheme.color ??
          IconTheme.of(tester.element(find.byType(Row))).color;
      for (final icon
          in tester
              .widgetList<RecurringIcon>(find.byType(RecurringIcon))
              .take(2)) {
        final paint = tester.widget<CustomPaint>(
          find.descendant(
            of: find.byWidget(icon),
            matching: find.byType(CustomPaint),
          ),
        );
        // ignore: avoid_dynamic_calls
        expect((paint.painter as dynamic).color, expected);
        expect(tester.getSize(find.byWidget(icon)), const Size.square(24));
      }
      expect(
        tester.getSize(find.byKey(const Key('rot'))),
        const Size.square(14),
      );
    });
  }
}
