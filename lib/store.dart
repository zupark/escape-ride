// Saved area, map downloads (Overpass) and learned rider speeds. Everything stays on the phone.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'graph.dart';
import 'ride.dart';
import 'terrain.dart';

// shortcut: shared free servers that are often busy; move to own tile server before others use the app
const _servers = ['https://overpass-api.de/api/interpreter', 'https://overpass.kumi.systems/api/interpreter'];

// US tiles rebuilt weekly by .github/workflows/tiles.yml; format in tools/tiler.py.
const _tiles = 'https://github.com/zupark/escape-ride/releases/download/tiles/';
const _regions = ['us-northeast', 'us-midwest', 'us-south', 'us-west', 'us-pacific'];
const _ua = {'User-Agent': 'EscapeRide/0.1 (+https://github.com/zupark/escape-ride)'};

class Store {
  final Directory dir;
  final g = Graph();
  List<List<num>> areas = []; // [lat, lon, radiusM, fileIndex]
  List<double> speed = [8.94, 8.94, 8.94]; // m/s per difficulty class, starts at 20 mph
  bool apple = false; // look: Night Dash (default) or Apple
  bool terrain = false; // optional shaded-relief layer; off by default because it fetches map images online
  late final relief = Terrain(Directory('${dir.path}/terrain'));
  RideOpts ride = RideOpts(); // trip planner settings
  Store._(this.dir);
  Store.at(this.dir); // tests and previews: a store in a given folder

  static Future<Store> load() async {
    final s = Store._(await getApplicationDocumentsDirectory());
    final f = File('${s.dir.path}/settings.json');
    if (await f.exists()) {
      final j = jsonDecode(await f.readAsString());
      s.areas = (j['areas'] as List).map((a) => (a as List).cast<num>()).toList();
      s.speed = (j['speed'] as List).map((v) => (v as num).toDouble()).toList();
      s.apple = j['look'] == 'apple';
      s.terrain = j['terrain'] == true;
      if (j['ride'] != null) s.ride = RideOpts.fromJson(j['ride']);
      for (final a in s.areas) {
        s.g.addOverpass(jsonDecode(await File('${s.dir.path}/area_${a[3]}.json').readAsString()));
      }
    }
    return s;
  }

  Future<void> save() => File('${dir.path}/settings.json').writeAsString(jsonEncode({'areas': areas, 'speed': speed, 'look': apple ? 'apple' : 'dash', 'terrain': terrain, 'ride': ride.toJson()}));

  /// Download all highways within [radius] m. Only the area is sent: no account, no rider ID.
  Future<void> download(double lat, double lon, double radius) async {
    final q = '[out:json][timeout:180];way["highway"](around:${radius.round()},$lat,$lon);(._;>;);out body qt;';
    String? body;
    try {
      body = await fetchTiles(lat, lon, radius);
    } on Exception {
      body = null; // tiles unreachable or mid-update: Overpass still works
    }
    body ??= await fetchOverpass(q);
    final json = jsonDecode(body) as Map<String, dynamic>;
    final idx = areas.isEmpty ? 0 : areas.map((a) => a[3]).reduce((a, b) => a > b ? a : b) + 1;
    await File('${dir.path}/area_$idx.json').writeAsString(body);
    g.addOverpass(json);
    areas.add([lat, lon, radius, idx]);
    await save();
  }

  static final _meta = <String, Map<String, dynamic>>{}, _index = <String, Map<String, dynamic>>{};

  /// Roads and paths around a point from the prebuilt US tiles, as Overpass-style JSON. Null outside the US.
  static Future<String?> fetchTiles(double lat, double lon, double radius) {
    final dLat = radius / 111320, dLon = radius / (111320 * cos(lat * pi / 180));
    return fetchTileKeys({
      for (var a = ((lat - dLat) / .1).floor(); a <= ((lat + dLat) / .1).floor(); a++)
        for (var b = ((lon - dLon) / .1).floor(); b <= ((lon + dLon) / .1).floor(); b++) '${a}_$b'
    });
  }

  /// The given 0.1° tiles ("lat10_lon10" keys), merged into Overpass-style JSON. Null when no tile exists.
  static Future<String?> fetchTileKeys(Set<String> keys) async {
    final ks = [for (final k in keys) k.split('_').map(int.parse).toList()];
    final la0 = ks.map((k) => k[0]).reduce(min) / 10, la1 = (ks.map((k) => k[0]).reduce(max) + 1) / 10;
    final lo0 = ks.map((k) => k[1]).reduce(min) / 10, lo1 = (ks.map((k) => k[1]).reduce(max) + 1) / 10;
    final nodes = <int, Map<String, dynamic>>{}, ways = <int, Map<String, dynamic>>{};
    var covered = false;
    final c = http.Client();
    try {
      for (final r in _regions) {
        final m = _meta[r] ??= jsonDecode((await c.get(Uri.parse('$_tiles$r.json'), headers: _ua).timeout(const Duration(seconds: 30))).body);
        final bb = (m['bbox'] as List).cast<num>();
        if (la1 < bb[0] || la0 > bb[2] || lo1 < bb[1] || lo0 > bb[3]) continue;
        final parts = (m['parts'] as List).cast<String>(), idxLen = m['indexLength'] as int;
        final idx = _index['$r-${m['version']}'] ??= _unzip(await _range(c, '$_tiles${parts[0]}', 0, idxLen));
        final hits = [for (final k in keys) if (idx[k] != null) (idx[k] as List).cast<int>()];
        covered |= hits.isNotEmpty;
        // Regions share border tiles; ways are complete in both, so de-duplicating by ID merges them.
        for (final t in await Future.wait(hits.map((e) => _range(c, '$_tiles${parts[e[0]]}', e[1] + (e[0] == 0 ? idxLen : 0), e[2])))) {
          _decode(_unzip(t), nodes, ways);
        }
      }
    } finally {
      c.close();
    }
    return covered ? jsonEncode({'elements': [...nodes.values, ...ways.values]}) : null;
  }

  /// True when (lat, lon) is well inside the saved map.
  bool covers(double lat, double lon) => areas.any((a) => dist(lat, lon, a[0].toDouble(), a[1].toDouble()) < a[2] - 1000);

  Graph? _trip;
  String? _tripKey;

  /// Map for a trip: the saved area when both ends are in it (works offline), otherwise a corridor download.
  Future<Graph> tripGraph(double la1, double lo1, double la2, double lo2) async {
    if (covers(la1, lo1) && covers(la2, lo2)) return g;
    final key = [la1, lo1, la2, lo2].map((v) => v.toStringAsFixed(2)).join(',');
    if (key == _tripKey) return _trip!;
    final buffer = (dist(la1, lo1, la2, lo2) * 0.2).clamp(3000.0, 8000.0); // room for detours
    String? body;
    try {
      body = await fetchTileKeys(corridorTiles(la1, lo1, la2, lo2, buffer));
    } on Exception {
      body = null;
    }
    body ??= await fetchOverpass(
        '[out:json][timeout:180];way["highway"](around:${buffer.round()},$la1,$lo1,$la2,$lo2);(._;>;);out body qt;');
    _trip = Graph()..addOverpass(jsonDecode(body));
    _tripKey = key;
    return _trip!;
  }

  /// Address / place search (OpenStreetMap Nominatim). Sends only the typed text and a rough area to prefer.
  static Future<List<(String, double, double)>> search(String q, double la, double lo) async {
    final u = Uri.https('nominatim.openstreetmap.org', '/search', {
      'q': q, 'format': 'jsonv2', 'limit': '6', 'countrycodes': 'us',
      'viewbox': '${(lo - .5).toStringAsFixed(2)},${(la + .5).toStringAsFixed(2)},${(lo + .5).toStringAsFixed(2)},${(la - .5).toStringAsFixed(2)}',
    });
    final r = await http.get(u, headers: _ua).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw HttpException('Search said ${r.statusCode}');
    return [
      for (final p in jsonDecode(r.body) as List)
        (p['display_name'] as String, double.parse(p['lat']), double.parse(p['lon']))
    ];
  }

  static Map<String, dynamic> _unzip(List<int> b) => jsonDecode(utf8.decode(gzip.decode(b)));

  /// Byte range of a release file. GitHub redirects to a signed URL; follow it by hand so Range survives.
  static Future<List<int>> _range(http.Client c, String url, int start, int len) async {
    for (var hop = 0; hop < 5; hop++) {
      final req = http.Request('GET', Uri.parse(url))
        ..followRedirects = false
        ..headers.addAll({..._ua, 'Range': 'bytes=$start-${start + len - 1}'});
      final r = await http.Response.fromStream(await c.send(req)).timeout(const Duration(seconds: 60));
      if (r.statusCode == 206 && r.bodyBytes.length == len) return r.bodyBytes;
      final to = r.headers['location'];
      if (r.statusCode ~/ 100 != 3 || to == null) throw HttpException('tile server said ${r.statusCode}');
      url = Uri.parse(url).resolve(to).toString();
    }
    throw const HttpException('too many redirects');
  }

  /// Tile record [wayId, tags, nodeIdDeltas, latDeltas, lonDeltas (micro-degrees), [[nodeIndex, barrier]]].
  static void _decode(Map<String, dynamic> t, Map<int, Map<String, dynamic>> nodes, Map<int, Map<String, dynamic>> ways) {
    for (final w in t['w'] as List) {
      if (ways.containsKey(w[0])) continue;
      final bars = {for (final b in w[5] as List) b[0] as int: b[1]};
      final ids = <int>[];
      var id = 0, la = 0, lo = 0;
      for (var i = 0; i < (w[2] as List).length; i++) {
        id += w[2][i] as int;
        la += w[3][i] as int;
        lo += w[4][i] as int;
        ids.add(id);
        nodes[id] ??= {'type': 'node', 'id': id, 'lat': la / 1e6, 'lon': lo / 1e6, if (bars[i] != null) 'tags': {'barrier': bars[i]}};
      }
      ways[w[0] as int] = {'type': 'way', 'id': w[0], 'nodes': ids, 'tags': w[1]};
    }
  }

  /// Busy servers answer 502/504/429, or 200 with an error "remark" and no data: retry, alternating servers.
  static Future<String> fetchOverpass(String q) async {
    Object? last;
    for (var attempt = 0; attempt < 6; attempt++) {
      if (attempt > 0) await Future.delayed(Duration(seconds: 3 * attempt));
      try {
        // Overpass answers 406 to generic clients (Dart's default User-Agent): name the app.
        final r = await http.post(Uri.parse(_servers[attempt % _servers.length]), body: {'data': q}, headers: {
          'User-Agent': 'EscapeRide/0.1 (+https://github.com/zupark/escape-ride)',
          'Referer': 'https://github.com/zupark/escape-ride',
          'Accept': '*/*',
        }).timeout(const Duration(minutes: 4));
        if (r.statusCode == 200 && r.body.contains('"elements"') && !r.body.contains('"remark"')) return r.body;
        last = 'map server said ${r.statusCode}';
      } on Exception catch (e) {
        last = e;
      }
    }
    throw HttpException('Map servers are busy ($last). Try again in a minute, or pick a smaller radius.');
  }

  /// Start over with a new home area.
  Future<void> reset() async {
    for (final a in areas) {
      await File('${dir.path}/area_${a[3]}.json').delete().catchError((_) => File(''));
    }
    areas = [];
    await save();
  }

  /// True when the rider is within 2 km of the edge of everything downloaded.
  bool nearEdge(double lat, double lon) =>
      areas.every((a) => dist(a[0].toDouble(), a[1].toDouble(), lat, lon) > a[2] - 2000);
}
