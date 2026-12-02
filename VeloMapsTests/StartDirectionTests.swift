import Testing
import Foundation
import CoreLocation
import simd
@testable import VeloMaps

/// Which way a parked car faces when a trip starts (owner, 12/2): one-way streets (the
/// server), where it parked, the phone and its learned mount, then the GPS from walking speed.
@Suite("Start direction")
@MainActor
struct StartDirectionTests {
    private let here = CLLocationCoordinate2D(latitude: 40.7850, longitude: -73.9700)

    private func fix(speed: Double = 0, course: Double = -1, courseAccuracy: Double = -1,
                     at coordinate: CLLocationCoordinate2D? = nil, accuracy: Double = 10, time: Date = .now) -> CLLocation {
        CLLocation(coordinate: coordinate ?? here, altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 5,
                   course: course, courseAccuracy: courseAccuracy, speed: speed, speedAccuracy: 1, timestamp: time)
    }

    private func defaults() -> UserDefaults {
        let name = "StartDirectionTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    // MARK: Choosing

    @Test func movingAtWalkingSpeedTheGPSTakesOver() {
        let walking = StartDirection.choose(fix: fix(speed: 1.5, course: 10), parked: 30, phone: .init(heading: 40, calibrated: true))
        #expect(walking.source == .gps && walking.moving?.bearing == 10 && walking.facing == nil)
        // Slower than walking: the GPS course is noise, the guesses decide.
        let creeping = StartDirection.choose(fix: fix(speed: 1.0, course: 10), parked: 180, phone: nil)
        #expect(creeping.source == .parked && creeping.facing == 180 && creeping.moving == nil)
    }

    @Test func backingOutOfASpaceIsNotTheWayTheCarWillDrive() {
        // Reversing at 2 m/s: the GPS course points behind the car.
        let reversing = StartDirection.choose(fix: fix(speed: 2, course: 0), parked: 180, phone: nil)
        #expect(reversing.source == .parked && reversing.facing == 180 && reversing.moving == nil)
        // Faster than reversing speed, or agreeing with the guess: the GPS.
        #expect(StartDirection.choose(fix: fix(speed: 4, course: 0), parked: 180, phone: nil).source == .gps)
        #expect(StartDirection.choose(fix: fix(speed: 2, course: 170), parked: 180, phone: nil).source == .gps)
    }

    @Test func whereItParkedBeatsAnUnlearnedPhone() {
        let d = StartDirection.choose(fix: fix(), parked: 90, phone: .init(heading: 270, calibrated: false))
        #expect(d.source == .parked && d.facing == 90)
        // A phone in a learned mount that disagrees wins: the car was turned round since.
        let turned = StartDirection.choose(fix: fix(), parked: 90, phone: .init(heading: 270, calibrated: true))
        #expect(turned.source == .phone && turned.facing == 270)
        // Agreeing within 90°: the parked course stands.
        #expect(StartDirection.choose(fix: fix(), parked: 90, phone: .init(heading: 150, calibrated: true)).facing == 90)
    }

    @Test func thePhoneAloneAndNothingAtAll() {
        let phone = StartDirection.choose(fix: fix(), parked: nil, phone: .init(heading: 359.7, calibrated: false))
        #expect(phone.source == .phone && phone.facing == 0)
        #expect(StartDirection.choose(fix: fix(), parked: nil, phone: nil) == .unknown)
    }

    @Test func anglesWrapAroundNorth() {
        #expect(StartDirection.angle(350, 10) == 20)
        #expect(StartDirection.turn(from: 350, to: 10) == 20)
        #expect(StartDirection.turn(from: 10, to: 350) == -20)
        #expect(StartDirection.normalised(-90) == 270)
    }

    // MARK: Where it parked

    @Test func theLastFixAtDrivingSpeedIsWhereItParked() {
        let d = defaults(), t0 = Date()
        ParkedMemory.remember(fix(speed: 8, course: 200, courseAccuracy: 5, time: t0), now: t0, in: d)
        // Walking away afterwards doesn't overwrite it.
        ParkedMemory.remember(fix(speed: 1.3, course: 20, courseAccuracy: 5, time: t0.addingTimeInterval(60)), now: t0.addingTimeInterval(60), in: d)
        #expect(ParkedMemory.facing(at: fix(), now: t0.addingTimeInterval(3600), in: d) == 200)
        // A block away (~110 m), or two weeks later: not where it parked.
        let block = CLLocationCoordinate2D(latitude: here.latitude + 0.001, longitude: here.longitude)
        #expect(ParkedMemory.facing(at: fix(at: block), now: t0, in: d) == nil)
        #expect(ParkedMemory.facing(at: fix(), now: t0.addingTimeInterval(15 * 24 * 3600), in: d) == nil)
    }

    @Test func anUnsureOrStaleCourseIsNotRemembered() {
        let d = defaults(), t0 = Date()
        ParkedMemory.remember(fix(speed: 8, course: 200, courseAccuracy: 60, time: t0), now: t0, in: d)
        ParkedMemory.remember(fix(speed: 8, course: 200, courseAccuracy: 5, time: t0.addingTimeInterval(-60)), now: t0, in: d)
        ParkedMemory.remember(fix(speed: 8, course: -1, time: t0), now: t0, in: d)
        #expect(ParkedMemory.spot(in: d) == nil)
    }

    // MARK: The phone

    /// A quaternion whose rotation maps the phone's axes (x right, y top, z out of the screen)
    /// to these world vectors (x north, y west, z up).
    private func attitude(right: SIMD3<Double>, top: SIMD3<Double>, screen: SIMD3<Double>) -> simd_quatd {
        simd_quatd(simd_double3x3(columns: (right, top, screen)))
    }
    private let north = SIMD3<Double>(1, 0, 0), south = SIMD3<Double>(-1, 0, 0)
    private let west = SIMD3<Double>(0, 1, 0), east = SIMD3<Double>(0, -1, 0), up = SIMD3<Double>(0, 0, 1)

    @Test func aPhoneStandingInAMountPointsOutOfItsBack() throws {
        // Upright, screen to the driver (west), back to the east: the car faces east.
        let q = attitude(right: south, top: up, screen: west)
        let gravity = SIMD3<Double>(0, -1, 0)            // straight down the phone's length
        #expect(try #require(PhoneFacing.heading(quaternion: q, gravity: gravity)).rounded() == 90)
        // The other turning convention gives the same answer, settled by gravity.
        #expect(try #require(PhoneFacing.heading(quaternion: q.conjugate, gravity: gravity)).rounded() == 90)
        // Sideways in a landscape mount, still out of the back.
        let landscape = attitude(right: up, top: north, screen: west)
        #expect(try #require(PhoneFacing.heading(quaternion: landscape, gravity: SIMD3(-1, 0, 0))).rounded() == 90)
    }

    @Test func aPhoneLyingFlatPointsOutOfItsTop() throws {
        // Flat, screen up, top to the north-west.
        let nw = simd_normalize(north + west), ne = simd_normalize(north + east)
        let q = attitude(right: ne, top: nw, screen: up)
        #expect(try #require(PhoneFacing.heading(quaternion: q, gravity: SIMD3(0, 0, -1))).rounded() == 315)
    }

    @Test func anAttitudeThatDisagreesWithGravityGivesNoReading() {
        let q = attitude(right: south, top: up, screen: west)
        #expect(PhoneFacing.heading(quaternion: q, gravity: SIMD3(1, 0, 0)) == nil)
    }

    @Test func aMagneticMountOrSteelMeansNoCompass() {
        #expect(PhoneFacing.trusted(fieldMicroteslas: SIMD3(20, 30, -30), calibration: 1))
        #expect(!PhoneFacing.trusted(fieldMicroteslas: SIMD3(20, 30, -30), calibration: -1), "uncalibrated")
        #expect(!PhoneFacing.trusted(fieldMicroteslas: SIMD3(200, 30, -30), calibration: 2), "a magnet nearby")
        #expect(!PhoneFacing.trusted(fieldMicroteslas: SIMD3(5, 5, -5), calibration: 2), "shielded")
    }

    // MARK: The mount

    @Test func theMountIsLearnedWhileDrivingStraight() throws {
        let pose = SIMD3<Double>(0, -0.9, -0.4)
        var m: MountOffset?
        for i in 0..<10 {   // the phone reads 30° left of the car, give or take
            m = MountOffset.learning(m, car: 10 + Double(i), phone: 340 + Double(i) + (i.isMultiple(of: 2) ? 2 : -2), pose: pose)
        }
        let offset = try #require(m?.offset(for: pose))
        #expect(abs(offset - 30) < 3)
        // Not learned enough yet, or the phone moved: nothing.
        #expect(MountOffset.learning(nil, car: 10, phone: 340, pose: pose).offset(for: pose) == nil)
        #expect(m?.offset(for: SIMD3(0, 0, -1)) == nil)
        // Moved to a new position: starts over there.
        let moved = MountOffset.learning(m, car: 100, phone: 100, pose: SIMD3(0, 0, -1))
        #expect(moved.samples == 1 && moved.offset == 0)
    }

    // MARK: The request

    @Test func aParkedGuessGoesToTheServerAsFacing() {
        let a = CLLocationCoordinate2D(latitude: 40.78, longitude: -73.98), b = CLLocationCoordinate2D(latitude: 40.69, longitude: -73.99)
        let parked = Router.trafficURL(from: a, to: b, moving: nil, facing: 270).absoluteString
        #expect(parked.hasSuffix("&facing=270") && !parked.contains("bearing"))
        // A moving car's course wins.
        let moving = Router.trafficURL(from: a, to: b, moving: Router.Moving(course: 90, speed: 8), facing: 270).absoluteString
        #expect(moving.contains("bearing=90") && !moving.contains("facing"))
    }
}
