import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tichu/agents/nn/belief_transformer.dart';
import 'package:tichu/agents/nn/move_encoder.dart';
import 'package:tichu/agents/nn/safetensors.dart';
import 'package:tichu/agents/nn/value_transformer.dart';
import 'package:tichu/headless/native_transformer_kernel.dart';

/// The native encoder must compute what PyTorch does (the parity fixtures
/// of `rl/value/value_export.py` and `rl/value/belief_fixture.py`) and what the Dart
/// layers do, up to float32 rounding.
void main() {
  // Built while the tests are declared: the bf16 tests skip CPUs without
  // AMX.
  final dir = Directory.systemTemp.createTempSync('transformer_kernel_');
  final lib = '${dir.path}/libmlp_kernel.so';
  final build = Process.runSync(
    'kernels/build_native.sh',
    const [],
    environment: {'OUT': lib},
  );
  if (build.exitCode != 0) {
    throw StateError('kernels/build_native.sh: ${build.stdout}${build.stderr}');
  }
  final kernel = NativeTransformerKernel.open(lib);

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
      final out = net.outputs(
        floats(row['s']),
        Int32List.fromList((row['h'] as List).cast<int>()),
      );
      final want = floats(row['outputs']);
      for (var k = 0; k < want.length; k++) {
        expect(out[k], closeTo(want[k], 1e-4), reason: 'row $i output $k');
      }
    }
  });

  test(
    'bf16 runs a net whose dim is no multiple of 32 in float32',
    () {
      // The scripts pass --native-bf16 on AMX machines for any net.
      final net = ValueTransformer.fromSafetensorsBytes(
        File('test/fixtures/value_transformer_test_net.safetensors')
            .readAsBytesSync(),
        encoder: NativeTransformerKernel.open(
          lib,
          precision: TransformerPrecision.bf16,
        ).encoder,
      );
      for (final (i, row) in rows(
        'test/fixtures/value_transformer_test_net.json',
      ).indexed) {
        final out = net.outputs(
          floats(row['s']),
          Int32List.fromList((row['h'] as List).cast<int>()),
        );
        final want = floats(row['outputs']);
        for (var k = 0; k < want.length; k++) {
          expect(out[k], closeTo(want[k], 1e-4), reason: 'row $i output $k');
        }
      }
    },
    skip: kernel.supports(TransformerPrecision.bf16)
        ? false
        : 'no bf16 on this machine',
  );

  test('belief net outputs match PyTorch (every token, one per move)', () {
    final net = BeliefTransformer.read(
      Safetensors.parse(
        File('test/fixtures/belief_transformer_test_net.safetensors')
            .readAsBytesSync(),
      ),
      encoder: kernel.encoder,
    );
    for (final (i, row) in rows(
      'test/fixtures/belief_transformer_test_net.json',
    ).indexed) {
      final out = net.outputs(
        floats(row['s']),
        MoveSequence([
          for (final move in row['moves'] as List) (move as List).cast<int>(),
        ], (row['playedAt'] as List).cast<int>()),
      );
      final want = floats(row['outputs']);
      for (var k = 0; k < want.length; k++) {
        expect(out[k], closeTo(want[k], 1e-3), reason: 'row $i output $k');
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
        (floats(row['s']), Int32List.fromList((row['h'] as List).cast<int>())),
    ];
    final batch = net.outputsAll(inputs);
    for (final (i, (s, h)) in inputs.indexed) {
      expect(batch[i], net.outputs(s, h), reason: 'row $i');
    }
  });

  // dim 128, 4 heads, 4 layers like the trained nets: random weights.
  Safetensors fullSize() {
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
    return Safetensors.parse(_encode(tensors));
  }

  List<List<Float64List>> positions(int count, int seed) {
    final rng = Random(seed);
    return [
      for (var n = 0; n < count; n++)
        [
          for (var t = 0; t < 19; t++)
            Float64List.fromList([
              for (var d = 0; d < 128; d++) rng.nextDouble() * 2 - 1,
            ]),
        ],
    ];
  }

  List<List<Float64List>> copy(List<List<Float64List>> x) => [
    for (final p in x) [for (final t in p) Float64List.fromList(t)],
  ];

  /// The largest difference of [x] and [y] over the tokens they encode.
  double gap(
    List<List<Float64List>> x,
    List<List<Float64List>> y, {
    required bool allTokens,
  }) {
    var most = 0.0;
    for (final (n, p) in x.indexed) {
      for (var t = 0; t < (allTokens ? 19 : 1); t++) {
        for (var d = 0; d < 128; d++) {
          most = max(most, (p[t][d] - y[n][t][d]).abs());
        }
      }
    }
    return most;
  }

  test('a full-size net: native and Dart layers agree', () {
    final file = fullSize();
    final native = kernel.encoder(file, '', dim: 128, heads: 4, layers: 4);
    final dart = dartTokenEncoder(file, '', dim: 128, heads: 4, layers: 4);
    for (final allTokens in [false, true]) {
      final x = positions(1, allTokens ? 1 : 2);
      final y = copy(x);
      native.encode(x.single, allTokens: allTokens);
      dart.encode(y.single, allTokens: allTokens);
      expect(gap(x, y, allTokens: allTokens), lessThan(1e-4));
    }
  });

  test('a full-size net: the SIMD and float64 Dart layers agree', () {
    final file = fullSize();
    final simd = dartTokenEncoder(file, '', dim: 128, heads: 4, layers: 4);
    final float64 = dartTokenEncoder(
      file,
      '',
      dim: 128,
      heads: 4,
      layers: 4,
      simd: false,
    );
    for (final allTokens in [false, true]) {
      // 19 tokens: blocks of 6 rows and a remainder.
      final x = positions(2, allTokens ? 5 : 6);
      final y = copy(x);
      simd.encodeAll(x, allTokens: allTokens);
      float64.encodeAll(y, allTokens: allTokens);
      expect(gap(x, y, allTokens: allTokens), lessThan(1e-4));
    }
  });

  for (final precision in TransformerPrecision.values) {
    final supported = kernel.supports(precision);
    test(
      '$precision: a full-size batch encodes each position as on its own',
      () {
        final encoder = NativeTransformerKernel.open(
          lib,
          precision: precision,
        ).encoder(fullSize(), '', dim: 128, heads: 4, layers: 4);
        for (final allTokens in [false, true]) {
          // 7 x 19 rows: blocks of 4 and 16 rows with remainders.
          final x = positions(7, allTokens ? 3 : 4);
          final y = copy(x);
          encoder.encodeAll(x, allTokens: allTokens);
          for (final p in y) {
            encoder.encode(p, allTokens: allTokens);
          }
          expect(gap(x, y, allTokens: allTokens), 0);
        }
      },
      skip: supported ? false : 'no $precision on this machine',
    );
  }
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
