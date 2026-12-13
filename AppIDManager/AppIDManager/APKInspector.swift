import Foundation

// MARK: - APK 体检模型

struct APKPermission : Identifiable {
var name : String
var chineseName : String?
var isDangerous : Bool
var id : String { name}
var shortName : String { name.split(separator : ".").last.map(String.init) ?? name}
}

struct APKFeature : Identifiable {
var name : String
var required : Bool
var glEsVersion : String?
var id : String { name}
}

struct APKInspection {
var fileName : String
var fileSize : Int64
var appName : String?
var packageName : String
var versionName : String?
var versionCode : Int64?
var versionCodeMajor : Int64?
var minSdk : Int?
var targetSdk : Int?
var maxSdk : Int?
var compileSdk : Int?
var compileSdkCodename : String?
var permissions : [APKPermission]
var features : [APKFeature]
var abis : [String]
var screensText : String?
var activityCount : Int
var serviceCount : Int
var receiverCount : Int
var providerCount : Int
var exportedCount : Int
var mainActivity : String?
var applicationClass : String?
var debuggable : Bool
var allowBackup : Bool?
var usesCleartextTraffic : Bool?
var largeHeap : Bool
var signingSchemes : [String]
var certSHA256 : String?
var certSubjectCN : String?
var certIssuerCN : String?
var iconData : Data?
var iconNote : String?
var dexCount : Int
var dexSize : Int64
var nativeLibSize : Int64
var entryCount : Int

var displayName : String { appName ?? packageName}

var fullVersionCode : String? {
guard let code = versionCode else { return nil}
if let major = versionCodeMajor, major > 0 {
return "\(major << 32 | (code & 0xFFFFFFFF))（major \(major) / code \(code)）"
}
return "\(code)"
}

var dangerousPermissions : [APKPermission] { permissions.filter(\.isDangerous)}

var summaryText : String {
var lines : [String] = []
lines.append("【APK 体检】\(displayName)")
lines.append("包名：\(packageName)")
if let versionName { lines.append("版本：\(versionName)\(fullVersionCode.map { "（versionCode \($0)）"} ?? "")")}
if let minSdk { lines.append("最低兼容：Android \(APKInspector.androidVersionName(forSdk : minSdk))（API \(minSdk)）")}
if let targetSdk { lines.append("目标版本：Android \(APKInspector.androidVersionName(forSdk : targetSdk))（API \(targetSdk)）")}
if let compileSdk { lines.append("编译版本：API \(compileSdk)\(compileSdkCodename.map { "（\($0)）"} ?? "")")}
if !abis.isEmpty { lines.append("CPU 架构：\(abis.joined(separator : "、"))")}
lines.append("权限：共 \(permissions.count) 项，其中敏感权限 \(dangerousPermissions.count) 项")
if !dangerousPermissions.isEmpty {
lines.append("敏感权限：" + dangerousPermissions.map { $0.chineseName ?? $0.shortName}.joined(separator : "、"))
}
lines.append("组件：Activity \(activityCount) / Service \(serviceCount) / Receiver \(receiverCount) / Provider \(providerCount)，对外暴露 \(exportedCount) 个")
if let mainActivity { lines.append("主入口：\(mainActivity)")}
if !signingSchemes.isEmpty { lines.append("签名方案：\(signingSchemes.joined(separator : " + "))")}
if let certSHA256 { lines.append("证书 SHA-256：\(certSHA256)")}
if debuggable { lines.append("⚠️ 可调试（debuggable=true）")}
if usesCleartextTraffic == true { lines.append("⚠️ 允许明文 HTTP 流量")}
lines.append("文件：\(fileName) · \(Format.fileSize(fileSize))，共 \(entryCount) 个条目，DEX \(dexCount) 个（\(Format.fileSize(dexSize))），原生库 \(Format.fileSize(nativeLibSize))")
return lines.joined(separator : "\n")
}
}

// MARK: - 字节读取工具（全部边界检查）

struct ByteReader {
let bytes : [UInt8]
var count : Int { bytes.count}

func u8(_ o : Int) -> UInt8? {
guard o >= 0, o < bytes.count else { return nil}
return bytes[o]
}
func u16(_ o : Int) -> UInt16? {
guard o >= 0, o + 2 <= bytes.count else { return nil}
return UInt16(bytes[o]) | (UInt16(bytes[o + 1]) << 8)
}
func u32(_ o : Int) -> UInt32? {
guard o >= 0, o + 4 <= bytes.count else { return nil}
return UInt32(bytes[o]) | (UInt32(bytes[o + 1]) << 8) | (UInt32(bytes[o + 2]) << 16) | (UInt32(bytes[o + 3]) << 24)
}
func i32(_ o : Int) -> Int32? { u32(o).map { Int32(bitPattern : $0)}}
func u64(_ o : Int) -> UInt64? {
guard o >= 0, o + 8 <= bytes.count else { return nil}
var v : UInt64 = 0
for k in 0..<8 { v |= UInt64(bytes[o + k]) << (8 * k)}
return v
}
func slice(_ o : Int, _ n : Int) -> [UInt8]? {
guard o >= 0, n >= 0, o + n <= bytes.count else { return nil}
return Array(bytes[o..<(o + n)])
}
}

// MARK: - Android 字符串池（AXML 与 resources.arsc 共用）

struct StringPool {
var strings : [String] = []

/// 在 chunk 起始处解析字符串池；失败返回空池。
static func parse(_ r : ByteReader, chunkStart : Int) -> StringPool {
var pool = StringPool()
guard let headerSize = r.u16(chunkStart + 2).map(Int.init),
let chunkSize = r.u32(chunkStart + 4).map(Int.init),
let stringCount = r.u32(chunkStart + 8).map(Int.init),
let flags = r.u32(chunkStart + 16),
let stringsStart = r.u32(chunkStart + 20).map(Int.init),
stringCount >= 0, stringCount < 1_000_000,
chunkSize > 0, chunkStart + chunkSize <= r.count else { return pool}
let isUTF8 = (flags & 0x100) != 0
let offsetsStart = chunkStart + headerSize
let dataStart = chunkStart + stringsStart
pool.strings.reserveCapacity(stringCount)
for i in 0..<stringCount {
guard let rel = r.u32(offsetsStart + i * 4).map(Int.init) else {
pool.strings.append("")
continue
}
let pos = dataStart + rel
if isUTF8 {
pool.strings.append(readUTF8(r, pos) ?? "")
} else {
pool.strings.append(readUTF16(r, pos) ?? "")
}
}
return pool
}

func string(at index : Int) -> String? {
guard index >= 0, index < strings.count else { return nil}
return strings[index]
}

/// UTF-8 池字符串：先 u16 字符数（可变长），再 u8 字节数（可变长），然后字节 + NUL。
private static func readUTF8(_ r : ByteReader, _ start : Int) -> String? {
var pos = start
func readLen8() -> Int? {
guard let b0 = r.u8(pos) else { return nil}
pos += 1
if b0 & 0x80 == 0 { return Int(b0)}
guard let b1 = r.u8(pos) else { return nil}
pos += 1
return (Int(b0 & 0x7F) << 8) | Int(b1)
}
guard readLen8() != nil, let byteLen = readLen8(), byteLen >= 0, byteLen < 10_000_000,
let raw = r.slice(pos, byteLen) else { return nil}
return String(bytes : raw, encoding:.utf8)
}

/// UTF-16 池字符串：u16 字符数（高位续接），然后 UTF-16LE + NUL。
private static func readUTF16(_ r : ByteReader, _ start : Int) -> String? {
var pos = start
guard let first = r.u16(pos) else { return nil}
pos += 2
var length = Int(first)
if first & 0x8000 != 0 {
guard let second = r.u16(pos) else { return nil}
pos += 2
length = (Int(first & 0x7FFF) << 16) | Int(second)
}
guard length >= 0, length < 5_000_000, let raw = r.slice(pos, length * 2) else { return nil}
var units : [UInt16] = []
units.reserveCapacity(length)
for i in 0..<length {
units.append(UInt16(raw[i * 2]) | (UInt16(raw[i * 2 + 1]) << 8))
}
return String(decoding : units, as : UTF16.self)
}
}

// MARK: - AXML 解析

struct AXMLAttribute {
var name : String
var resId : UInt32?
var rawValue : String?
var type : UInt8
var data : UInt32
var stringValue : String?

var intValue : Int? {
switch type {
case 0x10, 0x11, 0x1C, 0x1D, 0x1E, 0x1F :
return Int(Int32(bitPattern : data))
case 0x03 :
return stringValue.flatMap { Int($0)} ?? rawValue.flatMap { Int($0)}
default :
return nil
}
}

var boolValue : Bool? {
switch type {
case 0x12 : return data != 0
case 0x03 :
let s = (stringValue ?? rawValue)?.lowercased()
if s == "true" { return true}
if s == "false" { return false}
return nil
default : return nil
}
}

var textValue : String? { stringValue ?? rawValue}
var refId : UInt32? { type == 0x01 ? data : nil }
}

struct AXMLElement {
var name : String
var attributes : [AXMLElementAttributeAlias]
var children : [AXMLElement] = []

func attr(_ name : String) -> AXMLAttribute? { attributes.first { $0.name == name}}
func attr(resId : UInt32) -> AXMLAttribute? { attributes.first { $0.resId == resId}}
func attr(named name : String, resId : UInt32) -> AXMLAttribute? { attr(name) ?? attr(resId : resId)}
}

typealias AXMLElementAttributeAlias = AXMLAttribute

enum AXMLParser {
/// 解析 AndroidManifest.xml 二进制 XML，返回根元素；失败返回 nil。
static func parse(_ data : Data) -> AXMLElement? {
let r = ByteReader(bytes : [UInt8](data))
guard r.u16(0) == 0x0003, let totalSize = r.u32(4).map(Int.init), totalSize >= 8 else { return nil}
let limit = min(totalSize, r.count)
var pool = StringPool()
var resourceMap : [UInt32] = []
var stack : [AXMLElement] = []
var root : AXMLElement? = nil

var pos = 8
while pos + 8 <= limit {
guard let type = r.u16(pos), let headerSize = r.u16(pos + 2).map(Int.init),
let chunkSize = r.u32(pos + 4).map(Int.init), chunkSize >= 8, pos + chunkSize <= r.count else { break}
switch type {
case 0x0001 : // string pool
pool = StringPool.parse(r, chunkStart : pos)
case 0x0180 : // resource map
let count = max(0, (chunkSize - headerSize) / 4)
resourceMap = (0..<count).compactMap { r.u32(pos + headerSize + $0 * 4)}
case 0x0102 : // start element
if let element = parseStartElement(r, chunkStart : pos, headerSize : headerSize, pool : pool, resourceMap : resourceMap) {
stack.append(element)
} else {
stack.append(AXMLElement(name : "", attributes : []))
}
case 0x0103 : // end element
if let finished = stack.popLast() {
if stack.isEmpty {
root = finished
} else {
stack[stack.count - 1].children.append(finished)
}
}
default :
break
}
pos += chunkSize
}
if root == nil, let last = stack.last { root = last}
return root
}

private static func parseStartElement(_ r : ByteReader, chunkStart : Int, headerSize : Int, pool : StringPool, resourceMap : [UInt32]) -> AXMLElement? {
// ResXMLTree_node : chunk header(8) + lineNumber(4) + comment(4)，之后是 attrExt
let ext = chunkStart + 16
guard let nameIndex = r.i32(ext + 4).map(Int.init),
let attributeStart = r.u16(ext + 8).map(Int.init),
let attributeSize = r.u16(ext + 10).map(Int.init),
let attributeCount = r.u16(ext + 12).map(Int.init),
attributeSize >= 20, attributeCount >= 0, attributeCount < 10_000 else { return nil}
let elementName = pool.string(at : nameIndex) ?? ""
var attributes : [AXMLAttribute] = []
let attrsBase = ext + attributeStart
for i in 0..<attributeCount {
let a = attrsBase + i * attributeSize
guard let attrNameIndex = r.i32(a + 4).map(Int.init),
let rawIndex = r.i32(a + 8).map(Int.init),
let valueType = r.u8(a + 15),
let valueData = r.u32(a + 16) else { continue}
let attrName = pool.string(at : attrNameIndex) ?? ""
let rawValue = rawIndex >= 0 ? pool.string(at : rawIndex) : nil
var stringValue : String? = nil
if valueType == 0x03 {
stringValue = pool.string(at : Int(valueData))
}
let resId : UInt32? = (attrNameIndex >= 0 && attrNameIndex < resourceMap.count) ? resourceMap[attrNameIndex] : nil
attributes.append(AXMLAttribute(name : attrName, resId : resId, rawValue : rawValue, type : valueType, data : valueData, stringValue : stringValue))
}
return AXMLElement(name : elementName, attributes : attributes)
}
}

// MARK: - resources.arsc 解析（应用名 / 图标引用解析）

struct ResValue {
var type : UInt8
var data : UInt32
}

final class ArscResolver {
private let r : ByteReader
private var globalPool = StringPool()
private struct PackageInfo {
var id : UInt32
var start : Int
var end : Int
var typeStrings = StringPool()
}
private var packages : [PackageInfo] = []

init(data : Data) {
r = ByteReader(bytes : [UInt8](data))
parse()
}

private func parse() {
guard r.u16(0) == 0x0002, let headerSize = r.u16(2).map(Int.init),
let totalSize = r.u32(4).map(Int.init) else { return}
let limit = min(totalSize, r.count)
var pos = headerSize
while pos + 8 <= limit {
guard let type = r.u16(pos), let chunkSize = r.u32(pos + 4).map(Int.init),
chunkSize >= 8, pos + chunkSize <= r.count else { break}
switch type {
case 0x0001 :
globalPool = StringPool.parse(r, chunkStart : pos)
case 0x0200 :
if let pkg = parsePackage(pos, chunkSize : chunkSize) {
packages.append(pkg)
}
default :
break
}
pos += chunkSize
}
}

private func parsePackage(_ start : Int, chunkSize : Int) -> PackageInfo? {
guard let pkgId = r.u32(start + 8),
let typeStringsOffset = r.u32(start + 268).map(Int.init) else { return nil}
var pkg = PackageInfo(id : pkgId, start : start, end : start + chunkSize)
if typeStringsOffset > 0, start + typeStringsOffset < start + chunkSize {
pkg.typeStrings = StringPool.parse(r, chunkStart : start + typeStringsOffset)
}
return pkg
}

/// 解析资源引用，返回最终值（跟随引用链最多 3 跳）。
func resolve(_ resId : UInt32) -> ResValue? {
var current = resId
for _ in 0..<4 {
guard let value = resolveOnce(current) else { return nil}
if value.type == 0x01 {
current = value.data
continue
}
return value
}
return nil
}

func resolveString(_ resId : UInt32) -> String? {
guard let value = resolve(resId), value.type == 0x03 else { return nil}
return globalPool.string(at : Int(value.data))
}

private func resolveOnce(_ resId : UInt32) -> ResValue? {
let packageId = resId >> 24
let typeId = (resId >> 16) & 0xFF
let entryIndex = Int(resId & 0xFFFF)
guard typeId > 0 else { return nil}
guard let pkg = packages.first(where : { $0.id == packageId}) ?? packages.first else { return nil}

// 遍历包内 chunk，收集该 type 的所有配置，优先默认配置（mcc/mnc/language 为 0）
var best : (score : Int, value : ResValue)? = nil
var pos = pkg.start
guard let pkgHeaderSize = r.u16(pkg.start + 2).map(Int.init) else { return nil}
pos += pkgHeaderSize
while pos + 8 <= pkg.end {
guard let type = r.u16(pos), let chunkSize = r.u32(pos + 4).map(Int.init),
chunkSize >= 8, pos + chunkSize <= r.count else { break}
if type == 0x0201, let chunkTypeId = r.u8(pos + 8), UInt32(chunkTypeId) == typeId {
if let value = entryValue(typeChunkStart : pos, entryIndex : entryIndex) {
let score = configScore(typeChunkStart : pos)
if best == nil || score < best!.score {
best = (score, value)
}
}
}
pos += chunkSize
}
return best?.value
}

private func configScore(typeChunkStart : Int) -> Int {
// ResTable_config 在 type 头 +20 处：size u32, mcc u16, mnc u16, language[2], country[2]…
var score = 0
if (r.u16(typeChunkStart + 24) ?? 0) != 0 { score += 4} // mcc
if (r.u16(typeChunkStart + 26) ?? 0) != 0 { score += 4} // mnc
if (r.u16(typeChunkStart + 28) ?? 0) != 0 { score += 2} // language
if (r.u16(typeChunkStart + 30) ?? 0) != 0 { score += 2} // country
if (r.u8(typeChunkStart + 34) ?? 0) != 0 { score += 1} // density-ish region
return score
}

private func entryValue(typeChunkStart : Int, entryIndex : Int) -> ResValue? {
guard let headerSize = r.u16(typeChunkStart + 2).map(Int.init),
let flags = r.u8(typeChunkStart + 9),
let entryCount = r.u32(typeChunkStart + 12).map(Int.init),
let entriesStart = r.u32(typeChunkStart + 16).map(Int.init) else { return nil}
let offsetsBase = typeChunkStart + headerSize
var entryOffset : Int? = nil
if flags & 0x02 != 0 {
// sparse：每项 (idx u16, offset u16)，offset 以 4 字节为单位
for i in 0..<entryCount {
guard let idx = r.u16(offsetsBase + i * 4).map(Int.init),
let off = r.u16(offsetsBase + i * 4 + 2).map(Int.init) else { break}
if idx == entryIndex { entryOffset = off * 4; break}
}
} else {
guard entryIndex < entryCount,
let off = r.u32(offsetsBase + entryIndex * 4) else { return nil}
if off == 0xFFFFFFFF { return nil}
entryOffset = Int(off)
}
guard let rel = entryOffset else { return nil}
let entryStart = typeChunkStart + entriesStart + rel
guard let entrySize = r.u16(entryStart).map(Int.init),
let entryFlags = r.u16(entryStart + 2) else { return nil}
if entryFlags & 0x0001 != 0 { return nil} // complex（bag），不处理
let valueStart = entryStart + entrySize
guard let valueType = r.u8(valueStart + 3), let valueData = r.u32(valueStart + 4) else { return nil}
return ResValue(type : valueType, data : valueData)
}
}

// MARK: - 纯 Swift SHA-256（证书指纹用，避免依赖 CryptoKit）

enum SHA256 {
static func hash(_ input : [UInt8]) -> [UInt8] {
let k : [UInt32] = [
0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]
var h : [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
var msg = input
let bitLen = UInt64(input.count) * 8
msg.append(0x80)
while msg.count % 64 != 56 { msg.append(0)}
for i in (0..<8).reversed() { msg.append(UInt8((bitLen >> (8 * i)) & 0xFF))}

func rotr(_ x : UInt32, _ n : UInt32) -> UInt32 { (x >> n) | (x << (32 - n))}
var w = [UInt32](repeating : 0, count : 64)
for chunkStart in stride(from : 0, to : msg.count, by : 64) {
for i in 0..<16 {
let o = chunkStart + i * 4
w[i] = (UInt32(msg[o]) << 24) | (UInt32(msg[o + 1]) << 16) | (UInt32(msg[o + 2]) << 8) | UInt32(msg[o + 3])
}
for i in 16..<64 {
let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
}
var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
for i in 0..<64 {
let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
let ch = (e & f) ^ (~e & g)
let temp1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
let maj = (a & b) ^ (a & c) ^ (b & c)
let temp2 = s0 &+ maj
hh = g; g = f; f = e; e = d &+ temp1; d = c; c = b; b = a; a = temp1 &+ temp2
}
h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
}
var out : [UInt8] = []
for v in h {
out.append(UInt8((v >> 24) & 0xFF)); out.append(UInt8((v >> 16) & 0xFF))
out.append(UInt8((v >> 8) & 0xFF)); out.append(UInt8(v & 0xFF))
}
return out
}

static func hex(_ input : [UInt8]) -> String {
hash(input).map { String(format : "%02x", $0)}.joined()
}
}

// MARK: - DER 轻量解析（从 PKCS#7 里提取证书）

struct DERTLV {
    var tag : UInt8
    var contentStart : Int
    var contentLength : Int
    var totalLength : Int
    var contentEnd : Int { contentStart + contentLength }
}

enum DER {
    static func readTLV(_ r : ByteReader, at offset : Int, limit : Int) -> DERTLV? {
        guard offset >= 0, offset + 2 <= limit, let tag = r.u8(offset), let firstLen = r.u8(offset + 1) else { return nil }
        var headerLen = 2
        var length = 0
        if firstLen & 0x80 == 0 {
            length = Int(firstLen)
        } else {
            let numBytes = Int(firstLen & 0x7F)
            guard numBytes >= 1, numBytes <= 4, offset + 2 + numBytes <= limit else { return nil }
            for i in 0..<numBytes {
                guard let b = r.u8(offset + 2 + i) else { return nil }
                length = (length << 8) | Int(b)
            }
            headerLen = 2 + numBytes
        }
        let contentStart = offset + headerLen
        guard length >= 0, contentStart + length <= limit else { return nil }
        return DERTLV(tag : tag, contentStart : contentStart, contentLength : length, totalLength : headerLen + length)
    }

    static func children(_ r : ByteReader, of tlv : DERTLV) -> [DERTLV] {
        var result : [DERTLV] = []
        var pos = tlv.contentStart
        var guardCount = 0
        while pos < tlv.contentEnd, guardCount < 256 {
            guard let child = readTLV(r, at : pos, limit : tlv.contentEnd) else { break }
            result.append(child)
            pos += child.totalLength
            guardCount += 1
        }
        return result
    }

    /// 从 PKCS#7（.RSA/.DSA/.EC）中提取第一张证书的 DER 字节。
    static func firstCertificate(inPKCS7 data : Data) -> [UInt8]? {
        let r = ByteReader(bytes : [UInt8](data))
        guard let outer = readTLV(r, at : 0, limit : r.count), outer.tag == 0x30 else { return nil }
        for child in children(r, of : outer) where child.tag == 0xA0 {
            // [0] EXPLICIT 里是 SignedData SEQUENCE
            guard let signedData = readTLV(r, at : child.contentStart, limit : child.contentEnd), signedData.tag == 0x30 else { continue }
            for part in children(r, of : signedData) where part.tag == 0xA0 {
                // certificates [0] IMPLICIT：内部直接是证书 SEQUENCE 列表
                if let cert = readTLV(r, at : part.contentStart, limit : part.contentEnd), cert.tag == 0x30 {
                    return r.slice(part.contentStart, cert.totalLength)
                }
            }
        }
        return nil
    }

    /// 提取证书的 subject / issuer CN（尽力而为）。
    static func certificateNames(_ certDER : [UInt8]) -> (subject : String?, issuer : String?) {
        let r = ByteReader(bytes : certDER)
        guard let cert = readTLV(r, at : 0, limit : r.count), cert.tag == 0x30 else { return (nil, nil) }
        let certParts = children(r, of : cert)
        guard let tbs = certParts.first, tbs.tag == 0x30 else { return (nil, nil) }
        let fields = children(r, of : tbs)
        // TBSCertificate : [0] version(可选), serial, signature, issuer, validity, subject, ...
        var index = 0
        if let first = fields.first, first.tag == 0xA0 { index = 1 }
        guard fields.count > index + 4 else { return (nil, nil) }
        let issuer = fields[index + 2]
        let subject = fields[index + 4]
        return (commonName(r, name : subject), commonName(r, name : issuer))
    }

    private static func commonName(_ r : ByteReader, name : DERTLV) -> String? {
        // Name ::= SEQUENCE OF SET OF SEQUENCE { OID, value }
        for rdn in children(r, of : name) where rdn.tag == 0x31 {
            for atv in children(r, of : rdn) where atv.tag == 0x30 {
                let pair = children(r, of : atv)
                guard pair.count >= 2, pair[0].tag == 0x06 else { continue }
                guard let oidBytes = r.slice(pair[0].contentStart, pair[0].contentLength),
                      oidBytes == [0x55, 0x04, 0x03] else { continue } // 2.5.4.3 CN
                let value = pair[1]
                guard let raw = r.slice(value.contentStart, value.contentLength) else { continue }
                switch value.tag {
                case 0x0C : return String(bytes : raw, encoding : .utf8)
                case 0x13, 0x16, 0x14 : return String(bytes : raw, encoding : .isoLatin1)
                case 0x1E :
                    var units : [UInt16] = []
                    var i = 0
                    while i + 1 < raw.count { units.append((UInt16(raw[i]) << 8) | UInt16(raw[i + 1])); i += 2 }
                    return String(decoding : units, as : UTF16.self)
                default : continue
                }
            }
        }
        return nil
    }
}

// MARK: - APK 体检主逻辑

enum APKInspector {
    // Android 属性资源 ID（名字匹配失败时兜底）
    private enum AttrID {
        static let label : UInt32 = 0x01010001
        static let icon : UInt32 = 0x01010002
        static let name : UInt32 = 0x01010003
        static let debuggable : UInt32 = 0x0101000F
        static let exported : UInt32 = 0x01010010
        static let minSdk : UInt32 = 0x0101020C
        static let versionCode : UInt32 = 0x0101021B
        static let versionName : UInt32 = 0x0101021C
        static let targetSdk : UInt32 = 0x01010270
        static let maxSdk : UInt32 = 0x01010271
        static let allowBackup : UInt32 = 0x01010280
        static let glEsVersion : UInt32 = 0x01010281
        static let required : UInt32 = 0x0101028E
        static let usesCleartextTraffic : UInt32 = 0x010104EC
        static let versionCodeMajor : UInt32 = 0x010105A2
        static let compileSdk : UInt32 = 0x010105A3
        static let compileSdkCodename : UInt32 = 0x010105A4
        static let largeHeap : UInt32 = 0x0101031A
    }

    static func inspect(url : URL) throws -> APKInspection {
        let zip : ZipReader
        do {
            zip = try ZipReader(url : url)
        } catch {
            throw InspectError.notAnAPK
        }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath : url.path)[.size] as? Int64) ?? 0

        guard let manifestEntry = zip.entries["AndroidManifest.xml"] else {
            throw InspectError.notAnAPK
        }
        let manifestData : Data
        do {
            manifestData = try zip.data(for : manifestEntry)
        } catch {
            throw InspectError.badManifest
        }
        guard let root = AXMLParser.parse(manifestData), root.name == "manifest" else {
            throw InspectError.badManifest
        }

        let packageName = root.attr("package")?.textValue ?? "未知包名"
        let versionName = root.attr(named : "versionName", resId : AttrID.versionName)?.textValue
        let versionCode = root.attr(named : "versionCode", resId : AttrID.versionCode)?.intValue.map(Int64.init)
        let versionCodeMajor = root.attr(named : "versionCodeMajor", resId : AttrID.versionCodeMajor)?.intValue.map(Int64.init)
        let compileSdk = root.attr(named : "compileSdkVersion", resId : AttrID.compileSdk)?.intValue
        let compileSdkCodename = root.attr(named : "compileSdkVersionCodename", resId : AttrID.compileSdkCodename)?.textValue

        var minSdk : Int? = nil
        var targetSdk : Int? = nil
        var maxSdk : Int? = nil
        var permissions : [APKPermission] = []
        var seenPermissions = Set<String>()
        var features : [APKFeature] = []
        var screensText : String? = nil
        var application : AXMLElement? = nil

        for child in root.children {
            switch child.name {
            case "uses-sdk":
                minSdk = child.attr(named : "minSdkVersion", resId : AttrID.minSdk)?.intValue
                targetSdk = child.attr(named : "targetSdkVersion", resId : AttrID.targetSdk)?.intValue
                maxSdk = child.attr(named : "maxSdkVersion", resId : AttrID.maxSdk)?.intValue
            case "uses-permission", "uses-permission-sdk-23", "uses-permission-sdk-m":
                if let name = child.attr(named : "name", resId : AttrID.name)?.textValue, !seenPermissions.contains(name) {
                    seenPermissions.insert(name)
                    permissions.append(makePermission(name))
                }
            case "uses-feature":
                let glEs = child.attr(named : "glEsVersion", resId : AttrID.glEsVersion)?.intValue.map { v in
                    "\(v >> 16).\(v & 0xFFFF)"
                }
                let name = child.attr(named : "name", resId : AttrID.name)?.textValue ?? glEs.map { "OpenGL ES \($0)" } ?? "未知特性"
                let required = child.attr(named : "required", resId : AttrID.required)?.boolValue ?? true
                features.append(APKFeature(name : name, required : required, glEsVersion : glEs))
            case "supports-screens":
                screensText = describeScreens(child)
            case "application":
                application = child
            default :
                break
            }
        }
        permissions.sort { ($0.isDangerous ? 0 : 1, $0.name) < ($1.isDangerous ? 0 : 1, $1.name) }

        // 组件统计与主入口
        var activityCount = 0, serviceCount = 0, receiverCount = 0, providerCount = 0
        var exportedCount = 0
        var mainActivity : String? = nil
        if let application {
            for component in application.children {
                let isComponent : Bool
                switch component.name {
                case "activity", "activity-alias": activityCount += 1; isComponent = true
                case "service": serviceCount += 1; isComponent = true
                case "receiver": receiverCount += 1; isComponent = true
                case "provider": providerCount += 1; isComponent = true
                default : isComponent = false
                }
                guard isComponent else { continue }
                let exported = component.attr(named : "exported", resId : AttrID.exported)?.boolValue
                let hasIntentFilter = component.children.contains { $0.name == "intent-filter" }
                // Android 12+ 规则近似：显式 exported 优先；有 intent-filter 未声明时默认导出（旧规则）
                if exported == true || (exported == nil && hasIntentFilter) {
                    exportedCount += 1
                }
                if component.name == "activity" || component.name == "activity-alias" {
                    if mainActivity == nil, isLauncherActivity(component) {
                        mainActivity = component.attr(named : "name", resId : AttrID.name)?.textValue
                    }
                }
            }
        }

        // 资源解析：应用名与图标
        var arsc : ArscResolver? = nil
        if let arscEntry = zip.entries["resources.arsc"], let arscData = try? zip.data(for : arscEntry) {
            arsc = ArscResolver(data : arscData)
        }

        var appName : String? = nil
        var iconData : Data? = nil
        var iconNote : String? = nil
        var debuggable = false
        var allowBackup : Bool? = nil
        var usesCleartextTraffic : Bool? = nil
        var largeHeap = false
        var applicationClass : String? = nil

        if let application {
            if let labelAttr = application.attr(named : "label", resId : AttrID.label) {
                if let ref = labelAttr.refId {
                    appName = arsc?.resolveString(ref)
                } else {
                    appName = labelAttr.textValue
                }
            }
            debuggable = application.attr(named : "debuggable", resId : AttrID.debuggable)?.boolValue ?? false
            allowBackup = application.attr(named : "allowBackup", resId : AttrID.allowBackup)?.boolValue
            usesCleartextTraffic = application.attr(named : "usesCleartextTraffic", resId : AttrID.usesCleartextTraffic)?.boolValue
            largeHeap = application.attr(named : "largeHeap", resId : AttrID.largeHeap)?.boolValue ?? false
            applicationClass = application.attr(named : "name", resId : AttrID.name)?.textValue

            // 图标：先按 icon 引用解析到文件路径
            if let iconAttr = application.attr(named : "icon", resId : AttrID.icon) {
                if let ref = iconAttr.refId, let path = arsc?.resolveString(ref) {
                    if path.hasSuffix(".xml") {
                        iconNote = "自适应图标（adaptive icon）"
                    } else if let entry = zip.entries[path], let data = try? zip.data(for : entry) {
                        iconData = data
                    }
                } else if let literal = iconAttr.textValue, let entry = zip.entries[literal],
                          let data = try? zip.data(for : entry) {
                    iconData = data
                }
            }
        }
        if iconData == nil {
            let fallback = fallbackIcon(zip : zip)
            iconData = fallback.data
            if iconNote == nil { iconNote = fallback.note }
        }

        // 文件结构统计
        var abiSet = Set<String>()
        var dexCount = 0
        var dexSize : Int64 = 0
        var nativeLibSize : Int64 = 0
        for entry in zip.entries.values {
            let name = entry.name
            if name.hasPrefix("lib/") {
                nativeLibSize += entry.uncompressedSize
                let parts = name.split(separator : "/")
                if parts.count >= 3 { abiSet.insert(String(parts[1])) }
            }
            if !name.contains("/"), name.hasPrefix("classes"), name.hasSuffix(".dex") {
                dexCount += 1
                dexSize += entry.uncompressedSize
            }
        }

        // 签名：v1 证书 + 签名块方案
        var schemes : [String] = []
        var certSHA256 : String? = nil
        var certSubject : String? = nil
        var certIssuer : String? = nil
        let certEntries = zip.entries.values.filter { entry in
            let upper = entry.name.uppercased()
            return upper.hasPrefix("META-INF/") && (upper.hasSuffix(".RSA") || upper.hasSuffix(".DSA") || upper.hasSuffix(".EC"))
        }.sorted { $0.name < $1.name }
        if !certEntries.isEmpty {
            schemes.append("v1 (JAR)")
            if let first = certEntries.first, let certData = try? zip.data(for : first) {
                if let certDER = DER.firstCertificate(inPKCS7 : certData) {
                    certSHA256 = SHA256.hex(certDER)
                    let names = DER.certificateNames(certDER)
                    certSubject = names.subject
                    certIssuer = names.issuer
                } else {
                    certSHA256 = SHA256.hex([UInt8](certData))
                }
            }
        }
        schemes.append(contentsOf : signingBlockSchemes(url : url))

        return APKInspection(
            fileName : url.lastPathComponent,
            fileSize : fileSize,
            appName : appName,
            packageName : packageName,
            versionName : versionName,
            versionCode : versionCode,
            versionCodeMajor : versionCodeMajor,
            minSdk : minSdk,
            targetSdk : targetSdk,
            maxSdk : maxSdk,
            compileSdk : compileSdk,
            compileSdkCodename : compileSdkCodename,
            permissions : permissions,
            features : features,
            abis : abiSet.sorted(),
            screensText : screensText,
            activityCount : activityCount,
            serviceCount : serviceCount,
            receiverCount : receiverCount,
            providerCount : providerCount,
            exportedCount : exportedCount,
            mainActivity : mainActivity,
            applicationClass : applicationClass,
            debuggable : debuggable,
            allowBackup : allowBackup,
            usesCleartextTraffic : usesCleartextTraffic,
            largeHeap : largeHeap,
            signingSchemes : schemes,
            certSHA256 : certSHA256,
            certSubjectCN : certSubject,
            certIssuerCN : certIssuer,
            iconData : iconData,
            iconNote : iconNote,
            dexCount : dexCount,
            dexSize : dexSize,
            nativeLibSize : nativeLibSize,
            entryCount : zip.entries.count
        )
    }

    // MARK: 辅助

    private static func isLauncherActivity(_ activity : AXMLElement) -> Bool {
        for filter in activity.children where filter.name == "intent-filter" {
            var hasMain = false
            var hasLauncher = false
            for item in filter.children {
                let value = item.attr(named : "name", resId : AttrID.name)?.textValue
                if item.name == "action", value == "android.intent.action.MAIN" { hasMain = true }
                if item.name == "category", value == "android.intent.category.LAUNCHER" { hasLauncher = true }
            }
            if hasMain && hasLauncher { return true }
        }
        return false
    }

    private static func describeScreens(_ element : AXMLElement) -> String? {
        var parts : [String] = []
        func flag(_ name : String, _ label : String) {
            if element.attr(name)?.boolValue == true { parts.append(label) }
        }
        flag("smallScreens", "小屏")
        flag("normalScreens", "普通屏")
        flag("largeScreens", "大屏")
        flag("xlargeScreens", "超大屏")
        if let w = element.attr("requiresSmallestWidthDp")?.intValue, w > 0 {
            parts.append("最小宽度 \(w)dp")
        }
        if element.attr("anyDensity")?.boolValue == true { parts.append("任意密度") }
        return parts.isEmpty ? nil : parts.joined(separator : "、")
    }

    private static func fallbackIcon(zip : ZipReader) -> (data : Data?, note : String?) {
        let candidates = zip.entries.values.filter { entry in
            let lower = entry.name.lowercased()
            guard lower.hasPrefix("res/") else { return false }
            let file = lower.split(separator : "/").last.map(String.init) ?? ""
            guard file.hasPrefix("ic_launcher") else { return false }
            return lower.hasSuffix(".png") || lower.hasSuffix(".webp")
        }.sorted { $0.uncompressedSize > $1.uncompressedSize }
        let hasAdaptive = zip.entries.keys.contains { name in
            let lower = name.lowercased()
            return lower.hasPrefix("res/mipmap-anydpi") && lower.hasSuffix(".xml") && lower.contains("ic_launcher")
        }
        if let best = candidates.first, let data = try? zip.data(for : best) {
            return (data, hasAdaptive ? "自适应图标（显示的是静态图层）" : nil)
        }
        return (nil, hasAdaptive ? "自适应图标，未提取静态图" : nil)
    }

    /// 检测 APK Signing Block 中的 v2/v3/v3.1/v4 方案。
    private static func signingBlockSchemes(url : URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom : url) else { return [] }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), fileSize > 64 else { return [] }
        func readAt(_ offset : UInt64, _ count : Int) -> [UInt8]? {
            guard (try? handle.seek(toOffset : offset)) != nil,
                  let data = try? handle.read(upToCount : count), data.count == count else { return nil }
            return [UInt8](data)
        }
        let tailCount = Int(min(fileSize, 65557 + 22))
        guard let tail = readAt(fileSize - UInt64(tailCount), tailCount) else { return [] }
        let tailReader = ByteReader(bytes : tail)
        var eocdIndex : Int? = nil
        var i = tail.count - 22
        while i >= 0 {
            if tail[i] == 0x50, tail[i + 1] == 0x4B, tail[i + 2] == 0x05, tail[i + 3] == 0x06 {
                eocdIndex = i
                break
            }
            i -= 1
        }
        guard let eocd = eocdIndex, let cdOffset = tailReader.u32(eocd + 16).map(Int64.init), cdOffset >= 32 else { return [] }
        guard let footer = readAt(UInt64(cdOffset - 24), 24) else { return [] }
        let magic = [UInt8]("APK Sig Block 42".utf8)
        guard Array(footer[8..<24]) == magic else { return [] }
        let footerReader = ByteReader(bytes : footer)
        guard let blockSize = footerReader.u64(0), blockSize >= 32, blockSize <= 64 * 1024 * 1024 else { return [] }
        let blockStart = cdOffset - Int64(blockSize) - 8
        guard blockStart >= 0, let block = readAt(UInt64(blockStart), Int(blockSize) + 8) else { return [] }
        let r = ByteReader(bytes : block)
        var schemes : [String] = []
        var pos = 8 // 跳过开头的 size
        let pairsEnd = block.count - 24
        var guardCount = 0
        while pos + 12 <= pairsEnd, guardCount < 64 {
            guard let pairLen = r.u64(pos), pairLen >= 4, pos + 8 + Int(pairLen) <= block.count,
                  let id = r.u32(pos + 8) else { break }
            switch id {
            case 0x7109871A : schemes.append("v2")
            case 0xF05368C0 : schemes.append("v3")
            case 0x1B93AD61 : schemes.append("v3.1")
            case 0x42726577 : schemes.append("v4")
            default : break
            }
            pos += 8 + Int(pairLen)
            guardCount += 1
        }
        return schemes
    }

    // MARK: 权限与版本映射

    static func makePermission(_ name : String) -> APKPermission {
        let info = permissionInfo[name]
        return APKPermission(name : name, chineseName : info?.chinese, isDangerous : info?.dangerous ?? false)
    }

    private static let permissionInfo : [String : (chinese : String, dangerous : Bool)] = [
        "android.permission.CAMERA": ("相机", true),
        "android.permission.RECORD_AUDIO": ("录音", true),
        "android.permission.ACCESS_FINE_LOCATION": ("精确定位", true),
        "android.permission.ACCESS_COARSE_LOCATION": ("大概定位", true),
        "android.permission.ACCESS_BACKGROUND_LOCATION": ("后台定位", true),
        "android.permission.READ_CONTACTS": ("读取联系人", true),
        "android.permission.WRITE_CONTACTS": ("修改联系人", true),
        "android.permission.GET_ACCOUNTS": ("读取账号", true),
        "android.permission.READ_SMS": ("读取短信", true),
        "android.permission.SEND_SMS": ("发送短信", true),
        "android.permission.RECEIVE_SMS": ("接收短信", true),
        "android.permission.READ_CALL_LOG": ("读取通话记录", true),
        "android.permission.WRITE_CALL_LOG": ("修改通话记录", true),
        "android.permission.CALL_PHONE": ("拨打电话", true),
        "android.permission.READ_PHONE_STATE": ("读取手机状态", true),
        "android.permission.READ_PHONE_NUMBERS": ("读取本机号码", true),
        "android.permission.READ_EXTERNAL_STORAGE": ("读取外部存储", true),
        "android.permission.WRITE_EXTERNAL_STORAGE": ("写入外部存储", true),
        "android.permission.MANAGE_EXTERNAL_STORAGE": ("管理全部文件", true),
        "android.permission.READ_MEDIA_IMAGES": ("读取图片", true),
        "android.permission.READ_MEDIA_VIDEO": ("读取视频", true),
        "android.permission.READ_MEDIA_AUDIO": ("读取音频", true),
        "android.permission.BODY_SENSORS": ("身体传感器", true),
        "android.permission.ACTIVITY_RECOGNITION": ("活动识别", true),
        "android.permission.BLUETOOTH_CONNECT": ("蓝牙连接", true),
        "android.permission.BLUETOOTH_SCAN": ("蓝牙扫描", true),
        "android.permission.BLUETOOTH_ADVERTISE": ("蓝牙广播", true),
        "android.permission.POST_NOTIFICATIONS": ("发送通知", true),
        "android.permission.SCHEDULE_EXACT_ALARM": ("精确闹钟", true),
        "android.permission.REQUEST_INSTALL_PACKAGES": ("安装应用", true),
        "android.permission.SYSTEM_ALERT_WINDOW": ("悬浮窗", true),
        "android.permission.QUERY_ALL_PACKAGES": ("查询全部应用", true),
        "android.permission.INTERNET": ("网络访问", false),
        "android.permission.ACCESS_NETWORK_STATE": ("查看网络状态", false),
        "android.permission.ACCESS_WIFI_STATE": ("查看 Wi-Fi 状态", false),
        "android.permission.CHANGE_WIFI_STATE": ("修改 Wi-Fi 状态", false),
        "android.permission.VIBRATE": ("振动", false),
        "android.permission.WAKE_LOCK": ("保持唤醒", false),
        "android.permission.FOREGROUND_SERVICE": ("前台服务", false),
        "android.permission.RECEIVE_BOOT_COMPLETED": ("开机自启", false),
        "android.permission.USE_BIOMETRIC": ("生物识别", false),
        "android.permission.USE_FINGERPRINT": ("指纹识别", false),
        "android.permission.NFC": ("NFC", false),
        "android.permission.FLASHLIGHT": ("手电筒", false),
        "android.permission.SET_WALLPAPER": ("设置壁纸", false),
        "android.permission.MODIFY_AUDIO_SETTINGS": ("修改音频设置", false),
        "android.permission.BLUETOOTH": ("蓝牙", false),
        "android.permission.BLUETOOTH_ADMIN": ("蓝牙管理", false),
    ]

    static func androidVersionName(forSdk sdk : Int) -> String {
        switch sdk {
        case 1 : return "1.0"
        case 2 : return "1.1"
        case 3 : return "1.5"
        case 4 : return "1.6"
        case 5 : return "2.0"
        case 6 : return "2.0.1"
        case 7 : return "2.1"
        case 8 : return "2.2"
        case 9 : return "2.3"
        case 10 : return "2.3.3"
        case 11 : return "3.0"
        case 12 : return "3.1"
        case 13 : return "3.2"
        case 14 : return "4.0"
        case 15 : return "4.0.3"
        case 16 : return "4.1"
        case 17 : return "4.2"
        case 18 : return "4.3"
        case 19 : return "4.4"
        case 20 : return "4.4W"
        case 21 : return "5.0"
        case 22 : return "5.1"
        case 23 : return "6.0"
        case 24 : return "7.0"
        case 25 : return "7.1"
        case 26 : return "8.0"
        case 27 : return "8.1"
        case 28 : return "9"
        case 29 : return "10"
        case 30 : return "11"
        case 31 : return "12"
        case 32 : return "12L"
        case 33 : return "13"
        case 34 : return "14"
        case 35 : return "15"
        case 36 : return "16"
        default : return "API \(sdk)"
        }
    }
}
