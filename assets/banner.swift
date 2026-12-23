// Renders banner.png: swift assets/banner.swift assets/banner.png
import AppKit
import SwiftUI

let ink = Color(red: 0.16, green: 0.09, blue: 0.06)
let amber = Color(red: 0.96, green: 0.67, blue: 0.27)
let cream = Color(red: 1.0, green: 0.96, blue: 0.89)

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

struct Cup: View {
    var body: some View {
        ZStack(alignment: .bottom) {
            Circle().stroke(cream, lineWidth: 11).frame(width: 46, height: 46).offset(x: 62, y: -24)
            UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 46, bottomTrailingRadius: 46, topTrailingRadius: 6)
                .fill(cream).frame(width: 124, height: 88)
        }
        .overlay(alignment: .top) {
            HStack(spacing: 20) {
                ForEach([40.0, 58, 40], id: \.self) { h in
                    Steam().stroke(cream, style: .init(lineWidth: 6, lineCap: .round)).frame(width: 14, height: h)
                }
            }
            .frame(height: 58).offset(y: -74)
        }
    }
}

struct Laptop: View {
    var body: some View {
        VStack(spacing: 3) {
            UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14).frame(height: 13)
            UnevenRoundedRectangle(bottomLeadingRadius: 18, bottomTrailingRadius: 18).frame(height: 19)
        }
        .foregroundStyle(ink).frame(width: 640)
    }
}

struct Menu: View {
    func row(_ text: String, _ key: String = "", dim: Bool = false) -> some View {
        HStack { Text(text); Spacer(); Text(key).opacity(0.5) }
            .foregroundStyle(.black.opacity(dim ? 0.42 : 0.88)).padding(.horizontal, 16).frame(height: 29)
    }
    var line: some View { Rectangle().fill(.black.opacity(0.12)).frame(height: 1).padding(.horizontal, 16).padding(.vertical, 6) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("On: until 11:30 (1h 49m left)", dim: true)
            row("Turn Off", "⌘T")
            row("Turn Off Screen", "⌘S")
            line
            row("Keep Awake For", dim: true).font(.system(size: 14, weight: .semibold))
            ForEach(Array(["Indefinitely", "15 Minutes", "30 Minutes", "1 Hour", "2 Hours", "4 Hours", "8 Hours"].enumerated().dropFirst()), id: \.offset) { row($1, "⌘\($0)") }
            row("Indefinitely", "⌘0")
            line
            row("Settings…", "⌘,")
            row("Quit LidAwake", "⌘Q")
        }
        .font(.system(size: 17)).padding(.vertical, 8).frame(width: 310, alignment: .leading)
        .background(Color(white: 0.98), in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: ink.opacity(0.35), radius: 24, y: 12)
    }
}

/// The app's own mode change banner, see Banner.swift.
struct Pill: View {
    let accent = Color(red: 0.93, green: 0.5, blue: 0.08)
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "cup.and.saucer.fill").font(.system(size: 20, weight: .medium)).foregroundStyle(accent)
                .frame(width: 50, height: 50).overlay { Circle().strokeBorder(accent, lineWidth: 2) }
            VStack(alignment: .leading, spacing: 1) {
                Text("Awake Until 11:30").font(.system(size: 18, weight: .bold)).foregroundStyle(.black.opacity(0.88))
                Text("Even with the lid closed").font(.system(size: 15)).foregroundStyle(.black.opacity(0.55))
            }
        }
        .padding(9).padding(.trailing, 20)
        .background(Color(white: 0.98), in: Capsule())
        .shadow(color: ink.opacity(0.35), radius: 18, y: 8)
    }
}

struct Banner: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            amber
            HStack(spacing: 24) {
                Spacer()
                Image(systemName: "cup.and.saucer.fill").padding(.horizontal, 11).frame(height: 32)
                    .background(ink.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text("9:41").fontWeight(.medium)
            }
            .font(.system(size: 19)).foregroundStyle(ink).padding(.trailing, 72)
            .frame(width: 1280, height: 46).background(cream.opacity(0.45))
            Menu().offset(x: 898, y: 58)
            Pill().frame(width: 1280).offset(y: 62)
            VStack(alignment: .leading, spacing: 14) {
                Text("LidAwake").font(.system(size: 112, weight: .heavy)).tracking(-4)
                Text("Close the lid. Your Mac keeps going.").font(.system(size: 34, weight: .medium))
            }
            .foregroundStyle(ink).offset(x: 80, y: 148)
            Laptop().offset(x: 80, y: 548)
            Cup().offset(x: 470, y: 460)
        }
        .frame(width: 1280, height: 640)
    }
}

MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: Banner().environment(\.colorScheme, .light))
    renderer.scale = 2
    let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
