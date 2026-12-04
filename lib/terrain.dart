// Optional terrain (shaded relief) under the maps, from the USGS National Map: free, public domain, US only.
// Tiles are saved on the phone, so an area you've seen once also shows terrain with no signal.
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;

const _url = 'https://basemap.nationalmap.gov/arcgis/rest/services/USGSShadedReliefOnly/MapServer/tile';

class Terrain extends ChangeNotifier {
  final Directory dir;
  final _img = <String, ui.Image>{}, _busy = <String>{};
  Terrain(this.dir);

  /// Web-Mercator tile coordinates (fractional) of a point.
  static (double, double) tileXY(double lat, double lon, int z) {
    final n = 1 << z, r = lat * pi / 180;
    return ((lon + 180) / 360 * n, (1 - log(tan(r) + 1 / cos(r)) / pi) / 2 * n);
  }

  /// Lat/lon of a tile's top-left corner.
  static (double, double) tileCorner(int x, int y, int z) {
    final n = 1 << z, m = pi * (1 - 2 * y / n);
    return (atan((exp(m) - exp(-m)) / 2) * 180 / pi, x / n * 360 - 180);
  }

  // Warm sand, with the hillshade's shadows as opacity: slopes show as texture, flat ground stays the map color.
  static const _shadows = ColorFilter.matrix([0, 0, 0, 0, 214, 0, 0, 0, 0, 190, 0, 0, 0, 0, 150, -1 / 3, -1 / 3, -1 / 3, 0, 255]);

  /// Draws the tiles within [radius] m of (la, lo); [xy] maps lat/lon to the canvas. Missing tiles load in the background.
  void paint(Canvas c, double la, double lo, double radius, int z, Offset Function(double, double) xy, double strength) {
    final dLat = radius / 111320, dLon = radius / (111320 * cos(la * pi / 180));
    final (x0, y0) = tileXY(la + dLat, lo - dLon, z);
    final (x1, y1) = tileXY(la - dLat, lo + dLon, z);
    final p = Paint()
      ..colorFilter = _shadows
      ..color = Color.fromRGBO(255, 255, 255, strength)
      ..filterQuality = FilterQuality.medium;
    for (var x = x0.floor(); x <= x1.floor(); x++) {
      for (var y = y0.floor(); y <= y1.floor(); y++) {
        final key = '$z/$y/$x', im = _img[key];
        if (im == null) {
          _load(key);
          continue;
        }
        // Over ~1 km the map's flat projection is linear, so each tile is a rotated, scaled square.
        final (aN, oW) = tileCorner(x, y, z);
        final (aS, oE) = tileCorner(x + 1, y + 1, z);
        final o = xy(aN, oW), u = (xy(aN, oE) - o) / im.width.toDouble(), v = (xy(aS, oW) - o) / im.height.toDouble();
        c.save();
        c.transform(Float64List.fromList([u.dx, u.dy, 0, 0, v.dx, v.dy, 0, 0, 0, 0, 1, 0, o.dx, o.dy, 0, 1]));
        c.drawImage(im, Offset.zero, p);
        c.restore();
      }
    }
  }

  Future<void> _load(String key) async {
    if (!_busy.add(key)) return;
    try {
      final f = File('${dir.path}/$key.jpg');
      Uint8List bytes;
      if (await f.exists()) {
        bytes = await f.readAsBytes();
      } else {
        final r = await http.get(Uri.parse('$_url/$key'), headers: {'User-Agent': 'EscapeRide/0.1 (+https://github.com/zupark/escape-ride)'})
            .timeout(const Duration(seconds: 20));
        if (r.statusCode != 200) throw HttpException('${r.statusCode}'); // outside the US or offline: map stays plain
        bytes = r.bodyBytes;
        await f.parent.create(recursive: true);
        await f.writeAsBytes(bytes);
      }
      _img[key] = (await (await ui.instantiateImageCodec(bytes)).getNextFrame()).image;
      while (_img.length > 120) {
        _img.remove(_img.keys.first)!.dispose(); // oldest first; ~30 MB cap
      }
      notifyListeners();
    } catch (_) {
      Future.delayed(const Duration(seconds: 30), () => _busy.remove(key)); // retry later, not every frame
      return;
    }
    _busy.remove(key);
  }
}
