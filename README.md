<h1 align="center"> Velo Maps </h1> <br>
<p align="center">
  <a href="https://github.com/divinedavis/Velo-Maps">
    <img alt="Velo Maps" title="Velo Maps" src="marketing/brand/icon-1024.png" width="160">
  </a>
</p>

<p align="center">
  Turn-by-turn navigation with a 3D map, clear lane guidance and real highway signs. Built with SwiftUI and MapKit.
</p>

## Table of Contents

- [Introduction](#introduction)
- [Features](#features)
- [Feedback](#feedback)
- [Build Process](#build-process)
- [How It's Built](#how-its-built)
- [Acknowledgments](#acknowledgments)

## Introduction

Velo Maps is a navigation app for iPhone. It draws your route on Apple's 3D city map with the iOS 26 Liquid Glass look, tells you which lane to be in before a turn, and shows highway entrance and exit signs with their real wording.

**In beta on TestFlight for iPhone.**

<p align="center">
  <img src="marketing/asc-screenshots/02-turn-lanes.png" alt="Velo Maps showing a left turn with lane guidance, the speed limit and the trip card" width="350">
</p>

## Features

A few of the things you can do with Velo Maps:

* **3D map** — Apple's realistic 3D city view with a camera that follows the car smoothly through turns, plus a top-down 2D mode.
* **Turn banners that arrive at the right time** — when a banner appears depends on your speed, so you get about a mile of notice on a fast road and a shorter lead in town.
* **Lane guidance** — every lane is drawn, with yours highlighted before a turn or ramp.
* **Highway signs** — entrance and exit signs use the destination wording and exit numbers from OpenStreetMap, never invented text.
* **Speed limits** — shown as a US speed-limit sign, from OpenStreetMap data cached on the device.
* **Live traffic and faster routes** — routes use live traffic when available, and the app keeps checking for a faster route while you drive and switches when the saving is worth it.
* **Street closures in New York City** — routes go around streets the city has closed for parades, street fairs and block parties, using NYC's permitted-events data. Every closed block in the city is drawn on the map as a yellow line, before you plan a trip and while you drive, and if one comes up ahead on your route, the app reroutes you.
* **Add a stop and more while driving** — swipe the card up for Add Stop, Share ETA, Report an Incident and Voice Controls. A stop added mid-drive is kept through every reroute until you get there.
* **Spoken directions** — a natural voice for common prompts, falling back to recorded clips and then the iPhone's own voice.
* **Road reports** — one tap to mark a pothole, police, an accident or a closed road. Reporting a closed road finds you a way around it.
* **Walking mode** — a simpler glanceable screen for the walk at the end of a trip.
* **Home and search** — an Apple Maps-style sheet with search, recent places and suggestions. The map opens flat (2D), and a route preview always fits the whole route above the sheet.
* **Siri and Shortcuts** — "Navigate to Zabar's with Velo Maps", "Report a pothole in Velo Maps", "Share my ETA with Velo Maps" and "Stop navigation in Velo Maps" work out of the box. On iOS 27 the app also adopts Apple's maps App Intents schemas, so Siri can start, share and stop navigation and report incidents without set phrases.
* **Live Activity** — the next turn, the distance to it and the arrival time on the Lock Screen and in the Dynamic Island, kept short when the island is narrow (iOS 27).
* **Widget and Control Center** — a "Where to?" widget with your three newest places, each one tap from a trip, and a Control Center button that opens search.

<p align="center">
  <img src="marketing/asc-screenshots/03-exit-sign.png" alt="A highway exit sign" width="190">
  <img src="marketing/asc-screenshots/04-drive.png" alt="Driving" width="190">
  <img src="marketing/asc-screenshots/06-night.png" alt="Night mode" width="190">
  <img src="marketing/asc-screenshots/07-walk.png" alt="Walking mode" width="190">
</p>

## Feedback

Feel free to [file an issue](https://github.com/divinedavis/Velo-Maps/issues/new). Feature requests are always welcome.

## Build Process

Requirements: Xcode 27.1 or later (the app builds against the iOS 27 SDK and still runs on iOS 26), [XcodeGen](https://github.com/yonaskolb/XcodeGen), and an iOS 26 or 27 simulator or device. The scripts find Xcode 27.1 on their own (`scripts/xcode27.sh`); set `VELO_XCODE=/path/to/Xcode.app` to choose one.

```sh
./scripts/generate.sh     # writes VeloMaps.xcodeproj and the local secrets file
open VeloMaps.xcodeproj
```

`generate.sh` creates `VeloMaps/AppSecrets.swift`, which is deliberately not in the repo. Without a token the app still runs: it falls back to recorded voice clips, the iPhone voice and the public routing services.

Run the tests with `./scripts/run_tests.sh` (`unit`, `ui` or `perf` to run one suite).

## How It's Built

| Path | What's in it |
| --- | --- |
| `VeloMaps/` | The app: map views, trip logic, routing, turn banners, signs, voice, settings, App Intents (`Intents/`), the Live Activity controller |
| `VeloMapsWidgets/` | Widget extension: the Live Activity, the "Where to?" widget and the Control Center control |
| `Shared/` | Code both the app and the extension compile: Live Activity content, widget data, links |
| `VeloMapsTests/` | Unit tests (Swift Testing) |
| `VeloMapsUITests/` | UI tests, including an accessibility audit, widget links and App Intents (AppIntentsTesting, iOS 27) |
| `server/` | Two small Python services the app talks to: a voice proxy with a cache and daily budget, and a live-traffic routing proxy. Keys stay on the server |
| `scripts/` | Project generation, tests, performance gate, shipping to TestFlight, marketing captures |
| `marketing/` | App icon, screenshots and App Store creative |
| `release_notes/` | What changed in each TestFlight build |

The routing proxy also reads New York City's permitted-events list every 15 minutes, matches each closed stretch ("6 AVENUE between WEST 59 STREET and WEST 34 STREET") to OpenStreetMap streets, and asks our own router (Valhalla) to avoid the middle of each closed block (`server/route/closures.py`; the street index is built by `scripts/build_closure_streets.sh`). `GET /route/closures` lists every closure on now, which the app draws before a trip is planned.

Routing asks two sources at once: Apple's directions (live traffic, alternates) and our own Valhalla router on OpenStreetMap data (sign wording, exit numbers, lanes, the way the car points, closures, stops). The trip drives Apple's fastest route when it fits, matched onto our map for the signs and lanes, and our own route otherwise. Every service sits behind a server-side proxy with a daily cap, so the app never holds a provider key. Road reports (pothole, police, accident, road closed) are shared with every rider through `server/reports`.

## Acknowledgments

Map data from Apple MapKit and © OpenStreetMap contributors. Routing by Apple MapKit and [Valhalla](https://github.com/valhalla/valhalla) (MIT). Street closures from [NYC Open Data](https://opendata.cityofnewyork.us/) (NYC Permitted Event Information).
