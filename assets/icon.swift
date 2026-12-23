// Renders the app icon: swift assets/icon.swift AppIcon.icns
import AppKit
import SwiftUI

let ink = Color(red: 0.16, green: 0.09, blue: 0.06)
let cream = Color(red: 1.0, green: 0.96, blue: 0.89)
let amber = LinearGradient(colors: [Color(red: 1.0, green: 0.76, blue: 0.36), Color(red: 0.94, green: 0.58, blue: 0.18)],
                           startPoint: .top, endPoint: .bottom)

struct Steam: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.midX, y: r.minY),
                   control1: CGPoint(x: r.minX - r.width, y: r.height * 0.62),
                   control2: CGPoint(x: r.maxX + r.width, y: r.height * 0.38))
        return p
    }
}

/// Drawn on Apple's 1024 pt grid, where the tile itself is 824 pt wide. macOS adds the shadow.
struct Icon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous).fill(amber)
                .frame(width: 824, height: 824)
            // Steam
            HStack(spacing: 58) {
                ForEach([110.0, 150, 110], id: \.self) { height in
                    Steam().stroke(cream, style: .init(lineWidth: 26, lineCap: .round)).frame(width: 34, height: height)
                }
            }
            .position(x: 490, y: 290)
            // Cup
            Circle().stroke(cream, lineWidth: 36).frame(width: 140, height: 140).position(x: 670, y: 505)
            UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 150,
                                   bottomTrailingRadius: 150, topTrailingRadius: 20)
                .fill(cream).frame(width: 370, height: 268).position(x: 490, y: 544)
            // Closed laptop
            VStack(spacing: 10) {
                UnevenRoundedRectangle(topLeadingRadius: 34, topTrailingRadius: 34).frame(height: 38)
                UnevenRoundedRectangle(bottomLeadingRadius: 46, bottomTrailingRadius: 46).frame(height: 56)
            }
            .foregroundStyle(ink).frame(width: 640).position(x: 512, y: 730)
        }
        .frame(width: 1024, height: 1024)
    }
}

MainActor.assumeIsolated {
    let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).iconset")
    try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: iconset) }
    for points in [32, 128, 256, 512] {
        // No 16 and 32 pixel images: macOS doesn't recognise the tile in them and adds a grey one.
        for scale in [1, 2] where points * scale >= 64 {
            let renderer = ImageRenderer(content: Icon())
            renderer.scale = CGFloat(points * scale) / 1024
            let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            try! png.write(to: iconset.appendingPathComponent(name))
        }
    }
    let iconutil = try! Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"),
                                    arguments: ["-c", "icns", iconset.path, "-o", CommandLine.arguments[1]])
    iconutil.waitUntilExit()
    exit(iconutil.terminationStatus)
}
