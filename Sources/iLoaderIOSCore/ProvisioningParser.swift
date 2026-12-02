import Foundation

public struct ProvisioningProfileInfo: Equatable, Sendable {
    public let appIDName: String
    public let teamIdentifier: String
    public let creationDate: Date?
    public let expirationDate: Date
    public let uuid: String

    public init(
        appIDName: String,
        teamIdentifier: String,
        creationDate: Date?,
        expirationDate: Date,
        uuid: String
    ) {
        self.appIDName = appIDName
        self.teamIdentifier = teamIdentifier
        self.creationDate = creationDate
        self.expirationDate = expirationDate
        self.uuid = uuid
    }
}

public enum ProvisioningParser {
    /// Extrae el XML `<plist>...</plist>` incrustado dentro de un archivo CMS/DER
    /// `embedded.mobileprovision` y devuelve la fecha real `ExpirationDate`.
    public static func parse(data: Data) -> ProvisioningProfileInfo? {
        let startMarker = Data("<plist".utf8)
        let xmlMarker = Data("<?xml".utf8)
        let endMarker = Data("</plist>".utf8)

        let startRange = data.range(of: xmlMarker) ?? data.range(of: startMarker)
        guard let start = startRange?.lowerBound,
              let endRange = data.range(of: endMarker, in: start..<data.endIndex)
        else {
            return nil
        }

        let plistData = data.subdata(in: start..<endRange.upperBound)
        guard let rawObj = try? PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ),
            let dict = rawObj as? [String: Any],
            let expirationDate = dict["ExpirationDate"] as? Date
        else {
            return nil
        }

        let appIDName = (dict["AppIDName"] as? String)
            ?? (dict["Name"] as? String)
            ?? ""
        let teams = (dict["TeamIdentifier"] as? [String]) ?? []
        let teamId = teams.first ?? ""
        let creationDate = dict["CreationDate"] as? Date
        let uuid = (dict["UUID"] as? String) ?? ""

        return ProvisioningProfileInfo(
            appIDName: appIDName,
            teamIdentifier: teamId,
            creationDate: creationDate,
            expirationDate: expirationDate,
            uuid: uuid
        )
    }

    public static func parse(fileURL: URL) -> ProvisioningProfileInfo? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return parse(data: data)
    }

    public static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: raw) { return d }
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.date(from: raw)
    }
}
