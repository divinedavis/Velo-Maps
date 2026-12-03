import Foundation
import CoreLocation
import UIKit

/// A street closure from New York City's permitted-events list (parades, street fairs, block
/// parties, film shoots that close a street), as our routing server sends it with a route
/// (owner, 11/28: "the parade should reroute people"). The server already asked our router to
/// avoid these; the app draws them and, mid-drive, reroutes if one comes up ahead.
struct CityClosure: Equatable {
    /// The event's name as the city lists it ("99th Annual Macys Thanksgiving Day Parade").
    let name: String
    /// Until when (NYC local time, "2026-11-26T12:00"), as the permit says.
    let until: String
    /// Each closed block, corner to corner.
    let lines: [[CLLocationCoordinate2D]]

    static func == (a: CityClosure, b: CityClosure) -> Bool {
        a.name == b.name && a.until == b.until && a.lines.count == b.lines.count
            && zip(a.lines, b.lines).allSatisfy { l, m in
                l.count == m.count && zip(l, m).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
            }
    }

    /// "until 12 PM", or "" when the time can't be read.
    var untilText: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "America/New_York")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        guard let d = f.date(from: until) else { return "" }
        let out = DateFormatter()
        out.timeZone = f.timeZone
        out.dateFormat = Calendar.current.component(.minute, from: d) == 0 ? "h a" : "h:mm a"
        return "until \(out.string(from: d))"
    }
}

/// The server's "velo_closures" JSON.
struct VeloClosure: Decodable {
    let name: String
    let until: String
    let lines: [[[Double]]]          // [[lat, lon], …] per block

    var closure: CityClosure {
        CityClosure(name: name, until: until, lines: lines.map { $0.compactMap { p in
            p.count == 2 ? CLLocationCoordinate2D(latitude: p[0], longitude: p[1]) : nil
        } }.filter { $0.count >= 2 })
    }
}

/// The server's list of every closure on now (GET /route/closures).
struct VeloClosureList: Decodable {
    let velo_closures: [VeloClosure]
}

enum ClosureCheck {
    /// Closed streets are yellow lines wherever the map draws them (owner, 11/28: "Make them
    /// yellow lines"), on a darker edge so the yellow still reads on the light map.
    static let yellow = UIColor(red: 1, green: 0.80, blue: 0, alpha: 1)
    static let edge = UIColor(red: 0.42, green: 0.30, blue: 0, alpha: 0.85)

    /// Close enough to New York City for its closures to matter (the list is NYC only).
    static func nearNYC(_ c: CLLocationCoordinate2D) -> Bool {
        CLLocation(latitude: c.latitude, longitude: c.longitude)
            .distance(from: CLLocation(latitude: 40.7128, longitude: -74.0060)) < 60_000
    }

    /// `base` plus the closures in `extra` it doesn't have already (none drawn twice).
    static func merged(_ base: [CityClosure], _ extra: [CityClosure]) -> [CityClosure] {
        base + extra.filter { !base.contains($0) }
    }

    /// `-demoClosures YES` (previews): a closed street fair two blocks north of `c`.
    static func demo(near c: CLLocationCoordinate2D) -> [CityClosure] {
        let a = c.offset(by: 250, bearing: 0)
        let w = a.offset(by: 130, bearing: 270), e = a.offset(by: 130, bearing: 90)
        return [CityClosure(name: "Street fair", until: "", lines: [[w, e], [e, e.offset(by: 180, bearing: 0)]])]
    }

    /// A closed block's middle within this many metres of the route = the route uses it.
    static let onRoute: CLLocationDistance = 15
    /// Only closures at least this far ahead count (the one being driven out of doesn't).
    static let minAhead: CLLocationDistance = 40

    /// The first closure the rest of `route` (from `distance` on) drives through, if any.
    static func ahead(on route: Route, from distance: CLLocationDistance, in closures: [CityClosure]) -> CityClosure? {
        guard route.length > 0 else { return nil }
        var first: (CityClosure, CLLocationDistance)?
        for c in closures {
            for line in c.lines {
                let mid = middle(of: line)
                let s = route.snap(mid, near: distance, behind: 0, ahead: .infinity)
                if s.offBy <= onRoute, s.distance - distance >= minAhead, s.distance < (first?.1 ?? .infinity) {
                    first = (c, s.distance)
                }
            }
        }
        return first?.0
    }

    /// Does `route` (from its start) drive past `spot`?
    static func passes(_ route: Route, _ spot: CLLocationCoordinate2D) -> Bool {
        route.length > 0 && route.snap(spot, near: 0, behind: 0, ahead: .infinity).offBy <= onRoute
    }

    /// The point halfway along a block.
    static func middle(of line: [CLLocationCoordinate2D]) -> CLLocationCoordinate2D {
        guard line.count >= 2 else { return line.first ?? .init() }
        let lens = zip(line, line.dropFirst()).map { CLLocation(latitude: $0.latitude, longitude: $0.longitude)
            .distance(from: CLLocation(latitude: $1.latitude, longitude: $1.longitude)) }
        var goal = lens.reduce(0, +) / 2
        for (i, l) in lens.enumerated() {
            if goal <= l, l > 0 {
                let t = goal / l, a = line[i], b = line[i + 1]
                return .init(latitude: a.latitude + (b.latitude - a.latitude) * t,
                             longitude: a.longitude + (b.longitude - a.longitude) * t)
            }
            goal -= l
        }
        return line[line.count - 1]
    }

    /// One line for the route preview: "Avoids road closures: Macy's parade, until 12 PM".
    static func note(_ closures: [CityClosure]) -> String? {
        var names: [String] = []
        for c in closures where !names.contains(c.name) { names.append(c.name) }
        guard let first = names.first else { return nil }
        let until = closures.first { $0.name == first }?.untilText ?? ""
        let more = names.count > 1 ? " +\(names.count - 1) more" : ""
        return "Avoids road closures: \(first)\(until.isEmpty ? "" : ", \(until)")\(more)"
    }
}
