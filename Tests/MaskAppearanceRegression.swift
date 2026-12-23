// cat AnkiBeta/Models/MaskPalette.swift Tests/MaskAppearanceRegression.swift | xcrun swift -
import Foundation

let covered = MaskAppearance(isCovered: true, isSelected: false)
let revealed = MaskAppearance(isCovered: false, isSelected: false)
precondition(covered.fillAlpha == 1 && covered.borderAlpha == 1)
precondition(covered.borderWidth == 1.5 && revealed.borderWidth == 1.5)
precondition(revealed.fillAlpha == 0.10 && revealed.borderAlpha == 0.8)
precondition(covered.fillOverride(for: "E53935") == "FFB6D5")
precondition(covered.fillOverride(for: "#e53935") == "FFB6D5")
precondition(MaskAppearance(isCovered: true, isSelected: true).fillOverride(for: "E53935") == "FFB6D5")

for option in MaskPalette.colors {
    precondition(revealed.fillOverride(for: option.hex) == nil)
    if option.hex == MaskPalette.redHex { continue }
    precondition(covered.fillOverride(for: option.hex) == nil)
    guard let value = UInt32(option.hex, radix: 16) else { fatalError(option.name) }
    for shift in [16, 8, 0] {
        let channel = CGFloat((value >> shift) & 0xFF) / 255
        let lighter = covered.fillChannel(channel)
        precondition(lighter >= channel && lighter <= 1)
        if channel < 1 { precondition(lighter > channel) }
        precondition(revealed.fillChannel(channel) == channel)
    }
}

for state in [covered, revealed] {
    let selected = MaskAppearance(isCovered: state.isCovered, isSelected: true)
    precondition(selected.borderWidth == 3 && selected.borderAlpha == 1)
    precondition(selected.fillAlpha == state.fillAlpha)
}
print("Mask appearance checks passed")
