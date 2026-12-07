// Trip planner (pick a destination, compare routes, tune settings) and turn-by-turn ride navigation.
import 'dart:async';
import 'dart:math';
import 'package:flutter/services.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'graph.dart';
import 'looks.dart';
import 'main.dart' show here, Ended;
import 'ride.dart';
import 'router.dart';
import 'store.dart';

const _safety = {'Balanced': 1.0, 'Safest': 3.0, 'Fastest': 0.0};
String _mi(double m) => (m / 1609.34).toStringAsFixed(m < 16093 ? 1 : 0);
String _min(double s) => s < 3600 ? '${(s / 60).round()} min' : '${s ~/ 3600} h ${((s % 3600) / 60).round()} min';

/// North-up map fitted to a box, for planning. [toLatLon] turns a tap back into a place.
class _Fit {
  final double cla, clo, k, s;
  final Size size;
  _Fit(double la0, double lo0, double la1, double lo1, this.size)
      : cla = (la0 + la1) / 2,
        clo = (lo0 + lo1) / 2,
        k = 111320 * cos((la0 + la1) / 2 * pi / 180),
        s = min(size.width / max(1, (lo1 - lo0) * 111320 * cos((la0 + la1) / 2 * pi / 180)), size.height / max(1, (la1 - la0) * 111320));
  Offset xy(double la, double lo) => Offset(size.width / 2 + (lo - clo) * k * s, size.height / 2 - (la - cla) * 111320 * s);
  (double, double) toLatLon(Offset p) => (cla - (p.dy - size.height / 2) / s / 111320, clo + (p.dx - size.width / 2) / s / k);
}

class _PlanMap extends CustomPainter {
  final Graph g;
  final List<double> box; // la0, lo0, la1, lo1
  final List<RideRoute> routes;
  final int sel;
  final (double, double) from;
  final (double, double)? to;
  final bool apple;
  _PlanMap(this.g, this.box, this.routes, this.sel, this.from, this.to, this.apple);

  @override
  void paint(Canvas c, Size size) {
    final f = _Fit(box[0], box[1], box[2], box[3], size);
    c.drawRect(Offset.zero & size, Paint()..color = apple ? aMap : dBg);
    final roads = Path(), paths = Path();
    final (laT, loL) = f.toLatLon(Offset.zero); // draw the whole screen, not just the box
    final (laB, loR) = f.toLatLon(Offset(size.width, size.height));
    final local = (box[2] - box[0]) < 0.12; // skip side streets when zoomed far out
    for (final a in g.adj.keys) {
      final la = g.lat[a]!, lo = g.lon[a]!;
      if (la < laB || la > laT || lo < loL || lo > loR) continue;
      for (final e in g.adj[a]!) {
        if (e.to < a || (!local && e.kind == 1) || e.kind == 4) continue;
        final p = e.kind == 0 ? paths : roads;
        p
          ..moveTo(f.xy(la, lo).dx, f.xy(la, lo).dy)
          ..lineTo(f.xy(g.lat[e.to]!, g.lon[e.to]!).dx, f.xy(g.lat[e.to]!, g.lon[e.to]!).dy);
      }
    }
    Paint st(Color col, double w) => Paint()
      ..color = col
      ..strokeWidth = w
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    c.drawPath(roads, st(apple ? const Color(0xFF34373D) : const Color(0xFF24272D), 2));
    c.drawPath(paths, st(apple ? aGreen.withValues(alpha: 0.5) : dGreen.withValues(alpha: 0.4), 1.6));
    final accent = apple ? aBlue : dAmber;
    for (final i in [for (var i = 0; i < routes.length; i++) if (i != sel) i, if (sel < routes.length) sel]) {
      final r = routes[i], p = Path();
      for (var j = 0; j < r.path.length; j++) {
        final o = f.xy(g.lat[r.path[j]]!, g.lon[r.path[j]]!);
        j == 0 ? p.moveTo(o.dx, o.dy) : p.lineTo(o.dx, o.dy);
      }
      c.drawPath(p, st(i == sel ? accent : const Color(0xFF6E7178), i == sel ? 6 : 4));
    }
    c.drawCircle(f.xy(from.$1, from.$2), 8, Paint()..color = Colors.white);
    c.drawCircle(f.xy(from.$1, from.$2), 5.5, Paint()..color = accent);
    if (to != null) {
      final o = f.xy(to!.$1, to!.$2);
      c.drawCircle(o, 10, Paint()..color = apple ? aRed : dRed);
      c.drawCircle(o, 4, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(_PlanMap o) => true;
}

class Planner extends StatefulWidget {
  final Store store;
  final bool sim;
  const Planner(this.store, {required this.sim, super.key});
  @override
  State<Planner> createState() => _PlannerState();
}

class _PlannerState extends State<Planner> {
  late final s = widget.store;
  late RideOpts o = s.ride;
  (double, double)? from;
  (String, double, double)? to;
  Graph? tg;
  List<RideRoute> routes = [];
  List<(String, double, double)> results = [];
  int sel = 0;
  bool busy = false;
  String? msg;
  final q = TextEditingController();

  bool get apple => s.apple;
  Color get accent => apple ? aBlue : dAmber;

  @override
  void initState() {
    super.initState();
    () async {
      final a = s.areas.first;
      final p = widget.sim ? null : await here();
      if (mounted) setState(() => from = p != null ? (p.latitude, p.longitude) : (a[0].toDouble(), a[1].toDouble()));
    }();
  }

  List<double> get box {
    final f = from!;
    if (routes.isEmpty || tg == null) {
      final t = to;
      final la0 = min(f.$1, t?.$2 ?? f.$1), la1 = max(f.$1, t?.$2 ?? f.$1), lo0 = min(f.$2, t?.$3 ?? f.$2), lo1 = max(f.$2, t?.$3 ?? f.$2);
      return [la0 - .03, lo0 - .035, la1 + .03, lo1 + .035];
    }
    final g = tg!, ns = routes.expand((r) => r.path);
    final las = ns.map((n) => g.lat[n]!), los = ns.map((n) => g.lon[n]!);
    final pla = (las.reduce(max) - las.reduce(min)) * .08 + .003, plo = (los.reduce(max) - los.reduce(min)) * .08 + .003;
    return [las.reduce(min) - pla, los.reduce(min) - plo, las.reduce(max) + pla, los.reduce(max) + plo];
  }

  Future<void> search() async {
    if (q.text.trim().isEmpty || from == null) return;
    FocusScope.of(context).unfocus();
    setState(() => msg = 'Searching…');
    try {
      final r = await Store.search(q.text.trim(), from!.$1, from!.$2);
      setState(() {
        results = r;
        msg = r.isEmpty ? 'Nothing found. Try adding the town.' : null;
      });
    } catch (e) {
      setState(() => msg = 'Search needs internet. You can long-press the map instead.');
    }
  }

  Future<void> go((String, double, double) dest) async {
    setState(() {
      to = dest;
      results = [];
      routes = [];
      busy = true;
      msg = 'Finding routes…';
    });
    try {
      final f = from!;
      final g = await s.tripGraph(f.$1, f.$2, dest.$2, dest.$3);
      await Future.delayed(const Duration(milliseconds: 30)); // let the spinner draw before the heavy work
      final a = g.nearest(f.$1, f.$2, g.isBikeNode), b = g.nearest(dest.$2, dest.$3, g.isBikeNode);
      final r = a == null || b == null ? <RideRoute>[] : rideRoutes(g, a, b, o);
      setState(() {
        tg = g;
        routes = r;
        sel = 0;
        busy = false;
        msg = r.isEmpty ? 'No bikeable route found there.' : null;
      });
    } catch (e) {
      setState(() {
        busy = false;
        msg = 'Couldn\'t get the map for this trip: $e';
      });
    }
  }

  Future<void> settings() async {
    await showModalBottomSheet(
      context: context,
      backgroundColor: apple ? aCell : const Color(0xFF111317),
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        Widget slider(String label, String value, double v, double lo, double hi, int div, void Function(double) on) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [Text(label, style: sf(16, FontWeight.w500)), const Spacer(), Text(value, style: sf(16, FontWeight.w600, accent))]),
                Slider(value: v.clamp(lo, hi), min: lo, max: hi, divisions: div, activeColor: accent, onChanged: (x) => set(() => on(x))),
              ],
            );
        Widget sw(String label, String sub, bool v, void Function(bool) on) => SwitchListTile(
            contentPadding: EdgeInsets.zero, activeThumbColor: accent, value: v, onChanged: (x) => set(() => on(x)),
            title: Text(label, style: sf(16, FontWeight.w500)), subtitle: Text(sub, style: sf(13, FontWeight.w400, aGray)));
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Your bike', style: sf(22, FontWeight.w700)),
              const SizedBox(height: 8),
              slider('Top speed', '${(o.top / mph).round()} mph', o.top / mph, 10, 45, 35, (x) => o.top = x * mph),
              slider('Range on a full battery', '${(o.range / 1609.34).round()} mi', o.range / 1609.34, 5, 100, 19, (x) => o.range = x * 1609.34),
              slider('Battery now', '${(o.charge * 100).round()}%', o.charge * 100, 10, 100, 18, (x) => o.charge = x / 100),
              sw('Avoid gravel and trails', 'Paved only where possible; no singletrack', o.avoidUnpaved, (x) => o.avoidUnpaved = x),
              sw('Avoid main roads', 'Only uses them when there is no other way', o.avoidMain, (x) => o.avoidMain = x),
              sw('Round trip', 'Battery check counts the ride home', o.roundTrip, (x) => o.roundTrip = x),
            ]),
          ),
        );
      }),
    );
    s.ride = o;
    await s.save();
    if (to != null) go(to!);
  }

  Widget card(int i) {
    final r = routes[i], on = i == sel, b = r.battery(o);
    final txt = apple ? sf(13, FontWeight.w500, aGray) : mono(11, FontWeight.w700, dDim);
    return GestureDetector(
      onTap: () => setState(() => sel = i),
      child: Container(
        margin: EdgeInsets.only(right: i < routes.length - 1 ? 8 : 0),
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: apple ? aCell : const Color(0xFF111317),
          border: Border.all(color: on ? accent : Colors.transparent, width: 2),
          borderRadius: BorderRadius.circular(apple ? 14 : 6),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(apple ? r.label : r.label.toUpperCase(), style: apple ? sf(15, FontWeight.w600, on ? accent : Colors.white) : mono(13, FontWeight.w800, on ? accent : Colors.white)),
          Text(_min(r.seconds), style: apple ? sf(24, FontWeight.w700) : mono(22, FontWeight.w800)),
          for (final (i, l) in ['${_mi(r.meters)} mi', '${(r.quiet * 100).round()}% quiet', '${(b * 100).round()}% battery'].indexed)
            Text(apple ? l : l.toUpperCase(), maxLines: 1, overflow: TextOverflow.fade, softWrap: false,
                style: i == 2 && b > 1 ? txt.copyWith(color: apple ? aRed : dRed) : txt),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = sel < routes.length ? routes[sel] : null;
    final warn = <String>[
      if (r != null && r.battery(o) > 1) 'Not enough battery: needs ${(r.battery(o) * 100).round()}% of what you have.',
      if (r != null && r.battery(o) > 0.85 && r.battery(o) <= 1) 'Tight on battery: under 15% left at the end.',
      if (r != null && r.mainRoads.isNotEmpty) 'Uses ${r.mainRoads.take(2).join(' and ')} (${_mi(r.mainMeters)} mi on main roads).',
    ];
    return Scaffold(
      backgroundColor: apple ? Colors.black : dBg,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: Row(children: [
              IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.arrow_back_rounded, color: Colors.white)),
              Expanded(
                child: TextField(
                  controller: q,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => search(),
                  style: sf(17),
                  decoration: InputDecoration(
                    hintText: 'Where to?', hintStyle: sf(17, FontWeight.w400, aGray), filled: true,
                    fillColor: apple ? aCell : const Color(0xFF111317), isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, color: aGray),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(apple ? 12 : 6), borderSide: BorderSide.none),
                  ),
                ),
              ),
              IconButton(onPressed: settings, icon: Icon(Icons.tune_rounded, color: accent)),
            ]),
          ),
          Expanded(
            child: Stack(children: [
              if (from == null)
                const Center(child: CircularProgressIndicator())
              else
                LayoutBuilder(builder: (c, k) {
                  final g = tg ?? s.g, bx = box, size = k.biggest;
                  return InteractiveViewer(
                    maxScale: 8,
                    child: GestureDetector(
                      onLongPressStart: (d) {
                        final (la, lo) = _Fit(bx[0], bx[1], bx[2], bx[3], size).toLatLon(d.localPosition);
                        HapticFeedback.mediumImpact();
                        go(('Dropped pin', la, lo));
                      },
                      child: CustomPaint(size: size, painter: _PlanMap(g, bx, routes, sel, from!, to == null ? null : (to!.$2, to!.$3), apple)),
                    ),
                  );
                }),
              if (results.isNotEmpty)
                Container(
                  color: apple ? Colors.black : dBg,
                  child: ListView(children: [
                    for (final p in results)
                      ListTile(
                        leading: Icon(Icons.place_rounded, color: accent),
                        title: Text(p.$1.split(',').first, style: sf(16, FontWeight.w600)),
                        subtitle: Text(p.$1.split(',').skip(1).take(3).join(',').trim(), style: sf(13, FontWeight.w400, aGray)),
                        onTap: () => go(p),
                      ),
                  ]),
                ),
              if (msg != null || busy)
                Positioned(
                  left: 16, right: 16, top: 8,
                  child: banners(apple, [(msg ?? 'Working…', apple ? aBlue : dDim)]),
                ),
              if (to == null && results.isEmpty && msg == null)
                Positioned(
                  left: 16, right: 16, bottom: 12,
                  child: Text('Search above, or long-press the map to drop a pin.', textAlign: TextAlign.center, style: sf(14, FontWeight.w500, aGray)),
                ),
            ]),
          ),
          if (routes.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [for (var i = 0; i < routes.length; i++) Expanded(child: card(i)), for (var i = routes.length; i < 3; i++) const Spacer()]),
                if (o.roundTrip) Padding(padding: const EdgeInsets.only(top: 6), child: Text('Battery shown for the round trip.', style: sf(13, FontWeight.w500, aGray))),
                for (final w in warn) Padding(padding: const EdgeInsets.only(top: 6), child: Text(w, style: sf(13, FontWeight.w500, w.startsWith('Uses') ? aGray : (apple ? aOrange : dAmber)))),
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: () => Navigator.pushReplacement(context, MaterialPageRoute(
                      builder: (_) => RideNav(s, tg!, routes[sel], (to!.$2, to!.$3), sim: widget.sim))),
                  child: Container(
                    height: 54, alignment: Alignment.center,
                    decoration: apple
                        ? BoxDecoration(color: aGreen, borderRadius: BorderRadius.circular(27))
                        : BoxDecoration(border: Border.all(color: dGreen, width: 2), borderRadius: BorderRadius.circular(6)),
                    child: Text(apple ? 'Start' : 'START', style: apple ? sf(19, FontWeight.w600) : mono(18, FontWeight.w800, dGreen)),
                  ),
                ),
                const SizedBox(height: 10),
              ]),
            ),
        ]),
      ),
    );
  }
}

// ---------- Turn-by-turn ride ----------
class RideNav extends StatefulWidget {
  final Store store;
  final Graph g;
  final RideRoute route;
  final (double, double) dest;
  final bool sim;
  const RideNav(this.store, this.g, this.route, this.dest, {required this.sim, super.key});
  @override
  State<RideNav> createState() => _RideNavState();
}

class _RideNavState extends State<RideNav> {
  late final g = widget.g;
  late final o = widget.store.ride;
  late List<int> path = widget.route.path;
  final tts = FlutterTts(), clock = Stopwatch()..start();
  int behind = 0, off = 0, simIdx = 1;
  double? la, lo;
  double heading = 0, ridden = 0, lastSpeed = 0, speed = 0;
  Cue? c;
  String? spokenKey;
  bool arrived = false, rerouting = false;
  List<Line> lines = [];
  StreamSubscription<Position>? sub;
  StreamSubscription<CompassEvent>? compass;
  DateTime lastFix = DateTime.now();
  final timers = <Timer>[];

  @override
  void initState() {
    super.initState();
    speed = o.cruise;
    WakelockPlus.enable();
    start();
  }

  Future<void> start() async {
    await tts.setSharedInstance(true);
    await tts.setIosAudioCategory(IosTextToSpeechAudioCategory.playback,
        [IosTextToSpeechAudioCategoryOptions.duckOthers, IosTextToSpeechAudioCategoryOptions.mixWithOthers]);
    la = g.lat[path[0]];
    lo = g.lon[path[0]];
    if (path.length > 1) heading = bearing(la!, lo!, g.lat[path[1]]!, g.lon[path[1]]!);
    refreshLines();
    timers.add(Timer.periodic(const Duration(seconds: 3), (_) => refreshLines()));
    timers.add(Timer.periodic(const Duration(seconds: 1), (_) => widget.sim ? simStep() : setState(() {})));
    if (!widget.sim) {
      final p = await here();
      if (p != null) onPos(p.latitude, p.longitude, null, 0);
      sub = Geolocator.getPositionStream(
        locationSettings: AppleSettings(
          accuracy: LocationAccuracy.bestForNavigation,
          activityType: ActivityType.otherNavigation,
          pauseLocationUpdatesAutomatically: false,
          allowBackgroundLocationUpdates: true,
          showBackgroundLocationIndicator: true,
        ),
      ).listen((p) => onPos(p.latitude, p.longitude, p.speed > 2 && p.heading >= 0 ? p.heading : null, p.speed));
      compass = FlutterCompass.events?.listen((e) {
        final h = e.heading;
        if (h == null || lastSpeed > 2 || !mounted) return;
        final hh = (h + 360) % 360;
        if (turn(heading, hh).abs() > 2) setState(() => heading = hh);
      });
    }
    say('Starting ${widget.route.label.toLowerCase()} route. ${_min(remaining)}.');
  }

  void say(String t) {
    tts.speak(t);
    HapticFeedback.heavyImpact();
  }

  double edgeLen(int i) => g.adj[path[i]]!.firstWhere((e) => e.to == path[i + 1]).len;

  double get remaining {
    if (la == null || behind + 1 >= path.length) return 0;
    var m = dist(la!, lo!, g.lat[path[behind + 1]]!, g.lon[path[behind + 1]]!);
    for (var i = behind + 1; i + 1 < path.length; i++) {
      m += edgeLen(i);
    }
    return m;
  }

  void refreshLines() {
    if (la == null) return;
    lines = [
      for (final a in g.adj.keys)
        if ((g.lat[a]! - la!).abs() < 0.008 && (g.lon[a]! - lo!).abs() < 0.01)
          for (final e in g.adj[a]!)
            if (e.to > a) (g.lat[a]!, g.lon[a]!, g.lat[e.to]!, g.lon[e.to]!, e.car),
    ];
  }

  void onPos(double nla, double nlo, double? hd, double v) {
    if (arrived) return;
    if (la != null) ridden += dist(la!, lo!, nla, nlo);
    lastSpeed = v;
    if (v > 2) speed = speed * 0.95 + v * 0.05; // learn your real riding speed for the ETA
    la = nla;
    lo = nlo;
    lastFix = DateTime.now();
    if (hd != null) heading = hd;
    // Where are we on the route? Nearest route node a little behind / ahead of the last one.
    var best = behind, bd = double.infinity;
    for (var i = max(0, behind - 5); i < min(path.length, behind + 80); i++) {
      final d = dist(nla, nlo, g.lat[path[i]]!, g.lon[path[i]]!);
      if (d < bd) (bd, best) = (d, i);
    }
    // "behind" = last route node already passed, so the next turn is measured from where you really are.
    final passed = best + 1 < path.length &&
        turn(bearing(g.lat[path[best]]!, g.lon[path[best]]!, g.lat[path[best + 1]]!, g.lon[path[best + 1]]!),
                    bearing(g.lat[path[best]]!, g.lon[path[best]]!, nla, nlo))
                .abs() <
            90;
    behind = passed ? best : max(0, best - 1);
    final offRoute = bd > 45 && !(best + 1 < path.length && _segDist(nla, nlo, best) < 35);
    off = offRoute ? off + 1 : 0;
    if (off >= 3 && !rerouting) reroute();
    if (dist(nla, nlo, g.lat[path.last]!, g.lon[path.last]!) < 25) return arrive();
    updateCue();
  }

  double _segDist(double la0, double lo0, int i) {
    // distance from the rider to the route segment i..i+1 (flat approximation, fine at this scale)
    final k = 111320 * cos(la0 * pi / 180);
    final ax = (g.lon[path[i]]! - lo0) * k, ay = (g.lat[path[i]]! - la0) * 111320;
    final bx = (g.lon[path[i + 1]]! - lo0) * k, by = (g.lat[path[i + 1]]! - la0) * 111320;
    final dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy;
    final t = l2 == 0 ? 0.0 : (-(ax * dx + ay * dy) / l2).clamp(0.0, 1.0);
    return sqrt(pow(ax + t * dx, 2) + pow(ay + t * dy, 2));
  }

  void reroute() {
    rerouting = true;
    final n = g.nearest(la!, lo!, g.isBikeNode);
    final safety = _safety[widget.route.label] ?? 1;
    final p = n == null ? null : astar(g, n, path.last, (e) => rideCost(e, o, safety), o.top);
    if (p != null && p.length > 1) {
      say('Rerouting');
      path = p;
      behind = 0;
      simIdx = 1;
      off = 0;
    }
    rerouting = false;
  }

  void updateCue() {
    if (!mounted || la == null) return;
    final n = cue(g, path.sublist(behind), la!, lo!, heading);
    final key = '${n.turnNode}-${n.meters == null}-${n.meters != null && n.meters! <= 150}';
    if (key != spokenKey) {
      spokenKey = key;
      // Speak each turn twice: on first sight and again close to it.
      if (n.turnNode != null) say(n.text);
    }
    setState(() => c = n);
  }

  void arrive() {
    arrived = true;
    say('You have arrived.');
    final (m, t, a) = (ridden / 1609.34, clock.elapsed, widget.store.apple);
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => Ended(m, t, apple: a)));
  }

  void simStep() {
    if (la == null || arrived) return;
    var left = o.cruise;
    var (nla, nlo) = (la!, lo!);
    while (left > 0 && simIdx < path.length) {
      final t = path[simIdx], d = dist(nla, nlo, g.lat[t]!, g.lon[t]!);
      if (d > 0.5) heading = bearing(nla, nlo, g.lat[t]!, g.lon[t]!);
      if (d <= left) {
        (nla, nlo, left) = (g.lat[t]!, g.lon[t]!, left - d);
        simIdx++;
      } else {
        final f = left / d;
        (nla, nlo, left) = (nla + (g.lat[t]! - nla) * f, nlo + (g.lon[t]! - nlo) * f, 0);
      }
    }
    onPos(nla, nlo, heading, o.cruise);
  }

  @override
  void dispose() {
    for (final t in timers) {
      t.cancel();
    }
    sub?.cancel();
    compass?.cancel();
    tts.stop();
    WakelockPlus.disable();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final apple = widget.store.apple;
    final left = remaining, total = ridden + left;
    final battEnd = (o.charge - (ridden + left) / o.range) * 100;
    final gpsWeak = !widget.sim && DateTime.now().difference(lastFix).inSeconds > 5;
    final route = [
      if (la != null) (la!, lo!),
      for (final n in path.skip(behind + 1)) (g.lat[n]!, g.lon[n]!),
    ];
    return escapeView(
      apple,
      map: la == null ? const SizedBox() : CustomPaint(painter: EscapeMap(lines, route, la!, lo!, heading, apple, widget.store.terrain ? widget.store.relief : null)),
      cue: c,
      gap: null,
      miles: ridden / 1609.34,
      time: clock.elapsed,
      gpsOk: !gpsWeak,
      follow: 'Follow the route',
      stats: [
        (_min(left / max(speed, 2)), 'to go', null),
        ('${_mi(left)} mi', 'left', null),
        ('${battEnd.round()}%', 'battery at end', battEnd < 10 ? (apple ? aRed : dRed) : null),
      ],
      gauge: total == 0 ? 0 : ridden / total,
      alerts: [
        if (gpsWeak) ('GPS weak – keep following the line', Colors.orange),
        if (off > 0) ('Off route', apple ? aOrange : dAmber),
        if (widget.sim) ('Simulation', const Color(0xFFBF5AF2)),
      ],
      onEnd: () {
        final (m, t, a) = (ridden / 1609.34, clock.elapsed, apple);
        Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => Ended(m, t, apple: a)));
      },
    );
  }
}
