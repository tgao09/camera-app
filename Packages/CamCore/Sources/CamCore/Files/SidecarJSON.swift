import Foundation

/// How the sidecars of takes and photos are written.
enum SidecarJSON {
    private struct Version: Decodable { var version: Int }

    static func encode(_ sidecar: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        // One odd reading from the camera must not cost the whole record.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return try encoder.encode(sidecar)
    }

    static func decode<Sidecar: Decodable>(_ type: Sidecar.Type, from data: Data, newest: Int) throws -> Sidecar {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        let version = try decoder.decode(Version.self, from: data).version
        guard version <= newest else { throw SidecarError.newerVersion(version) }
        return try decoder.decode(type, from: data)
    }
}
