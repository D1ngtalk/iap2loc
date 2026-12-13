import Foundation

/// Encodes a fix as the NMEA stream the iPhone expects inside a 0xFFFB LocationInformation
/// message. Only GGA and RMC are ever sent: 0xFFFA can only subscribe to those two.
enum Nmea {
    struct Frame: Equatable {
        let point: GeoPoint
        let accuracy: Double
        let altitude: Double
        let speedMps: Double

        func adoptionRadius(isRoute: Bool) -> Double {
            // Allow two seconds of movement between transmission and Core Location feedback.
            isRoute ? max(5, speedMps * 2) : accuracy
        }
    }

    static let knotsPerMetrePerSecond = 1.94384449

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    static func encode(
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double?,
        bearingDegrees: Double?,
        speedMetersPerSecond: Double?,
        accuracyMeters: Double?,
        quality: Int,
        satellites: Int,
        utc: Date,
        encodedFrame: ((Frame) -> Void)? = nil
    ) -> String {
        precondition(latitude.isFinite && latitude >= -90 && latitude <= 90, "latitude must be within -90..90")
        precondition(longitude.isFinite && longitude >= -180 && longitude <= 180, "longitude must be within -180..180")

        let parts = utcCalendar.dateComponents([.hour, .minute, .second, .day, .month, .year], from: utc)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        let second = parts.second ?? 0
        let time = String(format: "%02d%02d%02d.00", hour, minute, second)
        let date = String(format: "%02d%02d%02d", parts.day ?? 1, parts.month ?? 1, (parts.year ?? 2000) % 100)

        let (latitudeText, latitudeHemisphere, lat) = coordinate(latitude, latitude: true)
        let (longitudeText, longitudeHemisphere, lon) = coordinate(longitude, latitude: false)

        let hdop: Double
        if let accuracyMeters, accuracyMeters.isFinite, accuracyMeters > 0 {
            hdop = min(50.0, max(0.5, accuracyMeters / 5.0))
        } else {
            hdop = 1.0
        }
        let hdopText = fixed(hdop, 1)
        let altitude = altitudeMeters.flatMap { $0.isFinite ? fixed($0, 1) : nil } ?? "0.0"

        var payload = ""

        // Field 6 is the fix quality (0..8) and field 7 the satellites used (0..99).
        let gga = "GPGGA," + time + "," + latitudeText + "," + latitudeHemisphere + "," +
            longitudeText + "," + longitudeHemisphere + "," +
            String(min(8, max(0, quality))) + "," +
            String(format: "%02d", min(99, max(0, satellites))) + "," +
            hdopText + "," + altitude + ",M,0.0,M,,"
        append(&payload, gga)

        let speed: String
        if let speedMetersPerSecond, speedMetersPerSecond.isFinite, speedMetersPerSecond >= 0 {
            speed = fixed(speedMetersPerSecond * knotsPerMetrePerSecond, 2)
        } else {
            speed = "0.00"
        }

        // Use the same HDOP scale and rounding as the outgoing GGA and RMC sentences.
        encodedFrame?(Frame(point: GeoPoint(lat, lon), accuracy: (Double(hdopText) ?? 1) * 5,
                            altitude: Double(altitude) ?? 0, speedMps: (Double(speed) ?? 0) / knotsPerMetrePerSecond))

        // An unknown course stays empty: 0.00 would claim the vehicle heads north.
        let course = bearingDegrees.flatMap { $0.isFinite ? fixed($0, 2) : nil } ?? ""

        let rmc = "GPRMC," + time + ",A," + latitudeText + "," + latitudeHemisphere + "," +
            longitudeText + "," + longitudeHemisphere + "," + speed + "," + course + "," + date + ",,"
        append(&payload, rmc)

        return payload
    }

    private static func append(_ payload: inout String, _ body: String) {
        payload += "$" + body + "*" + checksum(body) + "\r\n"
    }

    private static func coordinate(_ value: Double, latitude: Bool) -> (String, String, Double) {
        let absolute = abs(value)
        var degrees = Int(absolute)
        var minutes = (absolute - Double(degrees)) * 60.0
        if minutes >= 60.0 - 0.00005 {
            degrees += 1
            minutes = 0.0
        }

        let degreeText = String(format: latitude ? "%02d" : "%03d", degrees)
        var minuteText = fixed(minutes, 4)
        while minuteText.count < 7 { minuteText = "0" + minuteText }
        let hemisphere: String
        if latitude {
            hemisphere = value >= 0 ? "N" : "S"
        } else {
            hemisphere = value >= 0 ? "E" : "W"
        }

        let encoded = Double(degrees) + (Double(minuteText) ?? minutes) / 60
        return (degreeText + minuteText, hemisphere, value < 0 ? -encoded : encoded)
    }

    private static func checksum(_ body: String) -> String {
        var value: UInt8 = 0
        for byte in body.utf8 { value ^= byte }
        return String(format: "%02X", value)
    }

    /// Fixed-point formatting that matches the C#/Kotlin builds: the shortest round-trip decimal of
    /// the value, rounded half away from zero. `String(format:)` cannot be used here because C's
    /// printf rounds 58.25 to "58.2" while every other build prints "58.3".
    static func fixed(_ value: Double, _ decimals: Int) -> String {
        guard value.isFinite else {
            return decimals > 0 ? "0." + String(repeating: "0", count: decimals) : "0"
        }

        let negative = value < 0
        var text = String(abs(value))
        var exponent = 0
        if let marker = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = Int(text[text.index(after: marker)...]) ?? 0
            text = String(text[..<marker])
        }

        var digits = ""
        var pointPosition = 0
        if let dot = text.firstIndex(of: ".") {
            let integerPart = String(text[..<dot])
            let fractionPart = String(text[text.index(after: dot)...])
            digits = integerPart + fractionPart
            pointPosition = integerPart.count
        } else {
            digits = text
            pointPosition = text.count
        }
        pointPosition += exponent

        let digitArray = Array(digits)
        // How many digits of `digits` survive; everything after that is rounded away.
        let keep = pointPosition + decimals
        var kept = ""
        if keep > 0 {
            for index in 0..<keep {
                kept.append(index < digitArray.count ? digitArray[index] : "0")
            }
        }

        let nextIndex = max(0, keep)
        var roundUp = false
        if nextIndex >= 0 && nextIndex < digitArray.count && digitArray[nextIndex] >= "5" {
            roundUp = true
        }

        if roundUp {
            var characters = Array(kept)
            var index = characters.count - 1
            var carry = true
            while index >= 0 && carry {
                if characters[index] == "9" {
                    characters[index] = "0"
                    index -= 1
                } else if let digit = characters[index].wholeNumberValue {
                    characters[index] = Character(String(digit + 1))
                    carry = false
                } else {
                    carry = false
                }
            }
            if carry { characters.insert("1", at: 0) }
            kept = String(characters)
        }

        while kept.count <= decimals { kept = "0" + kept }
        let characters = Array(kept)
        let cut = characters.count - decimals
        let whole = String(characters[0..<cut])
        let fraction = decimals > 0 ? String(characters[cut...]) : ""
        let magnitude = decimals > 0 ? whole + "." + fraction : whole
        return negative ? "-" + magnitude : magnitude
    }
}
