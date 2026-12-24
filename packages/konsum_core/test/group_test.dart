import 'dart:math' as math;

import 'package:konsum_core/konsum_core.dart';
import 'package:test/test.dart';

/// Zwei Geräte derselben Gruppe mit steuerbarer Uhr.
class Setup {
  Setup() {
    alice = Group(HlcClock('alice', now: () => now), random: math.Random(1));
    bob = Group(HlcClock('bob', now: () => now), random: math.Random(2));
  }

  int now = 1000;
  late final Group alice;
  late final Group bob;

  /// Überträgt Änderungen von einem Gerät auf das andere.
  void send(List<Change> changes, Group to) => to.receive(changes);
}

void main() {
  late Setup s;
  late String listId;
  late String spaghetti;

  setUp(() {
    s = Setup();
    final list = s.alice.createList('Familie');
    final article = s.alice.createArticle('Spaghetti', defaultUnit: Units.pack);
    listId = list.id;
    spaghetti = article.id;
    s.send([...list.changes, ...article.changes], s.bob);
  });

  test('Artikel auf die Liste, abhaken, aufräumen', () {
    s.alice.addToList(listId, spaghetti, quantity: 2);
    expect(s.alice.entries(listId).single.unit, Units.pack);

    s.alice.setChecked(listId, spaghetti, true);
    s.alice.clearChecked(listId);

    expect(s.alice.entries(listId), isEmpty);
    expect(s.alice.article(spaghetti), isNotNull, reason: 'bleibt im Stamm');
    expect(s.alice.purchases.single.articleId, spaghetti);
  });

  test('Erneut hinzugefügter Artikel: frischer Eintrag, Notiz bleibt', () {
    s.alice.addToList(listId, spaghetti, quantity: 3);
    s.alice.setNote(spaghetti, 'Vollkorn');
    s.alice.setChecked(listId, spaghetti, true);
    s.alice.clearChecked(listId);

    s.alice.addToList(listId, spaghetti);
    final entry = s.alice.entries(listId).single;
    expect(entry.quantity, isNull);
    expect(entry.note, 'Vollkorn');
    expect(entry.checked, isFalse);
  });

  group('Notiz einer älteren Version am Eintrag', () {
    late String other;
    setUp(() {
      other = s.alice.createList('Party').id;
      s.alice.addToList(listId, spaghetti);
      s.alice.addToList(other, spaghetti);
      s.alice.updateEntry(listId, spaghetti, {'note': 'Vollkorn'});
    });

    test('gilt für den Artikel, auf allen Listen', () {
      expect(s.alice.note(spaghetti), 'Vollkorn');
      expect(s.alice.entries(other).single.note, 'Vollkorn');
    });

    test('bleibt nach Aufräumen, Entfernen und Löschen der Liste', () {
      for (final remove in [
        () {
          s.alice.setChecked(listId, spaghetti, true);
          return s.alice.clearChecked(listId);
        },
        () => s.alice.removeFromList(listId, spaghetti),
        () => s.alice.deleteList(listId),
      ]) {
        final before = s.alice.replica.snapshot();
        final g = Group(HlcClock('kopie'))..receive(before);
        final changes = remove();
        g.receive(changes);
        expect(s.alice.note(spaghetti), 'Vollkorn');
        expect(g.note(spaghetti), 'Vollkorn');
        // Zurück auf Anfang für den nächsten Weg.
        s.alice.replica.drop(Types.article, spaghetti);
        s.alice.updateArticle(spaghetti, {'name': 'Spaghetti'});
        s.alice.addToList(listId, spaghetti);
        s.alice.updateEntry(listId, spaghetti, {'note': 'Vollkorn'});
      }
    });

    test('Verschiedene Notizen auf zwei Listen gehen nicht verloren', () {
      s.alice.updateEntry(other, spaghetti, {'note': 'viele'});
      s.alice.removeFromList(listId, spaghetti);
      expect(
        s.alice.note(spaghetti)!.split(' · '),
        unorderedEquals(['Vollkorn', 'viele']),
      );
    });

    test('Löschen am Artikel löscht auch sie', () {
      s.alice.setNote(spaghetti, '');
      expect(s.alice.note(spaghetti), isNull);
      expect(s.alice.entries(listId).single.note, isNull);
      s.alice.removeFromList(listId, spaghetti);
      expect(s.alice.note(spaghetti), isNull);
    });
  });

  test('Gleichzeitige Änderungen verschiedener Felder bleiben erhalten', () {
    s.send(s.alice.addToList(listId, spaghetti), s.bob);

    final a = s.alice.updateEntry(listId, spaghetti, {'quantity': 4});
    final b = s.bob.updateEntry(listId, spaghetti, {'basePrice': 199});
    s.send(a, s.bob);
    s.send(b, s.alice);

    for (final g in [s.alice, s.bob]) {
      final e = g.entries(listId).single;
      expect(e.quantity, 4);
      expect(e.basePrice, 199);
    }
  });

  test('Gleichzeitiges Ändern desselben Feldes: beide Geräte einigen sich', () {
    s.send(s.alice.addToList(listId, spaghetti), s.bob);

    final a = s.alice.updateEntry(listId, spaghetti, {'quantity': 1});
    final b = s.bob.updateEntry(listId, spaghetti, {'quantity': 5});
    s.send(a, s.bob);
    s.send(b, s.alice);

    expect(
      s.alice.entries(listId).single.quantity,
      s.bob.entries(listId).single.quantity,
    );
  });

  test('Gleichzeitiges Hinzufügen erzeugt kein Duplikat', () {
    final a = s.alice.addToList(listId, spaghetti, quantity: 1);
    final b = s.bob.addToList(listId, spaghetti, quantity: 2);
    s.send(a, s.bob);
    s.send(b, s.alice);

    expect(s.alice.entries(listId), hasLength(1));
    expect(s.bob.entries(listId), hasLength(1));
  });

  test('Reihenfolge und Wiederholung beim Empfang spielen keine Rolle', () {
    final changes = [
      ...s.alice.addToList(listId, spaghetti, quantity: 1),
      ...s.alice.updateEntry(listId, spaghetti, {'quantity': 2}),
      ...s.alice.setChecked(listId, spaghetti, true),
    ];
    final carol = Group(HlcClock('carol'));
    carol.receive(s.alice.replica.snapshot().reversed);
    carol.receive(changes.reversed);
    carol.receive(changes);

    final e = carol.entries(listId).single;
    expect(e.quantity, 2);
    expect(e.checked, isTrue);
  });

  test('Barcodes: mehrere pro Artikel, Zuordnung verschiebbar', () {
    final nudeln = s.alice.createArticle('Nudeln').id;
    s.alice.assignBarcode('4000000000001', spaghetti);
    s.alice.assignBarcode('4000000000002', spaghetti);
    expect(s.alice.barcodesOf(spaghetti), hasLength(2));
    expect(s.alice.articleForBarcode('4000000000002')!.id, spaghetti);

    s.alice.assignBarcode('4000000000002', nudeln);
    expect(s.alice.articleForBarcode('4000000000002')!.id, nudeln);
    expect(s.alice.barcodesOf(spaghetti), ['4000000000001']);
  });

  test('Artikel endgültig löschen entfernt Barcodes und Einträge', () {
    s.alice.assignBarcode('4000000000001', spaghetti);
    s.alice.addToList(listId, spaghetti);
    s.send(s.alice.deleteArticle(spaghetti), s.bob);

    expect(s.alice.article(spaghetti), isNull);
    expect(s.alice.articleForBarcode('4000000000001'), isNull);
    expect(s.alice.entries(listId), isEmpty);
    expect(s.bob.article(spaghetti), isNull);
  });

  test('Sortierung nach Ladenlayout', () {
    final obst = s.alice.createCategory('Obst').id;
    final kuehl = s.alice.createCategory('Kühlregal').id;
    final aepfel = s.alice.createArticle('Äpfel', categoryId: obst).id;
    final milch = s.alice.createArticle('Milch', categoryId: kuehl).id;
    s.alice.updateArticle(spaghetti, {'categoryId': null});
    final famila = s.alice.createShop('Famila').id;
    final kaufland = s.alice.createShop('Kaufland').id;
    s.alice.updateShop(famila, categoryOrder: [obst, kuehl]);
    s.alice.updateShop(kaufland, categoryOrder: [kuehl, obst]);
    for (final a in [aepfel, milch, spaghetti]) {
      s.alice.addToList(listId, a);
    }

    List<String> order(String shop) => [
      for (final e in s.alice.entries(listId, shopId: shop))
        s.alice.article(e.articleId)!.name,
    ];
    expect(order(famila), ['Äpfel', 'Milch', 'Spaghetti']);
    expect(order(kaufland), ['Milch', 'Äpfel', 'Spaghetti']);
  });

  test(
    'Vorschläge: häufig gekaufte zuerst, nichts was schon auf der Liste steht',
    () {
      final milch = s.alice.createArticle('Milch').id;
      final mehl = s.alice.createArticle('Mehl').id;
      for (var i = 0; i < 2; i++) {
        s.alice.addToList(listId, milch);
        s.alice.setChecked(listId, milch, true);
        s.alice.clearChecked(listId);
      }
      expect(s.alice.suggestions(listId).map((a) => a.id), [
        milch,
        mehl,
        spaghetti,
      ]);

      s.alice.addToList(listId, milch);
      expect(s.alice.suggestions(listId, query: 'm').map((a) => a.id), [mehl]);
    },
  );

  test('Vorschläge: abgehakte Einträge nur mit includeChecked', () {
    final milch = s.alice.createArticle('Milch').id;
    s.alice.addToList(listId, milch);
    s.alice.setChecked(listId, milch, true);
    expect(s.alice.suggestions(listId, query: 'milch'), isEmpty);
    expect(
      s.alice
          .suggestions(listId, query: 'milch', includeChecked: true)
          .map((a) => a.id),
      [milch],
    );

    // Erneut hinzufügen holt den Eintrag zurück, statt einen zweiten anzulegen.
    s.alice.addToList(listId, milch);
    final entries = s.alice.entries(listId).where((e) => e.articleId == milch);
    expect(entries.single.checked, isFalse);
    expect(
      s.alice.suggestions(listId, query: 'milch', includeChecked: true),
      isEmpty,
    );
  });

  group('Einheit und Inhalt am Artikel', () {
    late String zweite;
    ListEntry on(String list) =>
        s.alice.entries(list).singleWhere((e) => e.articleId == spaghetti);

    setUp(() {
      final list = s.alice.createList('Zweite');
      zweite = list.id;
      s.send(list.changes, s.bob);
    });

    test('gehen in alle Einträge, auch auf andere Geräte', () {
      s.send([
        ...s.alice.addToList(listId, spaghetti, quantity: 2),
        ...s.alice.addToList(zweite, spaghetti, quantity: 3),
      ], s.bob);
      final changes = s.alice.setArticleUnit(
        spaghetti,
        unit: Units.can,
        packSize: 400,
        packUnit: Units.gram,
      );
      final a = s.alice.article(spaghetti)!;
      expect(a.defaultUnit, Units.can);
      expect((a.packSize, a.packUnit), (400, Units.gram));
      for (final (list, q) in [(listId, 2), (zweite, 3)]) {
        final e = on(list);
        expect((e.quantity, e.unit), (q, Units.can));
        expect((e.packSize, e.packUnit), (400, Units.gram));
      }
      s.send(changes, s.bob);
      expect(s.bob.entries(zweite).single.unit, Units.can);
    });

    test('anderer Inhalt: Menge und Preis je Einheit bleiben', () {
      s.alice.setArticleUnit(
        spaghetti,
        unit: Units.can,
        packSize: 400,
        packUnit: Units.gram,
      );
      s.alice.addToList(listId, spaghetti, quantity: 2);
      // 0,99 € je Dose à 400 g = 2,475 €/kg.
      s.alice.updateEntry(listId, spaghetti, {'basePrice': 247.5});
      s.alice.setArticleUnit(
        spaghetti,
        unit: Units.can,
        packSize: 500,
        packUnit: Units.gram,
      );
      final e = on(listId);
      expect(e.quantity, 2);
      expect(e.totalCents, 198);
    });

    test('umrechenbare Einheit: Menge umgerechnet, Grundpreis bleibt', () {
      s.alice.setArticleUnit(
        spaghetti,
        unit: Units.can,
        packSize: 400,
        packUnit: Units.gram,
      );
      s.alice.addToList(listId, spaghetti, quantity: 2);
      s.alice.updateEntry(listId, spaghetti, {'basePrice': 250});
      s.alice.setArticleUnit(spaghetti, unit: Units.kilogram);
      var e = on(listId);
      expect((e.quantity, e.unit, e.basePrice), (0.8, Units.kilogram, 250));
      expect(e.totalCents, 200);
      // Der Artikel behält seinen Inhalt für den Weg zurück.
      expect(s.alice.article(spaghetti)!.packSize, 400);

      s.alice.setArticleUnit(spaghetti, unit: Units.gram);
      expect(on(listId).quantity, 800);

      s.alice.setArticleUnit(
        spaghetti,
        unit: Units.can,
        packSize: 400,
        packUnit: Units.gram,
      );
      e = on(listId);
      expect((e.quantity, e.unit, e.totalCents), (2, Units.can, 200));
    });

    test('nicht umrechenbar: Zahl bleibt, hin und zurück ohne Verlust', () {
      s.alice.setArticleUnit(spaghetti, unit: Units.can);
      s.alice.addToList(listId, spaghetti, quantity: 2);
      s.alice.updateEntry(listId, spaghetti, {'basePrice': 99});
      s.alice.setArticleUnit(spaghetti);
      var e = on(listId);
      expect((e.quantity, e.unit, e.totalCents), (2, Units.pack, 198));
      s.alice.setArticleUnit(spaghetti, unit: Units.can);
      e = on(listId);
      expect((e.quantity, e.unit, e.totalCents), (2, Units.can, 198));
    });

    test('unveränderte Einträge bleiben unberührt', () {
      s.alice.addToList(listId, spaghetti, quantity: 2);
      expect(s.alice.setArticleUnit(spaghetti, unit: Units.pack), isEmpty);
    });
  });

  group('Preise', () {
    test('Beim Aufräumen wandert der Preis mit Laden in die Historie', () {
      final famila = s.alice.createShop('Famila').id;
      s.alice.addToList(listId, spaghetti, quantity: 2, unit: Units.pack);
      s.alice.updateEntry(listId, spaghetti, {'price': 258});
      s.alice.setChecked(listId, spaghetti, true);
      s.alice.clearChecked(listId, shopId: famila);

      final p = s.alice.priceHistory(articleId: spaghetti).single;
      expect(p.cents, 258);
      expect(p.quantity, 2);
      expect(p.shopId, famila);
      expect(p.basePriceCents, 129);
      expect(s.alice.purchases.single.shopId, famila);
    });

    test('Schätzung aus dem letzten Preis, bevorzugt im gewählten Laden', () {
      final famila = s.alice.createShop('Famila').id;
      final kaufland = s.alice.createShop('Kaufland').id;
      s.alice.recordPrice(
        spaghetti,
        129,
        quantity: 1,
        unit: Units.pack,
        shopId: famila,
      );
      s.now += 1000;
      s.alice.recordPrice(
        spaghetti,
        99,
        quantity: 1,
        unit: Units.pack,
        shopId: kaufland,
      );
      s.alice.addToList(listId, spaghetti, quantity: 3);
      final e = s.alice.entries(listId).single;

      expect(s.alice.estimatedPrice(e), 297);
      expect(s.alice.estimatedPrice(e, shopId: famila), 387);
      expect(s.alice.listTotal(listId, shopId: famila), (
        cents: 387,
        open: 387,
        unknown: 0,
      ));
    });

    test('Summe schließt abgehakte Einträge ein', () {
      final milch = s.alice.createArticle('Milch').id;
      s.alice.addToList(listId, spaghetti, quantity: 1);
      s.alice.addToList(listId, milch, quantity: 1);
      s.alice.updateEntry(listId, spaghetti, {'price': 129});
      s.alice.updateEntry(listId, milch, {'price': 99});
      s.alice.setChecked(listId, spaghetti, true);
      expect(s.alice.listTotal(listId), (cents: 228, open: 99, unknown: 0));
    });

    test('Unverändert übernommener Preis gilt als bestätigt', () {
      final famila = s.alice.createShop('Famila').id;
      final kaufland = s.alice.createShop('Kaufland').id;
      s.alice.recordPrice(
        spaghetti,
        129,
        quantity: 1,
        unit: Units.pack,
        shopId: famila,
      );
      s.now += 1000;
      s.alice.addToList(listId, spaghetti, quantity: 2);
      s.alice.setChecked(listId, spaghetti, true);
      s.alice.clearChecked(listId, shopId: famila);

      final p = s.alice.priceHistory(articleId: spaghetti).first;
      expect(s.alice.priceHistory(articleId: spaghetti), hasLength(2));
      expect(p.cents, 258);
      expect(p.quantity, 2);
      expect(p.shopId, famila);
      expect(p.millis, greaterThan(1000));

      // Auch in einem anderen Laden: dann für diesen Laden.
      s.now += 1000;
      s.alice.addToList(listId, spaghetti, quantity: 1);
      s.alice.setChecked(listId, spaghetti, true);
      s.alice.clearChecked(listId, shopId: kaufland);
      expect(s.alice.priceHistory(articleId: spaghetti), hasLength(3));
      final k = s.alice.priceHistory(shopId: kaufland).single;
      expect(k.cents, 129);
      expect(k.quantity, 1);
    });

    test('Keine Schätzung bei anderer Einheit', () {
      s.alice.recordPrice(spaghetti, 199, quantity: 1, unit: Units.kilogram);
      s.alice.addToList(listId, spaghetti, quantity: 2, unit: Units.pack);
      final e = s.alice.entries(listId).single;
      expect(s.alice.estimatedPrice(e), isNull);
      expect(s.alice.listTotal(listId), (cents: 0, open: 0, unknown: 1));
    });

    test('Grundpreis: Preis folgt der Menge', () {
      s.alice.addToList(listId, spaghetti, quantity: 100, unit: Units.gram);
      // 2,49 €/kg eingetragen → 100 g kosten 25 ct.
      s.alice.updateEntry(listId, spaghetti, {'basePrice': 249});
      var e = s.alice.entries(listId).single;
      expect(e.totalCents, 25);
      s.alice.updateEntry(listId, spaghetti, {'quantity': 200});
      e = s.alice.entries(listId).single;
      expect(e.totalCents, 50);
      expect(e.basePriceCents, 249);
    });

    test('Grundpreis aus dem Preis, wenn nur der Preis bekannt ist', () {
      s.alice.addToList(listId, spaghetti, quantity: 250, unit: Units.gram);
      s.alice.updateEntry(listId, spaghetti, {'price': 100});
      final e = s.alice.entries(listId).single;
      expect(e.totalCents, 100);
      expect(e.basePriceCents, 400);
      expect(e.base, (amount: 0.25, unit: Units.kilogram));
    });

    test('Packungsgröße: vom Artikel übernommen, Preis je kg', () {
      s.alice.updateArticle(spaghetti, {'packSize': 500, 'packUnit': 'g'});
      s.alice.addToList(listId, spaghetti, quantity: 3);
      var e = s.alice.entries(listId).single;
      expect(e.packSize, 500);
      expect(e.base, (amount: 1.5, unit: Units.kilogram));
      s.alice.updateEntry(listId, spaghetti, {'price': 297});
      e = s.alice.entries(listId).single;
      expect(e.basePriceCents, 198);

      // Die Packungsgröße wandert mit in die Historie; geschätzt wird
      // später über den Kilopreis, auch für lose Ware in Gramm.
      s.alice.setChecked(listId, spaghetti, true);
      s.alice.clearChecked(listId);
      final p = s.alice.priceHistory().single;
      expect(p.packSize, 500);
      expect(p.basePriceCents, 198);
      s.alice.addToList(listId, spaghetti, quantity: 250, unit: Units.gram);
      expect(s.alice.estimatedPrice(s.alice.entries(listId).single), 50);
    });

    test('Packungsgröße am Artikel gilt auch für vorhandene Einträge', () {
      s.alice.addToList(listId, spaghetti, quantity: 2);
      expect(s.alice.entries(listId).single.packSize, isNull);
      s.alice.updateArticle(spaghetti, {'packSize': 500, 'packUnit': 'g'});
      var e = s.alice.entries(listId).single;
      expect(e.base, (amount: 1, unit: Units.kilogram));
      // Eine eigene Packungsgröße des Eintrags hat Vorrang.
      s.alice.updateEntry(listId, spaghetti, {'packSize': 1, 'packUnit': 'kg'});
      e = s.alice.entries(listId).single;
      expect(e.base, (amount: 2, unit: Units.kilogram));
    });

    test('Ohne Einheit gilt Packung', () {
      s.alice.recordPrice(spaghetti, 129, quantity: 1, unit: Units.pack);
      final milch = s.alice.createArticle('Milch').id;
      s.alice.addToList(listId, milch, quantity: 2);
      final e = s.alice.entries(listId).single;
      expect(e.unit, isNull);
      expect(e.base, (amount: 2, unit: Units.pack));
      s.alice.updateEntry(listId, milch, {'price': 198});
      expect(s.alice.entries(listId).single.basePriceCents, 99);
    });

    test('Historie löschen: einzeln, je Artikel, je Laden, komplett', () {
      final milch = s.alice.createArticle('Milch').id;
      final famila = s.alice.createShop('Famila').id;
      final a = s.alice.recordPrice(spaghetti, 129).id;
      s.alice.recordPrice(spaghetti, 119, shopId: famila);
      s.alice.recordPrice(milch, 99, shopId: famila);
      s.alice.recordPrice(milch, 109);

      s.alice.deletePrice(a);
      expect(s.alice.priceHistory(), hasLength(3));
      s.alice.deletePriceHistory(shopId: famila);
      expect(s.alice.priceHistory().single.cents, 109);
      s.alice.deletePriceHistory(articleId: milch);
      expect(s.alice.priceHistory(), isEmpty);
    });

    test('Artikel löschen entfernt auch Käufe und Preise', () {
      s.alice.recordPrice(spaghetti, 129);
      s.alice.addToList(listId, spaghetti);
      s.alice.setChecked(listId, spaghetti, true);
      s.alice.clearChecked(listId);
      s.alice.deleteArticle(spaghetti);
      expect(s.alice.priceHistory(), isEmpty);
      expect(s.alice.purchases, isEmpty);
    });
  });

  test('Produktdaten am Barcode', () {
    s.alice.assignBarcode('4000000000001', spaghetti);
    s.send(
      s.alice.setProductInfo(
        '4000000000001',
        const ProductInfo(
          name: 'Spaghetti n.5',
          brand: 'Barilla',
          nutriments: {'energy-kcal': 359, 'proteins': 12.5},
        ),
      ),
      s.bob,
    );
    expect(s.bob.productInfo('4000000000001')!.name, 'Spaghetti n.5');
    expect(s.bob.articleForBarcode('4000000000001'), isNull);
    s.send(s.alice.replica.snapshot(), s.bob);
    expect(s.bob.productInfo('4000000000001')!.brand, 'Barilla');
    expect(s.bob.productInfo('4000000000001')!.nutriments['proteins'], 12.5);
    expect(s.bob.articleForBarcode('4000000000001')!.id, spaghetti);
  });

  group('Aufbewahrungsfrist', () {
    const day = 24 * 60 * 60 * 1000;
    late int start;

    /// Kauf und Grabstein (weggewischter Eintrag) zum Zeitpunkt [s.now].
    void buyAndRemove() {
      s.alice.addToList(listId, spaghetti);
      s.alice.setChecked(listId, spaghetti, true);
      s.alice.clearChecked(listId);
    }

    setUp(() {
      start = DateTime(2026, 1, 15).millisecondsSinceEpoch;
      s.now = start;
    });

    test('Vorgabe 6 Monate, gilt für alle Geräte', () {
      expect(s.alice.retentionMonths, Group.defaultRetentionMonths);
      s.send(s.alice.setRetentionMonths(12), s.bob);
      expect(s.bob.retentionMonths, 12);
    });

    test('Käufe und Grabsteine verfallen, Aktuelles bleibt', () {
      buyAndRemove();
      s.now = start + 100 * day;
      buyAndRemove();
      final entryId = '$listId/$spaghetti';
      expect(s.alice.purchases, hasLength(2));

      // 15.01. + 6 Monate = 15.07.; der erste Kauf ist dann älter.
      final removed = s.alice.expire(DateTime(2026, 7, 20));
      expect(removed, 1);
      expect(s.alice.purchases.single.millis, start + 100 * day);
      expect(s.alice.article(spaghetti), isNotNull);
      expect(s.alice.lists, hasLength(1));

      // Der Grabstein des Eintrags ist jünger (zweites Aufräumen) und bleibt.
      expect(s.alice.replica.snapshot().any((c) => c.id == entryId), isTrue);
      s.alice.expire(DateTime(2027, 1, 1));
      expect(s.alice.purchases, isEmpty);
      expect(
        s.alice.replica.snapshot().any((c) => c.id == entryId),
        isFalse,
        reason: 'Grabstein verfallen',
      );
    });

    test('Ohne automatisches Löschen bleibt alles', () {
      buyAndRemove();
      s.alice.setRetentionMonths(0);
      expect(s.alice.expire(DateTime(2030)), 0);
      expect(s.alice.purchases, hasLength(1));
    });
  });

  test('Change überlebt JSON-Rundreise', () {
    final c = s.alice
        .updateShop(s.alice.createShop('Famila').id, categoryOrder: ['x', 'y'])
        .single;
    final back = Change.fromJson(c.toJson());
    expect(back.hlc, c.hlc);
    expect(back.value, ['x', 'y']);
  });
}
