// Path graph built from OpenStreetMap (Overpass JSON). Pure Dart so it runs in tests and tool/simulate.dart.
import 'dart:collection';
import 'dart:math';

const footSpeed = 3.0; // m/s: driver chasing on foot where the car can't go
const mph = 0.44704;

class Edge {
  final int to;
  final double len; // meters
  final bool bike, car;
  final double carSpeed; // m/s, already 1.5x the limit
  final int diff; // 0 paved, 1 gravel/dirt, 2 singletrack
  // Ride planning only (escapes ignore these):
  final int kind; // 0 bike path/greenway, 1 quiet street, 2 collector, 3 main road, 4 sidewalk
  final bool lane; // painted or separated bike lane on this road
  final bool legal; // bikes may ride this direction (one-way streets)
  final String? name;
  Edge(this.to, this.len, this.bike, this.car, this.carSpeed, this.diff,
      {this.kind = 1, this.lane = false, this.legal = true, this.name});
}

const _laneTags = {'lane', 'track', 'buffered_lane', 'opposite_lane', 'opposite_track'};

const _noBikeHw = {'steps', 'motorway', 'motorway_link', 'trunk', 'trunk_link'};
const _skipHw = {'construction', 'proposed', 'raceway', 'bus_guideway', 'corridor', 'elevator', 'platform', 'abandoned'};
const _carMph = {
  'motorway': 65, 'trunk': 55, 'primary': 45, 'secondary': 45, 'tertiary': 35, 'unclassified': 35,
  'residential': 25, 'living_street': 15, 'service': 15, 'track': 15, 'road': 25,
};
const _paved = {'asphalt', 'concrete', 'paved', 'paving_stones', 'concrete:plates', 'chipseal', 'metal', 'wood'};
const _noCarBarrier = {'bollard', 'block', 'cycle_barrier', 'jersey_barrier', 'kissing_gate', 'stile', 'turnstile'};
const _noBikeBarrier = {'stile', 'turnstile', 'fence', 'wall'};
const _hardSac = {'demanding_mountain_hiking', 'alpine_hiking', 'demanding_alpine_hiking', 'difficult_alpine_hiking'};

double dist(double la1, double lo1, double la2, double lo2) {
  const r = 6371000.0, d = pi / 180;
  final a = pow(sin((la2 - la1) * d / 2), 2) + cos(la1 * d) * cos(la2 * d) * pow(sin((lo2 - lo1) * d / 2), 2);
  return 2 * r * asin(sqrt(a));
}

double bearing(double la1, double lo1, double la2, double lo2) {
  const d = pi / 180;
  final y = sin((lo2 - lo1) * d) * cos(la2 * d);
  final x = cos(la1 * d) * sin(la2 * d) - sin(la1 * d) * cos(la2 * d) * cos((lo2 - lo1) * d);
  return (atan2(y, x) / d + 360) % 360;
}

/// Signed turn from heading a to heading b in degrees, -180..180 (negative = left).
double turn(double a, double b) => (b - a + 540) % 360 - 180;

class Graph {
  final lat = <int, double>{}, lon = <int, double>{};
  final adj = <int, List<Edge>>{};
  final noCar = <int>{}, noBike = <int>{};
  final _ways = <int>{};

  void addOverpass(Map<String, dynamic> json) {
    final els = (json['elements'] as List).cast<Map<String, dynamic>>();
    for (final e in els.where((e) => e['type'] == 'node')) {
      final id = e['id'] as int;
      lat[id] = (e['lat'] as num).toDouble();
      lon[id] = (e['lon'] as num).toDouble();
      final b = (e['tags'] as Map?)?['barrier'];
      if (_noCarBarrier.contains(b)) noCar.add(id);
      if (_noBikeBarrier.contains(b)) noBike.add(id);
    }
    for (final w in els.where((e) => e['type'] == 'way')) {
      if (!_ways.add(w['id'] as int)) continue; // already merged from another download
      final t = (w['tags'] as Map? ?? {}).cast<String, dynamic>();
      final hw = (t['highway'] as String? ?? '').replaceAll('_link', '');
      if (hw.isEmpty || _skipHw.contains(hw) || t['area'] == 'yes') continue;
      if (t['access'] == 'private' || t['access'] == 'no' && t['bicycle'] == null) continue; // private property
      final carMph = _carMph[hw];
      final car = carMph != null;
      final mtb = int.tryParse('${t['mtb:scale'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
      final incline = double.tryParse('${t['incline'] ?? ''}'.replaceAll('%', '')) ?? 0;
      final bike = !_noBikeHw.contains(t['highway']) && mtb < 4 && incline.abs() < 20 && !_hardSac.contains(t['sac_scale']);
      if (!bike && !car) continue;
      final surf = t['surface'] as String?;
      final unpaved = surf != null ? !_paved.contains(surf) : (hw == 'path' || hw == 'track');
      final diff = mtb >= 1 || (hw == 'path' && unpaved) ? 2 : (unpaved ? 1 : 0);
      final limit = _limit(t['maxspeed']) ?? (carMph ?? 0) * mph;
      final bikeOk = t['bicycle'] == 'designated' || t['bicycle'] == 'yes';
      final kind = switch (hw) {
        'cycleway' || 'path' || 'bridleway' => 0,
        'footway' || 'pedestrian' => bikeOk ? 0 : 4,
        'residential' || 'living_street' || 'service' || 'track' || 'road' => 1,
        'tertiary' || 'unclassified' => 2,
        _ => 3,
      };
      final cw = [t['cycleway'], t['cycleway:both'], t['cycleway:left'], t['cycleway:right']];
      final lane = cw.any(_laneTags.contains);
      final ow = t['junction'] == 'roundabout' ? 'yes' : '${t['oneway'] ?? ''}';
      final both = t['oneway:bicycle'] == 'no' || cw.any((c) => '$c'.startsWith('opposite'));
      final fwdOk = ow != '-1' || both, backOk = !{'yes', 'true', '1'}.contains(ow) || both;
      final name = t['name'] as String?;
      final nodes = (w['nodes'] as List).cast<int>().where(lat.containsKey).toList();
      for (var i = 0; i + 1 < nodes.length; i++) {
        final a = nodes[i], b = nodes[i + 1];
        final len = dist(lat[a]!, lon[a]!, lat[b]!, lon[b]!);
        // Cars ignore one-ways, so every edge goes both ways.
        (adj[a] ??= []).add(Edge(b, len, bike, car, limit * 1.5, diff, kind: kind, lane: lane, legal: fwdOk, name: name));
        (adj[b] ??= []).add(Edge(a, len, bike, car, limit * 1.5, diff, kind: kind, lane: lane, legal: backOk, name: name));
      }
    }
  }

  static double? _limit(Object? tag) {
    final m = RegExp(r'(\d+)\s*(mph)?').firstMatch('${tag ?? ''}');
    if (m == null) return null;
    final v = double.parse(m[1]!);
    return m[2] != null ? v * mph : v / 3.6; // OSM default unit is km/h
  }

  bool isBikeNode(int n) => adj[n]?.any((e) => e.bike) ?? false;
  bool isCarNode(int n) => adj[n]?.any((e) => e.car) ?? false;
  int bikeDegree(int n) => adj[n]?.where((e) => e.bike).length ?? 0;

  /// Nearest node passing [ok]. shortcut: linear scan, fine for a county (~1M nodes); add a grid index if it lags.
  int? nearest(double la, double lo, bool Function(int) ok) {
    int? best;
    var bd = double.infinity;
    final k = cos(la * pi / 180);
    for (final n in adj.keys) {
      final dy = lat[n]! - la, dx = (lon[n]! - lo) * k, d2 = dx * dx + dy * dy;
      if (d2 < bd && ok(n)) (bd, best) = (d2, n);
    }
    return best;
  }

  /// Shortest times from [sources]. [cost] returns seconds for an edge, or null if it can't be used.
  Map<int, double> dijkstra(Iterable<int> sources, double? Function(Edge) cost,
      {Set<int> blocked = const {}, double limit = double.infinity, Map<int, int>? prev}) {
    final t = <int, double>{for (final s in sources) s: 0};
    final q = SplayTreeSet<(double, int)>((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2))
      ..addAll(t.keys.map((s) => (0.0, s)));
    while (q.isNotEmpty) {
      final (d, n) = q.first;
      q.remove(q.first);
      if (d > limit) break;
      for (final e in adj[n] ?? const <Edge>[]) {
        if (blocked.contains(e.to)) continue;
        final c = cost(e);
        if (c == null) continue;
        final nd = d + c;
        if (nd < (t[e.to] ?? double.infinity)) {
          if (t[e.to] != null) q.remove((t[e.to]!, e.to));
          t[e.to] = nd;
          prev?[e.to] = n;
          q.add((nd, e.to));
        }
      }
    }
    return t;
  }
}
