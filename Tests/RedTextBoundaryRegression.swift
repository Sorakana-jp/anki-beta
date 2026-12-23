// cat AnkiBeta/Detection/RedTextBoundary.swift Tests/RedTextBoundaryRegression.swift | xcrun swift -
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

private let green: [UInt8] = [20, 160, 45, 255]
private let blue: [UInt8] = [20, 160, 205, 255]
private let white: [UInt8] = [255, 255, 255, 255]
private enum Mark { case comma, colon, bracket, letter }

private func separated(_ mark: Mark, ink: [UInt8], paper: [UInt8] = white,
                       marker: Bool = false, continuous: Bool = false) -> Bool {
    let target = marker ? blue : red
    var pixels: [UInt8] = []
    var mask: [UInt8] = []
    for y in 0..<height {
        for x in 0..<width {
            let band = (2..<38).contains(y) && (continuous || !(58..<82).contains(x))
            let glyph: Bool
            switch mark {
            case .comma: glyph = (27..<34).contains(y) && (39..<43).contains(x - y)
            case .colon: glyph = (68..<72).contains(x) && ((15..<19).contains(y) || (29..<33).contains(y))
            case .bracket: glyph = abs(x - 66 - (y - 20) * (y - 20) / 40) < 2
            case .letter: glyph = (9..<31).contains(y) && (62..<78).contains(x)
                && (x < 65 || x > 74 || (18..<22).contains(y))
            }
            let pixel = glyph ? ink : (band ? target : paper)
            pixels.append(contentsOf: pixel)
            mask.append(pixel == target ? 1 : 0)
        }
    }
    let result = MaskSeparator.split(frame, mask: mask, pixels: pixels, width: width, marker: marker)
    if result == [frame] { return false }
    precondition(result.count == 2 && result[0].maxX <= 66 && result[1].minX >= 71)
    return true
}

precondition(separated(.comma, ink: black))
precondition(separated(.colon, ink: black))
precondition(separated(.bracket, ink: white, paper: blue))
precondition(separated(.letter, ink: green))
precondition(separated(.colon, ink: blue))
precondition(!separated(.comma, ink: red))
precondition(!separated(.colon, ink: white))
precondition(separated(.letter, ink: red, marker: true))
precondition(separated(.colon, ink: green, marker: true))
precondition(!separated(.letter, ink: red, marker: true, continuous: true))
precondition(!separated(.colon, ink: white, marker: true))

// Both lines occupy one dilated region. The black prefix/suffix must not
// inherit the neighboring line's width, even when punctuation nearly touches.
private func pairedLines(_ top: Range<Int>, _ bottom: Range<Int>, gap: Int) -> [CGRect] {
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    var mask = [UInt8](repeating: 0, count: width * height)
    for y in 2..<(height - 2) {
        if (20..<(20 + gap)).contains(y) { continue }
        let range = y < 20 ? top : bottom
        for x in 3..<137 {
            let index = y * width + x
            let isRed = range.contains(x)
            mask[index] = isRed ? 1 : 0
            for channel in 0..<3 { pixels[index * 4 + channel] = isRed ? red[channel] : black[channel] }
        }
    }
    return RedTextBoundary.split(frame, mask: mask, pixels: pixels, width: width)
}

let example = pairedLines(25..<137, 3..<88, gap: 2)
precondition(example.count == 2 && example[0].minX >= 23 && example[1].maxX <= 90)
precondition(example[0].maxY <= example[1].minY)
let assistance = pairedLines(3..<79, 3..<137, gap: 4)
precondition(assistance.count == 2 && assistance[0].maxX <= 81 && assistance[1].maxX >= 137)
precondition(pairedLines(3..<137, 3..<137, gap: 0) == [frame])

// bug5: two short runs on different lines share a few columns after dilation.
private func shortRuns(_ top: Range<Int>, _ bottom: Range<Int>, gap: Int = 6) -> [CGRect] {
    let rect = CGRect(x: 0, y: 0, width: 96, height: 52)
    var mask = [UInt8](repeating: 0, count: 96 * 52)
    for y in 3..<49 {
        if (23..<(23 + gap)).contains(y) { continue }
        let run = y < 23 ? top : bottom
        for x in run { mask[y * 96 + x] = 1 }
    }
    let pixels = [UInt8](repeating: 255, count: mask.count * 4)
    return RedTextBoundary.split(rect, mask: mask, pixels: pixels, width: 96)
}

let staggered = shortRuns(3..<35, 29..<93)
precondition(staggered.count == 2 && staggered[0].maxY < staggered[1].minY)
precondition(staggered[0].maxX <= 36 && staggered[1].minX >= 28)
precondition(shortRuns(29..<93, 3..<35).count == 2)
precondition(shortRuns(3..<35, 29..<93, gap: 0).count == 1)
precondition(shortRuns(12..<84, 12..<84).count == 1)
precondition(shortRuns(3..<15, 29..<93).count == 1)
print("Red text boundary checks passed")
