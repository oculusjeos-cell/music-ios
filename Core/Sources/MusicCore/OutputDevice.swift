import Foundation

/// What the music is coming out of, with the name and picture to show for it.
public struct OutputDevice: Equatable, Sendable {
    /// How the device is connected.
    public enum Connection: Sendable { case builtIn, wired, bluetooth, airPlay, car, usb, other }

    public let name: String
    /// An SF Symbol.
    public let icon: String
    public let isThisPhone: Bool

    /// `reported` is the name the system gives the device, `phone` what to call the phone itself.
    public init(_ connection: Connection, reported: String, phone: String = "iPhone") {
        let given = reported.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = Set(given.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        func has(_ part: String) -> Bool { given.lowercased().contains(part) }
        isThisPhone = connection == .builtIn
        switch connection {
        case .builtIn:
            name = phone
            icon = phone == "iPad" ? "ipad" : "iphone"
        case .car:
            name = given.isEmpty ? "Car" : given
            icon = "car.fill"
        case .wired:
            name = given.isEmpty ? "Headphones" : given
            icon = "headphones"
        case .airPlay:
            name = given.isEmpty ? "AirPlay" : given
            icon = has("homepod") ? "homepod.fill" : words.contains("tv") ? "tv" : "airplay.audio"
        case .bluetooth, .usb, .other:
            name = !given.isEmpty ? given : connection == .bluetooth ? "Bluetooth" : connection == .usb ? "USB" : "Speaker"
            if !words.isDisjoint(with: Self.cars) { icon = "car.fill" }
            else if has("airpods max") { icon = "airpods.max" }
            else if has("airpods pro") { icon = "airpods.pro" }
            else if has("airpods") { icon = "airpods" }
            else if has("beats") { icon = "beats.headphones" }
            else if has("headphone") || has("buds") || has("headset") { icon = "headphones" }
            else if connection == .usb { icon = "cable.connector" }
            else { icon = "hifispeaker.fill" }
        }
    }

    /// Cars often connect as a plain Bluetooth or USB device, so their name is what gives them away.
    private static let cars: Set<String> = [
        "car", "bmw", "mini", "audi", "mercedes", "benz", "vw", "volkswagen", "porsche", "toyota", "lexus", "honda", "acura", "ford",
        "lincoln", "chevrolet", "chevy", "gmc", "cadillac", "buick", "tesla", "hyundai", "kia", "genesis", "nissan", "infiniti", "mazda",
        "subaru", "volvo", "jeep", "dodge", "ram", "chrysler", "jaguar", "uconnect", "handsfreelink",
    ]
}
