// The two visual looks: Night Dash (default, motorcycle-dash HUD) and Apple (iOS / Apple Maps style).
// Screens in main.dart hold the logic and call these to draw.
import 'dart:math';
import 'package:material_ui/material_ui.dart';
import 'graph.dart';
import 'router.dart';
import 'terrain.dart';

// ---------- palettes ----------
const aBlue = Color(0xFF0A84FF), aGreen = Color(0xFF30D158), aRed = Color(0xFFFF453A), aOrange = Color(0xFFFF9F0A);
const aCell = Color(0xFF1C1C1E), aSep = Color(0xFF38383A), aGray = Color(0xFF8E8E93), aMap = Color(0xFF1A1C20);
const dBg = Color(0xFF07080A), dAmber = Color(0xFFFFB300), dRed = Color(0xFFFF3B30), dGreen = Color(0xFF39FF88), dDim = Color(0xFF5C5F66);

TextStyle sf(double s, [FontWeight w = FontWeight.w400, Color c = Colors.white]) =>
    TextStyle(fontFamily: 'Inter', fontSize: s, fontWeight: w, color: c, letterSpacing: s > 20 ? -0.6 : -0.2);
TextStyle mono(double s, [FontWeight w = FontWeight.w700, Color c = Colors.white]) =>
    TextStyle(fontFamily: 'JetBrainsMono', fontSize: s, fontWeight: w, color: c, letterSpacing: s < 16 ? 2 : 0);

String mmss(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
String gapText(double? g) => g == null ? '–' : g.isInfinite ? '∞' : g < 0 ? 'CLOSE' : mmss(Duration(seconds: g.round()));
Color gapColor(bool apple, double? g) =>
    g == null ? Colors.white : g < 0 ? (apple ? aRed : dRed) : g >= clearGap ? (apple ? aGreen : dGreen) : (apple ? Colors.white : dAmber);

IconData turnIcon(String word) => switch (word) {
      'Left' => Icons.turn_left_rounded,
      'Right' => Icons.turn_right_rounded,
      'Sharp left' => Icons.turn_sharp_left_rounded,
      'Sharp right' => Icons.turn_sharp_right_rounded,
      'U-turn' => Icons.u_turn_left_rounded,
      _ => Icons.straight_rounded,
    };

// ---------- escape map: heading-up, rider fixed low on screen ----------
typedef Line = (double, double, double, double, bool); // lat1, lon1, lat2, lon2, car can use it

class EscapeMap extends CustomPainter {
  final List<Line> lines;
  final List<(double, double)> route;
  final double la, lo, heading;
  final bool apple;
  final Terrain? relief; // null = terrain off
  EscapeMap(this.lines, this.route, this.la, this.lo, this.heading, this.apple, [this.relief]) : super(repaint: relief);

  static const scale = 0.5; // px per meter: ~1 km of map on screen

  @override
  void paint(Canvas c, Size s) {
    c.drawRect(Offset.zero & s, Paint()..color = apple ? aMap : dBg);
    final me = Offset(s.width / 2, s.height * 0.72);
    final k = 111320 * cos(la * pi / 180), h = heading * pi / 180, ch = cos(h), sh = sin(h);
    Offset xy(double a, double b) {
      final dx = (b - lo) * k, dy = (a - la) * 111320;
      return me + Offset(dx * ch - dy * sh, -(dx * sh + dy * ch)) * scale;
    }

    relief?.paint(c, la, lo, me.distance / scale + 100, 15, xy, 0.55);
    if (!apple && relief == null) {
      final gp = Paint()..color = const Color(0xFF0E1013);
      for (var x = 0.0; x < s.width; x += 24) {
        c.drawLine(Offset(x, 0), Offset(x, s.height), gp);
      }
      for (var y = 0.0; y < s.height; y += 24) {
        c.drawLine(Offset(0, y), Offset(s.width, y), gp);
      }
    }
    Paint st(Color col, double w) =>
        Paint()..color = col..style = PaintingStyle.stroke..strokeWidth = w..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round;
    final roads = Path(), paths = Path();
    for (final (a1, o1, a2, o2, car) in lines) {
      final (p, q) = (xy(a1, o1), xy(a2, o2));
      (car ? roads : paths)..moveTo(p.dx, p.dy)..lineTo(q.dx, q.dy);
    }
    c.drawPath(roads, st(apple ? const Color(0xFF34373D) : const Color(0xFF24272D), 7));
    c.drawPath(paths, st(apple ? const Color(0xFF2E7D4F) : const Color(0xFF1F6B42), 3.5));
    if (route.isNotEmpty) {
      final r = Path()..moveTo(me.dx, me.dy);
      for (final (a, b) in route) {
        final p = xy(a, b);
        r.lineTo(p.dx, p.dy);
      }
      final col = apple ? aBlue : dAmber;
      if (!apple) c.drawPath(r, st(col.withValues(alpha: 0.35), 16)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
      c.drawPath(r, st(col, 7));
    }
    // Rider: arrow pointing up (the way you're riding).
    final arrow = Path()..moveTo(me.dx, me.dy - 16)..lineTo(me.dx + 12, me.dy + 12)..lineTo(me.dx, me.dy + 5)..lineTo(me.dx - 12, me.dy + 12)..close();
    c.drawPath(arrow, st(Colors.white, 6));
    c.drawPath(arrow, Paint()..color = apple ? aBlue : dAmber);
  }

  @override
  bool shouldRepaint(_) => true;
}

// ---------- shared bits ----------
Widget glass({required Widget child, EdgeInsets pad = const EdgeInsets.all(18)}) => Container(
      padding: pad,
      decoration: BoxDecoration(
        color: const Color(0xEE1C1C1E), borderRadius: BorderRadius.circular(26),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: child,
    );

Widget dashFrame({required Widget child, Color? border}) => Container(
      decoration: BoxDecoration(border: Border.all(color: border ?? dDim.withValues(alpha: 0.6)), borderRadius: BorderRadius.circular(6)),
      child: child,
    );

Widget banners(bool apple, List<(String, Color)> list) => Column(
      children: [
        for (final (t, c) in list)
          apple
              ? Container(
                  margin: const EdgeInsets.only(top: 8), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(20)),
                  child: Text(t, style: sf(15, FontWeight.w600)))
              : Container(
                  width: double.infinity, margin: const EdgeInsets.fromLTRB(18, 8, 18, 0), padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(border: Border(left: BorderSide(color: c, width: 4)), color: c.withValues(alpha: 0.15)),
                  child: Text(t.toUpperCase(), style: mono(13, FontWeight.w800, c))),
      ],
    );

Widget dashTop(String right, {bool gpsOk = true}) => Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
      child: Row(children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: gpsOk ? dGreen : Colors.orange, shape: BoxShape.circle)),
        Text('  GPS', style: mono(12, FontWeight.w700, gpsOk ? dGreen : Colors.orange)),
        const Spacer(),
        Text(right, style: mono(12, FontWeight.w700, dDim)),
      ]),
    );

class GridPaint extends CustomPainter {
  @override
  void paint(Canvas c, Size s) {
    final p = Paint()..color = const Color(0xFF0E1013);
    for (var x = 0.0; x < s.width; x += 24) {
      c.drawLine(Offset(x, 0), Offset(x, s.height), p);
    }
    for (var y = 0.0; y < s.height; y += 24) {
      c.drawLine(Offset(0, y), Offset(s.width, y), p);
    }
  }

  @override
  bool shouldRepaint(_) => false;
}

class Gauge extends CustomPainter {
  final double frac;
  Gauge(this.frac);
  @override
  void paint(Canvas c, Size s) {
    final r = Rect.fromCircle(center: s.center(Offset.zero), radius: min(s.width, s.height) / 2 - 8);
    const a0 = pi * 0.75, sweep = pi * 1.5;
    Paint p(Color col, double w) => Paint()..color = col..style = PaintingStyle.stroke..strokeWidth = w;
    c.drawArc(r, a0, sweep, false, p(const Color(0xFF1C1E22), 10));
    for (var i = 0; i <= 20; i++) {
      final a = a0 + sweep * i / 20, d = Offset(cos(a), sin(a));
      c.drawLine(r.center + d * (r.width / 2 - (i % 4 == 0 ? 20 : 15)), r.center + d * (r.width / 2 - 10), p(dDim, i % 4 == 0 ? 2.5 : 1.2));
    }
    c.drawArc(r, a0, sweep * frac.clamp(0, 1), false, p(frac >= 1 ? dGreen : dAmber, 10)..maskFilter = const MaskFilter.blur(BlurStyle.solid, 4));
    c.drawArc(r, a0 + sweep - 0.04, 0.04, false, p(dGreen, 10));
  }

  @override
  bool shouldRepaint(_) => true;
}

// ---------- Home ----------
Widget homeView(bool apple,
    {required VoidCallback onEscape, required VoidCallback onExits, required VoidCallback onArea, required VoidCallback onLook,
    required VoidCallback onPlan,
    required VoidCallback onSim, required bool sim, required String area, required bool terrain, required VoidCallback onTerrain}) {
  if (apple) {
    Widget icon(IconData i, Color c) => Container(
        width: 30, height: 30, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(7)),
        child: Icon(i, color: Colors.white, size: 19));
    Widget row(IconData i, Color c, String t, Widget trailing, VoidCallback tap, {bool last = false}) => GestureDetector(
          onTap: tap, behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.only(left: 16),
            child: Row(children: [
              icon(i, c),
              const SizedBox(width: 14),
              Expanded(
                child: Container(
                  height: 52, padding: const EdgeInsets.only(right: 16),
                  decoration: BoxDecoration(border: last ? null : const Border(bottom: BorderSide(color: aSep, width: 0.5))),
                  child: Row(children: [Expanded(child: Text(t, style: sf(17))), trailing]),
                ),
              ),
            ]),
          ),
        );
    Widget chev([String? v]) => Row(children: [
          if (v != null) Text(v, style: sf(17, FontWeight.w400, aGray)),
          const SizedBox(width: 6),
          const Icon(Icons.chevron_right_rounded, color: Color(0xFF5A5A5E), size: 24),
        ]);
    Widget toggle(bool on) => Container(
          width: 51, height: 31, padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(color: on ? aGreen : const Color(0xFF39393D), borderRadius: BorderRadius.circular(16)),
          alignment: on ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(width: 27, height: 27, decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle)),
        );
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 12),
            Text('Escape Ride', style: sf(34, FontWeight.w700)),
            Text('Map saved · $area', style: sf(15, FontWeight.w400, aGray)),
            Expanded(
              child: Center(
                child: GestureDetector(
                  onTap: onEscape,
                  child: Container(
                    width: 250, height: 250,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const RadialGradient(colors: [Color(0xFFFF5A4E), Color(0xFFE0281E)], center: Alignment(-0.3, -0.4)),
                      boxShadow: [BoxShadow(color: aRed.withValues(alpha: 0.45), blurRadius: 60, spreadRadius: 6)],
                    ),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      const Icon(Icons.bolt_rounded, color: Colors.white, size: 54),
                      Text('Escape', style: sf(36, FontWeight.w700)),
                      Text(sim ? 'Simulation' : 'Tap to start', style: sf(15, FontWeight.w500, Colors.white70)),
                    ]),
                  ),
                ),
              ),
            ),
            Container(
              decoration: BoxDecoration(color: aCell, borderRadius: BorderRadius.circular(12)),
              child: Column(children: [
                row(Icons.directions_bike_rounded, aBlue, 'Plan a ride', chev(), onPlan),
                row(Icons.alt_route_rounded, aGreen, 'Know your exits', chev(), onExits),
                row(Icons.play_circle_fill_rounded, const Color(0xFFBF5AF2), 'Simulate ride', toggle(sim), onSim),
                row(Icons.terrain_rounded, const Color(0xFFA2845E), 'Terrain', toggle(terrain), onTerrain),
                row(Icons.palette_rounded, aOrange, 'Look', chev('Apple'), onLook),
                row(Icons.map_rounded, aBlue, 'Change area', chev(area), onArea, last: true),
              ]),
            ),
            const SizedBox(height: 24),
          ]),
        ),
      ),
    );
  }
  Widget btn(String t, Color c, VoidCallback tap) => Expanded(
        child: GestureDetector(
          onTap: tap,
          child: dashFrame(child: Padding(padding: const EdgeInsets.all(16), child: Text(t, textAlign: TextAlign.center, style: mono(14, FontWeight.w800, c)))),
        ),
      );
  return Scaffold(
    backgroundColor: dBg,
    body: Stack(children: [
      Positioned.fill(child: CustomPaint(painter: GridPaint())),
      SafeArea(
        child: Column(children: [
          dashTop('MAP ${area.toUpperCase()}'),
          const SizedBox(height: 24),
          Text('ESCAPE//RIDE', style: mono(14, FontWeight.w800, dAmber)),
          const Spacer(),
          GestureDetector(
            onTap: onEscape,
            child: Container(
              width: 270, height: 270,
              decoration: BoxDecoration(
                color: const Color(0xFF1A0605), borderRadius: BorderRadius.circular(44),
                border: Border.all(color: dRed, width: 5),
                boxShadow: [BoxShadow(color: dRed.withValues(alpha: 0.5), blurRadius: 50)],
              ),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text('ESCAPE', style: mono(46, FontWeight.w800, dRed)),
                const SizedBox(height: 8),
                Text(sim ? 'SIMULATION' : 'ONE TAP', style: mono(13, FontWeight.w700, dRed.withValues(alpha: 0.7))),
              ]),
            ),
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Column(children: [
              Row(children: [btn('EXITS MAP', dAmber, onExits), const SizedBox(width: 12), btn(sim ? 'SIM  ON' : 'SIM  OFF', sim ? dGreen : dDim, onSim)]),
              const SizedBox(height: 12),
              Row(children: [btn('LOOK: DASH', dDim, onLook), const SizedBox(width: 12), btn(terrain ? 'TERRAIN ON' : 'TERRAIN OFF', terrain ? dGreen : dDim, onTerrain)]),
              const SizedBox(height: 12),
              Row(children: [btn('PLAN RIDE', dAmber, onPlan), const SizedBox(width: 12), btn('NEW AREA', dDim, onArea)]),
            ]),
          ),
          const SizedBox(height: 20),
        ]),
      ),
    ]),
  );
}

// ---------- Escape ----------
Widget escapeView(bool apple,
    {required Widget map, required Cue? cue, required double? gap, required double miles, required Duration time,
    required List<(String, Color)> alerts, required bool gpsOk, required VoidCallback onEnd,
    List<(String, String, Color?)>? stats, double? gauge, String follow = 'Follow the blue line'}) {
  // Escape shows car gap / miles / time; trip navigation passes its own [stats] (first one goes in the gauge) and [gauge] 0..1.
  final gt = gapText(gap), gc = gapColor(apple, gap);
  final street = cue?.onto;
  if (apple) {
    Widget stat(String v, String l, [Color c = Colors.white]) =>
        Column(children: [Text(v, style: sf(28, FontWeight.w700, c)), Text(l, style: sf(13, FontWeight.w500, aGray))]);
    final turning = cue?.turnNode != null;
    return Scaffold(
      body: Stack(children: [
        Positioned.fill(child: map),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Column(children: [
              glass(
                child: Row(children: [
                  Icon(turnIcon(cue?.word ?? ''), color: Colors.white, size: 72),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(cue == null ? 'Routing…' : cue.meters != null ? '${cue.meters} m' : turning ? 'Now' : cue.word,
                          style: sf(40, FontWeight.w700)),
                      Text(cue == null ? 'Routing…' : turning ? (street != null ? '${cue.word} onto $street' : cue.word) : follow,
                          maxLines: 2, overflow: TextOverflow.ellipsis, style: sf(19, FontWeight.w500, const Color(0xFFD1D1D6))),
                    ]),
                  ),
                ]),
              ),
              banners(true, alerts),
              const Spacer(),
              glass(
                child: Column(children: [
                  Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                    for (final (v, l, c) in stats ?? [(gt, 'car gap', gc), (miles.toStringAsFixed(2), 'miles', null), (mmss(time), 'time', null)])
                      stat(v, l, c ?? Colors.white),
                  ]),
                  const SizedBox(height: 16),
                  GestureDetector(
                    onTap: onEnd,
                    child: Container(
                      height: 54, alignment: Alignment.center,
                      decoration: BoxDecoration(color: aRed, borderRadius: BorderRadius.circular(27)),
                      child: Text('End Ride', style: sf(19, FontWeight.w600)),
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 6),
            ]),
          ),
        ),
      ]),
    );
  }
  Widget stat(String l, String v) => Expanded(
        child: dashFrame(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(children: [Text(l, style: mono(11, FontWeight.w700, dDim)), Text(v, style: mono(24))]),
          ),
        ),
      );
  return Scaffold(
    backgroundColor: dBg,
    body: SafeArea(
      child: Column(children: [
        dashTop('T+${mmss(time)}', gpsOk: gpsOk),
        banners(false, alerts),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 10),
          child: Row(children: [
            SizedBox(
              width: 140, height: 130,
              child: Stack(alignment: Alignment.center, children: [
                Positioned.fill(child: CustomPaint(painter: Gauge(gauge ?? (gap == null || gap < 0 ? 0 : gap / clearGap)))),
                Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  if (stats != null) ...[
                    Text(stats[0].$1, style: mono(stats[0].$1.length > 4 ? 24 : 32, FontWeight.w800, stats[0].$3 ?? Colors.white)),
                    Text(stats[0].$2.toUpperCase(), style: mono(10, FontWeight.w700, dDim)),
                  ] else ...[
                    Text(gt, style: mono(gt.length > 4 ? 24 : 32, FontWeight.w800, gc)),
                    Text(gap != null && gap >= clearGap ? 'CLEAR' : 'GAP', style: mono(10, FontWeight.w700, gap != null && gap >= clearGap ? dGreen : dDim)),
                  ],
                ]),
              ]),
            ),
            const Spacer(),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Icon(turnIcon(cue?.word ?? ''), size: 84, color: Colors.white),
              Text((cue?.word ?? 'ROUTING').toUpperCase(), style: mono(cue == null || cue.word.length > 6 ? 24 : 34, FontWeight.w800)),
              Text(cue == null ? '' : cue.meters != null ? 'IN ${cue.meters} M' : cue.turnNode != null ? 'NOW' : 'FOLLOW LINE',
                  style: mono(20, FontWeight.w700, dAmber)),
              if (street != null && cue?.turnNode != null)
                SizedBox(width: 190, child: Text(street.toUpperCase(), textAlign: TextAlign.end, maxLines: 2, overflow: TextOverflow.ellipsis, style: mono(13, FontWeight.w700, dDim))),
            ]),
          ]),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: dashFrame(child: ClipRRect(borderRadius: BorderRadius.circular(6), child: SizedBox.expand(child: map))),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
          child: Row(children: [
            if (stats != null) ...[stat(stats[1].$2.toUpperCase(), stats[1].$1.toUpperCase()), const SizedBox(width: 12), stat(stats[2].$2.toUpperCase(), stats[2].$1.toUpperCase())]
            else ...[stat('DIST', '${miles.toStringAsFixed(2)} MI'), const SizedBox(width: 12), stat('TIME', mmss(time))],
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
          child: GestureDetector(
            onTap: onEnd,
            child: Container(
              height: 58, alignment: Alignment.center,
              decoration: BoxDecoration(border: Border.all(color: dRed, width: 2), borderRadius: BorderRadius.circular(6)),
              child: Text('END RIDE', style: mono(18, FontWeight.w800, dRed)),
            ),
          ),
        ),
      ]),
    ),
  );
}

// ---------- Ride ended ----------
Widget endedView(bool apple, double miles, Duration time, VoidCallback onHome) {
  if (apple) {
    Widget row(IconData i, Color c, String t, String v, {bool last = false}) => Padding(
          padding: const EdgeInsets.only(left: 16),
          child: Row(children: [
            Container(width: 30, height: 30, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(7)), child: Icon(i, color: Colors.white, size: 19)),
            const SizedBox(width: 14),
            Expanded(
              child: Container(
                height: 52, padding: const EdgeInsets.only(right: 16),
                decoration: BoxDecoration(border: last ? null : const Border(bottom: BorderSide(color: aSep, width: 0.5))),
                child: Row(children: [Expanded(child: Text(t, style: sf(17))), Text(v, style: sf(17, FontWeight.w400, aGray))]),
              ),
            ),
          ]),
        );
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(children: [
            const Spacer(),
            const Icon(Icons.check_circle_rounded, color: aGreen, size: 96),
            const SizedBox(height: 14),
            Text('Ride Ended', style: sf(30, FontWeight.w700)),
            const SizedBox(height: 28),
            Container(
              decoration: BoxDecoration(color: aCell, borderRadius: BorderRadius.circular(12)),
              child: Column(children: [
                row(Icons.straighten_rounded, aBlue, 'Distance', '${miles.toStringAsFixed(2)} mi'),
                row(Icons.timer_rounded, aOrange, 'Time', mmss(time), last: true),
              ]),
            ),
            const Spacer(),
            GestureDetector(
              onTap: onHome,
              child: Container(
                height: 54, alignment: Alignment.center,
                decoration: BoxDecoration(color: aBlue, borderRadius: BorderRadius.circular(14)),
                child: Text('Done', style: sf(17, FontWeight.w600)),
              ),
            ),
            const SizedBox(height: 16),
          ]),
        ),
      ),
    );
  }
  return Scaffold(
    backgroundColor: dBg,
    body: SafeArea(
      child: Column(children: [
        dashTop('RIDE LOG'),
        const Spacer(),
        Text('RIDE ENDED', style: mono(16, FontWeight.w800, dGreen)),
        const SizedBox(height: 26),
        Text(miles.toStringAsFixed(2), style: mono(84, FontWeight.w800)),
        Text('MILES', style: mono(13, FontWeight.w700, dDim)),
        const SizedBox(height: 26),
        Text(mmss(time), style: mono(84, FontWeight.w800)),
        Text('TIME', style: mono(13, FontWeight.w700, dDim)),
        const Spacer(),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
          child: GestureDetector(
            onTap: onHome,
            child: Container(
              height: 58, alignment: Alignment.center,
              decoration: BoxDecoration(color: dAmber, borderRadius: BorderRadius.circular(6)),
              child: Text('HOME', style: mono(18, FontWeight.w800, Colors.black)),
            ),
          ),
        ),
      ]),
    ),
  );
}

// ---------- Know your exits ----------
class ExitsMap extends CustomPainter {
  static const px = 2000.0, span = 10000.0; // 10 km across
  final bool apple;
  final double cla, clo;
  final Terrain? relief;
  final roads = Path(), dots = Path(), paths = List.generate(5, (_) => Path());

  ExitsMap(Graph g, Map<int, double> foot, this.cla, this.clo, this.apple, [this.relief]) : super(repaint: relief) {
    const s = px / span;
    final k = 111320 * cos(cla * pi / 180);
    Offset xy(int n) => Offset((g.lon[n]! - clo) * k * s + px / 2, px / 2 - (g.lat[n]! - cla) * 111320 * s);
    bool inView(Offset o) => o.dx >= 0 && o.dx <= px && o.dy >= 0 && o.dy <= px;
    for (final a in g.adj.keys) {
      final pa = xy(a);
      if (!inView(pa)) continue; // shortcut: only draws 10 km around you; scroll-to-load if people want more
      for (final e in g.adj[a]!) {
        if (e.to < a) continue; // each edge once
        final pb = xy(e.to);
        if (e.car) {
          roads..moveTo(pa.dx, pa.dy)..lineTo(pb.dx, pb.dy);
        } else {
          final v = min(foot[a] ?? 999, foot[e.to] ?? 999);
          paths[(v / 30).clamp(0, 4).floor()]..moveTo(pa.dx, pa.dy)..lineTo(pb.dx, pb.dy);
        }
      }
      if (g.bikeDegree(a) >= 3 && g.adj[a]!.any((e) => !e.car)) dots.addOval(Rect.fromCircle(center: pa, radius: 2));
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = apple ? aMap : dBg);
    const sc = px / span;
    final k = 111320 * cos(cla * pi / 180);
    relief?.paint(canvas, cla, clo, span * 0.72, 13, (a, b) => Offset((b - clo) * k * sc + px / 2, px / 2 - (a - cla) * 111320 * sc),
        0.55);
    canvas.drawPath(roads, Paint()..color = apple ? const Color(0xFF34373D) : const Color(0xFF24272D)..style = PaintingStyle.stroke..strokeWidth = 1.2);
    final near = apple ? aOrange : dAmber, far = apple ? aGreen : dGreen;
    for (var i = 0; i < 5; i++) {
      canvas.drawPath(paths[i], Paint()..color = Color.lerp(near, far, i / 4)!..style = PaintingStyle.stroke..strokeWidth = 2);
    }
    canvas.drawPath(dots, Paint()..color = Colors.white);
    canvas.drawCircle(const Offset(px / 2, px / 2), 7, Paint()..color = apple ? aBlue : dAmber);
  }

  @override
  bool shouldRepaint(_) => false;
}

Widget exitsView(bool apple, ExitsMap? painter, VoidCallback onBack) {
  final map = painter == null
      ? Center(child: Text(apple ? 'Working out car-free paths…' : 'COMPUTING EXITS…', style: apple ? sf(17, FontWeight.w400, aGray) : mono(14, FontWeight.w700, dDim)))
      : LayoutBuilder(
          builder: (_, box) => InteractiveViewer(
            // Open centered on the rider (middle of the canvas).
            transformationController: TransformationController(
                Matrix4.translationValues((box.maxWidth - ExitsMap.px) / 2, (box.maxHeight - ExitsMap.px) / 2, 0)),
            constrained: false, minScale: 0.1, maxScale: 20, boundaryMargin: const EdgeInsets.all(500),
            child: CustomPaint(size: const Size(ExitsMap.px, ExitsMap.px), painter: painter),
          ),
        );
  final legend = apple
      ? glass(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Know your exits', style: sf(22, FontWeight.w700)),
            const SizedBox(height: 6),
            Text('Colored paths are places a car can’t follow. Green ones are farthest from any road. White dots are junctions with several exits.',
                style: sf(15, FontWeight.w400, aGray)),
          ]),
        )
      : dashFrame(
          child: Container(
            color: dBg.withValues(alpha: 0.92), padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('KNOW YOUR EXITS', style: mono(16, FontWeight.w800, dAmber)),
              const SizedBox(height: 8),
              Row(children: [Container(width: 24, height: 3, color: dGreen), Text('  FAR FROM ROADS', style: mono(11, FontWeight.w700, dGreen))]),
              const SizedBox(height: 6),
              Row(children: [Container(width: 24, height: 3, color: dAmber), Text('  NEAR A ROAD', style: mono(11, FontWeight.w700, dAmber))]),
              const SizedBox(height: 6),
              Row(children: [Container(width: 8, height: 8, decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle)),
                Text('  MULTI-EXIT JUNCTION', style: mono(11, FontWeight.w700, dDim))]),
            ]),
          ),
        );
  return Scaffold(
    backgroundColor: apple ? aMap : dBg,
    body: Stack(children: [
      Positioned.fill(child: map),
      SafeArea(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: apple ? 10 : 18),
          child: Column(children: [
            Align(
              alignment: Alignment.centerLeft,
              child: GestureDetector(
                onTap: onBack,
                child: apple
                    ? Row(mainAxisSize: MainAxisSize.min, children: [const Icon(Icons.chevron_left_rounded, color: aBlue, size: 34), Text('Home', style: sf(17, FontWeight.w400, aBlue))])
                    : Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text('< BACK', style: mono(14, FontWeight.w800, dAmber))),
              ),
            ),
            const Spacer(),
            IgnorePointer(child: legend),
            const SizedBox(height: 10),
          ]),
        ),
      ),
    ]),
  );
}
