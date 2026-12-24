import 'hlc.dart';
import 'replica.dart';

/// Private Daten eines Benutzers innerhalb einer Gruppe, z. B. private
/// Notizen zu Artikeln. Sie werden nur zwischen den Geräten desselben
/// Benutzers abgeglichen, mit derselben Konfliktauflösung wie Gruppendaten.
class PrivateData {
  PrivateData(this.clock, {Replica? replica}) : replica = replica ?? Replica();

  static const _note = 'note';

  final HlcClock clock;
  final Replica replica;

  void receive(Iterable<Change> changes) {
    for (final c in changes) {
      clock.observe(c.hlc);
      replica.apply(c);
    }
  }

  /// Private Notiz zum Artikel [articleId]. Ohne eine eigene gelten die, die
  /// ältere Versionen an seinen Listeneinträgen abgelegt haben.
  String? note(String articleId) {
    final own = replica.get(_note, articleId);
    if (own != null) return own['text'] as String?;
    final texts = {
      for (final id in _legacyIds(articleId))
        replica.get(_note, id)!['text'] as String,
    };
    return texts.isEmpty ? null : texts.join(' · ');
  }

  /// Nicht leere Notizen älterer Versionen: ID `listId/articleId`.
  List<String> _legacyIds(String articleId) => [
    for (final id in replica.ids(_note))
      if (id.endsWith('/$articleId') && replica.get(_note, id)!['text'] != null)
        id,
  ]..sort();

  /// Setzt die private Notiz; leerer Text oder null löscht sie.
  /// Notizen älterer Versionen an seinen Einträgen sind damit ersetzt.
  List<Change> setNote(String articleId, String? text) {
    final hlc = clock.tick();
    Change change(String id, String? value) =>
        Change(type: _note, id: id, field: 'text', value: value, hlc: hlc);
    final changes = [
      change(articleId, text == null || text.isEmpty ? null : text),
      for (final id in _legacyIds(articleId)) change(id, null),
    ];
    replica.applyAll(changes);
    return changes;
  }
}
