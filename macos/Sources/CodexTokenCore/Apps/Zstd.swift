import Foundation

// A Zstandard frame decoder (RFC 8878) for DeepSeek Harness session logs. DSH writes session.v4.jsonl.zstd as
// independent, checksummed frames appended one after another (node:zlib zstdCompress, level 3, checksum flag on; the
// same on macOS, checked in DSH 0.2.2-rc.5's app.asar 2026-12-05). Apple's Compression framework has no zstd, and the
// Windows overlay used ZstdSharp, so this decodes what libzstd writes without a dictionary: raw, RLE and compressed
// blocks; raw, RLE, Huffman and treeless literals; predefined, RLE, FSE and repeated sequence tables; the content
// checksum (XXH64) is verified like ZstdSharp does. Frames that need a dictionary are not decoded.
enum Zstd {
    /// The end of each complete frame from the start, walking frame and block headers only (DeepSeekEvents.FrameEnds);
    /// a frame still being written is left for the next read. Skippable frames are stepped over.
    static func frameEnds(_ b: [UInt8]) -> [Int] {
        var ends: [Int] = []
        var i = 0
        while let end = frameEnd(b, i) { ends.append(end); i = end }
        return ends
    }

    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }

    private static func frameEnd(_ b: [UInt8], _ i: Int) -> Int? {
        if i + 4 > b.count { return nil }
        let magic = le32(b, i)
        if magic & 0xFFFF_FFF0 == 0x184D_2A50 {
            if i + 8 > b.count { return nil }
            let skip = i + 8 + Int(le32(b, i + 4))
            return skip <= b.count ? skip : nil
        }
        if magic != 0xFD2F_B528 { return nil }
        var p = i + 4
        if p >= b.count { return nil }
        let descriptor = Int(b[p]); p += 1
        let fcs = descriptor >> 6, single = (descriptor >> 5) & 1, checksum = (descriptor >> 2) & 1, dictionary = descriptor & 3
        p += (single == 1 ? 0 : 1) + [0, 1, 2, 4][dictionary] + [single, 2, 4, 8][fcs]
        while true {
            if p + 3 > b.count { return nil }
            let header = Int(b[p]) | Int(b[p + 1]) << 8 | Int(b[p + 2]) << 16
            p += 3
            let last = header & 1, blockType = (header >> 1) & 3, size = header >> 3
            if blockType == 3 { return nil }
            p += blockType == 1 ? 1 : size
            if p > b.count { return nil }
            if last == 1 { break }
        }
        p += checksum == 1 ? 4 : 0
        return p <= b.count ? p : nil
    }

    /// The content of the frames from the start, frame after frame; the first frame that is incomplete or does not
    /// decode ends the read (what came before it counts), as ZstdSharp's stream stops at a partial frame.
    static func decompress(_ data: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        var i = 0
        while i < data.count, let frame = decodeFrame(data, at: i) {
            output.append(contentsOf: frame.content)
            i = frame.end
        }
        return output
    }

    /// One frame at `start`: its content and where it ends; nil when incomplete, damaged or needing a dictionary.
    static func decodeFrame(_ b: [UInt8], at start: Int) -> (content: [UInt8], end: Int)? {
        guard start + 4 <= b.count else { return nil }
        let magic = le32(b, start)
        if magic & 0xFFFF_FFF0 == 0x184D_2A50 {
            guard start + 8 <= b.count else { return nil }
            let end = start + 8 + Int(le32(b, start + 4))
            return end <= b.count ? ([], end) : nil
        }
        guard magic == 0xFD2F_B528 else { return nil }
        var p = start + 4
        guard p < b.count else { return nil }
        let descriptor = Int(b[p]); p += 1
        let fcsFlag = descriptor >> 6, single = (descriptor >> 5) & 1, hasChecksum = (descriptor >> 2) & 1 == 1
        let dictionaryFlag = descriptor & 3
        guard descriptor & 0x08 == 0 else { return nil }   // reserved bit
        if single == 0 { p += 1 }                           // window descriptor: the whole frame is kept anyway
        let dictionarySize = [0, 1, 2, 4][dictionaryFlag]
        guard p + dictionarySize <= b.count else { return nil }
        var dictionaryID = 0
        for k in 0..<dictionarySize { dictionaryID |= Int(b[p + k]) << (8 * k) }
        p += dictionarySize
        guard dictionaryID == 0 else { return nil }
        let fcsSize = [single, 2, 4, 8][fcsFlag]
        guard p + fcsSize <= b.count else { return nil }
        var contentSize: UInt64?
        if fcsSize > 0 {
            var value: UInt64 = 0
            for k in 0..<fcsSize { value |= UInt64(b[p + k]) << (8 * UInt64(k)) }
            contentSize = fcsSize == 2 ? value + 256 : value
        }
        p += fcsSize

        var state = FrameState()
        var out: [UInt8] = []
        if let contentSize, contentSize < 1 << 28 { out.reserveCapacity(Int(contentSize)) }
        while true {
            guard p + 3 <= b.count else { return nil }
            let header = Int(b[p]) | Int(b[p + 1]) << 8 | Int(b[p + 2]) << 16
            p += 3
            let last = header & 1 == 1, blockType = (header >> 1) & 3, size = header >> 3
            switch blockType {
            case 0:
                guard p + size <= b.count else { return nil }
                out.append(contentsOf: b[p..<(p + size)])
                p += size
            case 1:
                guard p < b.count else { return nil }
                out.append(contentsOf: repeatElement(b[p], count: size))
                p += 1
            case 2:
                guard p + size <= b.count, size <= 128 * 1024,
                      decodeBlock(b, p, p + size, &state, &out) else { return nil }
                p += size
            default:
                return nil
            }
            if last { break }
        }
        if hasChecksum {
            guard p + 4 <= b.count else { return nil }
            guard UInt32(truncatingIfNeeded: XXH64.hash(out)) == le32(b, p) else { return nil }
            p += 4
        }
        if let contentSize, UInt64(out.count) != contentSize { return nil }
        return (out, p)
    }

    // MARK: Blocks

    private struct FrameState {
        var huffman: HuffmanTable?
        var literalLengths: FSETable?
        var offsets: FSETable?
        var matchLengths: FSETable?
        var repeats: [Int] = [1, 4, 8]
    }

    private static func decodeBlock(_ b: [UInt8], _ start: Int, _ end: Int, _ state: inout FrameState, _ out: inout [UInt8]) -> Bool {
        guard let (literals, afterLiterals) = decodeLiterals(b, start, end, &state) else { return false }
        var p = afterLiterals
        guard p < end else { return false }
        // Number of sequences.
        var count = Int(b[p]); p += 1
        if count == 0 {
            out.append(contentsOf: literals)
            return p == end
        }
        if count >= 128 {
            if count < 255 {
                guard p < end else { return false }
                count = ((count - 128) << 8) + Int(b[p]); p += 1
            } else {
                guard p + 2 <= end else { return false }
                count = Int(b[p]) + (Int(b[p + 1]) << 8) + 0x7F00; p += 2
            }
        }
        guard p < end else { return false }
        let modes = Int(b[p]); p += 1
        guard modes & 3 == 0 else { return false }
        guard let ll = table(b, &p, end, mode: (modes >> 6) & 3, kind: .literalLength, previous: state.literalLengths),
              let of = table(b, &p, end, mode: (modes >> 4) & 3, kind: .offset, previous: state.offsets),
              let ml = table(b, &p, end, mode: (modes >> 2) & 3, kind: .matchLength, previous: state.matchLengths)
        else { return false }
        state.literalLengths = ll; state.offsets = of; state.matchLengths = ml

        guard var bits = BackwardBits(b, p, end) else { return false }
        var llState = Int(bits.read(ll.log)), ofState = Int(bits.read(of.log)), mlState = Int(bits.read(ml.log))
        var literalAt = 0
        var rep = state.repeats
        for index in 0..<count {
            let ofCode = Int(of.symbol[ofState]), llCode = Int(ll.symbol[llState]), mlCode = Int(ml.symbol[mlState])
            guard ofCode <= 31, llCode < llBase.count, mlCode < mlBase.count else { return false }
            let offsetValue = (1 << ofCode) + Int(bits.read(ofCode))
            let matchLength = mlBase[mlCode] + Int(bits.read(mlBits[mlCode]))
            let literalLength = llBase[llCode] + Int(bits.read(llBits[llCode]))
            if index < count - 1 {
                llState = Int(ll.base[llState]) + Int(bits.read(Int(ll.bits[llState])))
                mlState = Int(ml.base[mlState]) + Int(bits.read(Int(ml.bits[mlState])))
                ofState = Int(of.base[ofState]) + Int(bits.read(Int(of.bits[ofState])))
            }

            // Repeat offsets (RFC 8878 3.1.1.5).
            let offset: Int
            if offsetValue > 3 {
                offset = offsetValue - 3
                rep = [offset, rep[0], rep[1]]
            } else {
                let which = offsetValue - 1 + (literalLength == 0 ? 1 : 0)
                switch which {
                case 0: offset = rep[0]
                case 1: offset = rep[1]; rep = [offset, rep[0], rep[2]]
                case 2: offset = rep[2]; rep = [offset, rep[0], rep[1]]
                default: offset = rep[0] - 1; rep = [offset, rep[0], rep[1]]
                }
            }

            guard literalAt + literalLength <= literals.count else { return false }
            out.append(contentsOf: literals[literalAt..<(literalAt + literalLength)])
            literalAt += literalLength
            guard offset > 0, offset <= out.count else { return false }
            let from = out.count - offset
            if offset >= matchLength {
                out.append(contentsOf: out[from..<(from + matchLength)])
            } else {
                out.reserveCapacity(out.count + matchLength)
                for k in 0..<matchLength { out.append(out[from + k]) }
            }
        }
        guard bits.position == 0 else { return false }
        state.repeats = rep
        out.append(contentsOf: literals[literalAt...])
        return true
    }

    // MARK: Literals

    private static func decodeLiterals(_ b: [UInt8], _ start: Int, _ end: Int, _ state: inout FrameState) -> ([UInt8], Int)? {
        guard start < end else { return nil }
        let b0 = Int(b[start])
        let type = b0 & 3, sizeFormat = (b0 >> 2) & 3
        if type == 0 || type == 1 {
            var p = start
            let size: Int
            switch sizeFormat {
            case 0, 2: size = b0 >> 3; p += 1
            case 1:
                guard start + 2 <= end else { return nil }
                size = (b0 >> 4) + (Int(b[start + 1]) << 4); p += 2
            default:
                guard start + 3 <= end else { return nil }
                size = (b0 >> 4) + (Int(b[start + 1]) << 4) + (Int(b[start + 2]) << 12); p += 3
            }
            if type == 0 {
                guard p + size <= end else { return nil }
                return (Array(b[p..<(p + size)]), p + size)
            }
            guard p < end else { return nil }
            return ([UInt8](repeating: b[p], count: size), p + 1)
        }
        let headerSize = [3, 3, 4, 5][sizeFormat], sizeBits = [10, 10, 14, 18][sizeFormat]
        guard start + headerSize <= end else { return nil }
        var header = 0
        for k in 0..<headerSize { header |= Int(b[start + k]) << (8 * k) }
        let mask = (1 << sizeBits) - 1
        let regenerated = (header >> 4) & mask, compressed = (header >> (4 + sizeBits)) & mask
        let streams = sizeFormat == 0 ? 1 : 4
        var p = start + headerSize
        let literalsEnd = p + compressed
        guard literalsEnd <= end else { return nil }
        if type == 2 {
            guard let (table, used) = readHuffman(b, p, literalsEnd) else { return nil }
            state.huffman = table
            p += used
        }
        guard let table = state.huffman else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(regenerated)
        if streams == 1 {
            guard table.decode(b, p, literalsEnd, count: regenerated, into: &out) else { return nil }
        } else {
            guard p + 6 <= literalsEnd else { return nil }
            let s1 = Int(b[p]) | Int(b[p + 1]) << 8, s2 = Int(b[p + 2]) | Int(b[p + 3]) << 8, s3 = Int(b[p + 4]) | Int(b[p + 5]) << 8
            p += 6
            let s4 = literalsEnd - p - s1 - s2 - s3
            guard s4 >= 0 else { return nil }
            let each = (regenerated + 3) / 4
            guard regenerated >= 3 * each else { return nil }
            var at = p
            for (k, size) in [s1, s2, s3, s4].enumerated() {
                let n = k < 3 ? each : regenerated - 3 * each
                guard table.decode(b, at, at + size, count: n, into: &out) else { return nil }
                at += size
            }
        }
        return (out, literalsEnd)
    }

    private struct HuffmanTable {
        var log: Int
        var symbol: [UInt8]
        var bits: [UInt8]

        func decode(_ b: [UInt8], _ start: Int, _ end: Int, count: Int, into out: inout [UInt8]) -> Bool {
            guard var stream = BackwardBits(b, start, end) else { return false }
            for _ in 0..<count {
                let v = Int(stream.peek(log))
                out.append(symbol[v])
                stream.position -= Int(bits[v])
            }
            return stream.position == 0
        }
    }

    /// Huffman tree description: weights given directly (4 bits each) or FSE-compressed; the last weight is implied.
    private static func readHuffman(_ b: [UInt8], _ start: Int, _ end: Int) -> (HuffmanTable, Int)? {
        guard start < end else { return nil }
        let header = Int(b[start])
        var weights: [Int] = []
        let used: Int
        if header >= 128 {
            let n = header - 127
            let bytes = (n + 1) / 2
            guard start + 1 + bytes <= end else { return nil }
            for i in 0..<n {
                let byte = Int(b[start + 1 + i / 2])
                weights.append(i % 2 == 0 ? byte >> 4 : byte & 15)
            }
            used = 1 + bytes
        } else {
            let compressedEnd = start + 1 + header
            guard header > 0, compressedEnd <= end,
                  let (norm, log, countBytes) = readCounts(b, start + 1, compressedEnd, maxSymbol: 255, maxLog: 6),
                  let fse = FSETable(norm: norm, log: log),
                  var bits = BackwardBits(b, start + 1 + countBytes, compressedEnd) else { return nil }
            var s1 = Int(bits.read(log)), s2 = Int(bits.read(log))
            // Two states take turns; the stream's end gives the other state's symbol last.
            while weights.count < 255 {
                weights.append(Int(fse.symbol[s1]))
                s1 = Int(fse.base[s1]) + Int(bits.read(Int(fse.bits[s1])))
                if bits.position < 0 { weights.append(Int(fse.symbol[s2])); break }
                weights.append(Int(fse.symbol[s2]))
                s2 = Int(fse.base[s2]) + Int(bits.read(Int(fse.bits[s2])))
                if bits.position < 0 { weights.append(Int(fse.symbol[s1])); break }
            }
            used = 1 + header
        }
        guard !weights.isEmpty, weights.count <= 255, weights.allSatisfy({ $0 <= 11 }) else { return nil }
        let sum = weights.reduce(0) { $0 + ($1 > 0 ? 1 << ($1 - 1) : 0) }
        guard sum > 0 else { return nil }
        let maxBits = highBit(sum) + 1
        let rest = (1 << maxBits) - sum
        guard rest > 0, rest & (rest - 1) == 0, maxBits <= 11 else { return nil }
        weights.append(highBit(rest) + 1)

        var rankStart = [Int](repeating: 0, count: 13)
        var next = 0
        for w in 1...maxBits {
            rankStart[w] = next
            next += weights.filter { $0 == w }.count << (w - 1)
        }
        let size = 1 << maxBits
        guard next == size else { return nil }
        var symbol = [UInt8](repeating: 0, count: size), bits = [UInt8](repeating: 0, count: size)
        for (s, w) in weights.enumerated() where w > 0 {
            let length = 1 << (w - 1)
            let at = rankStart[w]
            for k in at..<(at + length) { symbol[k] = UInt8(s); bits[k] = UInt8(maxBits + 1 - w) }
            rankStart[w] += length
        }
        return (HuffmanTable(log: maxBits, symbol: symbol, bits: bits), used)
    }

    // MARK: FSE

    private enum Kind { case literalLength, offset, matchLength }

    private struct FSETable {
        var log: Int
        var symbol: [UInt8]
        var bits: [UInt8]
        var base: [UInt16]

        init(log: Int, symbol: [UInt8], bits: [UInt8], base: [UInt16]) {
            self.log = log; self.symbol = symbol; self.bits = bits; self.base = base
        }

        /// The decoding table for normalized counts (-1 = "less than 1").
        init?(norm: [Int], log: Int) {
            let size = 1 << log
            var symbol = [UInt8](repeating: 0, count: size)
            var high = size - 1
            var next = [Int](repeating: 0, count: norm.count)
            for (s, count) in norm.enumerated() {
                if count == -1 { symbol[high] = UInt8(s); high -= 1; next[s] = 1 } else { next[s] = count }
            }
            var position = 0
            let step = (size >> 1) + (size >> 3) + 3, mask = size - 1
            for (s, count) in norm.enumerated() where count > 0 {
                for _ in 0..<count {
                    symbol[position] = UInt8(s)
                    repeat { position = (position + step) & mask } while position > high
                }
            }
            guard position == 0 else { return nil }
            var bits = [UInt8](repeating: 0, count: size), base = [UInt16](repeating: 0, count: size)
            for u in 0..<size {
                let s = Int(symbol[u])
                let n = next[s]; next[s] += 1
                let nb = log - highBit(n)
                bits[u] = UInt8(nb)
                base[u] = UInt16((n << nb) - size)
            }
            self.init(log: log, symbol: symbol, bits: bits, base: base)
        }
    }

    private static func table(_ b: [UInt8], _ p: inout Int, _ end: Int, mode: Int, kind: Kind, previous: FSETable?) -> FSETable? {
        switch mode {
        case 0:
            switch kind {
            case .literalLength: return predefinedLiteralLengths
            case .offset: return predefinedOffsets
            case .matchLength: return predefinedMatchLengths
            }
        case 1:
            guard p < end else { return nil }
            let s = b[p]; p += 1
            return FSETable(log: 0, symbol: [s], bits: [0], base: [0])
        case 2:
            let (maxSymbol, maxLog): (Int, Int)
            switch kind {
            case .literalLength: (maxSymbol, maxLog) = (35, 9)
            case .offset: (maxSymbol, maxLog) = (31, 8)
            case .matchLength: (maxSymbol, maxLog) = (52, 9)
            }
            guard let (norm, log, used) = readCounts(b, p, end, maxSymbol: maxSymbol, maxLog: maxLog),
                  let table = FSETable(norm: norm, log: log) else { return nil }
            p += used
            return table
        default:
            return previous
        }
    }

    /// FSE normalized counts (RFC 8878 4.1.1), read forward; nil when malformed.
    private static func readCounts(_ b: [UInt8], _ start: Int, _ end: Int, maxSymbol: Int, maxLog: Int) -> ([Int], Int, Int)? {
        var bits = ForwardBits(b, start, end)
        let log = Int(bits.read(4)) + 5
        guard log <= maxLog else { return nil }
        var remaining = (1 << log) + 1
        var threshold = 1 << log
        var nbBits = log + 1
        var norm: [Int] = []
        var previousZero = false
        while remaining > 1 && norm.count <= maxSymbol {
            if previousZero {
                while true {
                    let repeats = Int(bits.read(2))
                    norm.append(contentsOf: repeatElement(0, count: repeats))
                    if repeats != 3 { break }
                }
                guard norm.count <= maxSymbol else { return nil }
            }
            let maximum = (2 * threshold - 1) - remaining
            var count: Int
            let low = Int(bits.peek(nbBits - 1))
            if low < maximum {
                count = low
                bits.position += nbBits - 1
            } else {
                count = Int(bits.peek(nbBits))
                if count >= threshold { count -= maximum }
                bits.position += nbBits
            }
            count -= 1
            remaining -= abs(count)
            norm.append(count)
            previousZero = count == 0
            while remaining < threshold { nbBits -= 1; threshold >>= 1 }
        }
        guard remaining == 1, norm.count <= maxSymbol + 1 else { return nil }
        let used = (bits.position + 7) / 8
        guard start + used <= end else { return nil }
        return (norm, log, used)
    }

    private static let predefinedLiteralLengths = FSETable(norm: [4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2,
                                                                 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1], log: 6)!
    private static let predefinedMatchLengths = FSETable(norm: [1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
                                                                1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
                                                                -1, -1, -1, -1, -1], log: 6)!
    private static let predefinedOffsets = FSETable(norm: [1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
                                                           -1, -1, -1, -1, -1], log: 5)!

    private static let llBase: [Int] = Array(0...15) + [16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096,
                                                         8192, 16384, 32768, 65536]
    private static let llBits: [Int] = Array(repeating: 0, count: 16) + [1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
    private static let mlBase: [Int] = Array(3...34) + [35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051, 4099,
                                                         8195, 16387, 32771, 65539]
    private static let mlBits: [Int] = Array(repeating: 0, count: 32) + [1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]

    static func highBit(_ v: Int) -> Int { Int.bitWidth - 1 - v.leadingZeroBitCount }
}

/// Bits read from the end of a stream towards its start; the last byte's highest set bit marks where they begin.
/// Reading past the start gives zero bits and a negative position (the stream overflowed).
private struct BackwardBits {
    let data: [UInt8]
    let start: Int
    let end: Int
    var position: Int

    init?(_ data: [UInt8], _ start: Int, _ end: Int) {
        guard end > start, data[end - 1] != 0 else { return nil }
        self.data = data; self.start = start; self.end = end
        position = (end - start - 1) * 8 + Zstd.highBit(Int(data[end - 1]))
    }

    func peek(_ n: Int) -> UInt64 {
        if n == 0 { return 0 }
        let low = position - n
        if low >= 0 { return bits(low, n) }
        if position <= 0 { return 0 }
        return bits(0, position) << UInt64(-low)
    }

    mutating func read(_ n: Int) -> UInt64 {
        let value = peek(n)
        position -= n
        return value
    }

    private func bits(_ low: Int, _ n: Int) -> UInt64 {
        let first = start + (low >> 3), shift = low & 7
        let needed = (shift + n + 7) >> 3
        var value: UInt64 = 0
        for k in 0..<needed where first + k < end { value |= UInt64(data[first + k]) << UInt64(8 * k) }
        return (value >> UInt64(shift)) & (n >= 64 ? ~0 : (1 << UInt64(n)) - 1)
    }
}

/// Bits read from the start of a stream forward (FSE table descriptions).
private struct ForwardBits {
    let data: [UInt8]
    let start: Int
    let end: Int
    var position = 0

    init(_ data: [UInt8], _ start: Int, _ end: Int) { self.data = data; self.start = start; self.end = end }

    func peek(_ n: Int) -> UInt64 {
        if n == 0 { return 0 }
        let first = start + (position >> 3), shift = position & 7
        let needed = (shift + n + 7) >> 3
        var value: UInt64 = 0
        for k in 0..<needed where first + k < end { value |= UInt64(data[first + k]) << UInt64(8 * k) }
        return (value >> UInt64(shift)) & ((1 << UInt64(n)) - 1)
    }

    mutating func read(_ n: Int) -> UInt64 {
        let value = peek(n)
        position += n
        return value
    }
}

/// XXH64 (seed 0), the content checksum of a Zstandard frame (its low 32 bits).
enum XXH64 {
    private static let p1: UInt64 = 11_400_714_785_074_694_791
    private static let p2: UInt64 = 14_029_467_366_897_019_727
    private static let p3: UInt64 = 1_609_587_929_392_839_161
    private static let p4: UInt64 = 9_650_029_242_287_828_579
    private static let p5: UInt64 = 2_870_177_450_012_600_261

    private static func rotl(_ x: UInt64, _ r: UInt64) -> UInt64 { (x << r) | (x >> (64 - r)) }

    private static func round(_ acc: UInt64, _ input: UInt64) -> UInt64 {
        rotl(acc &+ input &* p2, 31) &* p1
    }

    private static func merge(_ acc: UInt64, _ value: UInt64) -> UInt64 {
        (acc ^ round(0, value)) &* p1 &+ p4
    }

    static func hash(_ data: [UInt8], seed: UInt64 = 0) -> UInt64 {
        data.withUnsafeBytes { raw -> UInt64 in
            let n = raw.count
            func u64(_ i: Int) -> UInt64 { UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)) }
            func u32(_ i: Int) -> UInt64 { UInt64(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
            var i = 0
            var h: UInt64
            if n >= 32 {
                var v1 = seed &+ p1 &+ p2, v2 = seed &+ p2, v3 = seed, v4 = seed &- p1
                while i + 32 <= n {
                    v1 = round(v1, u64(i)); v2 = round(v2, u64(i + 8)); v3 = round(v3, u64(i + 16)); v4 = round(v4, u64(i + 24))
                    i += 32
                }
                h = rotl(v1, 1) &+ rotl(v2, 7) &+ rotl(v3, 12) &+ rotl(v4, 18)
                h = merge(h, v1); h = merge(h, v2); h = merge(h, v3); h = merge(h, v4)
            } else {
                h = seed &+ p5
            }
            h = h &+ UInt64(n)
            while i + 8 <= n {
                h ^= round(0, u64(i))
                h = rotl(h, 27) &* p1 &+ p4
                i += 8
            }
            if i + 4 <= n {
                h ^= u32(i) &* p1
                h = rotl(h, 23) &* p2 &+ p3
                i += 4
            }
            while i < n {
                h ^= UInt64(raw[i]) &* p5
                h = rotl(h, 11) &* p1
                i += 1
            }
            h ^= h >> 33; h = h &* p2
            h ^= h >> 29; h = h &* p3
            h ^= h >> 32
            return h
        }
    }
}
