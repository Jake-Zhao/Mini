import Foundation

enum CockpitDataMode: CaseIterable, Identifiable {
    case live, demo

    var id: Self { self }
    var label: String { self == .live ? "LIVE（实车）" : "DEMO（模拟）" }
}

enum CockpitGlyphStyle: String, CaseIterable, Identifiable {
    case barlowCondensed = "BarlowCondensed-SemiBold"
    case chakraPetch = "ChakraPetch-SemiBold"

    static let key = "cockpit.glyphStyle"
    var id: Self { self }
    var postScriptName: String { rawValue }
    var label: String {
        switch self {
        case .barlowCondensed: return "Barlow Condensed SemiBold"
        case .chakraPetch: return "Chakra Petch SemiBold"
        }
    }
}

enum CockpitOrientation: String, CaseIterable, Identifiable {
    case landscape, portrait

    init(size: CGSize) { self = size.width > size.height ? .landscape : .portrait }
    var id: Self { self }
    var label: String { self == .landscape ? "横屏" : "竖屏" }
}
