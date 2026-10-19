// A stand-in Soulseek network on this Mac, for trying Slskpad in the iOS Simulator: the test
// server on 127.0.0.1:2242 and a user "alice" sharing a few made-up albums of real audio (tones
// encoded by afconvert: FLAC with tags and a cover, AAC without tags).
//
//   swift run slskpad-testserver [port]
//
// In the app: server 127.0.0.1, any username and password.

import CoreGraphics
import Foundation
import ImageIO
import MockSoulseekServer
import SoulseekKit
import UniformTypeIdentifiers

let port = UInt16(CommandLine.arguments.dropFirst().first ?? "") ?? 2242
let root = FileManager.default.temporaryDirectory.appendingPathComponent("slskpad-testserver")
let share = root.appendingPathComponent("share")
let work = root.appendingPathComponent("work")
try? FileManager.default.removeItem(at: root)
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

/// A WAV of `seconds` of a soft chord on `base` Hz.
func wav(seconds: Double, base: Double, rate: Int = 44100, bits: Int = 16) -> Data {
    let frames = Int(seconds * Double(rate))
    var pcm = Data(capacity: frames * 4 * bits / 16)
    for i in 0..<frames {
        let t = Double(i) / Double(rate)
        let envelope = min(1, t * 4) * min(1, (seconds - t) * 4)
        let v = envelope * 0.25 * (sin(2 * .pi * base * t) + 0.6 * sin(2 * .pi * base * 1.5 * t) + 0.4 * sin(2 * .pi * base * 2 * t)) / 2
        for _ in 0..<2 {
            if bits == 24 {
                let s = Int32(v * 8_388_607)
                pcm.append(contentsOf: [UInt8(truncatingIfNeeded: s), UInt8(truncatingIfNeeded: s >> 8), UInt8(truncatingIfNeeded: s >> 16)])
            } else {
                let s = Int16(v * 32_767)
                pcm.append(contentsOf: [UInt8(truncatingIfNeeded: s), UInt8(truncatingIfNeeded: s >> 8)])
            }
        }
    }
    func le32(_ n: Int) -> [UInt8] { [UInt8(n & 0xff), UInt8(n >> 8 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 24 & 0xff)] }
    func le16(_ n: Int) -> [UInt8] { [UInt8(n & 0xff), UInt8(n >> 8 & 0xff)] }
    var out = Data("RIFF".utf8) + Data(le32(36 + pcm.count)) + Data("WAVEfmt ".utf8)
    out += Data(le32(16) + le16(1) + le16(2) + le32(rate) + le32(rate * 2 * bits / 8) + le16(2 * bits / 8) + le16(bits))
    out += Data("data".utf8) + Data(le32(pcm.count)) + pcm
    return out
}

func run(_ args: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
    p.arguments = args
    try p.run()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw NSError(domain: "afconvert", code: Int(p.terminationStatus)) }
}

/// A plain-colour square PNG, for a cover.
func cover(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> Data {
    let ctx = CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
    ctx.fillEllipse(in: CGRect(x: 75, y: 75, width: 150, height: 150))
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// Replaces a FLAC file's metadata (but STREAMINFO) with Vorbis comments and a front cover.
func tagFLAC(_ data: Data, comments: [String], picture: Data?) -> Data {
    let bytes = [UInt8](data)
    guard bytes.count > 8, Array(bytes[0..<4]) == Array("fLaC".utf8) else { return data }
    var i = 4
    var streaminfo: [UInt8] = []
    var last = false
    while !last, i + 4 <= bytes.count {
        last = bytes[i] & 0x80 != 0
        let type = bytes[i] & 0x7f
        let length = Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
        if type == 0 { streaminfo = Array(bytes[(i + 4)..<(i + 4 + length)]) }
        i += 4 + length
    }
    func be24(_ n: Int) -> [UInt8] { [UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] }
    func be32(_ n: Int) -> [UInt8] { [UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] }
    func le32(_ n: Int) -> [UInt8] { [UInt8(n & 0xff), UInt8(n >> 8 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 24 & 0xff)] }
    var out = Array("fLaC".utf8) + [0] + be24(streaminfo.count) + streaminfo
    var vc = le32(8) + Array("testsrv!".utf8) + le32(comments.count)
    for c in comments { vc += le32(c.utf8.count) + Array(c.utf8) }
    out += [picture == nil ? 0x84 : 0x04] + be24(vc.count) + vc
    if let picture {
        let pic = be32(3) + be32(9) + Array("image/png".utf8) + be32(0) + be32(300) + be32(300) + be32(24) + be32(0) + be32(picture.count) + [UInt8](picture)
        out += [0x86] + be24(pic.count) + pic
    }
    return Data(out + bytes[i...])
}

struct Album {
    let artist, title, folder: String
    let year: Int
    let format: String
    let tracks: [String]
    let base: Double
    let color: (CGFloat, CGFloat, CGFloat)?
    let tagged: Bool
}

let albums = [
    Album(artist: "Daft Punk", title: "Discovery", folder: "Daft Punk/Discovery (2001)", year: 2001, format: "flac",
          tracks: ["One More Time", "Aerodynamic", "Digital Love", "Harder, Better, Faster, Stronger"], base: 220, color: (0.85, 0.2, 0.35), tagged: true),
    Album(artist: "Aphex Twin", title: "Selected Ambient Works 85-92", folder: "Aphex Twin/Selected Ambient Works 85-92 [FLAC 24-48]", year: 1992, format: "flac24",
          tracks: ["Xtal", "Tha", "Pulsewidth"], base: 174.6, color: (0.15, 0.45, 0.75), tagged: true),
    Album(artist: "Air", title: "Moon Safari", folder: "Air - Moon Safari", year: 1998, format: "m4a",
          tracks: ["La Femme d'Argent", "Sexy Boy", "Kelly Watch the Stars"], base: 261.6, color: nil, tagged: false),
]
var count = 0
for album in albums {
    let folder = share.appendingPathComponent(album.folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let art = album.color.map { cover($0.0, $0.1, $0.2) }
    for (i, title) in album.tracks.enumerated() {
        let bits = album.format == "flac24" ? 24 : 16
        let rate = album.format == "flac24" ? 48000 : 44100
        let source = work.appendingPathComponent("t\(count).wav")
        try wav(seconds: 25, base: album.base * pow(2, Double(i) / 12 * 3), rate: rate, bits: bits).write(to: source)
        let name = String(format: "%02d %@", i + 1, title)
        if album.format == "m4a" {
            try run(["-f", "m4af", "-d", "aac", "-b", "192000", source.path, folder.appendingPathComponent(name + ".m4a").path])
        } else {
            let raw = work.appendingPathComponent("t\(count).flac")
            try run(["-f", "flac", "-d", "flac", source.path, raw.path])
            let tagged = tagFLAC(try Data(contentsOf: raw), comments: [
                "TITLE=\(title)", "ARTIST=\(album.artist)", "ALBUMARTIST=\(album.artist)", "ALBUM=\(album.title)",
                "TRACKNUMBER=\(i + 1)", "DATE=\(album.year)", "GENRE=Électronique",
            ], picture: album.title == "Discovery" ? art : nil)
            try tagged.write(to: folder.appendingPathComponent(name + ".flac"))
        }
        count += 1
    }
    // The other album's cover sits next to its files, as cover.jpg does in many rips.
    if album.title != "Discovery", let art { try art.write(to: folder.appendingPathComponent("cover.png")) }
}
try? FileManager.default.removeItem(at: work)

let server = try await MockServer.start(port: port)
print("Serveur de test sur 127.0.0.1:\(await server.port)")

let alice = SoulseekClient(configuration: ClientConfiguration(
    serverHost: "127.0.0.1", serverPort: await server.port, listenPort: 0,
    downloadsFolder: root.appendingPathComponent("downloads"), incompleteFolder: root.appendingPathComponent("incomplete"),
    sharedFolder: share, shareName: "Musique", joinDistributedNetwork: false))
await alice.rescanShares()
try await alice.connect(username: "alice", password: "alice")
print("alice partage \(count) morceaux. Ctrl-C pour arrêter.")

for await event in alice.events {
    if case let .transfer(t) = event, t.state.isFinished {
        print("envoi à \(t.username) : \(t.name) — \(t.state)")
    }
    if case let .privateMessage(m) = event {
        print("message de \(m.username) : \(m.text)")
        _ = try? await alice.sendMessage("Salut \(m.username), c'est alice (serveur de test) !", to: m.username)
    }
}
