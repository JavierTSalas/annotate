import Foundation

/// A small picture with a fixed set of colours, drawn in code and written as a PNG.
///
/// The agent demo needs four screens that are the same bytes on each platform,
/// with no font file and no image file. So the canvas has its own 5 x 7 font,
/// draws without smoothing, and writes an indexed PNG with its own encoder.
public struct DemoCanvas: Sendable {
    public let width: Int
    public let height: Int
    private var pixels: [UInt8]
    /// The colours in use, as 0xRRGGBB. A pixel holds an index into this list.
    private var palette: [UInt32]

    public init(width: Int, height: Int, background: UInt32) {
        self.width = width
        self.height = height
        palette = [background]
        pixels = [UInt8](repeating: 0, count: width * height)
    }

    private mutating func index(_ colour: UInt32) -> UInt8 {
        if let i = palette.firstIndex(of: colour) { return UInt8(i) }
        precondition(palette.count < 256, "A demo screen has at most 256 colours")
        palette.append(colour)
        return UInt8(palette.count - 1)
    }

    /// The colour at a point, as 0xRRGGBB. Nil outside the picture.
    public func colour(x: Int, y: Int) -> UInt32? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return palette[Int(pixels[y * width + x])]
    }

    // MARK: Shapes

    public mutating func fill(x: Int, y: Int, w: Int, h: Int, _ colour: UInt32, radius: Int = 0) {
        let c = index(colour)
        let (x0, y0, x1, y1) = (max(0, x), max(0, y), min(width, x + w), min(height, y + h))
        guard x0 < x1, y0 < y1 else { return }
        let r = max(0, min(radius, min(w, h) / 2))
        let width = width
        pixels.withUnsafeMutableBufferPointer { buffer in
            for py in y0..<y1 {
                // A row between the corners is one run of the colour.
                if r == 0 || (py >= y + r && py < y + h - r) {
                    UnsafeMutableBufferPointer(rebasing: buffer[(py * width + x0)..<(py * width + x1)]).update(repeating: c)
                    continue
                }
                let cy = py < y + r ? y + r : y + h - r - 1
                for px in x0..<x1 {
                    // The distance to the centre of the nearest corner circle.
                    let cx = px < x + r ? x + r : (px >= x + w - r ? x + w - r - 1 : px)
                    let (dx, dy) = (px - cx, py - cy)
                    if dx * dx + dy * dy <= r * r { buffer[py * width + px] = c }
                }
            }
        }
    }

    /// A frame of `line` pixels inside the box.
    public mutating func stroke(x: Int, y: Int, w: Int, h: Int, _ colour: UInt32, line: Int = 1) {
        fill(x: x, y: y, w: w, h: line, colour)
        fill(x: x, y: y + h - line, w: w, h: line, colour)
        fill(x: x, y: y, w: line, h: h, colour)
        fill(x: x + w - line, y: y, w: line, h: h, colour)
    }

    public mutating func disc(cx: Int, cy: Int, radius: Int, _ colour: UInt32) {
        let c = index(colour)
        let (x0, y0, x1, y1) = (max(0, cx - radius), max(0, cy - radius), min(width - 1, cx + radius), min(height - 1, cy + radius))
        guard radius >= 0, x0 <= x1, y0 <= y1 else { return }
        for py in y0...y1 {
            for px in x0...x1 {
                let (dx, dy) = (px - cx, py - cy)
                if dx * dx + dy * dy <= radius * radius { pixels[py * width + px] = c }
            }
        }
    }

    /// A pen line through points that are fractions of the picture, as ink is stored.
    public mutating func ink(_ points: [(x: Double, y: Double)], _ colour: UInt32, width pen: Int = 7) {
        guard let first = points.first else { return }
        let radius = pen / 2
        var (lx, ly) = (first.x * Double(width), first.y * Double(height))
        disc(cx: Int(lx.rounded()), cy: Int(ly.rounded()), radius: radius, colour)
        for p in points.dropFirst() {
            let (x, y) = (p.x * Double(width), p.y * Double(height))
            let steps = max(1, Int(max(abs(x - lx), abs(y - ly)).rounded(.up)))
            for s in 1...steps {
                let t = Double(s) / Double(steps)
                disc(cx: Int((lx + (x - lx) * t).rounded()), cy: Int((ly + (y - ly) * t).rounded()), radius: radius, colour)
            }
            (lx, ly) = (x, y)
        }
    }

    // MARK: Text

    /// The width of one line of text at a scale. A glyph is 5 wide with 1 of space.
    public static func textWidth(_ text: String, scale: Int) -> Int {
        max(0, text.count * 6 - 1) * scale
    }

    /// The height of the capitals at a scale. The tail of a g or a y goes 2 dots below.
    public static func textHeight(scale: Int) -> Int { 7 * scale }

    /// Draws one line. `x`, `y` is the top left. `bold` draws each dot one pixel wider.
    public mutating func text(_ text: String, x: Int, y: Int, scale: Int, _ colour: UInt32, bold: Bool = false) {
        let c = index(colour)
        var left = x
        for ch in text {
            let rows = Self.glyphs[ch] ?? Self.glyphs["?"]!
            for (r, bits) in rows.enumerated() {
                for col in 0..<5 where bits & (0b10000 >> UInt8(col)) != 0 {
                    let (px0, py0) = (left + col * scale, y + r * scale)
                    for py in py0..<(py0 + scale) where py >= 0 && py < height {
                        for px in px0..<(px0 + scale + (bold ? max(1, scale / 3) : 0)) where px >= 0 && px < width {
                            pixels[py * width + px] = c
                        }
                    }
                }
            }
            left += 6 * scale
        }
    }

    /// Draws one line with its centre at `cx`.
    public mutating func text(_ text: String, centre cx: Int, y: Int, scale: Int, _ colour: UInt32, bold: Bool = false) {
        self.text(text, x: cx - Self.textWidth(text, scale: scale) / 2, y: y, scale: scale, colour, bold: bold)
    }

    /// Draws one line that ends at `right`.
    public mutating func text(_ text: String, right: Int, y: Int, scale: Int, _ colour: UInt32, bold: Bool = false) {
        self.text(text, x: right - Self.textWidth(text, scale: scale), y: y, scale: scale, colour, bold: bold)
    }

    /// 5 x 7 dots for each character, one number for each row, the left dot is the high bit.
    /// The letters g, j, p, q and y have 2 more rows below the line.
    static let glyphs: [Character: [UInt8]] = [
        " ": [0, 0, 0, 0, 0, 0, 0],
        "!": [4, 4, 4, 4, 4, 0, 4],
        "\"": [10, 10, 10, 0, 0, 0, 0],
        "#": [10, 10, 31, 10, 31, 10, 10],
        "$": [4, 15, 20, 14, 5, 30, 4],
        "%": [24, 25, 2, 4, 8, 19, 3],
        "&": [12, 18, 20, 8, 21, 18, 13],
        "'": [4, 4, 8, 0, 0, 0, 0],
        "(": [2, 4, 8, 8, 8, 4, 2],
        ")": [8, 4, 2, 2, 2, 4, 8],
        "*": [0, 4, 21, 14, 21, 4, 0],
        "+": [0, 4, 4, 31, 4, 4, 0],
        ",": [0, 0, 0, 0, 12, 4, 8],
        "-": [0, 0, 0, 31, 0, 0, 0],
        ".": [0, 0, 0, 0, 0, 12, 12],
        "/": [0, 1, 2, 4, 8, 16, 0],
        "0": [14, 17, 19, 21, 25, 17, 14],
        "1": [4, 12, 4, 4, 4, 4, 14],
        "2": [14, 17, 1, 2, 4, 8, 31],
        "3": [31, 2, 4, 2, 1, 17, 14],
        "4": [2, 6, 10, 18, 31, 2, 2],
        "5": [31, 16, 30, 1, 1, 17, 14],
        "6": [6, 8, 16, 30, 17, 17, 14],
        "7": [31, 1, 2, 4, 8, 8, 8],
        "8": [14, 17, 17, 14, 17, 17, 14],
        "9": [14, 17, 17, 15, 1, 2, 12],
        ":": [0, 12, 12, 0, 12, 12, 0],
        ";": [0, 12, 12, 0, 12, 4, 8],
        "<": [2, 4, 8, 16, 8, 4, 2],
        "=": [0, 0, 31, 0, 31, 0, 0],
        ">": [8, 4, 2, 1, 2, 4, 8],
        "?": [14, 17, 1, 2, 4, 0, 4],
        "@": [14, 17, 1, 13, 21, 21, 14],
        "A": [14, 17, 17, 17, 31, 17, 17],
        "B": [30, 17, 17, 30, 17, 17, 30],
        "C": [14, 17, 16, 16, 16, 17, 14],
        "D": [28, 18, 17, 17, 17, 18, 28],
        "E": [31, 16, 16, 30, 16, 16, 31],
        "F": [31, 16, 16, 30, 16, 16, 16],
        "G": [14, 17, 16, 23, 17, 17, 15],
        "H": [17, 17, 17, 31, 17, 17, 17],
        "I": [14, 4, 4, 4, 4, 4, 14],
        "J": [7, 2, 2, 2, 2, 18, 12],
        "K": [17, 18, 20, 24, 20, 18, 17],
        "L": [16, 16, 16, 16, 16, 16, 31],
        "M": [17, 27, 21, 21, 17, 17, 17],
        "N": [17, 17, 25, 21, 19, 17, 17],
        "O": [14, 17, 17, 17, 17, 17, 14],
        "P": [30, 17, 17, 30, 16, 16, 16],
        "Q": [14, 17, 17, 17, 21, 18, 13],
        "R": [30, 17, 17, 30, 20, 18, 17],
        "S": [15, 16, 16, 14, 1, 1, 30],
        "T": [31, 4, 4, 4, 4, 4, 4],
        "U": [17, 17, 17, 17, 17, 17, 14],
        "V": [17, 17, 17, 17, 17, 10, 4],
        "W": [17, 17, 17, 21, 21, 21, 10],
        "X": [17, 17, 10, 4, 10, 17, 17],
        "Y": [17, 17, 17, 10, 4, 4, 4],
        "Z": [31, 1, 2, 4, 8, 16, 31],
        "[": [14, 8, 8, 8, 8, 8, 14],
        "\\": [0, 16, 8, 4, 2, 1, 0],
        "]": [14, 2, 2, 2, 2, 2, 14],
        "^": [4, 10, 17, 0, 0, 0, 0],
        "_": [0, 0, 0, 0, 0, 0, 31],
        "`": [8, 4, 2, 0, 0, 0, 0],
        "a": [0, 0, 14, 1, 15, 17, 15],
        "b": [16, 16, 22, 25, 17, 17, 30],
        "c": [0, 0, 14, 16, 16, 17, 14],
        "d": [1, 1, 13, 19, 17, 17, 15],
        "e": [0, 0, 14, 17, 31, 16, 14],
        "f": [6, 9, 8, 28, 8, 8, 8],
        "g": [0, 0, 15, 17, 17, 17, 15, 1, 14],
        "h": [16, 16, 22, 25, 17, 17, 17],
        "i": [4, 0, 12, 4, 4, 4, 14],
        "j": [2, 0, 6, 2, 2, 2, 2, 18, 12],
        "k": [16, 16, 18, 20, 24, 20, 18],
        "l": [12, 4, 4, 4, 4, 4, 14],
        "m": [0, 0, 26, 21, 21, 17, 17],
        "n": [0, 0, 22, 25, 17, 17, 17],
        "o": [0, 0, 14, 17, 17, 17, 14],
        "p": [0, 0, 30, 17, 17, 17, 30, 16, 16],
        "q": [0, 0, 15, 17, 17, 17, 15, 1, 1],
        "r": [0, 0, 22, 25, 16, 16, 16],
        "s": [0, 0, 14, 16, 14, 1, 30],
        "t": [8, 8, 28, 8, 8, 9, 6],
        "u": [0, 0, 17, 17, 17, 19, 13],
        "v": [0, 0, 17, 17, 17, 10, 4],
        "w": [0, 0, 17, 17, 21, 21, 10],
        "x": [0, 0, 17, 10, 4, 10, 17],
        "y": [0, 0, 17, 17, 17, 17, 15, 1, 14],
        "z": [0, 0, 31, 2, 4, 8, 31],
        "{": [2, 4, 4, 8, 4, 4, 2],
        "|": [4, 4, 4, 4, 4, 4, 4],
        "}": [8, 4, 4, 2, 4, 4, 8],
        "~": [0, 0, 8, 21, 2, 0, 0],
        "\u{B7}": [0, 0, 0, 4, 0, 0, 0],
    ]

    // MARK: PNG

    /// The picture as a PNG with a colour table. The same picture gives the same bytes.
    public func png() -> Data {
        // Each row is stored as its difference to the row above (filter 2), so that
        // rows that repeat become zeros, and runs of one byte pack well.
        let (width, height) = (width, height)
        let stride = width + 1
        let raw = [UInt8](unsafeUninitializedCapacity: stride * height) { out, count in
            out.initialize(repeating: 0)
            pixels.withUnsafeBufferPointer { px in
                for y in 0..<height {
                    out[y * stride] = 2
                    if y == 0 {
                        for x in 0..<width { out[1 + x] = px[x] }
                    } else if memcmp(px.baseAddress! + y * width, px.baseAddress! + (y - 1) * width, width) != 0 {
                        for x in 0..<width { out[y * stride + 1 + x] = px[y * width + x] &- px[(y - 1) * width + x] }
                    }
                }
            }
            count = stride * height
        }
        var out = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var header = [UInt8]()
        header += Self.be32(UInt32(width)) + Self.be32(UInt32(height))
        header += [8, 3, 0, 0, 0] // 8 bits, colour table, deflate, filters, no interlace
        Self.chunk("IHDR", header, into: &out)
        Self.chunk("PLTE", palette.flatMap { [UInt8(($0 >> 16) & 0xFF), UInt8(($0 >> 8) & 0xFF), UInt8($0 & 0xFF)] }, into: &out)
        Self.chunk("IDAT", Self.zlib(raw), into: &out)
        Self.chunk("IEND", [], into: &out)
        return out
    }

    private static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func chunk(_ type: String, _ body: [UInt8], into out: inout Data) {
        let name = Array(type.utf8)
        out.append(contentsOf: be32(UInt32(body.count)))
        out.append(contentsOf: name)
        out.append(contentsOf: body)
        out.append(contentsOf: be32(crc32(name + body)))
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var (a, b): (UInt32, UInt32) = (1, 0)
        for byte in bytes {
            a = (a + UInt32(byte)) % 65_521
            b = (b + a) % 65_521
        }
        return (b << 16) | a
    }

    /// A zlib stream: one deflate block with the fixed codes, where a run of one
    /// byte is a copy from one byte back. No other match is looked for.
    static func zlib(_ data: [UInt8]) -> [UInt8] {
        var bits = BitWriter()
        bits.bytes = [0x78, 0x01]
        bits.write(1, count: 1) // the last block
        bits.write(1, count: 2) // fixed codes
        // The Adler-32 sum goes run by run: n equal bytes v add n * v to a, and n * a + v * n * (n + 1) / 2 to b.
        var (a, b): (UInt64, UInt64) = (1, 0)
        data.withUnsafeBufferPointer { p in
            let count = p.count
            var i = 0
            while i < count {
                var run = 1
                // 258 equal bytes after this one: one comparison of the block with itself, one byte on.
                if count - i > 258, memcmp(p.baseAddress! + i, p.baseAddress! + i + 1, 258) == 0 {
                    run = 259
                } else {
                    while i + run < count, p[i + run] == p[i], run < 259 { run += 1 }
                }
                let (v, n) = (UInt64(p[i]), UInt64(run < 4 ? 1 : run))
                b = (b + n * a + v * (n * (n + 1) / 2)) % 65_521
                a = (a + n * v) % 65_521
                bits.literal(Int(p[i]))
                i += 1
                run -= 1
                if run >= 3 {
                    bits.copy(length: run)
                    i += run
                }
            }
        }
        bits.literal(256)
        bits.flush()
        return bits.bytes + be32(UInt32(b << 16 | a))
    }

    private struct BitWriter {
        var bytes: [UInt8] = []
        private var hold: UInt32 = 0
        private var held = 0

        /// Writes the low `count` bits of `value`, the lowest bit first.
        mutating func write(_ value: Int, count: Int) {
            hold |= UInt32(value) << UInt32(held)
            held += count
            while held >= 8 {
                bytes.append(UInt8(hold & 0xFF))
                hold >>= 8
                held -= 8
            }
        }

        /// Writes a prefix code: its highest bit goes first.
        mutating func code(_ value: Int, count: Int) {
            var reversed = 0
            for bit in 0..<count where value & (1 << bit) != 0 { reversed |= 1 << (count - 1 - bit) }
            write(reversed, count: count)
        }

        /// A byte, a length symbol or the end of the block, in the fixed code.
        mutating func literal(_ symbol: Int) {
            switch symbol {
            case 0...143: code(0b0011_0000 + symbol, count: 8)
            case 144...255: code(0b1_1001_0000 + symbol - 144, count: 9)
            case 256...279: code(symbol - 256, count: 7)
            default: code(0b1100_0000 + symbol - 280, count: 8)
            }
        }

        private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131,
                                         163, 195, 227, 258]
        private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]

        /// Copies `length` bytes (3 to 258) from one byte back.
        mutating func copy(length: Int) {
            var s = Self.lengthBase.count - 1
            while Self.lengthBase[s] > length { s -= 1 }
            literal(257 + s)
            write(length - Self.lengthBase[s], count: Self.lengthExtra[s])
            code(0, count: 5) // distance 1
        }

        mutating func flush() {
            if held > 0 { write(0, count: 8 - held) }
        }
    }
}
