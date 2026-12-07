import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'graph.dart';
import 'looks.dart';
import 'plan.dart';
import 'router.dart';
import 'store.dart';

void main() => runApp(MaterialApp(
    title: 'Escape Ride', debugShowCheckedModeBanner: false,
    theme: ThemeData(brightness: Brightness.dark, fontFamily: 'Inter'), home: const Boot()));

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
          const SizedBox(height: 24),
          const Text('Map data © OpenStreetMap contributors · Terrain: USGS', style: TextStyle(fontSize: 12, color: Colors.grey)),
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

  Future<void> changeArea() async {
    final s = widget.store;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Change area?'),
        content: const Text('This deletes the saved map. You\'ll download a new one next.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete map')),
        ],
      ),
    );
    if (ok != true) return;
    await s.reset();
    final fresh = await Store.load();
    if (mounted) Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => Setup(fresh)));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.store;
    go(Widget w) => Navigator.push(context, MaterialPageRoute(builder: (_) => w)).then((_) => setState(() {}));
    return homeView(
      s.apple,
      sim: sim,
      area: s.areas.isEmpty ? '' : '${(s.areas.first[2] / 1000).round()} km',
      onEscape: () => go(Escape(s, sim: sim)),
      onExits: () => go(Exits(s)),
      onPlan: () => go(Planner(s, sim: sim)),
      onSim: () => setState(() => sim = !sim),
      onLook: () => setState(() {
        s.apple = !s.apple;
        s.save();
      }),
      terrain: s.terrain,
      onTerrain: () => setState(() {
        s.terrain = !s.terrain;
        s.save();
      }),
      onArea: changeArea,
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
  double heading = 0, miles = 0, lastSpeed = 0;
  StreamSubscription<CompassEvent>? compass;
  DateTime lastFix = DateTime.now(), lastLoadTry = DateTime(2000);
  bool loading = false;
  String? error, spokenKey;
  int simIdx = 1;
  List<Line> lines = []; // map within ~900 m, refreshed on each replan
  final seen = <int, double>{}; // node -> time last ridden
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
      // GPS only knows your direction once you're moving (~2 m/s); below that, turn the map with the compass.
      compass = FlutterCompass.events?.listen((e) {
        final h = e.heading;
        if (h == null || lastSpeed > 2 || !mounted) return;
        final hh = (h + 360) % 360;
        if (turn(heading, hh).abs() > 2) setState(() => heading = hh);
      });
    }
  }

  void onPos(double nla, double nlo, double? hd, double v) {
    miles += dist(la!, lo!, nla, nlo) / 1609.34;
    lastSpeed = v;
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
    seen[node!] = elapsed;
    seen.removeWhere((_, t) => elapsed - t > 120); // only the last 2 min
    plan = chase!.plan(node!, elapsed, widget.store.speed, heading: heading, keep: plan?.path.last, seen: seen.keys.toSet());
    lines = [
      for (final a in g.adj.keys)
        if ((g.lat[a]! - la!).abs() < 0.008 && (g.lon[a]! - lo!).abs() < 0.01)
          for (final e in g.adj[a]!)
            if (e.to > a) (g.lat[a]!, g.lon[a]!, g.lat[e.to]!, g.lon[e.to]!, e.car),
    ];
    simIdx = 1;
    updateCue();
  }

  void updateCue() {
    if (plan == null || !mounted) return;
    final n = cue(g, plan!.path, la!, lo!, heading);
    final key = '${n.turnNode}-${n.meters == null}';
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
    final (m, t, a) = (miles, clock.elapsed, widget.store.apple);
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => Ended(m, t, apple: a)));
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
    widget.store.save();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final apple = widget.store.apple;
    final gap = node == null || chase == null ? null : chase!.gapAt(node!, elapsed);
    final gpsWeak = !widget.sim && DateTime.now().difference(lastFix).inSeconds > 5;
    final route = [for (final n in plan?.path.skip(1) ?? const <int>[]) (g.lat[n]!, g.lon[n]!)];
    return escapeView(
      apple,
      map: la == null ? const SizedBox() : CustomPaint(painter: EscapeMap(lines, route, la!, lo!, heading, apple, widget.store.terrain ? widget.store.relief : null)),
      cue: c,
      gap: gap,
      miles: miles,
      time: clock.elapsed,
      gpsOk: !gpsWeak,
      alerts: [
        if (error != null) (error!, apple ? aRed : dRed),
        if (gpsWeak) ('GPS weak – keep following the line', Colors.orange),
        if (loading) ('Map loading…', apple ? aBlue : dDim),
        if (widget.sim) ('Simulation', const Color(0xFFBF5AF2)),
        if (gap != null && gap >= clearGap) ('Clear', apple ? aGreen : dGreen),
      ],
      onEnd: end,
    );
  }
}

// ---------- Ride ended ----------
class Ended extends StatelessWidget {
  final double miles;
  final Duration time;
  final bool apple;
  const Ended(this.miles, this.time, {required this.apple, super.key});
  @override
  Widget build(BuildContext context) => endedView(apple, miles, time, () => Navigator.pop(context));
}

// ---------- Know your exits ----------
class Exits extends StatefulWidget {
  final Store store;
  const Exits(this.store, {super.key});
  @override
  State<Exits> createState() => _ExitsState();
}

class _ExitsState extends State<Exits> {
  ExitsMap? painter;

  @override
  void initState() {
    super.initState();
    () async {
      final g = widget.store.g, a = widget.store.areas.first;
      final p = await here();
      final (cla, clo) = p != null ? (p.latitude, p.longitude) : (a[0].toDouble(), a[1].toDouble());
      // Seconds a driver needs on foot from the nearest road a car can use.
      final foot = g.dijkstra(g.adj.keys.where(g.isCarNode), (e) => e.car ? 0 : e.len / footSpeed);
      if (mounted) setState(() => painter = ExitsMap(g, foot, cla, clo, widget.store.apple, widget.store.terrain ? widget.store.relief : null));
    }();
  }

  @override
  Widget build(BuildContext context) => exitsView(widget.store.apple, painter, () => Navigator.pop(context));
}
