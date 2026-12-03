# Escape Ride (v1 prototype)

Guides an e-bike rider away from a vehicle that's following them. Routing runs on the phone; nothing about the rider is sent anywhere.

## Run it on your iPhone
You need a Mac with Xcode and Flutter installed.

1. `flutter pub get`
2. Plug in the iPhone, turn on Developer Mode (Settings → Privacy & Security).
3. `open ios/Runner.xcworkspace` → Runner → Signing & Capabilities → pick your Apple ID as Team.
4. `flutter run --release`

## Files
- `lib/graph.dart` – turns OpenStreetMap data into a path graph (what bikes and cars can use, barriers, speeds).
- `lib/router.dart` – car-gap scoring, route choice and turn cues.
- `lib/store.dart` – area download (Overpass), cache, learned rider speeds.
- `lib/main.dart` – screens: Setup, Home, Escape, Ride ended, Know your exits.
- `test/router_test.dart` – routing checks on a tiny made-up town (`flutter test`).

## How the car gap works
When you tap Escape, the car is assumed 50 m behind you on your heading (on top of you if you're standing still).
The app works out the earliest time a driver who ignores all traffic rules (1.5× the speed limit, wrong way down one-ways, through lots) could reach every point. Where the car can't go, the driver is assumed to chase on foot at 3 m/s.
Every 3 seconds it picks the route that keeps you furthest ahead of that driver, with bonuses for turns, junctions with several exits, and a penalty for dead ends.
