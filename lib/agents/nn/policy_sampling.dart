import 'dart:math';

/// The play net as a stochastic policy (PPO self-play, `rl/play/`): the
/// actions' point values divided by [temperature] are the logits of a
/// softmax, and the move is drawn from it with [random].
///
/// `rl/play/ppo_train.py` computes the same probabilities from the same net,
/// so the temperature must match the one the trainer is given.
class PolicySampling {
  /// Points per unit of logit: lower plays closer to the argmax.
  final double temperature;

  final Random random;

  PolicySampling({required this.temperature, required this.random}) {
    if (!(temperature > 0)) {
      throw ArgumentError.value(temperature, 'temperature', 'must be > 0');
    }
  }

  /// The index drawn from softmax([points] / [temperature]).
  int draw(List<double> points) {
    if (points.isEmpty) {
      throw ArgumentError.value(points, 'points', 'Must not be empty.');
    }
    final top = points.reduce(max);
    final weights = [for (final p in points) exp((p - top) / temperature)];
    var u = random.nextDouble() * weights.reduce((a, b) => a + b);
    for (var i = 0; i < weights.length; i++) {
      u -= weights[i];
      if (u < 0) return i;
    }
    return weights.length - 1;
  }
}
