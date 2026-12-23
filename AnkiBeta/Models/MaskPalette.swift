import Foundation

struct MaskColorOption: Identifiable, Hashable {
    let name: String
    let hex: String

    var id: String { hex }
}

struct MaskAppearance {
    let isCovered: Bool
    let isSelected: Bool

    var borderWidth: CGFloat { isSelected ? 3 : 1.5 }
    var borderAlpha: CGFloat { isSelected || isCovered ? 1 : 0.8 }
    var fillAlpha: CGFloat { isCovered ? 1 : 0.10 }

    func fillOverride(for hex: String) -> String? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        return isCovered && cleaned.uppercased() == MaskPalette.redHex ? "FFB6D5" : nil
    }

    // Mix with white instead of reducing opacity so the answer stays hidden.
    func fillChannel(_ channel: CGFloat) -> CGFloat {
        isCovered ? channel + (1 - channel) * 0.24 : channel
    }
}

enum MaskPalette {
    static let redHex = "E53935"
    static let colors: [MaskColorOption] = [
        MaskColorOption(name: "赤", hex: redHex),
        MaskColorOption(name: "オレンジ", hex: "FB8C00"),
        MaskColorOption(name: "黄", hex: "FDD835"),
        MaskColorOption(name: "緑", hex: "43A047"),
        MaskColorOption(name: "青", hex: "1E88E5"),
        MaskColorOption(name: "紫", hex: "8E24AA"),
        MaskColorOption(name: "黒", hex: "212121"),
        MaskColorOption(name: "灰", hex: "9E9E9E")
    ]
}
