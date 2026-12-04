// Saved area, map downloads (Overpass) and learned rider speeds. Everything stays on the phone.
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'graph.dart';

const _overpass = 'https://overpass-api.de/api/interpreter'; // shortcut: shared free server; move to own tile server before others use the app

class Store {
  final Directory dir;
  final g = Graph();
  List<List<num>> areas = []; // [lat, lon, radiusM, fileIndex]
  List<double> speed = [8.94, 8.94, 8.94]; // m/s per difficulty class, starts at 20 mph
  bool apple = false; // look: Night Dash (default) or Apple
  Store._(this.dir);

  static Future<Store> load() async {
    final s = Store._(await getApplicationDocumentsDirectory());
    final f = File('${s.dir.path}/settings.json');
    if (await f.exists()) {
      final j = jsonDecode(await f.readAsString());
      s.areas = (j['areas'] as List).map((a) => (a as List).cast<num>()).toList();
      s.speed = (j['speed'] as List).map((v) => (v as num).toDouble()).toList();
      s.apple = j['look'] == 'apple';
      for (final a in s.areas) {
        s.g.addOverpass(jsonDecode(await File('${s.dir.path}/area_${a[3]}.json').readAsString()));
      }
    }
    return s;
  }

  Future<void> save() => File('${dir.path}/settings.json').writeAsString(jsonEncode({'areas': areas, 'speed': speed, 'look': apple ? 'apple' : 'dash'}));

  /// Download all highways within [radius] m. Only the area is sent: no account, no rider ID.
  Future<void> download(double lat, double lon, double radius) async {
    final q = '[out:json][timeout:180];way["highway"](around:${radius.round()},$lat,$lon);(._;>;);out body qt;';
    // Overpass answers 406 to generic clients (Dart's default User-Agent): name the app.
    final r = await http.post(Uri.parse(_overpass), body: {'data': q}, headers: {
      'User-Agent': 'EscapeRide/0.1 (+https://github.com/zupark/escape-ride)',
      'Referer': 'https://github.com/zupark/escape-ride',
      'Accept': '*/*',
    });
    if (r.statusCode != 200) throw HttpException('Map server said ${r.statusCode}');
    final json = jsonDecode(r.body) as Map<String, dynamic>;
    final idx = areas.isEmpty ? 0 : areas.map((a) => a[3]).reduce((a, b) => a > b ? a : b) + 1;
    await File('${dir.path}/area_$idx.json').writeAsString(r.body);
    g.addOverpass(json);
    areas.add([lat, lon, radius, idx]);
    await save();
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
