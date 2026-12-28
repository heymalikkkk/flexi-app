import AppKit
import SwiftUI

// MARK: - Logo

let flexiGreenLight = Color(red: 0.24, green: 0.88, blue: 0.54)   // #3DE08A
let flexiGreen = Color(red: 0.13, green: 0.72, blue: 0.40)        // #21B866
let flexiGreenDark = Color(red: 0.04, green: 0.42, blue: 0.24)    // #0A6B3D

/// The Flexi mark: an "F" whose arms are two usage bars (one full, one part-filled).
struct FlexiMark: View {
    var height: CGFloat
    var color: Color = .white
    var trackOpacity: Double = 0.32

    var body: some View {
        let s = height / 430          // designed on a 370 × 430 grid
        let r = 48 * s
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(color)
                .frame(width: 96 * s, height: 430 * s)
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(color)
                .frame(width: 370 * s, height: 96 * s)
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(color.opacity(trackOpacity))
                .frame(width: 370 * s, height: 96 * s).offset(y: 170 * s)
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(color)
                .frame(width: 250 * s, height: 96 * s).offset(y: 170 * s)
        }
        .frame(width: 370 * s, height: 430 * s, alignment: .topLeading)
    }
}

/// The macOS app icon, drawn on the standard 1024 canvas.
struct FlexiIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [flexiGreenLight, flexiGreen, flexiGreenDark],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(
                    RoundedRectangle(cornerRadius: 185, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 4))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.28), radius: 22, y: 12)
            // the "island" at the top, a nod to the notch
            Capsule().fill(Color.black.opacity(0.88))
                .frame(width: 250, height: 58)
                .overlay(Circle().fill(flexiGreenLight).frame(width: 18, height: 18).offset(x: 82))
                .position(x: 512, y: 238)
            FlexiMark(height: 430)
                .position(x: 512 + 8, y: 572)
        }
        .frame(width: 1024, height: 1024)
    }
}

/// Icon + wordmark, for sharing the logo.
struct FlexiLockup: View {
    var body: some View {
        HStack(spacing: 36) {
            FlexiIcon().scaleEffect(0.3).frame(width: 308, height: 308)
            Text("Flexi")
                .font(.system(size: 150, weight: .heavy, design: .rounded))
                .foregroundStyle(flexiGreenDark)
        }
        .padding(.horizontal, 60)
        .frame(width: 900, height: 380)
        .background(Color.white)
    }
}

@discardableResult
func writePNG<V: View>(_ view: V, scale: CGFloat, to url: URL) -> Bool {
    MainActor.assumeIsolated {
        let r = ImageRenderer(content: view)
        r.scale = scale
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}

/// Menu bar version of the mark (black, used as a template so it follows light/dark mode).
func menuBarMark() -> NSImage? {
    MainActor.assumeIsolated {
        let r = ImageRenderer(content: FlexiMark(height: 14, color: .black, trackOpacity: 0.35).padding(.horizontal, 1))
        r.scale = 2
        guard let cg = r.cgImage else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        img.isTemplate = true
        return img
    }
}

