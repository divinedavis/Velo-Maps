import Foundation
import CoreLocation

/// Road reports every rider sees (owner, 12/3: "lets make them for all users"). Our droplet's
/// /reports service (server/reports) keeps them: a kind and a spot, no account, no text. The
/// phone sends a random per-install id (stored hashed there) so the server can rate-limit,
/// tell a second rider's confirmation from your own repeat tap, and let you take your own
/// report down.
///
/// Requests are bounded: one per report you make, one "not there" per answer, and a fetch of
/// the road ahead every `refreshEvery` while driving.
enum SharedReports {
    static let base = URL(string: "https://velomaps.104.236.120.144.sslip.io/reports")!
    static let refreshEvery: TimeInterval = 120
    /// Degrees per side the server accepts (its MAX_BOX).
    static let maxBox = 0.6

    /// Off under tests, the scripted demo, fixed-location UI tests and without the app token:
    /// tests never post to (or read from) what real riders see.
    static var enabled: Bool {
        let d = UserDefaults.standard
        return !AppSecrets.voiceToken.isEmpty && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            && d.string(forKey: "demo") == nil && d.string(forKey: "mockLocation") == nil
    }

    /// A random id made once per install; never tied to an account or the phone itself.
    static var device: String {
        let key = "reports.device"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    struct Remote: Decodable, Equatable {
        let id: String
        let kind: String
        let lat: Double
        let lon: Double
        let age_s: Int
        let confirmations: Int

        var reportKind: ReportKind? { SharedReports.kind(named: kind) }
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
        /// The same id as a UUID, so the map keeps one marker per report across refreshes.
        var localID: UUID { SharedReports.localID(for: id) }
    }

    static func name(of kind: ReportKind) -> String {
        switch kind {
        case .pothole: "pothole"
        case .police: "police"
        case .accident: "accident"
        case .closure: "closure"
        }
    }

    static func kind(named name: String) -> ReportKind? {
        ReportKind.allCases.first { self.name(of: $0) == name }
    }

    /// The server's 32-hex id → a UUID (same bytes), or a fresh one if it isn't hex.
    static func localID(for serverID: String) -> UUID {
        let h = Array(serverID)
        guard h.count == 32 else { return UUID() }
        let s = "\(String(h[0..<8]))-\(String(h[8..<12]))-\(String(h[12..<16]))-\(String(h[16..<20]))-\(String(h[20..<32]))"
        return UUID(uuidString: s) ?? UUID()
    }

    /// The box around the next stretch of the drive (up to `maxBox` on a side, centred on
    /// where the car is when the route ahead is longer than that).
    static func box(around points: [CLLocationCoordinate2D], margin: Double = 0.01) -> (Double, Double, Double, Double)? {
        guard let first = points.first else { return nil }
        var s = first.latitude, n = first.latitude, w = first.longitude, e = first.longitude
        for p in points {
            let ns = min(s, p.latitude), nn = max(n, p.latitude), nw = min(w, p.longitude), ne = max(e, p.longitude)
            if nn - ns + 2 * margin > maxBox || ne - nw + 2 * margin > maxBox { break }
            s = ns; n = nn; w = nw; e = ne
        }
        return (s - margin, w - margin, n + margin, e + margin)
    }

    static func parse(_ data: Data) throws -> [Remote] {
        struct List: Decodable { let reports: [Remote] }
        return try JSONDecoder().decode(List.self, from: data).reports.filter { $0.reportKind != nil }
    }

    private static func request(_ url: URL, method: String = "GET", body: [String: Any]? = nil) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 8
        req.setValue(AppSecrets.voiceToken, forHTTPHeaderField: "X-Velo-App")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    /// Send a report; the server's id for it (nil when offline, over the limit or disabled).
    static func post(_ kind: ReportKind, at c: CLLocationCoordinate2D) async -> String? {
        guard enabled else { return nil }
        let req = request(base, method: "POST", body: ["kind": name(of: kind), "lat": c.latitude,
                                                       "lon": c.longitude, "device": device])
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              [200, 201].contains((resp as? HTTPURLResponse)?.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["id"] as? String
    }

    /// Every live report in the box (nil when it couldn't be fetched: keep what's shown).
    static func fetch(box: (Double, Double, Double, Double)) async -> [Remote]? {
        guard enabled else { return nil }
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "bbox", value: String(format: "%.5f,%.5f,%.5f,%.5f", box.0, box.1, box.2, box.3))]
        guard let (data, resp) = try? await URLSession.shared.data(for: request(c.url!)),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? parse(data)
    }

    /// "Not there any more" (or taking back your own report).
    static func gone(_ serverID: String) async {
        guard enabled, serverID.count == 32 else { return }
        _ = try? await URLSession.shared.data(for: request(base.appendingPathComponent(serverID).appendingPathComponent("gone"),
                                                           method: "POST", body: ["device": device]))
    }
}
