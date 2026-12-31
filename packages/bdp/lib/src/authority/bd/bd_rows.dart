/// A read of a bd store, `bd list --json`, whole or of named beads, as the bd
/// authority carries it.
///
/// **What a read carries.** `bd list --json` leaves a field out of a row
/// when it is empty, so a row without a field does not by itself say
/// whether the bead's field is empty or the list path does not carry it.
/// The text fields ([bdTextFields]) are carried as one group: when any row
/// of the read holds a value ([bdHolds]) for any of them ([bdCarriesText]),
/// every bead of the read carries all five, and a row that leaves one out
/// holds it as empty text. A read where no row holds any text field carries
/// none of them, so they read unknown. Every other field bd omits when empty
/// (`external_ref`, `await_id`, `close_reason` and `metadata`) is carried
/// only when some row of the same read holds a value for that field
/// ([bdEvidencedFields]); otherwise it is left out of every bead and reads
/// unknown, never empty. `labels` are carried by their own evidence too, and
/// when some row of the read holds a label, a row that leaves them out holds
/// them as an empty list. The evidence is taken afresh on every whole read. A
/// narrow read, of named beads alone ([bdListArgumentsOf]), cannot show it,
/// so it is projected under the last whole read's ([bdEvidence]).
/// Dependencies are carried by their own rule: a row that lists none carries
/// none only when bd counts none.
///
/// The grouped text fields are the ruling
/// `beads_dart#the-bd-authority-reads-a-text-field-bd-omits-as-empty-when-its-read-carries-text`,
/// which amends `grid#the-work-scope-authority-projects-bd-until-bd-speaks-bdp`
/// D2 for the text fields only; the labels are the ruling
/// `beads_dart#the-bd-authority-reads-labels-bd-omits-as-empty-when-its-read-carries-a-label`,
/// which amends it for labels only.
library;

import '../json_text.dart';

/// The arguments of the one read: every bead bd holds, closed ones and
/// gates included, flat, unlimited, in id order, as JSON.
const bdListArguments = [
  'list',
  '--all',
  '--include-gates',
  '--flat',
  '--limit',
  '0',
  '--sort',
  'id',
  '--json',
];

/// The arguments of a narrow read, of the beads [ids] alone:
/// [bdListArguments] followed by exactly one `--id=` that holds every id, in
/// the order given, joined by commas. The flag is never repeated, since bd
/// 1.3.4 keeps only the last one. A caller passes at least one id, since an
/// empty text filters nothing, and no id that holds a comma, on which bd
/// splits the text.
List<String> bdListArgumentsOf(Iterable<String> ids) => [
  ...bdListArguments,
  '--id=${ids.join(',')}',
];

/// The control query an empty read is checked against: the store's
/// configuration, which has rows in every store bd can open.
const bdControlArguments = ['config', 'list', '--json'];

/// The fields a row carries when it has them.
const bdScalarFields = [
  'issue_type',
  'status',
  'priority',
  'assignee',
  'updated_at',
];

/// The text fields bd omits when empty, carried as one group: as the row's
/// value or empty text on every bead of a read that carries text
/// ([bdCarriesText]), on none otherwise.
const bdTextFields = [
  'title',
  'description',
  'design',
  'acceptance_criteria',
  'notes',
];

/// The other fields bd omits when empty: each carried as null (`metadata` as
/// an empty map) when the read evidences that field itself
/// ([bdEvidencedFields]).
const bdOptionalFields = ['external_ref', 'await_id', 'close_reason'];

/// The fields `bd list --json` leaves out of a row when they are empty: the
/// text fields among them follow [bdCarriesText], the rest
/// [bdEvidencedFields].
const bdOmittedWhenEmpty = {
  ...bdTextFields,
  ...bdOptionalFields,
  'metadata',
  'labels',
};

/// Whether [value], a field of a row, evidences the list path carries its
/// field: anything but null and an empty text, map or list.
bool bdHolds(Object? value) => switch (value) {
  null => false,
  final String text => text.isNotEmpty,
  final Map<Object?, Object?> map => map.isNotEmpty,
  final List<Object?> list => list.isNotEmpty,
  _ => true,
};

/// Whether [rows], one read, carry the text fields: some row holds a value
/// for one of them.
bool bdCarriesText(List<Object?> rows) => rows.any(
  (row) =>
      row is Map<String, Object?> &&
      bdTextFields.any((field) => bdHolds(row[field])),
);

/// The fields of [bdOptionalFields], `metadata` and `labels` that [rows],
/// one read, evidence, each by its own values: `labels` when some row holds
/// a non-empty list of them.
Set<String> bdEvidencedFields(List<Object?> rows) => {
  for (final row in rows)
    if (row is Map<String, Object?>)
      for (final field in const {...bdOptionalFields, 'metadata', 'labels'})
        if (bdHolds(row[field])) field,
};

/// What [bdEvidence] names the text fields' evidence by, the five of them one
/// group.
const bdTextEvidence = 'text';

/// What [rows] evidence: the fields of [bdEvidencedFields], and
/// [bdTextEvidence] when [bdCarriesText].
Set<String> bdEvidence(List<Object?> rows) => {
  ...bdEvidencedFields(rows),
  if (bdCarriesText(rows)) bdTextEvidence,
};

/// One bd dependency: [holder] depends on [target] as [type].
typedef BdDependency = ({String holder, String type, String target});

/// A read projected: each bead's properties by its bd id, in id
/// order, and every dependency the read lists.
typedef BdRead = ({
  Map<String, JsonMap> beads,
  List<BdDependency> dependencies,
});

/// [rows], one `bd list --json`, projected under [evidence], or, when none
/// is given, under what the rows themselves evidence ([bdEvidence]), as a
/// whole read is.
///
/// Throws a [FormatException] naming the row's index for a row that is no
/// object, names no bead, holds labels that are not a list of non-empty
/// text, or lists a dependency that names no target or type: a read that
/// cannot be carried whole is not carried at all.
BdRead projectBdRows(List<Object?> rows, {Set<String>? evidence}) {
  final evidenced = evidence ?? bdEvidence(rows);
  final carriesText = evidenced.contains(bdTextEvidence);
  final beads = <String, JsonMap>{};
  final dependencies = <BdDependency>[];
  for (final (index, row) in rows.indexed) {
    if (row is! Map<String, Object?>) {
      throw FormatException('bd list row $index is no object');
    }
    final id = row['id'];
    if (id is! String || id.isEmpty) {
      throw FormatException('bd list row $index names no bead');
    }
    final properties = <String, Object?>{
      'id': id,
      for (final key in bdScalarFields)
        if (row.containsKey(key)) key: row[key],
      for (final key in bdTextFields)
        if (carriesText) key: row[key] ?? '',
      for (final key in bdOptionalFields)
        if (bdHolds(row[key]) || evidenced.contains(key)) key: row[key],
    };
    if (bdHolds(row['metadata']) || evidenced.contains('metadata')) {
      if (_metadata(row['metadata']) case final metadata?) {
        properties['metadata'] = metadata;
      }
    }
    final labels = _labels(row['labels']);
    if (labels == null) {
      throw FormatException(
        'bd list row $index holds labels that are not a list of non-empty text',
      );
    }
    if (evidenced.contains('labels')) properties['labels'] = labels;
    final listed = row['dependencies'];
    if (listed == null) {
      if (row['dependency_count'] == 0) properties['dependencies'] = const [];
    } else if (listed is List<Object?>) {
      final carried = <JsonMap>[];
      for (final entry in listed) {
        final target = entry is Map<String, Object?>
            ? entry['depends_on_id']
            : null;
        final type = entry is Map<String, Object?> ? entry['type'] : null;
        if (target is! String || target.isEmpty) {
          throw FormatException(
            'bd list row $index lists a dependency that names no target',
          );
        }
        if (type is! String || type.isEmpty) {
          throw FormatException(
            'bd list row $index lists a dependency that names no type',
          );
        }
        carried.add({'depends_on_id': target, 'type': type});
        dependencies.add((holder: id, type: type, target: target));
      }
      properties['dependencies'] = carried;
    }
    beads[id] = properties;
  }
  return (beads: beads, dependencies: dependencies);
}

/// The labels a row carries, in bd's order: an empty list for none, and
/// nothing for a value that is not a list of non-empty text.
List<String>? _labels(Object? labels) => switch (labels) {
  null => <String>[],
  final List<Object?> list
      when list.every((label) => label is String && label.isNotEmpty) =>
    list.cast<String>().toList(),
  _ => null,
};

/// The metadata a row carries: an empty map for none, and nothing for a map
/// holding a number a Scope cannot store, so one bead's metadata never
/// stops the Scope from taking every other bead.
JsonMap? _metadata(Object? metadata) => switch (metadata) {
  null => const {},
  final Map<String, Object?> map when _storable(map) => map,
  _ => null,
};

bool _storable(Object? value) => switch (value) {
  final num number => isAdmissibleNumber(number),
  final Map<String, Object?> map => map.values.every(_storable),
  final List<Object?> list => list.every(_storable),
  _ => true,
};
