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
  /// [heading] penalizes starting with a U-turn; [keep] is the current target, kept unless another is clearly better;
  /// [seen] are nodes ridden recently: routes back over them are penalized so the rider doesn't ping-pong.
  Plan plan(int from, double elapsed, List<double> speed, {double? heading, int? keep, Set<int> seen = const {}}) {
    final prev = <int, int>{};
    final t = g.dijkstra([from], (e) => e.bike ? e.len / speed[e.diff] : null,
        blocked: g.noBike, limit: _horizon, prev: prev);
    final minM = <int, double>{from: double.infinity}, diff = <int, int>{from: 0}, turns = <int, int>{from: 0}, first = <int, int>{}, back = <int, bool>{from: false};
    final order = t.keys.toList()..sort((a, b) => t[a]!.compareTo(t[b]!));
    final scored = <(double, int, int)>[]; // (score, maxDiff, node)
    for (final n in order.skip(1)) {
      final p = prev[n]!;
      first[n] = p == from ? n : first[p]!;
      back[n] = back[p]! || seen.contains(n);
      final margin = gapAt(n, elapsed + t[n]!);
      minM[n] = min(minM[p]!, margin);
      diff[n] = max(diff[p]!, g.adj[p]!.firstWhere((e) => e.to == n && e.bike).diff);
      final pp = prev[p];
      final sharp = pp != null && turn(_b(pp, p), _b(p, n)).abs() > 45; // turns break line of sight
      turns[n] = turns[p]! + (sharp ? 1 : 0);
      if (t[n]! < 20) continue; // skip trivial nearby targets
      final deg = g.bikeDegree(n);
      final uTurn = heading != null && turn(heading, _b(from, first[n]!)).abs() > 135;
      final score = margin +
          min(minM[n]!, 0) + // caught along the way
          10 * min(turns[n]!, 6) +
          (deg >= 3 ? 15 * (deg - 2) : 0) + // many exits: driver can't guess where you come out
          (deg == 1 ? -120 : 0) + // dead end
          (uTurn ? -40 : 0) +
          (back[n]! ? -60 : 0);
      scored.add((score, diff[n]!, n));
    }
    if (scored.isEmpty) return Plan([from], gapAt(from, elapsed));
    final best = scored.map((s) => s.$1).reduce(max);
    // Within 20% of the best, take the easiest trail.
    var pick = scored.where((s) => s.$1 >= best - 0.2 * best.abs()).reduce(
        (a, b) => a.$2 != b.$2 ? (a.$2 < b.$2 ? a : b) : (a.$1 >= b.$1 ? a : b));
    // Stick with the current target unless another is clearly better, so cues don't flip-flop.
    final kept = scored.where((s) => s.$3 == keep);
    if (kept.isNotEmpty && kept.first.$1 >= best - 20) pick = kept.first;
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
  final String word; // Left, Right, Sharp left, Sharp right, U-turn, Straight, Keep going
  final int? meters; // null = now / no turn ahead
  final int? turnNode;
  final String? onto; // street name after the turn, when the map has one
  Cue(this.word, this.meters, this.turnNode, [this.onto]);
  String get _w => onto != null ? '$word onto $onto' : word;
  String get text => meters != null ? '$_w in $meters m' : (turnNode != null ? '$_w now' : word); // spoken and shown
}

/// Next instruction along [path] for a rider at (la, lo) heading [heading].
Cue cue(Graph g, List<int> path, double la, double lo, double heading) {
  if (path.length < 2) return Cue('Keep going', null, null);
  double b(int i) => bearing(g.lat[path[i]]!, g.lon[path[i]]!, g.lat[path[i + 1]]!, g.lon[path[i + 1]]!);
  Edge e(int i) => g.adj[path[i]]!.firstWhere((x) => x.to == path[i + 1]);
  final first = turn(heading, b(0));
  if (first.abs() > 35) return Cue(_word(first), null, path[0], e(0).name);
  var d = dist(la, lo, g.lat[path[1]]!, g.lon[path[1]]!);
  for (var i = 1; i + 1 < path.length; i++) {
    final a = turn(b(i - 1), b(i)), name = e(i).name;
    final bend = a.abs() <= 60 && name != null && name == e(i - 1).name; // the road curves, you stay on it
    if (a.abs() > 35 && !bend) return Cue(_word(a), d < 30 ? null : (d / 10).round() * 10, path[i], name);
    d += e(i).len;
  }
  return Cue('Straight', null, null);
}

String _word(double a) => a.abs() > 150 ? 'U-turn' : a.abs() > 110 ? (a < 0 ? 'Sharp left' : 'Sharp right') : (a < 0 ? 'Left' : 'Right');
