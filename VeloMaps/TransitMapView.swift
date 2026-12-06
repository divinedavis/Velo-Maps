import SwiftUI
import MapKit

/// MKMapView in Apple's realistic-elevation (3D city) mode, with a chase camera locked behind
/// the bus. UIKit rather than SwiftUI's Map because the camera is set every frame. Pinch, pan,
/// twist or double-tap the map to look around: the chase stops (trip.followsVehicle) until
/// Recenter eases the camera back behind the vehicle.
struct TransitMapView: UIViewRepresentable {
    @ObservedObject var trip: Trip
    /// Screen y of the card's top edge; the camera keeps the bus a fixed gap above it.
    var cardTop: CGFloat
    /// Settings: map appearance, 3D buildings, reported potholes.
    var style: UIUserInterfaceStyle = .unspecified
    var buildings3D = true
    var showPotholes = true

    func makeCoordinator() -> Coordinator { Coordinator(trip: trip) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.overrideUserInterfaceStyle = style
        map.showsCompass = false
        map.showsScale = false
        map.delegate = context.coordinator
        map.accessibilityIdentifier = "transit-map"
        context.coordinator.attach(map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.cardTop = cardTop
        if map.overrideUserInterfaceStyle != style { map.overrideUserInterfaceStyle = style }
        context.coordinator.applyBuildings(buildings3D)
        context.coordinator.syncRoute()
        context.coordinator.syncPotholes(show: showPotholes)
        context.coordinator.syncReports()
        context.coordinator.syncClosures()
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        let trip: Trip
        weak var map: MKMapView?
        var cardTop: CGFloat = 0
        /// Metres ahead of the bus the camera aims. Starts from the launch setting, then is
        /// nudged every frame until the bus sits `trip.busGap` points above the card.
        private lazy var leadMetres: Double = trip.cameraDistance * trip.cameraLead
        private var link: CADisplayLink?
        private var lastTick: CFTimeInterval = 0
        private let bus = BusAnnotation()
        private var drawnRouteLength: Double = -1

        init(trip: Trip) { self.trip = trip }

        func attach(_ map: MKMapView) {
            self.map = map
            // MapKit's own gestures move the map; ours only notice that the rider took over.
            let gestures: [UIGestureRecognizer] = [
                UIPanGestureRecognizer(), UIPinchGestureRecognizer(), UIRotationGestureRecognizer(),
                { let t = UITapGestureRecognizer(); t.numberOfTapsRequired = 2; return t }(),
            ]
            for g in gestures {
                g.addTarget(self, action: #selector(riderMovedMap(_:)))
                g.delegate = self
                g.cancelsTouchesInView = false
                g.delaysTouchesEnded = false
                map.addGestureRecognizer(g)
            }
            map.addAnnotation(bus)
            syncRoute()
            placeCamera()
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        /// Redraw the route overlays when the geometry changes. With a lane style the route is
        /// drawn in the lane to be in (owner, 11/8) instead of down the road's centre line.
        func syncRoute() {
            guard let map, trip.route.length != drawnRouteLength else { return }
            drawnRouteLength = trip.route.length
            map.removeOverlays(map.overlays)
            // The pin at the end of the line, with the place's icon (owner, 12/6).
            map.removeAnnotations(map.annotations.filter { $0 is DestinationAnnotation })
            if trip.route.kind == .drive, let end = trip.route.points.last {
                map.addAnnotation(DestinationAnnotation(coordinate: end, title: trip.route.destination))
            }
            let route = trip.route
            let style = trip.laneStyle
            let pts = style == 0 ? route.points : route.lanePath()
            switch style {
            case 2:
                map.addOverlay(LaneRibbon(coordinates: pts, count: pts.count), level: .aboveRoads)
                map.addOverlay(LaneDash(coordinates: pts, count: pts.count), level: .aboveRoads)
            case 3:
                for lane in route.lanePaths() {
                    map.addOverlay(LaneFaint(coordinates: lane, count: lane.count), level: .aboveRoads)
                }
                map.addOverlay(LaneCore(coordinates: pts, count: pts.count), level: .aboveRoads)
            case 1:
                map.addOverlay(RouteGlow(coordinates: pts, count: pts.count), level: .aboveRoads)
                map.addOverlay(LaneCore(coordinates: pts, count: pts.count), level: .aboveRoads)
            default:
                map.addOverlay(RouteGlow(coordinates: pts, count: pts.count), level: .aboveRoads)
                map.addOverlay(MKPolyline(coordinates: pts, count: pts.count), level: .aboveRoads)
            }
            map.view(for: bus)?.image = BusAnnotation.image(for: trip.route.kind)   // bus or car
            cameraHeading = nil   // new route: start facing its first heading
            drawnClosures = nil   // every overlay went: draw the closures again
        }

        /// New York City street closures near the trip: each closed block as a yellow line on a
        /// darker edge (as on the map before the trip), under the route line.
        func syncClosures() {
            guard let map, drawnClosures != trip.cityClosures else { return }
            drawnClosures = trip.cityClosures
            map.removeOverlays(map.overlays.filter { $0 is ClosureLine || $0 is ClosureFill })
            for line in trip.cityClosures.flatMap(\.lines) where line.count >= 2 {
                map.insertOverlay(ClosureFill(coordinates: line, count: line.count), at: 0, level: .aboveRoads)
                map.insertOverlay(ClosureLine(coordinates: line, count: line.count), at: 0, level: .aboveRoads)
            }
        }
        private var drawnClosures: [CityClosure]?

        private var shownPotholes: Set<UUID> = []
        private var shownReports: Set<UUID> = []
        private var buildingsShown: Bool?
        /// 3D buildings off = look straight down (2D). Apple keeps drawing 3D trees/landmarks in
        /// detailed cities under a tilted camera even with flat elevation and showsBuildings off.
        private var flatPitch = false

        /// 3D buildings on: Apple's realistic-elevation city; off: the flat map.
        func applyBuildings(_ on: Bool) {
            guard let map, buildingsShown != on else { return }
            buildingsShown = on
            let config = MKStandardMapConfiguration(elevationStyle: on ? .realistic : .flat, emphasisStyle: .default)
            config.pointOfInterestFilter = .excludingAll
            config.showsTraffic = false
            map.preferredConfiguration = config
            // Flat elevation alone still draws extruded buildings in detailed cities.
            map.showsBuildings = on
            flatPitch = !on
            settledFrames = 0
        }

        /// Warning signs for reported potholes; all removed when the setting is off.
        func syncPotholes(show: Bool) {
            guard let map else { return }
            if !show {
                let signs = map.annotations.filter { $0 is PotholeAnnotation }
                if !signs.isEmpty { map.removeAnnotations(signs) }
                shownPotholes = []
                return
            }
            // Other riders' potholes come and go with each shared fetch.
            let current = Set(trip.potholes.map(\.id))
            let stale = map.annotations.compactMap { $0 as? PotholeAnnotation }.filter { !current.contains($0.id) }
            if !stale.isEmpty { map.removeAnnotations(stale); stale.forEach { shownPotholes.remove($0.id) } }
            let new = trip.potholes.filter { !shownPotholes.contains($0.id) }
            guard !new.isEmpty else { return }
            map.addAnnotations(new.map { PotholeAnnotation(pothole: $0) })
            new.forEach { shownPotholes.insert($0.id) }
        }

        /// Tap a report or pothole marker: the ride screen asks "Still there?".
        func mapView(_ mapView: MKMapView, didSelect annotation: MKAnnotation) {
            let id = (annotation as? ReportAnnotation)?.id ?? (annotation as? PotholeAnnotation)?.id
            mapView.deselectAnnotation(annotation, animated: false)
            if let id { trip.ask(about: id) }
        }

        /// Police / Accident / Road closed markers.
        func syncReports() {
            guard let map else { return }
            let current = Set(trip.reports.map(\.id))
            let stale = map.annotations.compactMap { $0 as? ReportAnnotation }.filter { !current.contains($0.id) }
            if !stale.isEmpty { map.removeAnnotations(stale); stale.forEach { shownReports.remove($0.id) } }
            let new = trip.reports.filter { !shownReports.contains($0.id) }
            guard !new.isEmpty else { return }
            map.addAnnotations(new.map { ReportAnnotation(report: $0) })
            new.forEach { shownReports.insert($0.id) }
        }

        /// Frames in a row where the bus already sat where it should; once settled while
        /// paused, the camera stops being re-set so the map (and the glass over it) can idle.
        private var settledFrames = 0
        private var lastCardTop: CGFloat = -1

        @objc private func tick(_ link: CADisplayLink) {
            let dt = lastTick == 0 ? 0 : min(link.timestamp - lastTick, 0.1)
            lastTick = link.timestamp
            if cardTop != lastCardTop { settledFrames = 0; lastCardTop = cardTop }
            if trip.followsVehicle != following { followChanged(at: link.timestamp) }
            if trip.previewTurn?.id != shownPreview { previewChanged() }
            if trip.overview != showingOverview { overviewChanged() }
            if trip.paused && settledFrames > 30 { return }   // nothing moving: let the map idle
            trip.advance(by: dt)
            placeCamera(dt: dt, moveCamera: following && link.timestamp >= returningUntil)
        }

        /// What the camera did last frame: chasing the vehicle, or left where the rider put it.
        private var following = true
        /// While Recenter's ease-back animation runs, the per-frame camera waits.
        private var returningUntil: CFTimeInterval = 0

        @objc private func riderMovedMap(_ g: UIGestureRecognizer) {
            guard g.state == .began || g.state == .recognized else { return }
            if trip.followsVehicle { trip.followsVehicle = false }
        }

        /// The turn the camera is looking at (trip.previewTurn), nil when it is not looking ahead.
        private var shownPreview: Int?
        private var showingOverview = false

        /// The street pill was tapped: the rest of the route, flat and north-up, in the part of
        /// the map between the turn banner and the card (owner, 12/6).
        private func overviewChanged() {
            showingOverview = trip.overview
            guard trip.overview, let map else { return }
            settledFrames = 0
            let rest = trip.route.points(from: trip.distance, metres: trip.route.length)
            guard rest.count >= 2 else { return }
            let rect = MKPolyline(coordinates: rest, count: rest.count).boundingMapRect
            let flat = map.camera.copy() as! MKMapCamera
            flat.pitch = 0
            flat.heading = 0
            map.camera = flat
            let bottom = cardTop > 0 ? max(80, map.bounds.height - cardTop + 40) : 260
            map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 200, left: 40, bottom: bottom, right: 70), animated: true)
        }

        /// A sideways swipe on the card (owner, 12/2): glide to the corner of the coming turn,
        /// seen the way the driver will arrive at it. The corner sits a little above the middle
        /// of the screen, in the part of the map the card leaves clear.
        private func previewChanged() {
            shownPreview = trip.previewTurn?.id
            guard let turn = trip.previewTurn, let map else { return }
            settledFrames = 0
            let heading = trip.route.vehicleHeading(at: max(0, turn.at - 30))
            let corner = trip.route.position(at: turn.at).0
            let camera = MKMapCamera(lookingAtCenter: corner.offset(by: -abs(leadMetres) * 0.25, bearing: heading),
                                     fromDistance: trip.cameraDistance,
                                     pitch: flatPitch ? 0 : trip.cameraPitch, heading: heading)
            UIView.animate(withDuration: 0.6, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                map.camera = camera
            }
        }

        private func followChanged(at now: CFTimeInterval) {
            following = trip.followsVehicle
            settledFrames = 0
            guard following, let map else { return }
            // Recenter: ease from wherever the rider left the map back behind the vehicle.
            let camera = chaseCamera(heading: cameraHeading ?? trip.route.vehicleHeading(at: trip.distance))
            UIView.animate(withDuration: 0.6, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                map.camera = camera
            }
            returningUntil = now + 0.6
        }

        /// Where the chase camera sits for `heading`: behind the vehicle, aimed `leadMetres` ahead.
        private func chaseCamera(heading: CLLocationDirection) -> MKMapCamera {
            let d = trip.distance
            let coord = trip.laneStyle > 0 ? trip.route.lanePosition(at: d) : trip.route.position(at: d).0
            return MKMapCamera(lookingAtCenter: coord.offset(by: leadMetres, bearing: heading),
                               fromDistance: trip.cameraDistance,
                               pitch: flatPitch ? 0 : trip.cameraPitch, heading: heading)
        }

        /// Camera heading, eased toward the vehicle's heading over time (not snapped to it).
        private var cameraHeading: CLLocationDirection?
        private weak var vehicleView: MKAnnotationView?

        /// Chase camera like Apple Maps: the vehicle drives the rounded line and its icon turns
        /// with it; the camera eases its heading toward the vehicle's (≈0.45 s time constant),
        /// and is centred on the vehicle, offset along the *camera* heading — following the
        /// line instead cut corners and swung the view (owner, 11/8: "the navigation skips").
        private func placeCamera(dt: TimeInterval = 0, moveCamera: Bool = true) {
            guard let map else { return }
            let d = trip.distance
            // The vehicle drives in its lane when a lane style is on.
            let coord = trip.laneStyle > 0 ? trip.route.lanePosition(at: d) : trip.route.position(at: d).0
            bus.coordinate = coord
            let travel = trip.route.vehicleHeading(at: d)
            var heading = cameraHeading ?? travel
            let delta = Self.shortestTurn(from: heading, to: travel)
            heading = Self.normalised(heading + delta * (1 - exp(-dt / 0.45)))
            cameraHeading = heading
            guard moveCamera else {
                // The rider is looking around: the vehicle keeps driving under their camera,
                // its icon turned against wherever they twisted the map.
                let iconTurn = Self.shortestTurn(from: map.camera.heading, to: travel) * .pi / 180
                vehicleView?.transform = CGAffineTransform(rotationAngle: iconTurn)
                settledFrames += 1          // paused and left alone: the map can idle
                return
            }
            map.setCamera(chaseCamera(heading: heading), animated: false)
            // Screen-up is the camera heading; turn the icon by the difference.
            let iconTurn = Self.shortestTurn(from: heading, to: travel) * .pi / 180
            vehicleView?.transform = CGAffineTransform(rotationAngle: iconTurn)
            keepBusAboveCard(coord, in: map)
            if abs(delta) > 0.3 { settledFrames = 0 }
        }

        nonisolated static func shortestTurn(from a: CLLocationDirection, to b: CLLocationDirection) -> Double {
            var d = (b - a).truncatingRemainder(dividingBy: 360)
            if d > 180 { d -= 360 }
            if d < -180 { d += 360 }
            return d
        }

        nonisolated static func normalised(_ h: Double) -> Double {
            let r = h.truncatingRemainder(dividingBy: 360)
            return r < 0 ? r + 360 : r
        }

        /// Measures where the bus landed on screen and moves the aim point so its centre sits
        /// `busGap` points above the card. Bus too high → aim further ahead (bus moves down).
        private func keepBusAboveCard(_ coord: CLLocationCoordinate2D, in map: MKMapView) {
            guard cardTop > 0 else { return }
            let y = map.convert(coord, toPointTo: map).y
            guard y.isFinite else { return }
            let error = Double((cardTop - trip.busGap) - y)
            leadMetres = min(max(leadMetres + error * 0.12, -250), 250)
            settledFrames = abs(error) < 0.5 ? settledFrames + 1 : 0
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKPolylineRenderer(polyline: line)
            r.lineCap = .round
            r.lineJoin = .round
            let red = UIColor(red: 0.89, green: 0.11, blue: 0.17, alpha: 1)
            switch overlay {
            case is LaneCore:       // a lane-width line, not the road-width one
                r.strokeColor = red.withAlphaComponent(0.95); r.lineWidth = 9; return r
            case is LaneRibbon:     // the whole lane lit up
                r.strokeColor = red.withAlphaComponent(0.42); r.lineWidth = 15; return r
            case is LaneDash:       // white dashes down the middle of the lane
                r.strokeColor = UIColor.white.withAlphaComponent(0.95); r.lineWidth = 2.5
                r.lineCap = .butt; r.lineDashPattern = [7, 9]; return r
            case is LaneFaint:      // the other lanes of the road, faintly
                r.strokeColor = UIColor.white.withAlphaComponent(0.55); r.lineWidth = 10; return r
            case is ClosureLine:    // a closed block (city street closure): the darker edge
                r.strokeColor = ClosureCheck.edge; r.lineWidth = 10; return r
            case is ClosureFill:    // and the yellow line on it
                r.strokeColor = ClosureCheck.yellow; r.lineWidth = 6; return r
            default: break
            }
            if overlay is RouteGlow {
                r.strokeColor = UIColor(red: 0.93, green: 0.23, blue: 0.27, alpha: 0.28)
                r.lineWidth = 26
            } else {
                r.strokeColor = UIColor(red: 0.89, green: 0.11, blue: 0.17, alpha: 0.92)
                r.lineWidth = 14
            }
            return r
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let r = annotation as? ReportAnnotation {
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: "report")
                    ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "report")
                v.annotation = annotation
                v.image = ReportAnnotation.image(for: r.kind)
                v.zPriority = .defaultSelected
                v.collisionMode = .none
                v.accessibilityLabel = r.kind.rawValue
                v.accessibilityHint = "Asks whether it's still there"
                v.canShowCallout = false
                return v
            }
            if annotation is PotholeAnnotation {
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: "pothole")
                    ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "pothole")
                v.annotation = annotation
                v.image = PotholeAnnotation.sign
                v.centerOffset = CGPoint(x: 0, y: -PotholeAnnotation.sign.size.height / 2)  // sign stands on the spot
                v.zPriority = .defaultSelected
                v.collisionMode = .none
                v.accessibilityLabel = "Pothole"
                v.accessibilityHint = "Asks whether it's still there"
                v.canShowCallout = false
                return v
            }
            if annotation is DestinationAnnotation {
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: "destination") as? MKMarkerAnnotationView
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "destination")
                v.annotation = annotation
                v.markerTintColor = trip.destinationTint
                v.glyphImage = UIImage(systemName: trip.destinationIcon)
                v.titleVisibility = .hidden
                v.displayPriority = .required
                v.collisionMode = .none
                v.zPriority = .defaultSelected
                v.canShowCallout = false
                v.accessibilityLabel = "Destination, \(trip.route.destination)"
                return v
            }
            guard annotation is BusAnnotation else { return nil }
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "bus")
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "bus")
            v.annotation = annotation
            v.image = BusAnnotation.image(for: trip.route.kind)
            v.zPriority = .max
            vehicleView = v
            v.collisionMode = .none
            return v
        }
    }
}

final class RouteGlow: MKPolyline {}
final class LaneCore: MKPolyline {}
final class LaneRibbon: MKPolyline {}
final class LaneDash: MKPolyline {}
final class LaneFaint: MKPolyline {}
final class ClosureLine: MKPolyline {}
final class ClosureFill: MKPolyline {}

/// The trip's destination, at the end of the route line.
final class DestinationAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    init(coordinate: CLLocationCoordinate2D, title: String) { self.coordinate = coordinate; self.title = title }
}

final class BusAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate = CLLocationCoordinate2D()

    static func image(for kind: RouteKind) -> UIImage { kind == .drive ? car : image }

    /// White car seen from above: dark windscreen and rear window, front = screen-up.
    static let car: UIImage = {
        let size = CGSize(width: 26, height: 44)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            cg.setShadow(offset: CGSize(width: 2, height: 3), blur: 4, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            UIColor(white: 0.97, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 3, y: 2, width: 20, height: 40), cornerRadius: 8).fill()
            cg.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor(white: 0.7, alpha: 1).setStroke()
            let body = UIBezierPath(roundedRect: CGRect(x: 3, y: 2, width: 20, height: 40), cornerRadius: 8)
            body.lineWidth = 1; body.stroke()
            UIColor(white: 0.2, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 6, y: 9, width: 14, height: 7), cornerRadius: 3).fill()   // windscreen
            UIBezierPath(roundedRect: CGRect(x: 7, y: 31, width: 12, height: 5), cornerRadius: 2).fill()  // rear window
            UIColor(red: 0.84, green: 0.07, blue: 0.13, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 7, y: 18, width: 12, height: 11), cornerRadius: 2).fill() // red roof
        }
    }()

    /// White bus seen from above and behind, like the vehicle in the reference: roof with an
    /// AC unit, dark windscreen at the front (screen-up = direction of travel, since the camera
    /// heading follows the bus), and the rear face with a green livery stripe at the bottom.
    static let image: UIImage = {
        let size = CGSize(width: 30, height: 60)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            // soft ground shadow
            cg.setShadow(offset: CGSize(width: 2, height: 3), blur: 4, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            UIColor(white: 0.97, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 3, y: 2, width: 24, height: 54), cornerRadius: 6).fill()
            cg.setShadow(offset: .zero, blur: 0, color: nil)
            // body outline
            UIColor(white: 0.7, alpha: 1).setStroke()
            let outline = UIBezierPath(roundedRect: CGRect(x: 3, y: 2, width: 24, height: 54), cornerRadius: 6)
            outline.lineWidth = 1
            outline.stroke()
            // front windscreen
            UIColor(white: 0.22, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 6, y: 4, width: 18, height: 6), cornerRadius: 2.5).fill()
            // roof AC unit
            UIColor(white: 0.84, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 8, y: 16, width: 14, height: 14), cornerRadius: 2).fill()
            // rear face: dark window band + green livery stripe
            UIColor(white: 0.2, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 5, y: 40, width: 20, height: 7), cornerRadius: 2).fill()
            UIColor(red: 0.18, green: 0.62, blue: 0.27, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 5, y: 48.5, width: 20, height: 3.5), cornerRadius: 1.5).fill()
        }
    }()
}

/// A reported pothole on the map, drawn as a yellow warning sign on a short post.
final class PotholeAnnotation: NSObject, MKAnnotation {
    let id: UUID
    let coordinate: CLLocationCoordinate2D
    init(pothole: Pothole) { id = pothole.id; coordinate = pothole.coordinate }

    static let sign: UIImage = {
        let size = CGSize(width: 34, height: 42)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            // post
            UIColor(white: 0.35, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 15.5, y: 26, width: 3, height: 14), cornerRadius: 1.5).fill()
            // triangle with rounded corners, dark border
            cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            let tri = UIBezierPath()
            tri.move(to: CGPoint(x: 17, y: 2))
            tri.addLine(to: CGPoint(x: 32, y: 28))
            tri.addLine(to: CGPoint(x: 2, y: 28))
            tri.close()
            tri.lineJoinStyle = .round
            tri.lineWidth = 3.5
            UIColor(red: 0.99, green: 0.80, blue: 0.10, alpha: 1).setFill()
            tri.fill()
            cg.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor(white: 0.1, alpha: 1).setStroke()
            tri.stroke()
            // pothole glyph: dark ellipse with a crack
            UIColor(white: 0.12, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 10.5, y: 17, width: 13, height: 6)).fill()
            let crack = UIBezierPath()
            crack.move(to: CGPoint(x: 17, y: 10)); crack.addLine(to: CGPoint(x: 15.5, y: 13))
            crack.addLine(to: CGPoint(x: 18, y: 15)); crack.addLine(to: CGPoint(x: 16.5, y: 17.5))
            crack.lineWidth = 1.6
            UIColor(white: 0.12, alpha: 1).setStroke()
            crack.stroke()
        }
    }()
}

/// A Police / Accident / Road closed report on the map: the menu's coloured icon in a ring.
final class ReportAnnotation: NSObject, MKAnnotation {
    let id: UUID
    let kind: ReportKind
    let coordinate: CLLocationCoordinate2D
    init(report: RoadReport) { id = report.id; kind = report.kind; coordinate = report.coordinate }

    @MainActor static func image(for kind: ReportKind) -> UIImage {
        let size = CGSize(width: 34, height: 34)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: UIColor.black.withAlphaComponent(0.3).cgColor)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 32, height: 32)).fill()
            ctx.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor(kind.color).setFill()
            UIBezierPath(ovalIn: CGRect(x: 4, y: 4, width: 26, height: 26)).fill()
            let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
            if let glyph = UIImage(systemName: kind.icon, withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                glyph.draw(at: CGPoint(x: 17 - glyph.size.width / 2, y: 17 - glyph.size.height / 2))
            }
        }
    }
}

extension TransitMapView.Coordinator: UIGestureRecognizerDelegate {
    /// Watch alongside MapKit's own gestures; never take a touch from them.
    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer,
                                       shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
