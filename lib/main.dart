import 'dart:async';
import 'dart:math';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'graph.dart';
import 'router.dart';
import 'store.dart';

// shortcut: plain dark theme; visual style (user-customizable) comes after v1.
void main() => runApp(MaterialApp(title: 'Escape Ride', theme: ThemeData.dark(), home: const Boot()));

Future<Position?> here() async {
  var p = await Geolocator.checkPermission();
  if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
  if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return null;
  return await Geolocator.getLastKnownPosition() ?? await Geolocator.getCurrentPosition();
}

class Boot extends StatelessWidget {
  const Boot({super.key});
  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: Store.load(),
        builder: (_, s) => !s.hasData
            ? const Scaffold(body: Center(child: Text('Loading map…')))
            : s.data!.areas.isEmpty ? Setup(s.data!) : Home(s.data!),
      );
}

// ---------- Setup: location + radius, then download ----------
class Setup extends StatefulWidget {
  final Store store;
  const Setup(this.store, {super.key});
  @override
  State<Setup> createState() => _SetupState();
}

class _SetupState extends State<Setup> {
  final loc = TextEditingController();
  double km = 15;
  String status = '';
  bool busy = false;

  Future<void> useHere() async {
    final p = await here();
    if (p == null) return setState(() => status = 'Location permission is off. Type lat, lon instead.');
    loc.text = '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}';
  }

  Future<void> download() async {
    final parts = loc.text.split(',').map((s) => double.tryParse(s.trim())).toList();
    if (parts.length != 2 || parts.contains(null) || parts[0]!.abs() > 90 || parts[1]!.abs() > 180) {
      return setState(() => status = 'Enter location as: lat, lon');
    }
    setState(() {
      busy = true;
      status = 'Downloading paths… this can take a minute.';
    });
    try {
      await widget.store.download(parts[0]!, parts[1]!, km * 1000);
      if (mounted) Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => Home(widget.store)));
    } catch (e) {
      setState(() {
        busy = false;
        status = 'Download failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Set your area')),
        body: ListView(padding: const EdgeInsets.all(20), children: [
          TextField(controller: loc, decoration: const InputDecoration(labelText: 'Location (lat, lon)')),
          TextButton.icon(onPressed: useHere, icon: const Icon(Icons.my_location), label: const Text('Use my location')),
          const SizedBox(height: 20),
          Text('Radius: ${km.round()} km'),
          Slider(value: km, min: 5, max: 30, divisions: 5, label: '${km.round()} km', onChanged: (v) => setState(() => km = v)),
          FilledButton(onPressed: busy ? null : download, child: const Text('Download map')),
          const SizedBox(height: 12),
          Text(status),
        ]),
      );
}

// ---------- Home ----------
class Home extends StatefulWidget {
  final Store store;
  const Home(this.store, {super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  bool sim = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.store;
    go(Widget w) => Navigator.push(context, MaterialPageRoute(builder: (_) => w));
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(children: [
            Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: 1,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(shape: const CircleBorder(), backgroundColor: Colors.red, foregroundColor: Colors.white),
                    onPressed: () => go(Escape(s, sim: sim)),
                    child: const Text('ESCAPE', style: TextStyle(fontSize: 48, fontWeight: FontWeight.w900)),
                  ),
                ),
              ),
            ),
            SwitchListTile(title: const Text('Simulate (fake ride, no GPS)'), value: sim, onChanged: (v) => setState(() => sim = v)),
            OutlinedButton.icon(onPressed: () => go(Exits(s)), icon: const Icon(Icons.alt_route), label: const Text('Know your exits')),
            TextButton(
              onPressed: () async {
                await s.reset();
                final fresh = await Store.load();
                if (context.mounted) Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => Setup(fresh)));
              },
              child: const Text('Change area'),
            ),
          ]),
        ),
      ),
    );
  }
}

// ---------- Escape ----------
class Escape extends StatefulWidget {
  final Store store;
  final bool sim;
  const Escape(this.store, {required this.sim, super.key});
  @override
  State<Escape> createState() => _EscapeState();
}

class _EscapeState extends State<Escape> {
  late final g = widget.store.g;
  final tts = FlutterTts(), clock = Stopwatch()..start();
  Chase? chase;
  Plan? plan;
  Cue? c;
  int? node;
  double? la, lo;
  double heading = 0, miles = 0;
  DateTime lastFix = DateTime.now(), lastLoadTry = DateTime(2000);
  bool loading = false;
  String? error, spokenKey;
  int simIdx = 1;
  StreamSubscription<Position>? sub;
  final timers = <Timer>[];

  double get elapsed => clock.elapsedMilliseconds / 1000;

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    start();
  }

  Future<void> start() async {
    await tts.setSharedInstance(true);
    await tts.setIosAudioCategory(IosTextToSpeechAudioCategory.playback,
        [IosTextToSpeechAudioCategoryOptions.duckOthers, IosTextToSpeechAudioCategoryOptions.mixWithOthers]);
    double? hd;
    if (widget.sim) {
      final a = widget.store.areas.first;
      la = a[0].toDouble();
      lo = a[1].toDouble();
      hd = 0;
    } else {
      final p = await here();
      if (p == null) return setState(() => error = 'Location permission is off.');
      la = p.latitude;
      lo = p.longitude;
      if (p.speed > 1 && p.heading >= 0) hd = p.heading; // heading is only real while moving
    }
    heading = hd ?? 0;
    final car = carStartNode(g, la!, lo!, hd);
    if (car == null) return setState(() => error = 'No map here. Download this area first.');
    chase = Chase(g, car);
    replan();
    timers.add(Timer.periodic(const Duration(seconds: 3), (_) => replan()));
    timers.add(Timer.periodic(const Duration(seconds: 1), (_) => widget.sim ? simStep() : setState(() {})));
    if (!widget.sim) {
      sub = Geolocator.getPositionStream(
        locationSettings: AppleSettings(
          accuracy: LocationAccuracy.bestForNavigation,
          activityType: ActivityType.otherNavigation,
          pauseLocationUpdatesAutomatically: false,
          allowBackgroundLocationUpdates: true,
          showBackgroundLocationIndicator: true,
        ),
      ).listen((p) => onPos(p.latitude, p.longitude, p.speed > 2 && p.heading >= 0 ? p.heading : null, p.speed));
    }
  }

  void onPos(double nla, double nlo, double? hd, double v) {
    miles += dist(la!, lo!, nla, nlo) / 1609.34;
    la = nla;
    lo = nlo;
    lastFix = DateTime.now();
    if (hd != null) heading = hd;
    final p = plan;
    if (!widget.sim && v > 2 && p != null && p.path.length > 1) {
      final d = g.adj[p.path[0]]!.firstWhere((e) => e.to == p.path[1]).diff;
      widget.store.speed[d] = widget.store.speed[d] * 0.9 + v * 0.1; // learn real speed, no cap
    }
    if (widget.store.nearEdge(nla, nlo) && !loading && DateTime.now().difference(lastLoadTry).inSeconds > 30) {
      loading = true;
      lastLoadTry = DateTime.now();
      widget.store.download(nla, nlo, 5000).then((_) => chase?.rebuild()).whenComplete(() => loading = false).ignore();
    }
    updateCue();
  }

  void replan() {
    if (chase == null || la == null) return;
    node = g.nearest(la!, lo!, g.isBikeNode);
    if (node == null) return;
    plan = chase!.plan(node!, elapsed, widget.store.speed);
    simIdx = 1;
    updateCue();
  }

  void updateCue() {
    if (plan == null || !mounted) return;
    final n = cue(g, plan!.path, la!, lo!, heading);
    final key = '${n.turnNode}-${n.text.endsWith('now')}';
    if (key != spokenKey) {
      spokenKey = key;
      tts.speak(n.text);
      HapticFeedback.heavyImpact();
    }
    setState(() => c = n);
  }

  /// Fake rider: follows the current plan at the learned speed.
  void simStep() {
    final path = plan?.path ?? const [];
    var left = widget.store.speed[0];
    var (nla, nlo) = (la!, lo!);
    while (left > 0 && simIdx < path.length) {
      final t = path[simIdx], d = dist(nla, nlo, g.lat[t]!, g.lon[t]!);
      heading = bearing(nla, nlo, g.lat[t]!, g.lon[t]!);
      if (d <= left) {
        (nla, nlo, left) = (g.lat[t]!, g.lon[t]!, left - d);
        simIdx++;
      } else {
        final f = left / d;
        (nla, nlo, left) = (nla + (g.lat[t]! - nla) * f, nlo + (g.lon[t]! - nlo) * f, 0);
      }
    }
    onPos(nla, nlo, heading, widget.store.speed[0]);
  }

  void end() {
    final (m, t) = (miles, clock.elapsed);
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => Ended(m, t)));
  }

  @override
  void dispose() {
    for (final t in timers) {
      t.cancel();
    }
    sub?.cancel();
    tts.stop();
    WakelockPlus.disable();
    widget.store.save();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gap = node == null || chase == null ? null : chase!.gapAt(node!, elapsed);
    final gpsWeak = !widget.sim && DateTime.now().difference(lastFix).inSeconds > 5;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(children: [
          if (error != null) _banner(error!, Colors.red),
          if (gpsWeak) _banner('GPS weak – keep following the last route', Colors.orange),
          if (loading) _banner('Map loading…', Colors.blueGrey),
          if (widget.sim) _banner('SIMULATION', Colors.purple),
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Transform.rotate(angle: (c?.arrow ?? 0) * pi / 180, child: const Icon(Icons.arrow_upward, size: 260, color: Colors.white)),
              Text(c?.text ?? 'Finding a route…', textAlign: TextAlign.center, style: const TextStyle(fontSize: 40, fontWeight: FontWeight.bold)),
              if (gap != null && gap >= clearGap) _banner('CLEAR', Colors.green),
            ]),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            _stat('Car gap', gap == null ? '–' : gap.isInfinite ? '∞' : gap < 0 ? 'CLOSE' : _mmss(Duration(seconds: gap.round()))),
            _stat('Distance', '${miles.toStringAsFixed(2)} mi'),
            _stat('Time', _mmss(clock.elapsed)),
          ]),
          Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: double.infinity,
              height: 64,
              child: FilledButton(onPressed: end, child: const Text('End ride', style: TextStyle(fontSize: 24))),
            ),
          ),
        ]),
      ),
    );
  }
}

Widget _banner(String t, Color c) => Container(
    width: double.infinity, color: c, padding: const EdgeInsets.all(10),
    child: Text(t, textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)));

Widget _stat(String label, String v) => Column(children: [
      Text(label, style: const TextStyle(color: Colors.white70)),
      Text(v, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
    ]);

String _mmss(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

// ---------- Ride ended ----------
class Ended extends StatelessWidget {
  final double miles;
  final Duration time;
  const Ended(this.miles, this.time, {super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Ride ended', style: TextStyle(fontSize: 32)),
            const SizedBox(height: 20),
            _stat('Distance', '${miles.toStringAsFixed(2)} mi'),
            const SizedBox(height: 12),
            _stat('Time', _mmss(time)),
            const SizedBox(height: 30),
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Home')),
          ]),
        ),
      );
}

// ---------- Know your exits ----------
class Exits extends StatefulWidget {
  final Store store;
  const Exits(this.store, {super.key});
  @override
  State<Exits> createState() => _ExitsState();
}

class _ExitsState extends State<Exits> {
  _ExitsPainter? painter;

  @override
  void initState() {
    super.initState();
    () async {
      final g = widget.store.g, a = widget.store.areas.first;
      final p = await here();
      final (cla, clo) = p != null ? (p.latitude, p.longitude) : (a[0].toDouble(), a[1].toDouble());
      // Seconds a driver needs on foot from the nearest road a car can use.
      final foot = g.dijkstra(g.adj.keys.where(g.isCarNode), (e) => e.car ? 0 : e.len / footSpeed);
      if (mounted) setState(() => painter = _ExitsPainter(g, foot, cla, clo));
    }();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Know your exits')),
        body: painter == null
            ? const Center(child: Text('Working out car-free paths…'))
            : Column(children: [
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Car-free paths: orange = near a road, green = far from any road a car can use. White dots = junctions with several exits.'),
                ),
                Expanded(
                  child: InteractiveViewer(
                    constrained: false, minScale: 0.1, maxScale: 20, boundaryMargin: const EdgeInsets.all(500),
                    child: CustomPaint(size: const Size(_ExitsPainter.px, _ExitsPainter.px), painter: painter),
                  ),
                ),
              ]),
      );
}

class _ExitsPainter extends CustomPainter {
  static const px = 2000.0, span = 10000.0; // 10 km across
  final roads = Path(), dots = Path(), paths = List.generate(5, (_) => Path());

  _ExitsPainter(Graph g, Map<int, double> foot, double cla, double clo) {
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
    canvas.drawPath(roads, Paint()..color = Colors.grey.shade700..style = PaintingStyle.stroke..strokeWidth = 0.8);
    for (var i = 0; i < 5; i++) {
      canvas.drawPath(paths[i], Paint()..color = Color.lerp(Colors.orange, Colors.greenAccent, i / 4)!..style = PaintingStyle.stroke..strokeWidth = 2);
    }
    canvas.drawPath(dots, Paint()..color = Colors.white);
    canvas.drawCircle(const Offset(px / 2, px / 2), 6, Paint()..color = Colors.lightBlueAccent);
  }

  @override
  bool shouldRepaint(_) => false;
}
