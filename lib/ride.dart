// Ride planning: A to B on e-bike-friendly roads. Pure Dart so it runs in tests.
import 'dart:collection';
import 'dart:math';
import 'graph.dart';

class RideOpts {
  double top; // m/s, the bike's top speed
  double range; // m on a full battery
  double charge; // 0..1 battery now
  bool avoidUnpaved, avoidMain, roundTrip;
  RideOpts({this.top = 28 * mph, this.range = 40 * 1609.34, this.charge = 1, this.avoidUnpaved = false, this.avoidMain = false, this.roundTrip = false});

  double get cruise => top * 0.85; // average riding speed: lights, corners, traffic
  double get usable => range * charge;

  Map<String, dynamic> toJson() => {'top': top, 'range': range, 'charge': charge, 'unpaved': avoidUnpaved, 'main': avoidMain, 'round': roundTrip};
  static RideOpts fromJson(Map j) => RideOpts(
      top: (j['top'] as num).toDouble(), range: (j['range'] as num).toDouble(), charge: (j['charge'] as num).toDouble(),
      avoidUnpaved: j['unpaved'] == true, avoidMain: j['main'] == true, roundTrip: j['round'] == true);
}

// How much worse a meter on each kind of way feels than a meter of greenway (balanced setting).
// 0 bike path, 1 quiet street, 2 collector, 3 main road, 4 sidewalk (pedestrians, driveways, sometimes not legal).
const _feel = [1.0, 1.08, 1.4, 2.3, 1.3];
const _surfSpeed = [1.0, 0.75, 0.5]; // paved, gravel, singletrack

/// Riding seconds for an edge at your cruise speed, before any safety weighting.
double rideSeconds(Edge e, RideOpts o) => e.len / (o.cruise * _surfSpeed[e.diff]);

/// Weighted cost of an edge; [safety] 0 = fastest, 1 = balanced, 3 = safest. Null = can't ride it.
double? rideCost(Edge e, RideOpts o, double safety) {
  if (!e.bike || !e.legal) return null;
  if (o.avoidUnpaved && e.diff == 2) return null;
  var m = _feel[e.kind];
  if (e.car && e.carSpeed / 1.5 > o.top + 10 * mph) m += 0.6; // traffic much faster than you can go
  if (e.lane && e.kind >= 2) m = 1 + (m - 1) * 0.5; // a bike lane halves the stress
  var c = rideSeconds(e, o) * (1 + (m - 1) * safety);
  if (o.avoidMain && e.kind == 3) c *= 6; // still usable when it's the only way across
  if (o.avoidUnpaved && e.diff == 1) c *= 3;
  return c;
}

class RideRoute {
  final String label;
  final List<int> path;
  final double meters, seconds, quiet, mainMeters;
  final List<String> mainRoads; // main roads you'd ride on, longest first
  RideRoute(this.label, this.path, this.meters, this.seconds, this.quiet, this.mainMeters, this.mainRoads);

  /// Share of the usable battery this trip takes (both ways if round trip).
  double battery(RideOpts o) => meters * (o.roundTrip ? 2 : 1) / o.usable;
}

/// A* from [from] to [to]. Straight-line distance at top speed never overestimates, so the route is still the best one.
List<int>? astar(Graph g, int from, int to, double? Function(Edge) cost, double top) {
  final tla = g.lat[to]!, tlo = g.lon[to]!;
  double h(int n) => dist(g.lat[n]!, g.lon[n]!, tla, tlo) / top;
  final best = <int, double>{from: 0}, prev = <int, int>{};
  final q = SplayTreeSet<(double, int)>((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2))..add((h(from), from));
  final done = <int>{};
  while (q.isNotEmpty) {
    final (_, n) = q.first;
    q.remove(q.first);
    if (n == to) {
      final path = [to];
      while (path.last != from) {
        path.add(prev[path.last]!);
      }
      return path.reversed.toList();
    }
    if (!done.add(n)) continue;
    for (final e in g.adj[n] ?? const <Edge>[]) {
      if (g.noBike.contains(e.to) || done.contains(e.to)) continue;
      final c = cost(e);
      if (c == null) continue;
      final nd = best[n]! + c;
      if (nd < (best[e.to] ?? double.infinity)) {
        if (best[e.to] != null) q.remove((best[e.to]! + h(e.to), e.to));
        best[e.to] = nd;
        prev[e.to] = n;
        q.add((nd + h(e.to), e.to));
      }
    }
  }
  return null;
}

RideRoute _measure(Graph g, String label, List<int> path, RideOpts o) {
  var m = 0.0, s = 0.0, quiet = 0.0, main = 0.0;
  final roads = <String, double>{};
  for (var i = 0; i + 1 < path.length; i++) {
    final e = g.adj[path[i]]!.firstWhere((x) => x.to == path[i + 1]);
    m += e.len;
    s += rideSeconds(e, o);
    if (e.kind <= 1 || e.lane) quiet += e.len;
    if (e.kind == 3 && !e.lane) {
      main += e.len;
      if (e.name != null) roads[e.name!] = (roads[e.name!] ?? 0) + e.len;
    }
  }
  final names = roads.keys.toList()..sort((a, b) => roads[b]!.compareTo(roads[a]!));
  return RideRoute(label, path, m, s, m == 0 ? 1 : quiet / m, main, names);
}

/// Up to three different routes: Safest, Balanced, Fastest (duplicates dropped).
List<RideRoute> rideRoutes(Graph g, int from, int to, RideOpts o) {
  final out = <RideRoute>[];
  for (final (label, safety) in [('Balanced', 1.0), ('Safest', 3.0), ('Fastest', 0.0)]) {
    final p = astar(g, from, to, (e) => rideCost(e, o, safety), o.top);
    if (p == null) continue;
    if (out.any((r) => r.path.length == p.length && r.path.last == p.last && _same(r.path, p))) continue;
    out.add(_measure(g, label, p, o));
  }
  return out;
}

bool _same(List<int> a, List<int> b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Map tiles (0.1° keys) to download for a trip: everything within [buffer] m of the straight line, for detours.
Set<String> corridorTiles(double la1, double lo1, double la2, double lo2, double buffer) {
  final keys = <String>{};
  final steps = max(1, (dist(la1, lo1, la2, lo2) / 2000).ceil());
  final dLat = buffer / 111320;
  for (var i = 0; i <= steps; i++) {
    final la = la1 + (la2 - la1) * i / steps, lo = lo1 + (lo2 - lo1) * i / steps;
    final dLon = buffer / (111320 * cos(la * pi / 180));
    for (var a = ((la - dLat) / .1).floor(); a <= ((la + dLat) / .1).floor(); a++) {
      for (var b = ((lo - dLon) / .1).floor(); b <= ((lo + dLon) / .1).floor(); b++) {
        keys.add('${a}_$b');
      }
    }
  }
  return keys;
}
