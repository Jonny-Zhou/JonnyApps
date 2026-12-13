import Foundation
import Security
import CryptoKit

// MARK: - 证书查看模型

struct CertificateDetails {
    var commonName : String?
    var subject : String?
    var issuer : String?
    var issuerCommonName : String?
    var serialNumber : String?
    var notBefore : Date?
    var notAfter : Date?
    var hasPrivateKey : Bool
    var isSelfSigned : Bool
    var keyAlgorithm : String?
    var fingerprintSHA256 : String
}

struct ProvisioningDetails {
    var name : String?
    var teamName : String?
    var teamID : String?
    var appIDName : String?
    var applicationIdentifier : String?
    var uuid : String?
    var creationDate : Date?
    var expirationDate : Date?
    var deviceCount : Int?
    var provisionsAllDevices : Bool
    var getTaskAllow : Bool?
    var appGroups : [String]
    var pushEnvironment : String?
    var associatedDomains : [String]
    var keychainAccessGroups : [String]
    var iCloudContainers : [String]
    var certificates : [CertificateDetails]
}

enum CertificateInspectionResult {
    case certificate(CertificateDetails)
    case provisioning(ProvisioningDetails)
}

enum CertificateError : LocalizedError {
    case wrongPassword
    case invalidP12
    case invalidCertificate
    case invalidProvision
    case unsupportedFile
    case readFailed(String)

    var errorDescription : String? {
        switch self {
        case .wrongPassword : return "P12 密码不正确，请重新输入。"
        case .invalidP12 : return "这个 P12 文件无法解析，可能已损坏或不是标准 PKCS#12 文件。"
        case .invalidCertificate : return "这个证书文件无法解析，可能已损坏或不是标准 X.509 证书。"
        case .invalidProvision : return "这个描述文件无法解析，可能已损坏或不是标准 mobileprovision 文件。"
        case .unsupportedFile : return "只支持 .p12 / .pfx / .cer / .crt / .der / .pem / .mobileprovision 文件。"
        case .readFailed(let detail) : return "读取失败：\(detail)"
        }
    }
}

// MARK: - 证书解析

enum CertificateInspector {
    static func inspect(url : URL, password : String?) throws -> CertificateInspectionResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        let data : Data
        do {
            data = try Data(contentsOf : url)
        } catch {
            throw CertificateError.readFailed(error.localizedDescription)
        }
        return try inspect(data : data, fileName : url.lastPathComponent, password : password)
    }

    static func inspect(data : Data, fileName : String, password : String?) throws -> CertificateInspectionResult {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "p12", "pfx" :
            return .certificate(try inspectP12(data : data, password : password ?? ""))
        case "cer", "crt", "der", "pem" :
            return .certificate(try inspectCertificateData(data))
        case "mobileprovision", "provisionprofile" :
            return .provisioning(try inspectProvision(data))
        default :
            if data.range(of : Data("<?xml".utf8)) != nil, data.range(of : Data("</plist>".utf8)) != nil {
                return .provisioning(try inspectProvision(data))
            }
            if let details = try? inspectCertificateData(data) {
                return .certificate(details)
            }
            throw CertificateError.unsupportedFile
        }
    }

    static func isP12(fileName : String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return ext == "p12" || ext == "pfx"
    }

    // MARK: P12

    private static func inspectP12(data : Data, password : String) throws -> CertificateDetails {
        let options : [String : Any] = [kSecImportExportPassphrase as String : password]
        var items : CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        if status == errSecAuthFailed {
            throw CertificateError.wrongPassword
        }
        guard status == errSecSuccess, let items, CFArrayGetCount(items) > 0 else {
            throw CertificateError.invalidP12
        }
        func dictionaryValue(_ dict : CFDictionary, _ key : CFString) -> UnsafeRawPointer? {
            CFDictionaryGetValue(dict, Unmanaged.passUnretained(key).toOpaque())
        }
        for index in 0..<CFArrayGetCount(items) {
            let item = unsafeBitCast(CFArrayGetValueAtIndex(items, index), to : CFDictionary.self)
            if let identityPointer = dictionaryValue(item, kSecImportItemIdentity) {
                let secIdentity = unsafeBitCast(identityPointer, to : SecIdentity.self)
                var certificate : SecCertificate?
                guard SecIdentityCopyCertificate(secIdentity, &certificate) == errSecSuccess,
                      let certificate else { continue }
                var privateKey : SecKey?
                let hasKey = SecIdentityCopyPrivateKey(secIdentity, &privateKey) == errSecSuccess
                let der = SecCertificateCopyData(certificate) as Data
                var details = try parseX509(der)
                details.hasPrivateKey = hasKey
                return details
            }
        }
        for index in 0..<CFArrayGetCount(items) {
            let item = unsafeBitCast(CFArrayGetValueAtIndex(items, index), to : CFDictionary.self)
            if let chainPointer = dictionaryValue(item, kSecImportItemCertChain) {
                let chain = unsafeBitCast(chainPointer, to : CFArray.self)
                if CFArrayGetCount(chain) > 0 {
                    let first = unsafeBitCast(CFArrayGetValueAtIndex(chain, 0), to : SecCertificate.self)
                    var details = try parseX509(SecCertificateCopyData(first) as Data)
                    details.hasPrivateKey = false
                    return details
                }
            }
        }
        throw CertificateError.invalidP12
    }

    // MARK: CER / PEM

    private static func inspectCertificateData(_ data : Data) throws -> CertificateDetails {
        let der : Data
        if let pem = String(data : data, encoding : .utf8),
           pem.contains("BEGIN CERTIFICATE") {
            let base64 = pem
                .components(separatedBy : .newlines)
                .filter { !$0.contains("-----") }
                .joined()
            guard let decoded = Data(base64Encoded : base64, options : [.ignoreUnknownCharacters]) else {
                throw CertificateError.invalidCertificate
            }
            der = decoded
        } else {
            der = data
        }
        guard SecCertificateCreateWithData(nil, der as CFData) != nil else {
            throw CertificateError.invalidCertificate
        }
        return try parseX509(der)
    }

    // MARK: 描述文件

    private static func inspectProvision(_ data : Data) throws -> ProvisioningDetails {
        guard let start = data.range(of : Data("<?xml".utf8)),
              let end = data.range(of : Data("</plist>".utf8)) else {
            throw CertificateError.invalidProvision
        }
        let slice = Data(data[start.lowerBound..<end.upperBound])
        let object : Any
        do {
            object = try PropertyListSerialization.propertyList(from : slice, options : [], format : nil)
        } catch {
            throw CertificateError.invalidProvision
        }
        guard let profile = object as? [String : Any] else {
            throw CertificateError.invalidProvision
        }
        let entitlements = (profile["Entitlements"] as? [String : Any]) ?? [:]
        let certificates = dataArray(profile["DeveloperCertificates"]).compactMap { try? parseX509($0) }
        return ProvisioningDetails(
            name : profile["Name"] as? String,
            teamName : profile["TeamName"] as? String,
            teamID : stringArray(profile["TeamIdentifier"]).first ?? (entitlements["com.apple.developer.team-identifier"] as? String),
            appIDName : profile["AppIDName"] as? String,
            applicationIdentifier : entitlements["application-identifier"] as? String,
            uuid : profile["UUID"] as? String,
            creationDate : profile["CreationDate"] as? Date,
            expirationDate : profile["ExpirationDate"] as? Date,
            deviceCount : profile["ProvisionedDevices"] == nil ? nil : stringArray(profile["ProvisionedDevices"]).count,
            provisionsAllDevices : boolValue(profile["ProvisionsAllDevices"]) ?? false,
            getTaskAllow : boolValue(entitlements["get-task-allow"]),
            appGroups : stringArray(entitlements["com.apple.security.application-groups"]),
            pushEnvironment : entitlements["aps-environment"] as? String,
            associatedDomains : stringArray(entitlements["com.apple.developer.associated-domains"]),
            keychainAccessGroups : stringArray(entitlements["keychain-access-groups"]),
            iCloudContainers : uniqueStrings(
                stringArray(entitlements["com.apple.developer.icloud-container-identifiers"]) +
                stringArray(entitlements["com.apple.developer.ubiquity-container-identifiers"])
            ),
            certificates : certificates
        )
    }

    // MARK: X.509 解析

    private struct TLV {
        var tag : Int
        var start : Int
        var contentStart : Int
        var length : Int
        var end : Int
    }

    private static func parseX509(_ der : Data) throws -> CertificateDetails {
        let bytes = [UInt8](der)
        func readTLV(_ offset : Int) -> TLV? {
            guard offset >= 0, offset + 2 <= bytes.count else { return nil }
            var pos = offset
            let tag = Int(bytes[pos])
            pos += 1
            if (tag & 0x1F) == 0x1F {
                while pos < bytes.count {
                    let byte = bytes[pos]
                    pos += 1
                    if (byte & 0x80) == 0 { break }
                }
            }
            guard pos < bytes.count else { return nil }
            let firstLength = Int(bytes[pos])
            pos += 1
            var length = 0
            if firstLength < 0x80 {
                length = firstLength
            } else {
                let count = firstLength & 0x7F
                guard count >= 1, count <= 4, pos + count <= bytes.count else { return nil }
                for i in 0..<count {
                    length = (length << 8) | Int(bytes[pos + i])
                }
                pos += count
            }
            guard length >= 0, pos + length <= bytes.count else { return nil }
            return TLV(tag : tag, start : offset, contentStart : pos, length : length, end : pos + length)
        }
        func parseTime(_ tlv : TLV) -> Date? {
            guard let text = String(bytes : Array(bytes[tlv.contentStart..<tlv.end]), encoding : .ascii) else { return nil }
            let chars = Array(text)
            let yearDigits = tlv.tag == 0x17 ? 2 : 4
            guard chars.count >= yearDigits + 8 else { return nil }
            func number(_ start : Int, _ count : Int) -> Int? {
                guard start + count <= chars.count else { return nil }
                return Int(String(chars[start..<(start + count)]))
            }
            guard var year = number(0, yearDigits),
                  let month = number(yearDigits, 2),
                  let day = number(yearDigits + 2, 2),
                  let hour = number(yearDigits + 4, 2),
                  let minute = number(yearDigits + 6, 2) else { return nil }
            if tlv.tag == 0x17 { year = year < 50 ? 2000 + year : 1900 + year }
            var pos = yearDigits + 8
            var second = 0
            if pos + 2 <= chars.count, number(pos, 2) != nil,
               pos + 2 == chars.count || chars[pos + 2] == "Z" || chars[pos + 2] == "+" || chars[pos + 2] == "-" || chars[pos + 2] == "." {
                second = number(pos, 2) ?? 0
                pos += 2
            }
            if pos < chars.count, chars[pos] == "." {
                pos += 1
                while pos < chars.count, chars[pos].isNumber { pos += 1 }
            }
            var offsetSeconds = 0
            if pos < chars.count, chars[pos] == "+" || chars[pos] == "-" {
                let sign = chars[pos] == "+" ? 1 : -1
                guard let offsetHour = number(pos + 1, 2), let offsetMinute = number(pos + 3, 2) else { return nil }
                offsetSeconds = sign * (offsetHour * 3600 + offsetMinute * 60)
            }
            var components = DateComponents()
            components.calendar = Calendar(identifier : .gregorian)
            components.timeZone = TimeZone(secondsFromGMT : 0)
            components.year = year
            components.month = month
            components.day = day
            components.hour = hour
            components.minute = minute
            components.second = second
            guard let date = components.calendar?.date(from : components) else { return nil }
            return date.addingTimeInterval(TimeInterval(-offsetSeconds))
        }
        func parseOID(_ tlv : TLV) -> String? {
            guard tlv.length > 0 else { return nil }
            let first = Int(bytes[tlv.contentStart])
            var parts = [first / 40, first % 40]
            var value = 0
            var inProgress = false
            for i in 1..<tlv.length {
                let byte = Int(bytes[tlv.contentStart + i])
                value = (value << 7) | (byte & 0x7F)
                inProgress = true
                if (byte & 0x80) == 0 {
                    parts.append(value)
                    value = 0
                    inProgress = false
                }
            }
            if inProgress { return nil }
            return parts.map(String.init).joined(separator : ".")
        }
        func parseDirectoryString(_ tlv : TLV) -> String? {
            let slice = Array(bytes[tlv.contentStart..<tlv.end])
            switch tlv.tag {
            case 0x0C, 0x13, 0x16, 0x1A : // UTF8 / Printable / IA5 / Visible
                return String(bytes : slice, encoding : .utf8)
            case 0x14 : // Teletex（近似 Latin-1）
                return String(bytes : slice, encoding : .isoLatin1)
            case 0x1E : // BMPString UTF-16BE
                var units : [UInt16] = []
                var i = 0
                while i + 1 < slice.count {
                    units.append((UInt16(slice[i]) << 8) | UInt16(slice[i + 1]))
                    i += 2
                }
                return String(decoding : units, as : UTF16.self)
            case 0x1C : // UniversalString UTF-32BE
                var scalars : [UnicodeScalar] = []
                var i = 0
                while i + 3 < slice.count {
                    let value = (UInt32(slice[i]) << 24) | (UInt32(slice[i + 1]) << 16) | (UInt32(slice[i + 2]) << 8) | UInt32(slice[i + 3])
                    if let scalar = UnicodeScalar(value) { scalars.append(scalar) }
                    i += 4
                }
                return String(String.UnicodeScalarView(scalars))
            default :
                return String(bytes : slice, encoding : .utf8)
            }
        }
        func oidShortName(_ oid : String) -> String {
            switch oid {
            case "2.5.4.3" : return "CN"
            case "2.5.4.10" : return "O"
            case "2.5.4.11" : return "OU"
            case "2.5.4.6" : return "C"
            case "2.5.4.7" : return "L"
            case "2.5.4.8" : return "ST"
            case "1.2.840.113549.1.9.1" : return "emailAddress"
            default : return oid
            }
        }
        func parseName(_ tlv : TLV) -> (dn : String?, commonName : String?) {
            var rdns : [String] = []
            var commonName : String? = nil
            var pos = tlv.contentStart
            while pos < tlv.end {
                guard let set = readTLV(pos) else { break }
                var inner = set.contentStart
                while inner < set.end {
                    guard let attribute = readTLV(inner), attribute.tag == 0x30 else { break }
                    if let oidTLV = readTLV(attribute.contentStart),
                       let oid = parseOID(oidTLV),
                       let valueTLV = readTLV(oidTLV.end),
                       let value = parseDirectoryString(valueTLV) {
                        rdns.append("\(oidShortName(oid))=\(value)")
                        if oid == "2.5.4.3" { commonName = value }
                    }
                    inner = attribute.end
                }
                pos = set.end
            }
            return (rdns.isEmpty ? nil : rdns.joined(separator : ", "), commonName)
        }

        guard let cert = readTLV(0), cert.tag == 0x30,
              let tbs = readTLV(cert.contentStart), tbs.tag == 0x30 else {
            throw CertificateError.invalidCertificate
        }
        var pos = tbs.contentStart
        guard let first = readTLV(pos) else { throw CertificateError.invalidCertificate }
        let serialTLV : TLV
        if first.tag == 0xA0 {
            guard let serial = readTLV(first.end) else { throw CertificateError.invalidCertificate }
            serialTLV = serial
        } else {
            serialTLV = first
        }
        pos = serialTLV.end
        var serialBytes = Array(bytes[serialTLV.contentStart..<serialTLV.end])
        while serialBytes.count > 1, serialBytes.first == 0 { serialBytes.removeFirst() }
        let serialNumber = serialBytes.map { String(format : "%02X", $0) }.joined(separator : ":")

        guard let signature = readTLV(pos) else { throw CertificateError.invalidCertificate }
        pos = signature.end
        guard let issuerTLV = readTLV(pos) else { throw CertificateError.invalidCertificate }
        pos = issuerTLV.end
        guard let validity = readTLV(pos), validity.tag == 0x30,
              let notBeforeTLV = readTLV(validity.contentStart),
              let notAfterTLV = readTLV(notBeforeTLV.end) else {
            throw CertificateError.invalidCertificate
        }
        pos = validity.end
        guard let subjectTLV = readTLV(pos) else { throw CertificateError.invalidCertificate }
        pos = subjectTLV.end

        var keyAlgorithm : String? = nil
        if let spki = readTLV(pos), spki.tag == 0x30,
           let algorithm = readTLV(spki.contentStart), algorithm.tag == 0x30,
           let oidTLV = readTLV(algorithm.contentStart),
           let oid = parseOID(oidTLV) {
            switch oid {
            case "1.2.840.113549.1.1.1" : keyAlgorithm = "RSA"
            case "1.2.840.10045.2.1" : keyAlgorithm = "EC"
            case "1.3.101.112" : keyAlgorithm = "Ed25519"
            case "1.3.101.113" : keyAlgorithm = "Ed448"
            default : keyAlgorithm = oid
            }
        }

        let issuer = parseName(issuerTLV)
        let subject = parseName(subjectTLV)
        let issuerRaw = Array(bytes[issuerTLV.start..<issuerTLV.end])
        let subjectRaw = Array(bytes[subjectTLV.start..<subjectTLV.end])
        var hasher = CryptoKit.SHA256()
        hasher.update(data : der)
        let fingerprint = hasher.finalize().map { String(format : "%02X", $0) }.joined(separator : ":")

        return CertificateDetails(
            commonName : subject.commonName,
            subject : subject.dn,
            issuer : issuer.dn,
            issuerCommonName : issuer.commonName,
            serialNumber : serialNumber.isEmpty ? nil : serialNumber,
            notBefore : parseTime(notBeforeTLV),
            notAfter : parseTime(notAfterTLV),
            hasPrivateKey : false,
            isSelfSigned : issuerRaw == subjectRaw,
            keyAlgorithm : keyAlgorithm,
            fingerprintSHA256 : fingerprint
        )
    }

    // MARK: plist 辅助

    private static func stringArray(_ value : Any?) -> [String] {
        if let array = value as? [String] { return array }
        if let array = value as? [Any] {
            return array.compactMap { item in
                if let string = item as? String { return string }
                if let number = item as? NSNumber { return number.stringValue }
                return nil
            }
        }
        if let string = value as? String { return [string] }
        return []
    }

    private static func boolValue(_ value : Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }

    private static func dataArray(_ value : Any?) -> [Data] {
        if let array = value as? [Data] { return array }
        if let array = value as? [Any] {
            return array.compactMap { $0 as? Data }
        }
        if let data = value as? Data { return [data] }
        return []
    }

    private static func uniqueStrings(_ values : [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}
