// Escape routing: car-gap scoring against a worst-case driver who knows where you are.
import 'dart:math';
import 'graph.dart';

const clearGap = 300.0; // seconds: "Clear" badge at 5 min
const _horizon = 300.0; // look up to 5 min of riding ahead

class Plan {
  final List<int> path;
  final double score;
  Plan(this.path, this.score);
}

class Chase {
  final Graph g;
  final int carStart;
  late Map<int, double> carEff;

  Chase(this.g, this.carStart) {
    rebuild();
  }

  /// Seconds after the escape started that the car (or its driver on foot) can reach each node.
  /// shortcut: a driver who leaves the car at a bollard can "re-board" further on; overestimates the threat, which is the safe side.
  void rebuild() => carEff = g.dijkstra([carStart],
      (e) => e.car && !g.noCar.contains(e.to) ? e.len / e.carSpeed : e.len / footSpeed);

  double gapAt(int n, double elapsed) => (carEff[n] ?? double.infinity) - elapsed;

  /// Best route from [from]. [speed] is rider m/s per difficulty class.
  Plan plan(int from, double elapsed, List<double> speed) {
    final prev = <int, int>{};
    final t = g.dijkstra([from], (e) => e.bike ? e.len / speed[e.diff] : null,
        blocked: g.noBike, limit: _horizon, prev: prev);
    final minM = <int, double>{from: double.infinity}, diff = <int, int>{from: 0}, turns = <int, int>{from: 0};
    final order = t.keys.toList()..sort((a, b) => t[a]!.compareTo(t[b]!));
    final scored = <(double, int, int)>[]; // (score, maxDiff, node)
    for (final n in order.skip(1)) {
      final p = prev[n]!;
      final margin = gapAt(n, elapsed + t[n]!);
      minM[n] = min(minM[p]!, margin);
      diff[n] = max(diff[p]!, g.adj[p]!.firstWhere((e) => e.to == n && e.bike).diff);
      final pp = prev[p];
      final sharp = pp != null && turn(_b(pp, p), _b(p, n)).abs() > 45; // turns break line of sight
      turns[n] = turns[p]! + (sharp ? 1 : 0);
      if (t[n]! < 20) continue; // skip trivial nearby targets
      final deg = g.bikeDegree(n);
      final score = margin +
          min(minM[n]!, 0) + // caught along the way
          10 * min(turns[n]!, 6) +
          (deg >= 3 ? 15 * (deg - 2) : 0) + // many exits: driver can't guess where you come out
          (deg == 1 ? -120 : 0); // dead end
      scored.add((score, diff[n]!, n));
    }
    if (scored.isEmpty) return Plan([from], gapAt(from, elapsed));
    final best = scored.map((s) => s.$1).reduce(max);
    // Within 20% of the best, take the easiest trail.
    final pick = scored.where((s) => s.$1 >= best - 0.2 * best.abs()).reduce(
        (a, b) => a.$2 != b.$2 ? (a.$2 < b.$2 ? a : b) : (a.$1 >= b.$1 ? a : b));
    final path = [pick.$3];
    while (path.last != from) {
      path.add(prev[path.last]!);
    }
    return Plan(path.reversed.toList(), pick.$1);
  }

  double _b(int a, int b) => bearing(g.lat[a]!, g.lon[a]!, g.lat[b]!, g.lon[b]!);
}

/// Where the car is assumed to be: 50 m behind on your heading. Unknown heading = right on top of you.
int? carStartNode(Graph g, double la, double lo, double? heading) {
  var (cla, clo) = (la, lo);
  if (heading != null) {
    final back = (heading + 180) * pi / 180;
    cla += 50 * cos(back) / 111320;
    clo += 50 * sin(back) / (111320 * cos(la * pi / 180));
  }
  return g.nearest(cla, clo, g.isCarNode);
}

class Cue {
  final String text; // spoken and shown
  final double arrow; // degrees relative to rider heading
  final int? turnNode;
  Cue(this.text, this.arrow, this.turnNode);
}

/// Next instruction along [path] for a rider at (la, lo) heading [heading].
Cue cue(Graph g, List<int> path, double la, double lo, double heading) {
  if (path.length < 2) return Cue('Keep going', 0, null);
  double b(int i) => bearing(g.lat[path[i]]!, g.lon[path[i]]!, g.lat[path[i + 1]]!, g.lon[path[i + 1]]!);
  // Arrow points at the path ~25 m ahead.
  var ahead = path.last, run = 0.0;
  for (var i = 0; i + 1 < path.length; i++) {
    run += g.adj[path[i]]!.firstWhere((e) => e.to == path[i + 1]).len;
    if (run >= 25) {
      ahead = path[i + 1];
      break;
    }
  }
  final arrow = turn(heading, bearing(la, lo, g.lat[ahead]!, g.lon[ahead]!));
  final first = turn(heading, b(0));
  if (first.abs() > 35) return Cue('${_word(first)} now', arrow, path[0]);
  var d = dist(la, lo, g.lat[path[1]]!, g.lon[path[1]]!);
  for (var i = 1; i + 1 < path.length; i++) {
    final a = turn(b(i - 1), b(i));
    if (a.abs() > 35) return Cue(d < 30 ? '${_word(a)} now' : '${_word(a)} in ${(d / 10).round() * 10} m', arrow, path[i]);
    d += g.adj[path[i]]!.firstWhere((e) => e.to == path[i + 1]).len;
  }
  return Cue('Straight', arrow, null);
}

String _word(double a) => a.abs() > 150 ? 'U-turn' : a.abs() > 110 ? (a < 0 ? 'Sharp left' : 'Sharp right') : (a < 0 ? 'Left' : 'Right');
