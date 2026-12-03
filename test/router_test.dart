import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:escape_ride/graph.dart';
import 'package:escape_ride/router.dart';

// Tiny town at 35°N in local meters. Main road east-west at y=0, a back road at y=600
// joined only at the far ends, and a car-free path network between them.
const la0 = 35.0, lo0 = -79.0;
Map<String, dynamic> node(int id, double x, double y, [Map? tags]) => {
      'type': 'node', 'id': id, 'lat': la0 + y / 111320, 'lon': lo0 + x / (111320 * cos(la0 * pi / 180)),
      'tags': ?tags,
    };
Map<String, dynamic> way(int id, List<int> nodes, Map tags) => {'type': 'way', 'id': id, 'nodes': nodes, 'tags': tags};

Graph town() {
  final els = <Map<String, dynamic>>[];
  for (var i = 0; i <= 12; i++) {
    els.add(node(i + 1, -200 + 100.0 * i, 0)); // main road 1..13
    els.add(node(i + 201, -200 + 100.0 * i, 600)); // back road 201..213
  }
  els.addAll([
    node(101, 100, 150), node(102, 100, 300), node(103, 0, 450), node(104, 200, 450),
    node(105, 0, 600), node(106, 200, 600), node(107, 100, 450), // path network
    node(300, -200, 300), node(301, 1000, 300), // connector roads at the ends
    node(400, 500, 100, {'barrier': 'bollard'}), node(401, 500, 200), node(402, 600, 200), // stairs off road
  ]);
  els.addAll([
    way(1, List.generate(13, (i) => i + 1), {'highway': 'residential'}),
    way(2, List.generate(13, (i) => i + 201), {'highway': 'residential'}),
    way(3, [1, 300, 201], {'highway': 'residential'}),
    way(4, [13, 301, 213], {'highway': 'residential'}),
    way(5, [4, 101, 102, 107], {'highway': 'cycleway'}),
    way(6, [102, 103, 205], {'highway': 'path', 'surface': 'dirt'}),
    way(7, [102, 104, 207], {'highway': 'footway'}),
    way(8, [6, 400, 401], {'highway': 'service'}),
    way(9, [401, 402], {'highway': 'steps'}),
  ]);
  return Graph()..addOverpass({'elements': els});
}

void main() {
  final g = town();

  test('OSM parsing: bollards stop cars, steps stop bikes, paths are car-free', () {
    expect(g.noCar, contains(400));
    expect(g.adj[401]!.any((e) => e.to == 402 && e.bike), isFalse);
    expect(g.adj[4]!.where((e) => e.to == 101).single.car, isFalse);
    expect(g.adj[102]!.where((e) => e.to == 103).single.diff, 2);
    expect(g.adj[1]!.first.carSpeed, closeTo(25 * mph * 1.5, 0.01));
  });

  test('rider on the main road heading east escapes onto the car-free paths', () {
    final car = carStartNode(g, g.lat[3]!, g.lon[3]!, 90)!;
    expect(car, anyOf(2, 3));
    final plan = Chase(g, car).plan(3, 0, [8.94, 8.94, 8.94]);
    expect(plan.path.first, 3);
    expect(plan.path, contains(101), reason: 'should leave the road for the path');
    expect(plan.path, isNot(contains(2)), reason: 'never back along the car\'s road');
  });

  test('car-free path gives a bigger gap than staying on the road', () {
    final ch = Chase(g, 2);
    expect(ch.gapAt(107, 0), greaterThan(ch.gapAt(10, 0)));
  });

  test('cue: heading east at node 3, path turns north at node 4', () {
    final c = cue(g, [3, 4, 101, 102], g.lat[3]!, g.lon[3]!, 90);
    expect(c.text, 'Left in 100 m');
    expect(c.turnNode, 4);
    expect(cue(g, [4, 101], g.lat[4]!, g.lon[4]!, 90).text, 'Left now');
  });

  test('replanning does not ping-pong back and forth', () {
    final ch = Chase(g, 2);
    var at = 3, keep = -1, h = 90.0;
    final seen = <int>{}, seq = <int>[];
    for (var step = 0; step < 40; step++) {
      seen.add(at);
      seq.add(at);
      final p = ch.plan(at, step * 3.0, [8.94, 8.94, 8.94], heading: h, keep: keep, seen: seen);
      if (p.path.length < 2) break;
      keep = p.path.last;
      h = bearing(g.lat[at]!, g.lon[at]!, g.lat[p.path[1]]!, g.lon[p.path[1]]!);
      at = p.path[1];
    }
    // A -> B -> A -> B ... while there is somewhere else to go is the bug. (After ~20 steps this tiny town
    // leaves only a small car-free pocket boxed in by roads, where circling is the least-bad option.)
    final early = seq.take(20).toList();
    final reversals = [for (var i = 2; i < early.length; i++) if (early[i] == early[i - 2]) i].length;
    expect(reversals, lessThanOrEqualTo(1), reason: seq.join(' '));
  });
}
