import 'package:flutter_test/flutter_test.dart';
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
}
