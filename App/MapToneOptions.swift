import UIKit

enum MapToneMode: String, Codable, CaseIterable {
    case grid = "格局", chart = "調線", category = "調類"
}

enum MapContour: String, CaseIterable, Codable {
    case level = "平調", rising = "升調", falling = "降調"
    case dipping = "降升調", peaking = "升降調", other = "其他"

    init(_ pitch: String) {
        self.init(levels: MapTone.levels(pitch))
    }

    init(levels: [Int]) {
        guard levels.count > 1 else { self = .other; return }
        // Ignore plateaus, but never treat a second turn as a simple dip or peak.
        var direction = 0
        var turned = false
        for (a, b) in zip(levels, levels.dropFirst()) where a != b {
            let next = b > a ? 1 : -1
            if direction != 0 && direction != next {
                guard !turned else { self = .other; return }
                turned = true
            }
            direction = next
        }
        if direction == 0 { self = .level }
        else if turned { self = direction > 0 ? .dipping : .peaking }
        else { self = direction > 0 ? .rising : .falling }
    }
}

struct MapToneOptions: Codable, Equatable {
    static let key = "mapToneOptions"
    var showValues = true
    var showCurves = true
    var showLabels = true
    var showNames = true
    var showExtras = true
    var autoScale = true
    var fontSize = 13.0
    var yinHex = ""
    var yangHex = ""
    var colorByContour = true
    var contourHex = [String: String]()

    static func load(_ raw: String) -> Self {
        (try? JSONDecoder().decode(Self.self, from: Data(raw.utf8))) ?? Self()
    }

    var encoded: String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func custom(_ hex: String?) -> UIColor? {
        guard var hex else { return nil }
        if hex.first == "#" { hex.removeFirst() }
        guard hex.utf8.count == 6, UInt32(hex, radix: 16) != nil else { return nil }
        return TableColors.uiColor("#" + hex)
    }

    var yin: UIColor { custom(yinHex) ?? Self.yinColor }
    var yang: UIColor { custom(yangHex) ?? Self.yangColor }

    func color(_ contour: MapContour) -> UIColor {
        if let color = custom(contourHex[contour.rawValue]) { return color }
        switch contour {
        case .level: return Self.green
        case .rising: return Self.blue
        case .falling: return Self.orange
        case .dipping: return Self.purple
        case .peaking: return Self.rose
        case .other: return .secondaryLabel
        }
    }

    private static func adaptive(_ light: String, _ dark: String) -> UIColor {
        UIColor { TableColors.uiColor("#" + ($0.userInterfaceStyle == .dark ? dark : light)) }
    }
    private static let yinColor = adaptive("006165", "63EFDF")
    private static let yangColor = adaptive("994400", "FFC475")
    private static let green = adaptive("006E57", "62E4B9")
    private static let blue = adaptive("135AA9", "76BDFF")
    private static let orange = adaptive("A14704", "FFC075")
    private static let purple = adaptive("7242AB", "CEA6FF")
    private static let rose = adaptive("B71B50", "FF8DB2")
}
