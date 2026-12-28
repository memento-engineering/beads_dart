import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  String read(String path) => File(path).readAsStringSync();

  test('shared runner contract', () {
    final runner = read('tool/bd_compatibility/run.sh');
    const selected = [
      'test/integration/cross_workspace_probe_test.dart',
      'test/integration/no_sql_no_hooks_test.dart',
      'test/integration/reactive_lifecycle_test.dart',
      'test/integration/sql_cli_equivalence_test.dart',
      'test/integration/wisp_snapshot_test.dart',
    ];
    for (final path in selected) {
      expect(runner, contains(path));
    }
    expect(runner, isNot(contains('ready_work_differential_test.dart')));
    expect(runner, contains('upstream_protocol_replay_test.dart'));
    expect(runner, contains('BD_PROTOCOL_ROOT='));
    expect(runner, contains('BD_JSON_ENVELOPE=1'));
    expect(runner, contains('BD_NON_INTERACTIVE=1'));
    expect(runner, contains('[[ \$# -eq 2 ]]'));
    expect(runner, contains('[[ "\$upstream_dir" = /*'));
    expect(runner, contains('[[ "\$bd_bin" = /* && -x'));
    expect(runner, contains('dirname "\$bd_bin"'));

    final policy = loadYaml(read('bd_compatibility.yaml'));
    final forkPatches = policy['fork_patches'] as YamlMap;
    final patch = forkPatches['graph_apply_parent_cycle_skip'] as YamlMap;
    expect(patch['repository'], 'nicholasspencer/beads');
    expect(patch['base_sha'], 'f9fe4ef2a6d3d90b52f1b62df15a5b2c0833c82b');
    expect(patch['ref'], 'grid-v1.0.5-graph-apply-parent-cycle-skip.1');
    expect(
      patch['fixture_set'],
      '2026-09-01-bd-grid-v1.0.5-graph-apply-parent-cycle-skip.1',
    );
    final receipt = read(patch['resolved_sha_receipt'] as String);
    expect(receipt, contains('grid-v1.0.5-graph-apply-parent-cycle-skip.1'));
    expect(
      RegExp(r'resolved SHA:\*\* `[0-9a-f]{40}`').hasMatch(receipt),
      isTrue,
    );
    expect(receipt, contains('BD_JSON_ENVELOPE=1'));
    final indexedRecursion =
        forkPatches['dep_cycle_indexed_recursion'] as YamlMap;
    expect(indexedRecursion['repository'], 'nicholasspencer/beads');
    expect(
      indexedRecursion['base_sha'],
      'a45199a546f959044426b98716975c70b7c77a16',
    );
    expect(
      indexedRecursion['ref'],
      'grid-head-a45199a-dep-cycle-indexed-recursion.1',
    );
    final indexedReceipt = read(
      indexedRecursion['resolved_sha_receipt'] as String,
    );
    expect(
      indexedReceipt,
      contains('grid-head-a45199a-dep-cycle-indexed-recursion.1'),
    );
    expect(
      RegExp(r'resolved SHA:\*\* `[0-9a-f]{40}`').hasMatch(indexedReceipt),
      isTrue,
    );
    expect(indexedReceipt, contains('BD_JSON_ENVELOPE=1'));
    expect(
      indexedRecursion['fixture_set'],
      indexedRecursion['resolved_sha_receipt'].toString().split('/')[2],
    );
    expect(policy['floor'], 'v1.0.5');
    // No release embargo: a publish is never gated on what bd has RELEASED,
    // because this package ships candidates against bd's candidates.
    expect(policy, isNot(contains('day_one_wait_through')));
  });
}
