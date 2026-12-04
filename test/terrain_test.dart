import 'package:flutter_test/flutter_test.dart';
import 'package:escape_ride/terrain.dart';

void main() {
  test('terrain tile math: a point lies inside the tile it maps to', () {
    const la = 35.6, lo = -82.55;
    final (x, y) = Terrain.tileXY(la, lo, 15);
    final (aN, oW) = Terrain.tileCorner(x.floor(), y.floor(), 15);
    final (aS, oE) = Terrain.tileCorner(x.floor() + 1, y.floor() + 1, 15);
    expect(la < aN && la > aS && lo > oW && lo < oE, isTrue);
    expect(aN - aS, closeTo(0.0089, 0.0005)); // ~1 km tiles at zoom 15
  });
}
