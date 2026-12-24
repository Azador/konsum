import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:konsum_core/konsum_core.dart';

import '../services/open_food_facts.dart';
import '../state/group_session.dart';
import 'dialogs.dart';
import 'format.dart';
import 'pack_size_dialog.dart';
import 'price_dialog.dart';
import 'purchases_page.dart';
import 'scan.dart';
import 'scope.dart';
import 'unit_field.dart';
import 'recurring_icon.dart';

/// Einzelner Artikel: Name, Kategorie, Einheit und Inhalt, wiederkehrend,
/// Notizen, Barcodes, Preishistorie, Käufe, endgültiges Löschen.
class ArticlePage extends StatelessWidget {
  const ArticlePage({
    super.key,
    required this.session,
    required this.articleId,
  });

  final GroupSession session;
  final String articleId;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final group = session.group;
    final article = group.article(articleId);
    if (article == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Artikel wurde gelöscht.')),
      );
    }
    final prices = group.priceHistory(articleId: articleId);
    final purchases = group.purchasesOf(articleId: articleId);
    final barcodes = group.barcodesOf(articleId);
    final heading = Theme.of(context).textTheme.titleMedium;
    final packLabel =
        'Inhalt je ${unitLabel(article.defaultUnit ?? Units.pack)}';

    return Scaffold(
      appBar: AppBar(
        title: Text(article.name),
        actions: [
          IconButton(
            tooltip: 'Umbenennen',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () async {
              final name = await promptText(
                context,
                title: 'Artikel umbenennen',
                initial: article.name,
              );
              if (name != null) {
                session.apply(group.updateArticle(articleId, {'name': name}));
              }
            },
          ),
          IconButton(
            tooltip: 'Endgültig löschen',
            icon: const Icon(Icons.delete_forever_outlined),
            onPressed: () async {
              if (await confirm(
                context,
                title: '„${article.name}“ endgültig löschen?',
                message:
                    'Der Artikel verschwindet für alle in der Gruppe, '
                    'samt Barcodes, Listeneinträgen, Preishistorie und '
                    'Käufen.',
              )) {
                session.apply(group.deleteArticle(articleId));
                if (context.mounted) Navigator.pop(context);
              }
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<String?>(
            initialValue: article.categoryId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Kategorie',
              border: OutlineInputBorder(),
            ),
            items: [
              const DropdownMenuItem(child: Text('–')),
              for (final c in group.categories)
                DropdownMenuItem(
                  value: c.id,
                  child: Text(c.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => session.apply(
              group.updateArticle(articleId, {'categoryId': v}),
            ),
          ),
          const SizedBox(height: 12),
          UnitField(
            label: 'Einheit auf der Liste',
            helperText:
                'Gilt auch für die Einträge auf den Listen, z. B. kg für '
                'lose Ware.',
            // Ohne Angabe gilt Packung; gespeichert wird sie weiter als
            // null (siehe Group.setArticleUnit).
            value: article.defaultUnit ?? Units.pack,
            allowNone: false,
            onChanged: (v) => session.apply(
              group.setArticleUnit(
                articleId,
                unit: v,
                packSize: article.packSize,
                packUnit: article.packUnit,
              ),
            ),
          ),
          // Der Inhalt gehört zur Einheit darüber („1 Kiste à 20 Flaschen“)
          // und ergibt nur bei Zähleinheiten Sinn, nicht bei kg oder l.
          if (Units.isCount(article.defaultUnit))
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.scale_outlined),
              title: Text(packLabel),
              subtitle: Text(
                article.packSize == null
                    ? 'Keiner (z. B. 500 g, 1,5 l) – für den Preis je kg/l'
                    : formatQuantity(article.packSize, article.packUnit),
              ),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () async {
                final result = await showPackSizeDialog(
                  context,
                  size: article.packSize,
                  unit: article.packUnit,
                  title: packLabel,
                );
                if (result == null) return;
                session.apply(
                  group.setArticleUnit(
                    articleId,
                    unit: article.defaultUnit,
                    packSize: result.size,
                    packUnit: result.unit,
                  ),
                );
              },
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: RecurringIcon(off: article.autoExcluded),
            title: const Text('Wiederkehrend'),
            subtitle: Text(
              _recurringNote(
                group.consumption(articleId),
                group.autoAmountFor(articleId),
                automatic: app.automatic,
                excluded: article.autoExcluded,
              ),
            ),
            value: !article.autoExcluded,
            onChanged: (on) => session.apply(
              group.updateArticle(articleId, {'autoExcluded': !on}),
            ),
          ),
          _NoteTile(
            icon: Icons.group_outlined,
            label: 'Notiz für alle',
            note: group.note(articleId),
            onChanged: (text) => session.apply(group.setNote(articleId, text)),
          ),
          _NoteTile(
            icon: Icons.lock_outline,
            label: 'Private Notiz (nur für mich)',
            note: session.private.note(articleId),
            onChanged: (text) =>
                session.applyPrivate(session.private.setNote(articleId, text)),
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(child: Text('Barcodes', style: heading)),
              IconButton(
                tooltip: 'Barcode hinzufügen',
                icon: const Icon(Icons.qr_code_scanner),
                onPressed: () =>
                    addBarcodeToArticle(context, session, articleId),
              ),
            ],
          ),
          if (barcodes.isEmpty) const Text('Keine Barcodes.'),
          for (final code in barcodes)
            _BarcodeTile(session: session, code: code),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(child: Text('Preishistorie', style: heading)),
              IconButton(
                tooltip: 'Preis eintragen',
                icon: const Icon(Icons.add),
                onPressed: () => showPriceDialog(
                  context,
                  session,
                  articleId,
                  shopId: AppScope.of(context).shopFor(session),
                ),
              ),
              if (prices.isNotEmpty)
                TextButton(
                  onPressed: () async {
                    if (await confirm(
                      context,
                      title: 'Preishistorie von „${article.name}“ löschen?',
                    )) {
                      session.apply(
                        group.deletePriceHistory(articleId: articleId),
                      );
                    }
                  },
                  child: const Text('Alle löschen'),
                ),
            ],
          ),
          if (prices.isEmpty)
            const Text(
              'Noch keine Preise. Preise, die auf der Liste eingetragen '
              'sind, landen beim Aufräumen hier.',
            ),
          for (final p in prices)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                [
                  formatCents(p.cents),
                  if (formatAmount(
                        quantity: p.quantity,
                        unit: p.unit,
                        packSize: p.packSize,
                        packUnit: p.packUnit,
                      )
                      case final amount?)
                    'für $amount',
                  if (p.basePriceCents case final b?)
                    '(${formatBasePrice(b, p.base!.unit)})',
                ].join(' '),
              ),
              subtitle: Text(
                [
                  formatDate(p.millis),
                  if (p.shopId != null) group.shop(p.shopId!)?.name ?? '?',
                ].join(' · '),
              ),
              trailing: IconButton(
                tooltip: 'Löschen',
                icon: const Icon(Icons.close),
                onPressed: () => session.apply(group.deletePrice(p.id)),
              ),
            ),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(child: Text('Käufe', style: heading)),
              if (purchases.isNotEmpty)
                TextButton(
                  onPressed: () async {
                    if (await confirm(
                      context,
                      title: 'Käufe von „${article.name}“ löschen?',
                      message:
                          'Vorschläge und wiederkehrende Menge fangen für '
                          'diesen Artikel von vorn an.',
                    )) {
                      session.apply(
                        group.deletePurchases(articleId: articleId),
                      );
                    }
                  },
                  child: const Text('Alle löschen'),
                ),
            ],
          ),
          if (purchases.isEmpty)
            const Text(
              'Noch keine Käufe. Abgehakte Einträge werden beim Aufräumen '
              'der Liste als Kauf verbucht.',
            ),
          for (final p in purchases)
            PurchaseTile(session: session, purchase: p),
        ],
      ),
    );
  }

  /// Erklärt, was die Automatik für den Artikel weiß und vorschlägt.
  static String _recurringNote(
    Consumption? c,
    Amount? now, {
    required bool automatic,
    required bool excluded,
  }) {
    if (excluded) return 'Von der Automatik ausgenommen';
    final parts = <String>[
      if (!automatic) 'Automatik ist auf diesem Gerät aus (im Menü)',
      if (c == null)
        'Noch zu wenige Käufe mit Menge, um den Verbrauch zu schätzen'
      else
        'Verbrauch ca. ${_rate(c.perDay, c.unit)} · zuletzt gekauft am '
            '${formatDate(c.last.millis)}',
      if (now != null) 'seitdem verbraucht: ${formatAmountOf(now)}',
    ];
    return parts.join(' · ');
  }

  /// „4 l pro Woche“, bei wenig Verbrauch pro Monat.
  static String _rate(double perDay, String unit) {
    final week = perDay * 7;
    final (amount, per) = week >= 0.5
        ? (week, 'Woche')
        : (perDay * 30, 'Monat');
    final rounded = amount >= 10 ? amount.round() : (amount * 10).round() / 10;
    return '${formatQuantity(rounded, unit)} pro $per';
  }
}

/// Notiz des Artikels; Antippen bearbeitet sie, leerer Text löscht sie.
class _NoteTile extends StatelessWidget {
  const _NoteTile({
    required this.icon,
    required this.label,
    required this.note,
    required this.onChanged,
  });

  final IconData icon;
  final String label;
  final String? note;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon),
    title: Text(label),
    subtitle: Text(note ?? 'Keine Notiz'),
    trailing: const Icon(Icons.edit_outlined),
    onTap: () async {
      final text = await promptText(
        context,
        title: label,
        initial: note ?? '',
        label: 'Notiz',
        allowEmpty: true,
      );
      if (text != null && text != (note ?? '')) onChanged(text);
    },
  );
}

const _nutrimentLabels = {
  'energy-kcal': ('Energie', 'kcal'),
  'fat': ('Fett', 'g'),
  'saturated-fat': ('davon gesättigte Fettsäuren', 'g'),
  'carbohydrates': ('Kohlenhydrate', 'g'),
  'sugars': ('davon Zucker', 'g'),
  'proteins': ('Eiweiß', 'g'),
  'salt': ('Salz', 'g'),
};

/// Ein Barcode mit Produktdaten und Nährwerten (aufklappbar).
class _BarcodeTile extends StatelessWidget {
  const _BarcodeTile({required this.session, required this.code});

  final GroupSession session;
  final String code;

  @override
  Widget build(BuildContext context) {
    final info = session.group.productInfo(code);
    final remove = IconButton(
      tooltip: 'Barcode entfernen',
      icon: const Icon(Icons.close),
      onPressed: () => session.apply(session.group.removeBarcode(code)),
    );
    if (info == null) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.qr_code),
        title: Text(code),
        trailing: remove,
      );
    }
    final number = NumberFormat.decimalPattern('de');
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      leading: const Icon(Icons.qr_code),
      title: Text([?info.brand, ?info.name].join(' · ')),
      subtitle: Text([code, ?info.quantity].join(' · ')),
      trailing: remove,
      childrenPadding: const EdgeInsets.only(left: 40, bottom: 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Bei Kosmetik und sonstigen Produkten gibt es keine Nährwerte.
        if (info.nutriments.isEmpty)
          if (info.productType case null || 'food' || 'petfood')
            const Text('Keine Nährwerte bekannt.')
          else
            const SizedBox.shrink()
        else ...[
          const Text('Nährwerte je 100 g/ml'),
          for (final e in _nutrimentLabels.entries)
            if (info.nutriments[e.key] case final num v)
              Text('${e.value.$1}: ${number.format(v)} ${e.value.$2}'),
        ],
        if (info.nutriScore != null)
          Text('Nutri-Score: ${info.nutriScore!.toUpperCase()}'),
        const SizedBox(height: 4),
        Text(
          'Daten: ${OpenFoodFacts.sourceOf(info.productType)}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}
