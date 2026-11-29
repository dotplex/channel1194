// A version number in front of every encoded message and file, so that a reader can tell a
// newer format from a damaged one. Binary property lists; decoding never traps.

import Foundation

enum VersionedCoding {
    private struct Header: Decodable {
        let version: Int
    }

    private struct Envelope<Body: Codable>: Codable {
        let version: Int
        let body: Body
    }

    static func encode<Body: Codable>(_ body: Body, version: Int) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(Envelope(version: version, body: body))
    }

    /// The version in front of `data`, or nil if `data` is not an envelope.
    static func version(of data: Data) -> Int? {
        try? PropertyListDecoder().decode(Header.self, from: data).version
    }

    /// The body of `data` if it carries exactly `version`, else nil.
    static func decode<Body: Codable>(_ type: Body.Type, from data: Data, version: Int) -> Body? {
        guard let envelope = try? PropertyListDecoder().decode(Envelope<Body>.self, from: data),
              envelope.version == version else { return nil }
        return envelope.body
    }
}
