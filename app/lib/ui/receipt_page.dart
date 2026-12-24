import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:konsum_core/konsum_core.dart';

import '../services/receipt_image.dart' show ocrVariants;
import '../services/receipt_ocr.dart';
import '../state/group_session.dart';
import 'dialogs.dart';
import 'format.dart';
import 'scope.dart';

/// Kassenbon fotografieren, Positionen prüfen, Preise übernehmen.
///
/// Noch im Test: erreichbar über das Seitenmenü.
class ReceiptPage extends StatefulWidget {
  const ReceiptPage({
    super.key,
    required this.session,
    this.engine,
    this.photo,
  });

  final GroupSession session;

  /// Für Tests ersetzbar.
  final OcrEngine? engine;

  /// Gleich dieses Foto lesen (für Tests).
  final Uint8List? photo;

  @override
  State<ReceiptPage> createState() => _ReceiptPageState();
}

/// Neuer Artikel, der erst beim Übernehmen angelegt wird.
class _NewArticle {
  _NewArticle(this.name);
  final String name;
}

class _Row {
  _Row(this.line, this.match)
    : articleId = match.articleId,
      ignore = match.ignore,
      take = match.confident;

  final ReceiptLine line;
  ReceiptMatch match;
  String? articleId;

  /// Statt [articleId]: noch nicht angelegter Artikel. Zeilen desselben
  /// neuen Artikels teilen sich das Objekt.
  _NewArticle? create;
  bool ignore;
  bool take;

  /// Zugeordneter Artikel (ID oder [_NewArticle]), wenn die Zeile übernommen
  /// wird; sonst null.
  Object? get assigned => take && !ignore ? articleId ?? create : null;

  /// Von Hand geändert: bei Ladenwechsel nicht neu vorschlagen.
  bool touched = false;
}

class _ReceiptPageState extends State<ReceiptPage> {
  late final OcrEngine _engine = widget.engine ?? OcrEngine.forPlatform();

  /// Ob die Texterkennung läuft; `null` solange noch geprüft wird.
  bool? _ready;
  Uint8List? _photo;
  int _turns = 0;
  ({int done, int total})? _progress;
  String? _error;
  Receipt? _receipt;
  List<_Row> _rows = [];
  String? _shopId;
  String? _listId;

  Group get _group => widget.session.group;

  @override
  void initState() {
    super.initState();
    _photo = widget.photo;
    _check();
  }

  Future<void> _check() async {
    setState(() => _ready = null);
    final ok = await _engine.available();
    if (!mounted) return;
    setState(() => _ready = ok);
    if (ok && _photo != null && _receipt == null) await _read(null);
  }

  bool get _camera => !kIsWeb && Platform.isAndroid;

  Future<void> _pick(ImageSource source) async {
    final XFile? file;
    try {
      file = await ImagePicker().pickImage(source: source);
    } catch (e) {
      setState(() => _error = 'Foto nicht verfügbar: $e');
      return;
    }
    if (file == null) return;
    _photo = await file.readAsBytes();
    await _read(null);
  }

  Future<void> _read(int? turns) async {
    final photo = _photo;
    if (photo == null) return;
    setState(() {
      _error = null;
      _receipt = null;
      _progress = (done: 0, total: ocrVariants.length);
    });
    try {
      final r = await readReceiptPhoto(
        photo,
        engine: _engine,
        quarterTurns: turns,
        onProgress: (done, total) {
          if (mounted) setState(() => _progress = (done: done, total: total));
        },
      );
      if (!mounted) return;
      final app = AppScope.of(context);
      _listId = app.currentGroup == widget.session ? app.currentListId : null;
      _shopId =
          shopFromReceipt(_group, r.receipt.header)?.id ??
          app.shopFor(widget.session) ??
          _recentShop();
      setState(() {
        _turns = r.quarterTurns;
        _receipt = r.receipt;
        _progress = null;
        _rows = [
          for (final l in r.receipt.lines) _Row(l, const ReceiptMatch()),
        ];
        _rematch();
      });
    } on OcrException catch (e) {
      _fail(e.message);
    } catch (e) {
      _fail('Fehler beim Lesen: $e');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _progress = null;
    });
  }

  String? _recentShop() {
    final since = DateTime.now()
        .subtract(ReceiptGroup.tripWindow)
        .millisecondsSinceEpoch;
    for (final p in _group.purchases) {
      if (p.millis >= since && p.shopId != null) return p.shopId;
    }
    return null;
  }

  ReceiptMatcher get _matcher => ReceiptMatcher(
    _group,
    shopId: _shopId,
    trip: _group.receiptTrip(listId: _listId),
  );

  /// Vorschläge neu berechnen (z. B. nach Ladenwechsel), außer für von Hand
  /// geänderte Zeilen. Erst die sicheren; die übrigen Zeilen bekommen dann
  /// keinen Artikel mehr, der schon vergeben ist.
  void _rematch() {
    final m = _matcher;
    void suggest(_Row r, Set<String> taken) {
      r.match = m.match(r.line, taken: taken);
      if (r.touched) return;
      r.articleId = r.match.articleId;
      r.ignore = r.match.ignore;
      r.take = r.match.confident;
    }

    for (final r in _rows) {
      suggest(r, const {});
    }
    final taken = {for (final r in _rows) ?_takenId(r)};
    for (final r in _rows) {
      if (!r.match.confident) suggest(r, taken);
    }
  }

  static String? _takenId(_Row r) => r.assigned == null ? null : r.articleId;

  /// Artikel dieses Einkaufs, denen noch keine Bonzeile zugeordnet ist.
  List<Article> _openArticles() {
    final taken = {for (final r in _rows) ?_takenId(r)};
    return [
      for (final id in _group.receiptTrip(listId: _listId))
        if (!taken.contains(id)) ?_group.article(id),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  void _apply() {
    final changes = <Change>[];
    // Neue Artikel jetzt anlegen, jeden nur einmal.
    final created = <_NewArticle, String>{};
    String? articleOf(_Row r) {
      if (r.ignore) return null;
      final n = r.create;
      if (n == null) return r.articleId;
      return created.putIfAbsent(n, () {
        final a = _group.createArticle(n.name);
        changes.addAll(a.changes);
        return a.id;
      });
    }

    final lines = [
      for (final r in _rows)
        if (r.line.cents != null && r.take && (r.ignore || r.assigned != null))
          ReceiptAssignment.of(
            r.line,
            articleId: articleOf(r),
            ignore: r.ignore,
          ),
    ];
    changes.addAll(
      _group.applyReceipt(lines, shopId: _shopId, listId: _listId),
    );
    widget.session.apply(changes);
    final prices = lines.where((l) => !l.ignore).length;
    AppScope.of(context).status
        .show(prices == 1 ? '1 Preis übernommen' : '$prices Preise übernommen');
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final receipt = _receipt;
    final taken = _rows.where((r) => r.assigned != null);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Kassenbon (Test)'),
        actions: [
          if (_photo != null && _progress == null)
            IconButton(
              tooltip: 'Foto drehen',
              icon: const Icon(Icons.rotate_90_degrees_cw_outlined),
              onPressed: () => _read((_turns + 1) % 4),
            ),
          if (_progress == null && _ready == true) ..._sourceButtons(),
        ],
      ),
      body: _progress != null
          ? _Progress(_progress!)
          : _ready == null
          ? const Center(child: CircularProgressIndicator())
          : _ready == false
          ? _Missing(onRetry: _check)
          : receipt == null
          ? _Start(error: _error, camera: _camera, onPick: _pick)
          : ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [_header(receipt), for (final r in _rows) _rowTile(r)],
            ),
      floatingActionButton: receipt == null
          ? null
          : FloatingActionButton.extended(
              onPressed: taken.isEmpty && !_rows.any((r) => r.take && r.ignore)
                  ? null
                  : _apply,
              icon: const Icon(Icons.check),
              label: Text('${taken.length} übernehmen'),
            ),
    );
  }

  List<Widget> _sourceButtons() => [
    if (_camera)
      IconButton(
        tooltip: 'Foto aufnehmen',
        icon: const Icon(Icons.photo_camera_outlined),
        onPressed: () => _pick(ImageSource.camera),
      ),
    IconButton(
      tooltip: 'Foto auswählen',
      icon: const Icon(Icons.photo_library_outlined),
      onPressed: () => _pick(ImageSource.gallery),
    ),
  ];

  Widget _header(Receipt receipt) {
    final theme = Theme.of(context);
    final total = receipt.totalCents;
    final sum = receipt.sumCents;
    final (icon, color, text) = total == null
        ? (
            Icons.help_outline,
            theme.colorScheme.onSurfaceVariant,
            'Summe ${formatCents(sum)} · Bonsumme nicht lesbar',
          )
        : receipt.balanced
        ? (
            Icons.check_circle_outline,
            theme.colorScheme.primary,
            'Summe ${formatCents(sum)} · stimmt mit dem Bon überein',
          )
        : (
            Icons.error_outline,
            theme.colorScheme.error,
            'Positionen ${formatCents(sum)} · Bon ${formatCents(total)}',
          );
    final open = _openArticles();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<String?>(
            initialValue: _shopId,
            decoration: const InputDecoration(labelText: 'Laden'),
            items: [
              const DropdownMenuItem(value: null, child: Text('Kein Laden')),
              for (final s in _group.shops)
                DropdownMenuItem(value: s.id, child: Text(s.name)),
            ],
            onChanged: (id) => setState(() {
              _shopId = id;
              _rematch();
            }),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(text, style: TextStyle(color: color)),
              ),
            ],
          ),
          if (open.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Vom Zettel noch ohne Bonzeile: '
              '${open.map((a) => a.name).join(', ')}',
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  /// Hinweis unter einer zugeordneten Zeile: abweichende Menge oder nicht
  /// auf dem Zettel. Null, wenn nichts Besonderes ist.
  String? _hint(_Row r) {
    final target = r.assigned;
    if (target == null) return null;
    final same = [
      for (final o in _rows)
        if (o.assigned == target) ReceiptAssignment.of(o.line),
    ];
    final count = ReceiptTotal.of(same).count;
    final article = r.articleId == null ? null : _group.article(r.articleId!);
    final listId = _listId;
    final entry = listId == null || article == null
        ? null
        : _group
              .entries(listId)
              .where((e) => e.articleId == article.id)
              .firstOrNull;
    // Schon aufgeräumt: Menge aus dem Kauf.
    final trip = _group.receiptTrip(listId: listId);
    final amount =
        entry?.effectiveAmount ??
        (article != null && trip.contains(article.id)
            ? _group.purchasesOf(articleId: article.id).firstOrNull?.amount
            : null);
    final unit = amount?.unit ?? article?.defaultUnit ?? Units.pack;
    final planned = Units.isCount(unit) ? amount?.quantity : null;
    return [
      if (count != null &&
          (same.length > 1 || (planned != null && planned != count)))
        '${same.length > 1 ? 'zusammen ' : ''}'
            '${formatQuantity(count, Units.isCount(unit) ? unit : Units.pack)}'
            '${planned == null ? '' : ' (Zettel: ${formatQuantity(planned, null)})'}',
      if (entry != null && !entry.checked)
        'auf dem Zettel nicht abgehakt'
      // Ohne erkennbaren Einkauf wäre das bei jeder Zeile zu lesen.
      else if (entry == null && trip.isNotEmpty && !trip.contains(article?.id))
        'nicht auf dem Zettel',
    ].join(' · ').nullIfEmpty;
  }

  Widget _rowTile(_Row r) {
    final theme = Theme.of(context);
    final line = r.line;
    final article = r.articleId == null ? null : _group.article(r.articleId!);
    final muted = theme.colorScheme.onSurfaceVariant;
    final String target;
    TextStyle? targetStyle;
    if (r.ignore) {
      target = 'wird ignoriert';
      targetStyle = TextStyle(color: muted, fontStyle: FontStyle.italic);
    } else if (r.create case final n?) {
      target = '${n.name} (neu)';
      targetStyle = const TextStyle(fontWeight: FontWeight.w500);
    } else if (article == null) {
      target = 'nicht zugeordnet';
      targetStyle = TextStyle(color: muted);
    } else {
      target = r.match.confident || r.touched
          ? article.name
          : '${article.name}?';
      targetStyle = TextStyle(
        color: r.match.confident || r.touched ? null : muted,
        fontWeight: FontWeight.w500,
      );
    }
    final qty = line.quantity != null && line.unitCents != null
        ? '${formatQuantity(line.quantity, null)} × '
              '${formatCents(line.unitCents!)}'
        : null;
    final hint = _hint(r);
    return ListTile(
      leading: Checkbox(
        value: r.take,
        onChanged: (v) => setState(() {
          r.take = v ?? false;
          r.touched = true;
        }),
      ),
      title: Text(
        line.text,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 14),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('→ $target', style: targetStyle),
          if (hint != null)
            Text(
              hint,
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
        ],
      ),
      trailing: InkWell(
        onTap: () => _editPrice(r),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              line.cents == null ? '?' : formatCents(line.cents!),
              style: line.check == ReceiptCheck.none && line.votes < 4
                  ? TextStyle(color: theme.colorScheme.error)
                  : null,
            ),
            if (qty != null) Text(qty, style: theme.textTheme.bodySmall),
          ],
        ),
      ),
      onTap: () => _choose(r),
    );
  }

  Future<void> _editPrice(_Row r) async {
    final text = await promptText(
      context,
      title: 'Preis',
      label: r.line.text,
      initial: r.line.cents == null ? '' : formatCentsInput(r.line.cents!),
    );
    if (text == null) return;
    final cents = parseCents(text);
    if (cents != null) setState(() => r.line.cents = cents);
  }

  Future<void> _choose(_Row r) async {
    final others = {
      for (final o in _rows)
        if (o != r) ?o.assigned,
    };
    final result = await showDialog<_Choice>(
      context: context,
      builder: (_) => _ArticleChooser(
        group: _group,
        line: r.line,
        matcher: _matcher,
        current: r.create ?? r.articleId,
        open: {for (final a in _openArticles()) a.id},
        taken: others.whereType<String>().toSet(),
        created: others.whereType<_NewArticle>().toList(),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      r.touched = true;
      r.ignore = result.ignore;
      r.articleId = result.articleId;
      r.create = result.create;
      r.take = result.ignore || (result.articleId ?? result.create) != null;
      // Der Artikel ist jetzt vergeben: unsichere Vorschläge anpassen.
      _rematch();
    });
  }
}

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}

class _Start extends StatelessWidget {
  const _Start({
    required this.error,
    required this.camera,
    required this.onPick,
  });

  final String? error;
  final bool camera;
  final void Function(ImageSource) onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.receipt_long_outlined,
              size: 64,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            const Text(
              'Den ganzen Bon flach hinlegen und von oben fotografieren. '
              'Die Positionen werden auf dem Gerät gelesen; das Foto wird '
              'nicht gespeichert und nicht verschickt.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            if (camera)
              FilledButton.icon(
                onPressed: () => onPick(ImageSource.camera),
                icon: const Icon(Icons.photo_camera_outlined),
                label: const Text('Foto aufnehmen'),
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => onPick(ImageSource.gallery),
              icon: const Icon(Icons.photo_library_outlined),
              label: const Text('Foto auswählen'),
            ),
            if (error != null) ...[
              const SizedBox(height: 24),
              Text(
                error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Unter Linux fehlt das Programm `tesseract`: Anleitung zum Installieren.
class _Missing extends StatelessWidget {
  const _Missing({required this.onRetry});

  final VoidCallback onRetry;

  static const command = 'sudo apt install tesseract-ocr';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.extension_off_outlined,
                size: 64,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 16),
              const Text(
                'Zum Lesen der Kassenbons braucht Konsum das Programm '
                'Tesseract. Es ist auf diesem Rechner nicht installiert.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              const Text(
                'Unter Debian und Ubuntu im Terminal eingeben:',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.only(left: 12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        command,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    const _CopyButton(command),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Auf anderen Systemen heißt das Paket meist „tesseract“.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
                label: const Text('Erneut prüfen'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Kopiert [text]; zeigt danach kurz einen Haken.
class _CopyButton extends StatefulWidget {
  const _CopyButton(this.text);

  final String text;

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: _copied ? 'Kopiert' : 'Befehl kopieren',
    icon: Icon(_copied ? Icons.check : Icons.copy),
    onPressed: _copy,
  );
}

class _Progress extends StatelessWidget {
  const _Progress(this.progress);

  final ({int done, int total}) progress;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 200,
            child: LinearProgressIndicator(
              value: progress.total == 0
                  ? null
                  : progress.done / progress.total,
            ),
          ),
          const SizedBox(height: 16),
          Text('Bon wird gelesen … ${progress.done}/${progress.total}'),
        ],
      ),
    ),
  );
}

class _Choice {
  const _Choice({this.articleId, this.ignore = false, this.create});

  final String? articleId;
  final bool ignore;
  final _NewArticle? create;
}

/// Artikel für eine Bonzeile wählen oder neu anlegen, in Gruppen: passt zum
/// Namen, vom Zettel noch offen, schon zugeordnet, alle weiteren.
class _ArticleChooser extends StatefulWidget {
  const _ArticleChooser({
    required this.group,
    required this.line,
    required this.matcher,
    required this.current,
    required this.open,
    required this.taken,
    required this.created,
  });

  final Group group;
  final ReceiptLine line;
  final ReceiptMatcher matcher;

  /// Bisherige Wahl: Artikel-ID oder [_NewArticle].
  final Object? current;

  /// Artikel des Einkaufs ohne Bonzeile.
  final Set<String> open;

  /// Anderen Zeilen zugeordnete Artikel, vorhandene und neue.
  final Set<String> taken;
  final List<_NewArticle> created;

  @override
  State<_ArticleChooser> createState() => _ArticleChooserState();
}

class _ArticleChooserState extends State<_ArticleChooser> {
  final _query = TextEditingController();

  late final List<Article> _articles = [...widget.group.articles]
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// Passende Artikel, beste zuerst.
  late final List<Article> _fitting = () {
    final m = widget.matcher;
    final scores = {
      for (final a in _articles)
        if (m.fits(widget.line, a.id)) a: m.score(widget.line, a.id),
    };
    return scores.keys.toList()
      ..sort((a, b) => scores[b]!.compareTo(scores[a]!));
  }();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// Neuer Artikel. Gibt es den Namen schon, ist dieser Artikel gemeint.
  Future<void> _create() async {
    final query = _query.text.trim();
    final name = query.isNotEmpty
        ? query
        : await promptText(
            context,
            title: 'Neuer Artikel',
            initial: widget.line.text,
          );
    if (name == null || !mounted) return;
    bool same(String other) => other.toLowerCase() == name.toLowerCase();
    final existing = _articles.where((a) => same(a.name)).firstOrNull;
    Navigator.pop(
      context,
      existing != null
          ? _Choice(articleId: existing.id)
          : _Choice(
              create:
                  widget.created.where((n) => same(n.name)).firstOrNull ??
                  _NewArticle(name),
            ),
    );
  }

  Widget _title(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge
          ?.copyWith(color: Theme.of(context).colorScheme.primary),
    ),
  );

  Widget _tile(Article a) => ListTile(
    title: Text(a.name),
    selected: a.id == widget.current,
    onTap: () => Navigator.pop(context, _Choice(articleId: a.id)),
  );

  @override
  Widget build(BuildContext context) {
    final query = _query.text.trim();
    final q = query.toLowerCase();
    bool found(String name) => q.isEmpty || name.toLowerCase().contains(q);

    final fitting = _fitting.where((a) => found(a.name)).toList();
    final open = <Article>[];
    final taken = <Article>[];
    final rest = <Article>[];
    for (final a in _articles) {
      if (!found(a.name) || _fitting.contains(a)) continue;
      (widget.open.contains(a.id)
              ? open
              : widget.taken.contains(a.id)
              ? taken
              : rest)
          .add(a);
    }
    final created = widget.created.where((n) => found(n.name)).toList();
    return AlertDialog(
      title: Text(
        widget.line.text,
        style: const TextStyle(fontFamily: 'monospace'),
      ),
      contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
      content: SizedBox(
        width: 400,
        height: 420,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: TextField(
                controller: _query,
                autofocus: !kIsWeb && !Platform.isAndroid,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Artikel suchen',
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  ListTile(
                    leading: const Icon(Icons.add),
                    title: Text(
                      query.isEmpty
                          ? 'Neuer Artikel …'
                          : 'Neuer Artikel „$query“',
                    ),
                    onTap: _create,
                  ),
                  if (fitting.isNotEmpty) ...[
                    _title('Passt zum Namen'),
                    for (final a in fitting) _tile(a),
                  ],
                  if (open.isNotEmpty) ...[
                    _title('Vom Zettel, noch offen'),
                    for (final a in open) _tile(a),
                  ],
                  if (taken.isNotEmpty || created.isNotEmpty) ...[
                    _title('Schon zugeordnet'),
                    for (final n in created)
                      ListTile(
                        title: Text('${n.name} (neu)'),
                        selected: n == widget.current,
                        onTap: () => Navigator.pop(context, _Choice(create: n)),
                      ),
                    for (final a in taken) _tile(a),
                  ],
                  if (rest.isNotEmpty) ...[
                    _title('Weitere Artikel'),
                    for (final a in rest) _tile(a),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, const _Choice(ignore: true)),
          child: const Text('Immer ignorieren'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, const _Choice()),
          child: const Text('Keinem zuordnen'),
        ),
      ],
    );
  }
}
