import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:escape_ride/graph.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:escape_ride/store.dart';

void main() {
  test('busy map server: retries on the backup server and skips error "remarks"', () async {
    final hosts = <String>[];
    final replies = [
      http.Response('Bad Gateway', 502),
      http.Response('{"elements":[],"remark":"runtime error: timed out"}', 200),
      http.Response('{"version":0.6,"elements":[{"type":"node","id":1,"lat":1,"lon":1}]}', 200),
    ];
    final body = await http.runWithClient(() => Store.fetchOverpass('q'), () => MockClient((req) async {
          hosts.add(req.url.host);
          expect(req.headers['User-Agent'], startsWith('EscapeRide/'));
          return replies[hosts.length - 1];
        }));
    expect(body, contains('"id":1'));
    expect(hosts, ['overpass-api.de', 'overpass.kumi.systems', 'overpass-api.de']);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('US tiles: follows the release redirect, range-reads the tile written by tools/tiler.py', () async {
    final meta = jsonDecode(File('test/fixtures/us-test.json').readAsStringSync());
    final bin = File('test/fixtures/us-test-000000.0.bin').readAsBytesSync();
    final ranges = <String>[];
    final client = MockClient((req) async {
      final u = req.url.toString();
      if (u.endsWith('us-south.json')) return http.Response(jsonEncode(meta), 200);
      if (u.endsWith('.json')) return http.Response('{"bbox":[0,0,0,0],"parts":[],"indexLength":0,"version":"x"}', 200);
      if (req.url.host == 'github.com') return http.Response('', 302, headers: {'location': 'https://signed.example/blob?sig=1'});
      final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(req.headers['Range'] ?? '')!;
      ranges.add(m[0]!);
      return http.Response.bytes(bin.sublist(int.parse(m[1]!), int.parse(m[2]!) + 1), 206);
    });
    final body = (await http.runWithClient(() => Store.fetchTiles(35.955, -79.055, 1000), () => client))!;
    final els = (jsonDecode(body)['elements'] as List).cast<Map>();
    expect(els.where((e) => e['type'] == 'way').map((e) => e['id']).toSet(), {10, 11}); // non-road way 12 dropped
    final n2 = els.firstWhere((e) => e['id'] == 2);
    expect([n2['lat'], n2['lon'], n2['tags']], [35.96, -79.06, {'barrier': 'bollard'}]);
    expect(ranges.first, 'bytes=0-${meta['indexLength'] - 1}');
    final g = Graph()..addOverpass(jsonDecode(body));
    expect(g.adj, isNotEmpty);
    expect(await http.runWithClient(() => Store.fetchTiles(48.85, 2.35, 1000), () => client), isNull); // Paris: not covered
  });
}
