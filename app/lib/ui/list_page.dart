import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:konsum_core/konsum_core.dart';

import '../services/open_food_facts.dart';
import '../state/group_session.dart';
import 'auto_span.dart';
import 'dialogs.dart';
import 'drawer.dart';
import 'entry_sheet.dart';
import 'format.dart';
import 'large_text.dart';
import 'scan.dart';
import 'scope.dart';
import 'status_line.dart';

/// Hauptseite: die gewählte Liste mit Eingabezeile zum Hinzufügen.
class ListPage extends StatefulWidget {
  const ListPage({super.key, required this.session, required this.listId});

  final GroupSession session;
  final String listId;

  @override
  State<ListPage> createState() => _ListPageState();
}

class _ListPageState extends State<ListPage> {
  final _input = TextEditingController();
  final _focus = FocusNode();

  /// Die Vorschläge liegen in einer eigenen Ebene über dem Eingabefeld.
  final _suggestionsPortal = OverlayPortalController()..show();

  /// Schlüssel der Einträge, um zu einem neuen hinzuscrollen.
  final _entryKeys = <String, GlobalKey>{};

  /// Ob die Bildschirmtastatur beim letzten Aufbau offen war.
  bool _keyboardOpen = false;

  GroupSession get _session => widget.session;
  Group get _group => widget.session.group;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() {}));
    _input.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _add(String input) {
    // Ein Handscanner tippt den Barcode ins Feld und schickt Enter.
    if (OpenFoodFacts.isProductCode(input.trim())) {
      _input.clear();
      _scan(input.trim());
      return;
    }
    final parsed = parseQuickAdd(input);
    if (parsed.name.isEmpty) return;
    final existing = _group.articles
        .where((a) => a.name.toLowerCase() == parsed.name.toLowerCase())
        .firstOrNull;
    _addArticle(
      existing?.id,
      name: parsed.name,
      quantity: parsed.quantity,
      unit: parsed.unit,
    );
  }

  void _addArticle(
    String? articleId, {
    String? name,
    num? quantity,
    String? unit,
  }) {
    final changes = <Change>[];
    if (articleId == null) {
      final r = _group.createArticle(name!, defaultUnit: unit);
      articleId = r.id;
      changes.addAll(r.changes);
    }
    changes.addAll(
      _group.addToList(
        widget.listId,
        articleId,
        quantity: quantity,
        unit: unit,
      ),
    );
    _session.apply(changes);
    _input.clear();
    _focus.requestFocus();
    _scrollTo(articleId);
  }

  Future<void> _scan(String code) async {
    final added = await handleListScan(context, _session, widget.listId, code);
    if (added != null) _scrollTo(added);
  }

  /// Scrollt nach dem nächsten Aufbau so, dass der Eintrag zu sehen ist.
  void _scrollTo(String articleId) {
    final id = ListEntry.entryId(widget.listId, articleId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _entryKeys[id]?.currentContext;
      if (target == null || !target.mounted) return;
      Scrollable.ensureVisible(
        target,
        // Mittig, damit er nicht unter den Vorschlägen liegt.
        alignment: 0.5,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  /// Schließt man die Tastatur (z. B. mit „Zurück“), behält das Feld auf
  /// Android den Fokus. Dann auch den Fokus und damit die Vorschläge weg.
  void _watchKeyboard(BuildContext context) {
    final open = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (_keyboardOpen && !open && _focus.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _focus.unfocus());
    }
    _keyboardOpen = open;
  }

  @override
  Widget build(BuildContext context) {
    _watchKeyboard(context);
    final app = AppScope.of(context);
    final list = _group.lists.where((l) => l.id == widget.listId).firstOrNull;
    final shopId = app.shopFor(_session);
    final all = _group.entries(widget.listId, shopId: shopId);
    final open = all.where((e) => !e.checked).toList();
    final checked = all.where((e) => e.checked).toList();
    final total = _group.listTotal(widget.listId, shopId: shopId);
    // Mit großer Schrift bliebe sonst für den Namen der Liste kein Platz.
    final cramped = isCramped(context);

    return Scaffold(
      drawer: const GroupDrawer(),
      appBar: AppBar(
        title: Text(list?.name ?? ''),
        actions: [
          _ShopMenu(session: _session, shopId: shopId, showName: !cramped),
          if (!cramped)
            IconButton(
              tooltip: app.showChecked
                  ? 'Abgehakte ausblenden'
                  : 'Abgehakte einblenden',
              icon: Icon(
                app.showChecked ? Icons.visibility : Icons.visibility_off,
              ),
              onPressed: app.toggleShowChecked,
            ),
          IconButton(
            tooltip: 'Abgehakte entfernen',
            icon: Badge(
              isLabelVisible: checked.isNotEmpty,
              label: Text('${checked.length}'),
              child: const Icon(Icons.cleaning_services_outlined),
            ),
            onPressed: checked.isEmpty
                ? null
                : () => _session.apply(
                    _group.clearChecked(widget.listId, shopId: shopId),
                  ),
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'checked') {
                app.toggleShowChecked();
              } else if (v == 'rename') {
                final name = await promptText(
                  context,
                  title: 'Liste umbenennen',
                  initial: list?.name ?? '',
                );
                if (name != null) {
                  _session.apply(_group.renameList(widget.listId, name));
                }
              } else if (v == 'delete' &&
                  await confirm(
                    context,
                    title: 'Liste löschen?',
                    message:
                        'Die Liste wird für alle in der Gruppe gelöscht. '
                        'Artikel und Preise bleiben erhalten.',
                  )) {
                app.deleteList(_session, widget.listId);
              }
            },
            itemBuilder: (_) => [
              if (cramped)
                CheckedPopupMenuItem(
                  value: 'checked',
                  checked: app.showChecked,
                  child: const Text('Abgehakte zeigen'),
                ),
              const PopupMenuItem(value: 'rename', child: Text('Umbenennen')),
              const PopupMenuItem(
                value: 'delete',
                child: Text('Liste löschen'),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(child: _listAndTotal(all, open, checked, total, shopId)),
          OverlayPortal.overlayChildLayoutBuilder(
            controller: _suggestionsPortal,
            overlayChildBuilder: (context, info) =>
                _suggestionsAbove(context, info),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: TextField(
                controller: _input,
                focusNode: _focus,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  hintText: 'Hinzufügen, z. B. „2 kg Mehl“',
                  prefixIcon: const Icon(Icons.add_shopping_cart),
                  border: const OutlineInputBorder(),
                  suffixIcon: _input.text.isEmpty
                      ? IconButton(
                          tooltip: 'Barcode scannen',
                          icon: const Icon(Icons.qr_code_scanner),
                          onPressed: () async {
                            final code = await scanBarcode(context);
                            if (code != null && context.mounted) {
                              await _scan(code);
                            }
                          },
                        )
                      : IconButton(
                          icon: const Icon(Icons.send),
                          onPressed: () => _add(_input.text),
                        ),
                ),
                onSubmitted: _add,
              ),
            ),
          ),
          const StatusLine(),
        ],
      ),
    );
  }

  /// Liste der Einträge, darunter die Summe.
  Widget _listAndTotal(
    List<ListEntry> all,
    List<ListEntry> open,
    List<ListEntry> checked,
    ({int cents, int open, int unknown}) total,
    String? shopId,
  ) {
    final app = AppScope.of(context);
    final ids = {for (final e in all) e.id};
    _entryKeys.removeWhere((id, _) => !ids.contains(id));
    return Column(
      children: [
        Expanded(
          child: all.isEmpty
              ? const Center(child: Text('Die Liste ist leer.'))
              // Alle Einträge gebaut (keine lange Liste), damit sich jeder
              // per ensureVisible in die Sicht holen lässt.
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ..._withHeaders(open, shopId != null),
                      if (checked.isNotEmpty && app.showChecked) ...[
                        const Divider(),
                        for (final e in checked) _tile(e, shopId),
                      ],
                      if (checked.isNotEmpty && !app.showChecked)
                        ListTile(
                          dense: true,
                          title: Text('${checked.length} abgehakt'),
                          onTap: app.toggleShowChecked,
                        ),
                    ],
                  ),
                ),
        ),
        if (total.cents > 0)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            // Darf umbrechen: Mit großer Schrift passt „offen …“ und
            // „(… ohne Preis)“ nicht immer in eine Zeile.
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: 'Summe ca. ${formatCents(total.cents)}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  // Während des Einkaufs: wie viel noch in den Wagen kommt.
                  if (checked.isNotEmpty && open.isNotEmpty)
                    TextSpan(text: '  · offen ${formatCents(total.open)}'),
                  if (total.unknown > 0)
                    TextSpan(text: '  (${total.unknown} ohne Preis)'),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _tile(ListEntry e, String? shopId) => KeyedSubtree(
    key: _entryKeys.putIfAbsent(e.id, GlobalKey.new),
    child: _EntryTile(_session, e, shopId),
  );

  /// Legt die Vorschläge direkt über das Eingabefeld ([info] beschreibt
  /// dessen Lage). Sie dürfen bis unter die Statusleiste reichen: Mit großer
  /// Schrift und offener Tastatur bleibt für die Liste oft kaum Platz, und
  /// die Vorschläge sollen trotzdem zu sehen sein.
  Widget _suggestionsAbove(BuildContext context, OverlayChildLayoutInfo info) {
    if (!_focus.hasFocus) return const SizedBox.shrink();
    final origin = MatrixUtils.transformPoint(
      info.childPaintTransform,
      Offset.zero,
    );
    final top = MediaQueryData.fromView(View.of(context)).padding.top;
    final available = origin.dy - top;
    if (available <= 0) return const SizedBox.shrink();
    // Etwa drei Reihen Chips, mit der Schrift größer.
    final row = MediaQuery.textScalerOf(context).scale(24) + 20;
    return Stack(
      children: [
        Positioned(
          left: origin.dx,
          width: info.childSize.width,
          bottom: info.overlaySize.height - origin.dy,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: math.min(available, 3 * row),
            ),
            // Auf dem Desktop nimmt ein Mausklick außerhalb dem Feld den
            // Fokus – und damit die Vorschläge, bevor der Klick ankommt. So
            // gelten sie als Teil des Felds.
            child: TextFieldTapRegion(child: _suggestions()),
          ),
        ),
      ],
    );
  }

  /// Vorschläge, halbdurchsichtig über dem unteren Rand der Liste; nur so
  /// hoch wie nötig.
  Widget _suggestions() {
    final query = parseQuickAdd(_input.text);
    final items = _group
        .suggestions(
          widget.listId,
          query: query.name,
          // Wer Abgehakte ausblendet, für den sind sie von der Liste
          // verschwunden; dann sollen sie auch vorgeschlagen werden.
          includeChecked: !AppScope.of(context).showChecked,
        )
        .take(12)
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    // Material für die Chips und für Texte ohne gelbe Unterstreichung.
    return Material(
      type: MaterialType.transparency,
      child: Container(
        color: colors.surface.withValues(alpha: 0.25),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: SingleChildScrollView(
          // Chips liegen auf einem Material in der deckenden canvasColor; ohne
          // diese Überschreibung wäre ihr Hintergrund nicht durchsichtig.
          child: Theme(
            data: Theme.of(context).copyWith(canvasColor: Colors.transparent),
            child: Wrap(
              spacing: 6,
              runSpacing: 0,
              children: [
                for (final a in items)
                  ActionChip(
                    // Lange Namen unterscheiden sich oft erst am Ende; zwei
                    // Zeilen zeigen meist genug davon.
                    label: Text(
                      a.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    // Fast deckend, damit der Name über der Liste lesbar bleibt.
                    backgroundColor: colors.secondaryContainer.withValues(
                      alpha: 0.8,
                    ),
                    side: BorderSide.none,
                    // Kein Schatten: der schiene durch den halbtransparenten
                    // Hintergrund und dunkelte ihn nur ab.
                    elevation: 0,
                    pressElevation: 0,
                    onPressed: () => _addArticle(
                      a.id,
                      quantity: query.quantity,
                      unit: query.unit,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Einträge, bei gewähltem Laden mit Kategorie-Überschriften.
  List<Widget> _withHeaders(List<ListEntry> entries, bool headers) {
    final result = <Widget>[];
    String? lastCategory = '';
    final names = {for (final c in _group.categories) c.id: c.name};
    for (final e in entries) {
      if (headers) {
        final catId = _group.article(e.articleId)?.categoryId;
        final category = names[catId];
        if (category != lastCategory) {
          result.add(
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: Text(
                category ?? 'Sonstiges',
                style: Theme.of(context).textTheme.labelMedium
                    ?.copyWith(color: Theme.of(context).colorScheme.primary),
              ),
            ),
          );
          lastCategory = category;
        }
      }
      result.add(_tile(e, AppScope.of(context).shopFor(_session)));
    }
    return result;
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile(this.session, this.entry, this.shopId);

  final GroupSession session;
  final ListEntry entry;
  final String? shopId;

  @override
  Widget build(BuildContext context) {
    final group = session.group;
    final article = group.article(entry.articleId)!;
    final privateNote = session.private.note(entry.articleId);
    final price = group.estimatedPrice(entry, shopId: shopId);
    final estimated = entry.totalCents == null;
    final base = entry.effectiveBase;
    final basePrice = estimated
        ? group.lastPrice(entry.articleId, shopId: shopId)?.basePriceCents
        : entry.basePriceCents;
    // Preis je Packung (Dose, Flasche, …), wie er groß am Regal steht; bei
    // loser Ware der Preis je kg bzw. l. Nur, wenn er nicht schon der
    // Gesamtpreis ist (Menge 1).
    final amount = entry.effectiveAmount;
    final unit = amount.unit ?? Units.pack;
    final perUnit = Units.isCount(unit)
        ? Amount(
            quantity: 1,
            unit: unit,
            packSize: amount.packSize,
            packUnit: amount.packUnit,
          ).base
        : (amount: 1, unit: base?.unit ?? unit);
    final shelfUnit = Units.isCount(unit) ? unit : perUnit?.unit;
    final shelfPrice =
        basePrice != null &&
            base != null &&
            perUnit != null &&
            shelfUnit != null &&
            perUnit.unit == base.unit &&
            base.amount != perUnit.amount
        ? (basePrice * perUnit.amount).round()
        : null;
    final muted = entry.checked
        ? TextStyle(
            decoration: TextDecoration.lineThrough,
            color: Theme.of(context).disabledColor,
          )
        : null;
    // Was die Automatik sagt, getrennt von der Menge von Hand.
    final auto = switch (entry.autoAmount) {
      final a? => 'automatisch ${formatAmountOf(a)}',
      null when entry.autoAdded => 'automatisch hinzugefügt',
      null => null,
    };
    final parts = <InlineSpan>[
      if (formatAmount(
            quantity: entry.quantity,
            unit: entry.unit,
            packSize: entry.packSize,
            packUnit: entry.packUnit,
          )
          case final amount?)
        TextSpan(text: amount),
      if (auto != null) autoSpan(context, auto, muted),
      for (final text in [
        ?entry.note,
        if (privateNote != null) '🔒 $privateNote',
      ])
        if (text.isNotEmpty) TextSpan(text: text),
    ];
    final details = [
      for (final (i, part) in parts.indexed) ...[
        if (i > 0) const TextSpan(text: ' · '),
        part,
      ],
    ];

    return Dismissible(
      key: ValueKey(entry.id),
      direction: DismissDirection.endToStart,
      background: Container(
        color: Theme.of(context).colorScheme.errorContainer,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: const Icon(Icons.remove_shopping_cart),
      ),
      onDismissed: (_) =>
          session.apply(group.removeFromList(entry.listId, entry.articleId)),
      child: CheckboxListTile(
        visualDensity: const VisualDensity(vertical: -4),
        minVerticalPadding: 5,
        minTileHeight: 0,
        // Rechts reicht wenig Rand neben dem Stift; der Platz gehört dem Namen.
        contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 8),
        controlAffinity: ListTileControlAffinity.leading,
        value: entry.checked,
        onChanged: (v) => session.apply(
          group.setChecked(entry.listId, entry.articleId, v ?? false),
        ),
        // Der Name reicht bis an den Gesamtpreis, die Details bis an den
        // Preis je Packung darunter. Mit großer Schrift rücken die Preise
        // unter den Text, bevor ein Wort zerrissen würde.
        title: price == null
            ? Text(article.name, style: muted)
            : TrailingOrBelow(
                main: Text(article.name, style: muted),
                trailing: Text(
                  estimated ? '≈ ${formatCents(price)}' : formatCents(price),
                  style: muted,
                ),
              ),
        subtitle: switch ((details.isEmpty, shelfPrice)) {
          (true, null) => null,
          (_, null) => Text.rich(TextSpan(children: details), style: muted),
          (_, final shelf?) => TrailingOrBelow(
            main: Text.rich(TextSpan(children: details), style: muted),
            trailing: Text(formatShelfPrice(shelf, shelfUnit!), style: muted),
          ),
        },
        secondary: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Bearbeiten',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => showEntrySheet(context, session, entry),
            ),
          ],
        ),
      ),
    );
  }
}

class _ShopMenu extends StatelessWidget {
  const _ShopMenu({
    required this.session,
    required this.shopId,
    this.showName = true,
  });

  final GroupSession session;
  final String? shopId;

  /// Name des gewählten Ladens neben dem Symbol; sonst nur im Hinweis.
  final bool showName;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final shops = session.group.shops;
    final current = shopId == null ? null : session.group.shop(shopId!);
    return PopupMenuButton<String>(
      tooltip: current == null || showName
          ? 'Laden wählen'
          : 'Laden wählen (${current.name})',
      onSelected: (id) => app.selectShop(session, id.isEmpty ? null : id),
      itemBuilder: (_) => [
        CheckedPopupMenuItem(
          value: '',
          checked: shopId == null,
          child: const Text('Kein Laden (alphabetisch)'),
        ),
        for (final s in shops)
          CheckedPopupMenuItem(
            value: s.id,
            checked: s.id == shopId,
            child: Text(s.name),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            const Icon(Icons.storefront_outlined),
            if (current != null && showName) ...[
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 90),
                child: Text(current.name, overflow: TextOverflow.ellipsis),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
