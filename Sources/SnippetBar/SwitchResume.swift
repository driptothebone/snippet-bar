import Foundation

/// One switch the user left on (#11). Saved next to snippets.json so that
/// after a quit, crash, restart or update the switch comes back on its own
/// until the user turns it off. Nothing here is tied to a particular switch.
///
/// A record holds a fingerprint (SHA-256) of the switch's category, name and
/// exact command, never the text itself. A command can be as large as
/// snippets.json allows, so keeping it would make the file larger than any
/// sane load limit and let one big switch disable the others; the fingerprint
/// keeps every record the same small size whatever the switch holds, and the
/// file can never carry a command to run.
struct SwitchResumeRecord: Codable, Equatable, Hashable, Sendable {
    /// `fingerprint(category:name:command:)` of the switch that was running.
    /// A record is resumed only while snippets.json still holds a switch with
    /// this exact category, name and command.
    var fingerprint: String
    /// The supervisor process that ran it. A relaunch waits for that old copy
    /// to finish before starting the command again, so two never overlap.
    var supervisor: Int32?

    init(fingerprint: String, supervisor: Int32?) {
        self.fingerprint = fingerprint
        self.supervisor = supervisor
    }

    init(category: String, name: String, command: String, supervisor: Int32?) {
        self.init(fingerprint: Self.fingerprint(category: category, name: name, command: command),
                  supervisor: supervisor)
    }

    /// SHA-256 (lowercase hex) over the three fields, each with its byte
    /// length in front, so no category/name/command split can collide.
    static func fingerprint(category: String, name: String, command: String) -> String {
        var message = Array("snippet-bar.switch.v1".utf8)
        for field in [category, name, command] {
            let bytes = Array(field.utf8)
            message.append(0)
            withUnsafeBytes(of: UInt64(bytes.count).bigEndian) { message.append(contentsOf: $0) }
            message.append(contentsOf: bytes)
        }
        return SHA256Hash.hex(message)
    }
}

/// `running-switches.json` in the snippets folder. It holds only which
/// switches are on, never a command: every record must match a switch in
/// snippets.json exactly (`SwitchResumePlan`), so this file cannot start
/// anything the user has not saved as a switch.
struct SwitchResumeStore: Sendable {
    static let fileName = "running-switches.json"
    /// Records are fixed-size fingerprints (a few hundred bytes for the three
    /// switches that are allowed), so this is far above any real file and
    /// anything larger is not ours.
    static let maximumBytes = 64 * 1024
    static let formatVersion = 1

    private struct File: Codable {
        var version: Int
        var running: [SwitchResumeRecord]
    }

    enum SaveError: Error { case tooLarge }

    let url: URL
    private let write: @Sendable (Data, URL) throws -> Void

    init(directory: URL,
         write: @escaping @Sendable (Data, URL) throws -> Void = { try SnippetRepository.writeOwnerOnlyAtomically($0, to: $1) }) {
        url = directory.appending(path: Self.fileName)
        self.write = write
    }

    /// The saved records. A missing, unreadable, foreign, oversized or unknown
    /// file resumes nothing: when in doubt a switch stays off.
    func load() -> [SwitchResumeRecord] {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
              let size = (attributes[.size] as? NSNumber)?.intValue, size <= Self.maximumBytes,
              let data = try? Data(contentsOf: url), data.count <= Self.maximumBytes,
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.version == Self.formatVersion else { return [] }
        return file.running
    }

    /// Never writes a file `load()` would refuse.
    func save(_ records: [SwitchResumeRecord]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(File(version: Self.formatVersion, running: records))
        guard data.count <= Self.maximumBytes else { throw SaveError.tooLarge }
        try write(data, url)
    }
}

enum SwitchResumePlan {
    struct Resumable: Equatable {
        let selection: Selection
        let command: String
        let record: SwitchResumeRecord
    }

    /// The switches that may run again: those in the document whose category,
    /// name and exact command match a saved record. Anything else (edited,
    /// deleted, no longer a switch, unknown fingerprint) is not resumed. Each
    /// switch at most once, in document order; the first record wins.
    static func resumable(_ records: [SwitchResumeRecord], in document: SnippetDocument) -> [Resumable] {
        var byFingerprint: [String: SwitchResumeRecord] = [:]
        for record in records where byFingerprint[record.fingerprint] == nil {
            byFingerprint[record.fingerprint] = record
        }
        var seen = Set<Selection>()
        var result: [Resumable] = []
        for category in document.categories {
            for snippet in category.snippets where snippet.kind == .switch {
                let fingerprint = SwitchResumeRecord.fingerprint(category: category.name, name: snippet.name, command: snippet.body)
                let selection = Selection(category: category.name, name: snippet.name)
                guard let record = byFingerprint[fingerprint], seen.insert(selection).inserted else { continue }
                result.append(Resumable(selection: selection, command: snippet.body, record: record))
            }
        }
        return result
    }
}

/// SHA-256 (FIPS 180-4), small and dependency-free so the app and the Linux
/// checks share one implementation. Only used to fingerprint switches.
enum SHA256Hash {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    static func hex(_ message: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var output = [UInt8]()
        for byte in digest(message) {
            output.append(digits[Int(byte >> 4)])
            output.append(digits[Int(byte & 15)])
        }
        return String(decoding: output, as: UTF8.self)
    }

    static func digest(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var padded = message
        padded.append(0x80)
        while padded.count % 64 != 56 { padded.append(0) }
        withUnsafeBytes(of: (UInt64(message.count) &* 8).bigEndian) { padded.append(contentsOf: $0) }
        var w = [UInt32](repeating: 0, count: 64)
        for block in stride(from: 0, to: padded.count, by: 64) {
            for i in 0..<16 {
                let j = block + i * 4
                w[i] = UInt32(padded[j]) << 24 | UInt32(padded[j + 1]) << 16 | UInt32(padded[j + 2]) << 8 | UInt32(padded[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let choice = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ choice &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ majority
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }
        var out = [UInt8]()
        for word in h {
            out.append(UInt8(truncatingIfNeeded: word >> 24))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word))
        }
        return out
    }

    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
}
