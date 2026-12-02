import CoreLocation
import CoreMotion
import Foundation
import simd

/// Which way the car faces when a trip starts (owner, 12/2: "at the beginning of the drive
/// [Apple and Google Maps can't] tell which way you're actually facing"). GPS only knows a
/// direction once the car moves, so a parked start used to snap to the nearest road and could
/// open with "make a U-turn". The first route now leaves the way the car most likely faces,
/// in the owner's order:
///
///  1. One-way streets: the router keeps to them by itself. The guess below only narrows which
///     way along the street (±90°) and only for a road within 30 m; where a one-way street
///     disagrees, nothing matches and the server asks again without it (velomaps_route.py).
///  2. Where the car was parked: the GPS course of the last fix at driving speed, if this
///     trip starts within ~60 m of it (ParkedMemory).
///  3. The phone: its compass, out of the back when it stands up in a mount or a hand, out of
///     the top when it lies flat (PhoneFacing), turned by
///  4. the mount's learned offset: while driving straight, the difference between the GPS
///     course and the phone's heading, kept per phone position (MountOffset).
///  5. Moving at walking speed or faster, the GPS course takes over (Router.Moving).
///
/// A guess goes to the router as `facing`; with no guess the route is asked for as before.
enum StartDirection {
    enum Source: String { case gps, parked, phone, none }

    /// What a trip's first route request carries.
    struct Departure: Equatable {
        var moving: Router.Moving?
        var facing: Int?
        var source: Source

        static let unknown = Departure(moving: nil, facing: nil, source: .none)
    }

    /// The phone's guess at the car's heading. `calibrated`: turned by a learned mount offset.
    struct PhoneGuess: Equatable {
        let heading: Double
        let calibrated: Bool
    }

    /// Below this, GPS movement can be a car backing out of its space: a course opposite the
    /// guess is the car reversing, not the way it will drive.
    static let reversingBelow: CLLocationSpeed = 3

    static func choose(fix: CLLocation, parked: Double?, phone: PhoneGuess?) -> Departure {
        let guess: (heading: Double, source: Source)? = {
            switch (parked, phone) {
            case let (p?, ph?):
                // The parked course wins, unless a phone in a learned mount says otherwise
                // (the car may have been turned round since, or parked on the other side).
                return ph.calibrated && angle(p, ph.heading) > 90 ? (ph.heading, .phone) : (p, .parked)
            case let (p?, nil): return (p, .parked)
            case let (nil, ph?): return (ph.heading, .phone)
            case (nil, nil): return nil
            }
        }()
        if let moving = Router.Moving(fix) {
            if fix.speed < reversingBelow, let guess, angle(Double(moving.bearing), guess.heading) > 135 {
                return Departure(moving: nil, facing: whole(guess.heading), source: guess.source)
            }
            return Departure(moving: moving, facing: nil, source: .gps)
        }
        guard let guess else { return .unknown }
        return Departure(moving: nil, facing: whole(guess.heading), source: guess.source)
    }

    /// The smaller angle between two headings, 0–180°.
    static func angle(_ a: Double, _ b: Double) -> Double { abs(turn(from: a, to: b)) }

    /// The signed turn from `a` to `b`, −180…180°.
    static func turn(from a: Double, to b: Double) -> Double {
        let d = (b - a).truncatingRemainder(dividingBy: 360)
        return d > 180 ? d - 360 : d < -180 ? d + 360 : d
    }

    static func normalised(_ h: Double) -> Double {
        let r = h.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    static func whole(_ h: Double) -> Int { Int(normalised(h).rounded()) % 360 }
}

// MARK: 2. Where the car was parked

/// The last fix at driving speed: where the car was and which way it was going. A trip that
/// starts close to it most likely starts facing the same way (parked on the street).
struct ParkedSpot: Codable, Equatable {
    var latitude: Double
    var longitude: Double
    var course: Double
    var at: Date
}

enum ParkedMemory {
    static let key = "startDirection.parked.v1"
    /// Driving, not walking or rolling into the space.
    static let minSpeed: CLLocationSpeed = 2.5
    /// The space is usually within a few car lengths of the last fix at speed.
    static let near: CLLocationDistance = 60
    static let maxAge: TimeInterval = 14 * 24 * 3600

    static func remember(_ fix: CLLocation, now: Date = .now, in d: UserDefaults = .standard) {
        guard fix.speed >= minSpeed, fix.course >= 0, fix.courseAccuracy <= 30,
              now.timeIntervalSince(fix.timestamp) < 10 else { return }
        if let last = spot(in: d), now.timeIntervalSince(last.at) < 2 { return }
        let spot = ParkedSpot(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude,
                              course: fix.course, at: now)
        if let data = try? JSONEncoder().encode(spot) { d.set(data, forKey: key) }
    }

    /// The course the car was parked on, if this fix is where it was parked.
    static func facing(at fix: CLLocation, now: Date = .now, in d: UserDefaults = .standard) -> Double? {
        guard let spot = spot(in: d), now.timeIntervalSince(spot.at) <= maxAge else { return nil }
        let there = CLLocation(latitude: spot.latitude, longitude: spot.longitude)
        let slack = min(max(fix.horizontalAccuracy, 0), 40)
        return fix.distance(from: there) <= near + slack ? spot.course : nil
    }

    static func spot(in d: UserDefaults = .standard) -> ParkedSpot? {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(ParkedSpot.self, from: $0) }
    }
}

// MARK: 3. The phone

/// The phone's heading from Core Motion's attitude, in a reference frame with x to north
/// (true or magnetic), y to west and z up.
enum PhoneFacing {
    /// The phone counts as standing up (mount, hand) when gravity is at most this much along
    /// its screen axis: then the car's forward is out of the back; flatter, out of the top.
    static let uprightBelow = 0.75

    /// The heading (0–360°, clockwise from north) the phone points the car, or nil when the
    /// attitude can't say (the chosen axis points nearly straight up or down).
    ///
    /// `gravity` (the phone's axes, as CMDeviceMotion gives it) also settles which way the
    /// quaternion turns: the attitude must map the phone's frame to the reference frame such
    /// that "down" comes out as `gravity`. Either convention is tried, so a wrong guess about
    /// Core Motion's cannot point the car backwards; neither matching gives no reading.
    static func heading(quaternion q: simd_quatd, gravity g: SIMD3<Double>) -> Double? {
        let r = simd_double3x3(q)
        let down = SIMD3<Double>(0, 0, -1)
        let g = simd_normalize(g)
        let phoneToWorld: simd_double3x3
        if simd_dot(r.transpose * down, g) > 0.9 { phoneToWorld = r }
        else if simd_dot(r * down, g) > 0.9 { phoneToWorld = r.transpose }
        else { return nil }
        let axis = abs(g.z) <= uprightBelow ? SIMD3<Double>(0, 0, -1) : SIMD3<Double>(0, 1, 0)
        let v = phoneToWorld * axis
        guard (v.x * v.x + v.y * v.y).squareRoot() > 0.3 else { return nil }
        return StartDirection.normalised(atan2(-v.y, v.x) * 180 / .pi)
    }

    /// A compass worth using: calibrated at least a little, and a field the strength of the
    /// Earth's (~25–65 µT). A magnetic mount or the car's steel shows up as far more or less.
    static func trusted(fieldMicroteslas f: SIMD3<Double>, calibration: Int) -> Bool {
        let strength = simd_length(f)
        return calibration >= 0 && (20...70).contains(strength)
    }
}

// MARK: 4. The mount

/// Car heading minus phone heading, learned while driving straight, for one phone position
/// (its gravity in its own axes). The phone moved to another position starts over.
struct MountOffset: Codable, Equatable {
    var pose: [Double]
    var offset: Double
    var samples: Int

    static let key = "startDirection.mount.v1"
    /// Same position: gravity within this many degrees.
    static let samePose = 20.0
    /// Samples (one a second, driving straight) before the offset is used.
    static let minSamples = 8

    static func learning(_ current: MountOffset?, car: Double, phone: Double, pose: SIMD3<Double>) -> MountOffset {
        let sample = StartDirection.turn(from: phone, to: car)
        guard let current, current.matches(pose) else {
            return MountOffset(pose: [pose.x, pose.y, pose.z], offset: sample, samples: 1)
        }
        let weight = 1 / Double(min(current.samples + 1, 20))
        let offset = StartDirection.turn(from: 0, to: current.offset + StartDirection.turn(from: current.offset, to: sample) * weight)
        return MountOffset(pose: current.pose, offset: offset, samples: current.samples + 1)
    }

    func matches(_ pose: SIMD3<Double>) -> Bool {
        guard self.pose.count == 3 else { return false }
        let a = simd_normalize(SIMD3(self.pose[0], self.pose[1], self.pose[2])), b = simd_normalize(pose)
        return acos(min(1, max(-1, simd_dot(a, b)))) * 180 / .pi <= Self.samePose
    }

    /// The offset for the phone in this position, once learned.
    func offset(for pose: SIMD3<Double>) -> Double? {
        samples >= Self.minSamples && matches(pose) ? offset : nil
    }

    static func load(from d: UserDefaults = .standard) -> MountOffset? {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(MountOffset.self, from: $0) }
    }

    func save(to d: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { d.set(data, forKey: Self.key) }
    }
}

// MARK: Live

/// Reads the phone's attitude (5 a second, only while the app is in use or a trip runs),
/// remembers where the car parks and learns the mount; `departure(at:)` is what a trip's
/// first route request carries. Nothing on the simulator, under tests or the demo.
@MainActor
final class StartDirectionService {
    struct Reading {
        let heading: Double
        let pose: SIMD3<Double>
        let trusted: Bool
        let at: Date
    }

    private let motion = CMMotionManager()
    private(set) var latest: Reading?
    private var mount = MountOffset.load()
    private var lastCourse: (course: Double, at: Date)?
    private var unsaved = 0

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        // True north when Core Motion can get it (it uses the location); magnetic otherwise —
        // New York's ~13° of declination is well inside the ±90° the router allows.
        let frame: CMAttitudeReferenceFrame = frames.contains(.xTrueNorthZVertical) ? .xTrueNorthZVertical
            : frames.contains(.xMagneticNorthZVertical) ? .xMagneticNorthZVertical : []
        guard !frame.isEmpty else { return }
        motion.deviceMotionUpdateInterval = 0.2
        motion.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] m, _ in
            guard let m else { return }
            MainActor.assumeIsolated { self?.read(m) }
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        latest = nil
        saveMount()
    }

    private func read(_ m: CMDeviceMotion) {
        let q = m.attitude.quaternion
        let g = SIMD3(m.gravity.x, m.gravity.y, m.gravity.z)
        guard let h = PhoneFacing.heading(quaternion: simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w), gravity: g) else { return }
        let f = m.magneticField
        let trusted = PhoneFacing.trusted(fieldMicroteslas: SIMD3(f.field.x, f.field.y, f.field.z),
                                          calibration: Int(f.accuracy.rawValue))
        // Smoothed over about a second, as a unit vector so 359° and 1° average to 0°.
        let heading: Double, pose: SIMD3<Double>
        if let prev = latest, Date().timeIntervalSince(prev.at) < 1 {
            heading = StartDirection.normalised(prev.heading + StartDirection.turn(from: prev.heading, to: h) * 0.3)
            pose = prev.pose + (g - prev.pose) * 0.3
        } else {
            heading = h
            pose = g
        }
        latest = Reading(heading: heading, pose: pose, trusted: trusted, at: Date())
    }

    /// The phone's guess at the car's heading right now.
    var phoneGuess: StartDirection.PhoneGuess? {
        guard let r = latest, r.trusted, Date().timeIntervalSince(r.at) < 2 else { return nil }
        if let off = mount?.offset(for: r.pose) {
            return .init(heading: StartDirection.normalised(r.heading + off), calibrated: true)
        }
        return .init(heading: r.heading, calibrated: false)
    }

    func departure(at fix: CLLocation) -> StartDirection.Departure {
        StartDirection.choose(fix: fix, parked: ParkedMemory.facing(at: fix), phone: phoneGuess)
    }

    /// Every GPS fix: remember the last one at driving speed; while a trip runs and the car
    /// drives straight, learn how the phone sits relative to it.
    func observe(_ fix: CLLocation, driving: Bool) {
        ParkedMemory.remember(fix)
        defer { lastCourse = fix.course >= 0 ? (fix.course, fix.timestamp) : nil }
        guard driving, fix.speed >= 5, fix.course >= 0, (0...15).contains(fix.courseAccuracy),
              let last = lastCourse, fix.timestamp.timeIntervalSince(last.at) < 2.5,
              StartDirection.angle(last.course, fix.course) < 4,
              let r = latest, r.trusted, Date().timeIntervalSince(r.at) < 1 else { return }
        mount = MountOffset.learning(mount, car: fix.course, phone: r.heading, pose: r.pose)
        unsaved += 1
        if unsaved >= 5 { saveMount() }
    }

    private func saveMount() {
        guard unsaved > 0 else { return }
        mount?.save()
        unsaved = 0
    }
}
