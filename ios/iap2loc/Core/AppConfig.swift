import Foundation

struct Favorite: Identifiable, Equatable {
    var id: String
    var name: String
    var latitude: Double
    var longitude: Double
    var altitude: Double?
    var accuracy: Double?
    var route: [RouteVertex]? = nil
    var pathSpeedMps: Double? = nil
    var pathLoop: Bool? = nil
    var pathSpeedJitterMps: Double? = nil
    var pathSpeedProfile: String? = nil
    var pathRealism: Bool? = nil

    var coordinate: GeoPoint { GeoPoint(latitude, longitude, altitude) }
}

/// The single settings file: accessory identity and saved points. Same file format as the desktop
/// iap2loc.json, so a config can be copied between the two.
///
/// The serial rotates on every start, because iOS keeps per-accessory location state and drops
/// fixes from an accessory whose last known position is far away.
final class AppConfig {
    let file: URL
    private let gate = NSLock()

    private(set) var randomizeIdentity = true
    private(set) var randomizeAdapter = true
    private(set) var accessory = AccessoryProfile.standard
    private var favorites: [Favorite] = []

    /// Runtime switch for --fixed-identity; never written to the file.
    var rotateIdentityOnStart = true
    /// Runtime switch for --fixed-adapter; never written to the file.
    var useAdapterOverride = true

    var effectiveProfile: AccessoryProfile {
        gate.lock()
        defer { gate.unlock() }
        return effectiveProfileLocked()
    }

    var favoritesSnapshot: [Favorite] {
        gate.lock()
        defer { gate.unlock() }
        return favorites
    }

    private init(file: URL) {
        self.file = file
    }

    static func load(_ url: URL) -> AppConfig {
        let config = AppConfig(file: url)
        defer { config.normalizeManufacturer() }
        do {
            guard FileManager.default.fileExists(atPath: url.path) else { return config }
            let data = try Data(contentsOf: url)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ConfigError.notAnObject
            }
            if let value = root["randomizeIdentity"] as? Bool { config.randomizeIdentity = value }
            if let value = root["randomizeAdapter"] as? Bool { config.randomizeAdapter = value }
            if let node = root["accessory"] as? [String: Any] {
                config.accessory = AccessoryProfile(
                    name: node["name"] as? String ?? "",
                    model: node["model"] as? String ?? "",
                    manufacturer: node["manufacturer"] as? String ?? "",
                    serial: node["serial"] as? String ?? "",
                    firmware: node["firmware"] as? String ?? "",
                    hardware: node["hardware"] as? String ?? "",
                    adapterAddress: node["adapterAddress"] as? String
                ).sanitized()
            }
            if let list = root["favorites"] as? [[String: Any]] {
                config.favorites = list.compactMap { AppConfig.readFavorite($0) }
            }
        } catch {
            Log.warn(L10n.text("配置文件无法读取，改用默认值：\(error.localizedDescription)"))
        }
        return config
    }

    /// Migrate only the advertised manufacturer; keep serial, model and imported material intact.
    private func normalizeManufacturer() {
        gate.lock()
        defer { gate.unlock() }
        guard accessory.manufacturer != "iap2loc" else { return }
        accessory.manufacturer = "iap2loc"
        saveLocked()
    }

    /// Rotates the identity and fills in the adapter address on first run, then persists both.
    func prepareForRun(localAdapter: Bytes?) {
        gate.lock()
        defer { gate.unlock() }
        if randomizeIdentity && rotateIdentityOnStart { accessory = accessory.rotate() }

        if randomizeAdapter && useAdapterOverride && accessory.adapterOverride() == nil {
            accessory.adapterAddress = AccessoryProfile.randomAdapterAddress(localAdapter)
        }

        Log.info(L10n.text("配置 \(file.path)"))
        let profile = effectiveProfileLocked()
        Log.info(L10n.text("配件身份 \(profile.serial)，蓝牙地址 \(profile.adapterAddress ?? L10n.text("本机"))"))
        saveLocked()
    }

    /// Rotates the identity and the reported adapter address together, then persists both.
    func rotateIdentity(localAdapter: Bytes?) -> AccessoryProfile {
        gate.lock()
        defer { gate.unlock() }
        var next = accessory.rotate()
        if randomizeAdapter && useAdapterOverride {
            next.adapterAddress = AccessoryProfile.randomAdapterAddress(localAdapter)
        }
        accessory = next
        saveLocked()
        return effectiveProfileLocked()
    }

    /// Settings screen: the switches that live in the file.
    func update(randomizeIdentity: Bool? = nil, randomizeAdapter: Bool? = nil, adapterAddress: String? = nil) {
        gate.lock()
        defer { gate.unlock() }
        if let randomizeIdentity { self.randomizeIdentity = randomizeIdentity }
        if let randomizeAdapter { self.randomizeAdapter = randomizeAdapter }
        if let adapterAddress { accessory.adapterAddress = adapterAddress.isEmpty ? nil : adapterAddress }
        saveLocked()
    }

    @discardableResult
    func addFavorite(name: String?, latitude: Double, longitude: Double, altitude: Double?, accuracy: Double?,
                     route: [RouteVertex]? = nil, pathSpeedMps: Double? = nil, pathLoop: Bool? = nil,
                     pathSpeedJitterMps: Double? = nil, pathSpeedProfile: String? = nil, pathRealism: Bool? = nil) -> Favorite {
        let favorite = Favorite(
            id: AppConfig.newId(),
            name: {
                let trimmed = name?.trimmingCharacters(in: .whitespaces) ?? ""
                return trimmed.isEmpty ? AppConfig.label(latitude, longitude) : trimmed
            }(),
            latitude: latitude,
            longitude: longitude,
            altitude: altitude,
            accuracy: accuracy, route: route, pathSpeedMps: pathSpeedMps, pathLoop: pathLoop,
            pathSpeedJitterMps: pathSpeedJitterMps, pathSpeedProfile: pathSpeedProfile, pathRealism: pathRealism
        )

        gate.lock()
        favorites.insert(favorite, at: 0)
        while favorites.count > 200 { favorites.removeLast() }
        saveLocked()
        gate.unlock()
        return favorite
    }

    @discardableResult
    func removeFavorite(id: String) -> Bool {
        gate.lock()
        defer { gate.unlock() }
        let before = favorites.count
        favorites.removeAll { $0.id == id }
        let removed = favorites.count != before
        if removed { saveLocked() }
        return removed
    }

    func save() {
        gate.lock()
        saveLocked()
        gate.unlock()
    }

    // MARK: - Persistence

    private func effectiveProfileLocked() -> AccessoryProfile {
        var profile = accessory
        if !(randomizeAdapter && useAdapterOverride) { profile.adapterAddress = nil }
        return profile
    }

    private func saveLocked() {
        do {
            let data = try encodedDataLocked()
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            Log.warn(L10n.text("配置保存失败（\(file.path)）：\(error.localizedDescription)"))
        }
    }

    func exportData() throws -> Data {
        gate.lock()
        defer { gate.unlock() }
        return try encodedDataLocked()
    }

    /// Validate and persist before changing live state; failed imports leave the old file intact.
    func importData(_ data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let identity = root["randomizeIdentity"] as? Bool,
              let adapter = root["randomizeAdapter"] as? Bool,
              let node = root["accessory"] as? [String: Any],
              let list = root["favorites"] as? [[String: Any]], list.count <= 200 else {
            throw ConfigError.notAnObject
        }
        let fields = ["name", "model", "manufacturer", "serial", "firmware", "hardware"]
        guard fields.allSatisfy({ node[$0] is String }) else { throw ConfigError.notAnObject }
        let imported = list.compactMap(Self.readFavorite)
        guard imported.count == list.count,
              Set(imported.map(\.id)).count == imported.count,
              imported.allSatisfy({ $0.latitude.isFinite && $0.longitude.isFinite && abs($0.latitude) <= 90 && abs($0.longitude) <= 180 }) else {
            throw ConfigError.notAnObject
        }
        let profile = AccessoryProfile(name: node["name"] as! String, model: node["model"] as! String,
            manufacturer: node["manufacturer"] as! String, serial: node["serial"] as! String,
            firmware: node["firmware"] as! String, hardware: node["hardware"] as! String,
            adapterAddress: node["adapterAddress"] as? String).sanitized()
        gate.lock()
        defer { gate.unlock() }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        randomizeIdentity = identity
        randomizeAdapter = adapter
        accessory = profile
        accessory.manufacturer = "iap2loc"
        favorites = imported
    }

    private func encodedDataLocked() throws -> Data {
            let profile = accessory
            let adapter: Any = profile.adapterAddress as Any? ?? NSNull()
            let root: [String: Any] = [
                "randomizeIdentity": randomizeIdentity,
                "randomizeAdapter": randomizeAdapter,
                "accessory": [
                    "name": profile.name,
                    "model": profile.model,
                    "manufacturer": profile.manufacturer,
                    "serial": profile.serial,
                    "firmware": profile.firmware,
                    "hardware": profile.hardware,
                    "adapterAddress": adapter,
                ],
                "favorites": favorites.map { favorite in
                    var node: [String: Any] = [
                        "id": favorite.id,
                        "name": favorite.name,
                        "latitude": favorite.latitude,
                        "longitude": favorite.longitude,
                        "altitude": favorite.altitude as Any? ?? NSNull(),
                        "accuracy": favorite.accuracy as Any? ?? NSNull(),
                    ]
                    if let route = favorite.route {
                        node["route"] = route.map { vertex in
                            ["latitude": vertex.point.latitude, "longitude": vertex.point.longitude,
                             "altitude": vertex.point.altitude as Any? ?? NSNull(),
                             "timeSeconds": vertex.timeSeconds as Any? ?? NSNull()] as [String: Any]
                        }
                        node["pathSpeedMps"] = favorite.pathSpeedMps as Any? ?? NSNull()
                        node["pathLoop"] = favorite.pathLoop as Any? ?? NSNull()
                        node["pathSpeedJitterMps"] = favorite.pathSpeedJitterMps as Any? ?? NSNull()
                        node["pathSpeedProfile"] = favorite.pathSpeedProfile as Any? ?? NSNull()
                        node["pathRealism"] = favorite.pathRealism as Any? ?? NSNull()
                    }
                    return node
                },
            ]

            return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])

    }

    private static func readFavorite(_ node: [String: Any]) -> Favorite? {
        guard let latitude = number(node["latitude"]), let longitude = number(node["longitude"]) else { return nil }
        var route: [RouteVertex]?
        if let value = node["route"], !(value is NSNull) {
            guard let vertices = value as? [[String: Any]], !vertices.isEmpty,
                  vertices.count <= LocationTarget.maxRoutePoints else { return nil }
            var parsed: [RouteVertex] = []
            for vertex in vertices {
                guard let latitude = number(vertex["latitude"]), let longitude = number(vertex["longitude"]),
                      latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
                parsed.append(RouteVertex(GeoPoint(latitude, longitude, number(vertex["altitude"])), number(vertex["timeSeconds"])))
            }
            route = parsed
        }
        return Favorite(
            id: node["id"] as? String ?? newId(),
            name: node["name"] as? String ?? label(latitude, longitude),
            latitude: latitude,
            longitude: longitude,
            altitude: number(node["altitude"]),
            accuracy: number(node["accuracy"]), route: route,
            pathSpeedMps: number(node["pathSpeedMps"]), pathLoop: node["pathLoop"] as? Bool,
            pathSpeedJitterMps: number(node["pathSpeedJitterMps"]), pathSpeedProfile: node["pathSpeedProfile"] as? String, pathRealism: node["pathRealism"] as? Bool
        )
    }

    private static func number(_ any: Any?) -> Double? {
        if let value = any as? Double { return value }
        if let value = any as? Int { return Double(value) }
        if let value = any as? NSNumber { return value.doubleValue }
        return nil
    }

    private static func newId() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
    }

    private static func label(_ latitude: Double, _ longitude: Double) -> String {
        String(format: "%.4f, %.4f", latitude, longitude)
    }
}

enum ConfigError: LocalizedError {
    case notAnObject

    var errorDescription: String? { L10n.text("配置格式无效，请选择桌面版或 iOS 导出的 iap2loc.json。") }
}
