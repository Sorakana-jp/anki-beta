// Run together with RedTextBoundary.swift as described in README.md.
import Foundation

private let width = 140
private let height = 40
private let frame = CGRect(x: 0, y: 0, width: width, height: height)
private let red: [UInt8] = [220, 24, 25, 255]
private let black: [UInt8] = [20, 20, 20, 255]

private func sample(ink: [UInt8]?, short: Bool = false, repeatMark: Bool = false) -> [CGRect] {
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    var mask = [UInt8](repeating: 0, count: width * height)
    func paint(_ x: Int, _ y: Int, _ rgb: [UInt8]) {
        let index = y * width + x
        mask[index] = rgb == red ? 1 : 0
        for channel in 0..<3 { pixels[index * 4 + channel] = rgb[channel] }
    }
    for y in 4..<36 {
        for x in 3..<137 where !(40..<58).contains(x) && !(90..<110).contains(x) {
            paint(x, y, red)
        }
        guard let ink, !short || y >= 32 else { continue }
        // Curved strokes in gaps of 18 and 20 pixels, as in 1-2 and 1-4.
        let bend = (y - 20) * (y - 20) / 48
        for x in 44...47 {
            paint(x + bend, y, ink)
            if repeatMark { paint(x + bend + 51, y, ink) }
        }
    }
    return RedTextBoundary.split(frame, mask: mask, pixels: pixels, width: width)
}

let two = sample(ink: black)
precondition(two.count == 2 && two[0].maxX <= 44 && two[1].minX > 52)
precondition(two[0].maxX >= 40 && two[1].minX <= 58)
precondition(two[0].minX == 0 && two[1].maxX == frame.maxX)
precondition(sample(ink: black, repeatMark: true).count == 3)
precondition(sample(ink: nil) == [frame])
precondition(sample(ink: red) == [frame])
precondition(sample(ink: black, short: true) == [frame])
print("Red text boundary checks passed")
