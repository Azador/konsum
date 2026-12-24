import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:konsum/main.dart';
import 'package:konsum/services/receipt_image.dart';
import 'package:konsum/services/receipt_ocr.dart';
import 'package:konsum/state/app_state.dart';
import 'package:konsum/storage/store.dart';
import 'package:konsum/ui/receipt_page.dart';
import 'package:konsum_core/konsum_core.dart';

/// Liefert für jeden Lauf denselben (erfundenen) Bontext.
class _FakeOcr implements OcrEngine {
  _FakeOcr(this.text, {this.installed = true});
  final String text;
  bool installed;
  int calls = 0;

  @override
  int get parallel => 2;

  @override
  Future<bool> available() async => installed;

  @override
  Future<String> recognize(GrayImage image, {required int psm}) async {
    calls++;
    return text;
  }
}

const _bon = '''
Frischmarkt
Hauptstr. 1
BIO VOLLMILCH 1L        2,58 € B
  (2 x 1,29 €/ST)
OA ORIGINAL SCHEIB      3,49 € B
PFAND                   0,25 € A
Summe                   6,32 €
''';

Future<Uint8List> _photo() async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 60, 120),
    Paint()..color = const Color(0xFFFFFFFF),
  );
  final image = await recorder.endRecording().toImage(60, 120);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  return png!.buffer.asUint8List();
}

const _jamBon = '''
Frischmarkt
Hauptstr. 1
MARMELADE ERDBEER       1,99 € B
MARMELADE KIRSCH        2,09 € B
MARMELADE APRIKOSE      2,19 € B
MARMELADE HIMBEER       2,29 € B
KNUSPERTRAUM            1,00 € B
KNUSPERWOLKE            1,50 € B
Summe                  11,06 €
''';

/// Öffnet die Seite und wartet, bis [last] gelesen ist.
Future<void> _open(
  WidgetTester tester,
  AppState state,
  String bon,
  String last,
) async {
  final photo = (await tester.runAsync(_photo))!;
  await tester.pumpWidget(KonsumApp(state: state));
  tester
      .state<NavigatorState>(find.byType(Navigator).first)
      .push(
        MaterialPageRoute<void>(
          builder: (_) => ReceiptPage(
            session: state.currentGroup!,
            engine: _FakeOcr(bon),
            photo: photo,
          ),
        ),
      );
  for (var i = 0; i < 600 && find.text(last).evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
  }
}

void main() {
  testWidgets('Mehrere Sorten, neuer Artikel, Rest vom Zettel', (tester) async {
    tester.view
      ..physicalSize = const Size(800, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = (await tester.runAsync(
      () => AppState.load(MemoryStore(), random: math.Random(1)),
    ))!;
    final session = state.currentGroup!;
    final group = session.group;
    final list = state.currentListId!;
    final jam = group.createArticle('Marmelade', defaultUnit: Units.pack);
    final butter = group.createArticle('Butter');
    session
      ..apply(jam.changes)
      ..apply(butter.changes);
    for (final (id, n) in [(jam.id, 3), (butter.id, 1)]) {
      session
        ..apply(group.addToList(list, id, quantity: n))
        ..apply(group.setChecked(list, id, true));
    }
    final before = group.articles.length;
    await _open(tester, state, _jamBon, 'KNUSPERWOLKE');

    expect(find.text('→ Marmelade'), findsNWidgets(4));
    expect(find.text('zusammen 4 Packungen (Zettel: 3)'), findsNWidgets(4));
    // Unerkanntes bekommt nichts vom Zettel angedichtet.
    expect(find.text('→ nicht zugeordnet'), findsNWidgets(2));
    expect(find.text('Vom Zettel noch ohne Bonzeile: Butter'), findsOneWidget);

    // Neuer Artikel, Name mit dem Bontext vorbelegt.
    await tester.tap(find.text('KNUSPERTRAUM'));
    await tester.pumpAndSettle();
    expect(find.text('Vom Zettel, noch offen'), findsOneWidget);
    expect(find.text('Schon zugeordnet'), findsOneWidget);
    await tester.tap(find.text('Neuer Artikel …'));
    await tester.pumpAndSettle();
    final field = find.widgetWithText(TextField, 'KNUSPERTRAUM');
    expect(field, findsOneWidget);
    await tester.enterText(field, 'Kekse');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('→ Kekse (neu)'), findsOneWidget);
    expect(find.text('nicht auf dem Zettel'), findsOneWidget);
    expect(group.articles.length, before); // noch nicht angelegt

    // Denselben neuen Artikel einer zweiten Zeile zuordnen.
    await tester.tap(find.text('KNUSPERWOLKE'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Kekse (neu)'));
    await tester.pumpAndSettle();
    expect(find.text('→ Kekse (neu)'), findsNWidgets(2));

    await tester.tap(find.text('6 übernehmen'));
    await tester.pumpAndSettle();
    expect(group.articles.length, before + 1);
    final cookies = group.articles.singleWhere((a) => a.name == 'Kekse');
    expect(group.lastPrice(cookies.id)!.cents, 250);
    expect(group.purchasesOf(articleId: cookies.id).single.amount!.quantity, 2);
    final entry = group.entries(list).singleWhere((e) => e.articleId == jam.id);
    expect(entry.quantity, 4);
    expect(entry.price, 856);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Abbrechen legt keinen neuen Artikel an', (tester) async {
    final state = (await tester.runAsync(
      () => AppState.load(MemoryStore(), random: math.Random(1)),
    ))!;
    final group = state.currentGroup!.group;
    final before = group.articles.length;
    await _open(tester, state, _bon, 'PFAND');
    await tester.tap(find.text('OA ORIGINAL SCHEIB'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Neuer Artikel …'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('→ OA ORIGINAL SCHEIB (neu)'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(group.articles.length, before);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Bon lesen, zuordnen, Preise übernehmen', (tester) async {
    final state = (await tester.runAsync(
      () => AppState.load(MemoryStore(), random: math.Random(1)),
    ))!;
    final session = state.currentGroup!;
    final group = session.group;
    final milk = group.createArticle('Milch');
    final cheese = group.createArticle('old Amsterdam');
    final shop = group.createShop('Frischmarkt');
    session
      ..apply(milk.changes)
      ..apply(cheese.changes)
      ..apply(shop.changes);
    final photo = (await tester.runAsync(_photo))!;
    final ocr = _FakeOcr(_bon);

    await tester.pumpWidget(KonsumApp(state: state));
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) =>
                ReceiptPage(session: session, engine: ocr, photo: photo),
          ),
        );
    // Lesen läuft in Isolates: echte Zeit vergehen lassen.
    for (var i = 0; i < 600 && find.text('PFAND').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    expect(ocr.calls, ocrVariants.length);
    expect(find.textContaining('stimmt mit dem Bon überein'), findsOneWidget);
    // Laden aus dem Bonkopf erkannt.
    expect(find.text('Frischmarkt'), findsWidgets);
    expect(find.text('→ Milch'), findsOneWidget);
    expect(find.text('→ nicht zugeordnet'), findsNWidgets(2));

    // Käse von Hand zuordnen, Pfand immer ignorieren.
    await tester.tap(find.text('OA ORIGINAL SCHEIB'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'old Amsterdam'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PFAND'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Immer ignorieren'));
    await tester.pumpAndSettle();
    expect(find.text('→ wird ignoriert'), findsOneWidget);

    await tester.tap(find.text('2 übernehmen'));
    await tester.pumpAndSettle();
    expect(group.lastPrice(milk.id)!.cents, 258);
    expect(group.lastPrice(milk.id)!.quantity, 2);
    expect(group.lastPrice(cheese.id)!.shopId, shop.id);
    expect(find.text('2 Preise übernommen'), findsOneWidget);

    // Beim nächsten Bon sind die Zuordnungen gelernt.
    final m = ReceiptMatcher(group, shopId: shop.id);
    expect(
      m.match(ReceiptLine(text: 'OA ORIGINAL SCHEIB', cents: 349)).articleId,
      cheese.id,
    );
    expect(m.match(ReceiptLine(text: 'PFAND', cents: 25)).ignore, isTrue);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Tesseract fehlt: Anleitung und erneut prüfen', (tester) async {
    final state = (await tester.runAsync(
      () => AppState.load(MemoryStore(), random: math.Random(1)),
    ))!;
    final ocr = _FakeOcr(_bon, installed: false);
    await tester.pumpWidget(KonsumApp(state: state));
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) =>
                ReceiptPage(session: state.currentGroup!, engine: ocr),
          ),
        );
    await tester.pumpAndSettle();
    expect(find.text('sudo apt install tesseract-ocr'), findsOneWidget);
    expect(find.text('Foto auswählen'), findsNothing);
    expect(find.byTooltip('Foto auswählen'), findsNothing);

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    await tester.tap(find.byTooltip('Befehl kopieren'));
    await tester.pump();
    expect(copied, 'sudo apt install tesseract-ocr');
    expect(find.byTooltip('Kopiert'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byTooltip('Befehl kopieren'), findsOneWidget);

    ocr.installed = true;
    await tester.tap(find.text('Erneut prüfen'));
    await tester.pumpAndSettle();
    expect(find.text('Foto auswählen'), findsOneWidget);
    expect(find.text('sudo apt install tesseract-ocr'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });
}
