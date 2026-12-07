import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/bot_config.dart';
import 'package:tichu/agents/nn/belief_model.dart';
import 'package:tichu/agents/nn/play_transformer.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/agents/shipped_bots.dart';
import 'package:tichu/headless/native_transformer_kernel.dart';

/// The native encoder must compute what PyTorch does (the parity fixtures
/// of `rl/value_export.py` and `rl/play_fixtures.py`) and what the Dart
/// layers do, up to float32 rounding.
void main() {
  late Directory dir;
  late NativeTransformerKernel kernel;

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('transformer_kernel_');
    final lib = '${dir.path}/libmlp_kernel.so';
    final build = Process.runSync(
      'native_kernel/build.sh',
      const [],
      environment: {'OUT': lib},
    );
    expect(build.exitCode, 0, reason: '${build.stdout}\n${build.stderr}');
    kernel = NativeTransformerKernel.open(lib);
  });

  tearDownAll(() => dir.deleteSync(recursive: true));

  List<Map<String, dynamic>> rows(String path) =>
      (jsonDecode(File(path).readAsStringSync()) as List)
          .cast<Map<String, dynamic>>();
  Float64List floats(Object? list) => Float64List.fromList([
    for (final x in (list! as List).cast<num>()) x.toDouble(),
  ]);

  test('value net outputs match PyTorch', () {
    final net = ValueTransformer.fromSafetensorsBytes(
      File('test/fixtures/value_transformer_test_net.safetensors')
          .readAsBytesSync(),
      encoder: kernel.encoder,
    );
    for (final (i, row) in rows(
      'test/fixtures/value_transformer_test_net.json',
    ).indexed) {
      final out = net.outputs(floats(row['s']), (row['h'] as List).cast<int>());
      final want = floats(row['outputs']);
      for (var k = 0; k < want.length; k++) {
        expect(out[k], closeTo(want[k], 1e-4), reason: 'row $i output $k');
      }
    }
  });

  test('play net values match PyTorch (every token through the encoder)', () {
    final net = PlayTransformer.fromSafetensorsBytes(
      File('test/fixtures/play_transformer_test_net.safetensors')
          .readAsBytesSync(),
      belief: BeliefModel(
        LoadedNet.fromBytes(File(ShippedBots.beliefAsset).readAsBytesSync())
            .network,
      ),
      encoder: kernel.encoder,
    );
    for (final (i, row) in rows(
      'test/fixtures/play_transformer_test_net.json',
    ).indexed) {
      final got = net.values(
        floats(row['s']),
        [for (final slot in row['p'] as List) floats(slot)],
        [for (final a in row['w'] as List) floats(a)],
        [for (final a in row['f'] as List) floats(a)],
      );
      final want = floats(row['values']);
      for (var a = 0; a < want.length; a++) {
        expect(got[a], closeTo(want[a], 1e-3), reason: 'row $i action $a');
      }
    }
  });

  test('a batch encodes each position as on its own', () {
    final net = ValueTransformer.fromSafetensorsBytes(
      File('test/fixtures/value_transformer_test_net.safetensors')
          .readAsBytesSync(),
      encoder: kernel.encoder,
    );
    final inputs = [
      for (final row in rows('test/fixtures/value_transformer_test_net.json'))
        (floats(row['s']).toList(), (row['h'] as List).cast<int>()),
    ];
    final batch = net.outputsAll(inputs);
    for (final (i, (s, h)) in inputs.indexed) {
      expect(batch[i], net.outputs(s, h), reason: 'row $i');
    }
  });

  test('a full-size net: native and Dart layers agree', () {
    // dim 128, 4 heads, 4 layers like the trained nets: random weights.
    final rng = Random(3);
    const dim = 128;
    final tensors = <String, (List<int>, Float64List)>{};
    void add(String name, List<int> shape) {
      final n = shape.reduce((a, b) => a * b);
      tensors[name] = (
        shape,
        Float64List.fromList([
          for (var i = 0; i < n; i++) (rng.nextDouble() - 0.5) * 0.2,
        ]),
      );
    }

    for (var l = 0; l < 4; l++) {
      final at = 'encoder.layers.$l';
      add('$at.norm1.weight', [dim]);
      add('$at.norm1.bias', [dim]);
      add('$at.self_attn.in_proj_weight', [3 * dim, dim]);
      add('$at.self_attn.in_proj_bias', [3 * dim]);
      add('$at.self_attn.out_proj.weight', [dim, dim]);
      add('$at.self_attn.out_proj.bias', [dim]);
      add('$at.norm2.weight', [dim]);
      add('$at.norm2.bias', [dim]);
      add('$at.linear1.weight', [2 * dim, dim]);
      add('$at.linear1.bias', [2 * dim]);
      add('$at.linear2.weight', [dim, 2 * dim]);
      add('$at.linear2.bias', [dim]);
    }
    final file = Safetensors.parse(_encode(tensors));
    final native = kernel.encoder(file, '', dim: dim, heads: 4, layers: 4);
    final dart = dartTokenEncoder(file, '', dim: dim, heads: 4, layers: 4);
    for (final allTokens in [false, true]) {
      final x = [
        for (var t = 0; t < 19; t++)
          Float64List.fromList([
            for (var d = 0; d < dim; d++) rng.nextDouble() * 2 - 1,
          ]),
      ];
      final y = [for (final t in x) Float64List.fromList(t)];
      native.encode(x, allTokens: allTokens);
      dart.encode(y, allTokens: allTokens);
      for (var t = 0; t < (allTokens ? 19 : 1); t++) {
        for (var d = 0; d < dim; d++) {
          expect(x[t][d], closeTo(y[t][d], 1e-4), reason: 'token $t, $d');
        }
      }
    }
  });
}

/// A float32 safetensors file of [tensors].
Uint8List _encode(Map<String, (List<int>, Float64List)> tensors) {
  final header = <String, Object>{};
  var offset = 0;
  for (final MapEntry(:key, :value) in tensors.entries) {
    final bytes = value.$2.length * 4;
    header[key] = {
      'dtype': 'F32',
      'shape': value.$1,
      'data_offsets': [offset, offset + bytes],
    };
    offset += bytes;
  }
  final json = utf8.encode(jsonEncode(header));
  final out = BytesBuilder()
    ..add(
      (ByteData(
        8,
      )..setUint32(0, json.length, Endian.little)).buffer.asUint8List(),
    )
    ..add(json);
  for (final (_, data) in tensors.values) {
    out.add(Float32List.fromList(data).buffer.asUint8List());
  }
  return out.toBytes();
}
