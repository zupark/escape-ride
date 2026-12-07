import 'package:flutter_test/flutter_test.dart';
import 'package:escape_ride/graph.dart';
import 'package:escape_ride/ride.dart';
import 'package:escape_ride/router.dart';

// A (1) ---- 45 mph main road "Hwy 54" ---- B (2), 2 km due east.
// Detour: A north 300 m on "Oak St" (residential) to 3, greenway east to 4, south on "Elm St" to B. ~2.6 km.
// One-way "Short Cut" from B back west to A (wrong way for A -> B).
Graph town() => Graph()
  ..addOverpass({
    'elements': [
      {'type': 'node', 'id': 1, 'lat': 35.900, 'lon': -79.000},
      {'type': 'node', 'id': 2, 'lat': 35.900, 'lon': -78.97785},
      {'type': 'node', 'id': 3, 'lat': 35.9027, 'lon': -79.000},
      {'type': 'node', 'id': 4, 'lat': 35.9027, 'lon': -78.97785},
      {'type': 'node', 'id': 5, 'lat': 35.8995, 'lon': -78.98892},
      {'type': 'way', 'id': 10, 'nodes': [1, 2], 'tags': {'highway': 'primary', 'maxspeed': '45 mph', 'name': 'Hwy 54'}},
      {'type': 'way', 'id': 11, 'nodes': [1, 3], 'tags': {'highway': 'residential', 'name': 'Oak St'}},
      {'type': 'way', 'id': 12, 'nodes': [3, 4], 'tags': {'highway': 'cycleway', 'name': 'Bolin Creek Trail'}},
      {'type': 'way', 'id': 13, 'nodes': [4, 2], 'tags': {'highway': 'residential', 'name': 'Elm St'}},
      {'type': 'way', 'id': 14, 'nodes': [2, 5, 1], 'tags': {'highway': 'residential', 'oneway': 'yes', 'name': 'Short Cut'}},
    ]
  });

void main() {
  test('balanced and safest take the greenway, fastest takes the main road', () {
    final g = town(), o = RideOpts(top: 28 * mph);
    final r = {for (final x in rideRoutes(g, 1, 2, o)) x.label: x};
    expect(r['Balanced']!.path, [1, 3, 4, 2]);
    expect(r['Balanced']!.quiet, 1.0);
    expect(r.containsKey('Safest'), isFalse); // same as balanced, dropped
    expect(r['Fastest']!.path, [1, 2]);
    expect(r['Fastest']!.mainRoads, ['Hwy 54']);
    expect(r['Fastest']!.seconds, closeTo(2000 / (28 * mph * 0.85), 5));
  });

  test('one-ways: never routed the wrong way; avoid-main still crosses when it is the only way', () {
    final g = town(), o = RideOpts(avoidMain: true);
    final p = astar(g, 1, 2, (e) => rideCost(e, o, 0), o.top)!;
    expect(p.contains(5), isFalse); // Short Cut is one-way B -> A
    expect(astar(g, 2, 1, (e) => rideCost(e, o, 0), o.top), [2, 5, 1]); // fine the legal way
    final only = Graph()
      ..addOverpass({
        'elements': [
          {'type': 'node', 'id': 1, 'lat': 35.9, 'lon': -79.0},
          {'type': 'node', 'id': 2, 'lat': 35.9, 'lon': -78.99},
          {'type': 'way', 'id': 1, 'nodes': [1, 2], 'tags': {'highway': 'primary'}},
        ]
      });
    expect(astar(only, 1, 2, (e) => rideCost(e, o, 1), o.top), [1, 2]);
  });

  test('battery share counts round trips and current charge', () {
    final g = town(), o = RideOpts(range: 10000, charge: 0.5, roundTrip: true);
    final r = rideRoutes(g, 1, 2, o).first;
    expect(r.battery(o), closeTo(r.meters * 2 / 5000, 1e-9));
  });

  test('directions name the street you turn onto', () {
    final g = town();
    final c = cue(g, [1, 3, 4, 2], 35.900, -79.000, 0); // heading north up Oak St
    expect(c.word, 'Right');
    expect(c.onto, 'Bolin Creek Trail');
    expect(c.text, 'Right onto Bolin Creek Trail in 300 m');
  });

  test('corridor covers both ends and the line between', () {
    final k = corridorTiles(35.91, -79.06, 35.78, -78.64, 3000);
    expect(k, containsAll(['359_-791', '357_-787', '358_-788']));
    expect(k.length, lessThan(30));
  });
}
