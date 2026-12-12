import Foundation

/// GPX import: trkpt, rtept and wpt, with <ele> and <time> when present. The same rules as the web
/// console: keep the timestamps so playback follows the recording, downsample absurd files.
enum GPX {
    static let maxPoints = 5_000

    static func parse(_ data: Data) throws -> [RouteVertex] {
        let parser = Parser()
        return try parser.parse(data)
    }

    static func parse(url: URL) throws -> [RouteVertex] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try parse(Data(contentsOf: url))
    }

    private final class Parser: NSObject, XMLParserDelegate {
        private var vertices: [RouteVertex] = []
        private var latitude: Double?
        private var longitude: Double?
        private var altitude: Double?
        private var time: Double?
        private var text = ""
        private var inPoint = false
        private var failure: Error?

        private let withFraction: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()

        private let plain: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter
        }()

        func parse(_ data: Data) throws -> [RouteVertex] {
            let parser = XMLParser(data: data)
            parser.delegate = self
            guard parser.parse() || !vertices.isEmpty else {
                throw parser.parserError ?? NSError(domain: "iap2loc.gpx", code: 1,
                                                    userInfo: [NSLocalizedDescriptionKey: L10n.text("这个 GPX 无法解析")])
            }
            guard vertices.count >= 2 else {
                throw NSError(domain: "iap2loc.gpx", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: L10n.text("这个 GPX 里没有可用的轨迹点（至少需要两个）")])
            }
            return Parser.downsample(vertices)
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            switch elementName {
            case "trkpt", "rtept", "wpt":
                inPoint = true
                latitude = Double(attributeDict["lat"] ?? "")
                longitude = Double(attributeDict["lon"] ?? "")
                altitude = nil
                time = nil
            case "ele", "time":
                text = ""
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            switch elementName {
            case "ele":
                if inPoint { altitude = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            case "time":
                if inPoint {
                    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let date = withFraction.date(from: value) ?? plain.date(from: value)
                    time = date?.timeIntervalSince1970
                }
            case "trkpt", "rtept", "wpt":
                if let latitude, let longitude,
                   abs(latitude) <= 90, abs(longitude) <= 180 {
                    vertices.append(RouteVertex(GeoPoint(latitude, longitude, altitude), time))
                }
                inPoint = false
                latitude = nil
                longitude = nil
            default:
                break
            }
        }

        private static func downsample(_ vertices: [RouteVertex]) -> [RouteVertex] {
            guard vertices.count > maxPoints else { return vertices }
            let step = Double(vertices.count) / Double(maxPoints)
            var result: [RouteVertex] = []
            result.reserveCapacity(maxPoints)
            for index in 0..<maxPoints {
                let source = min(vertices.count - 1, Int(Double(index) * step))
                result.append(vertices[source])
            }
            return result
        }
    }
}
