// Renders an SVG to a square PNG with WebKit (no third-party tools needed).
//   swift scripts/render-svg.swift in.svg out.png [size]
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count >= 3 else {
    FileHandle.standardError.write("usage: render-svg.swift in.svg out.png [size]\n".data(using: .utf8)!)
    exit(2)
}
let input = URL(fileURLWithPath: args[1])
let output = URL(fileURLWithPath: args[2])
let size = args.count > 3 ? Int(args[3]) ?? 1024 : 1024

final class Renderer: NSObject, WKNavigationDelegate {
    let web: WKWebView
    init(size: Int) {
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        web.setValue(false, forKey: "drawsBackground")
        super.init()
        web.navigationDelegate = self
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Give WebKit a moment to paint before taking the snapshot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let config = WKSnapshotConfiguration()
            config.rect = webView.bounds
            config.snapshotWidth = NSNumber(value: size)
            webView.takeSnapshot(with: config) { image, error in
                guard let image, let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff) else {
                    FileHandle.standardError.write("snapshot failed: \(String(describing: error))\n".data(using: .utf8)!)
                    exit(1)
                }
                // Snapshot width is in points; force the exact pixel size.
                let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
                NSGraphicsContext.current?.imageInterpolation = .high
                rep.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
                NSGraphicsContext.restoreGraphicsState()
                try! out.representation(using: .png, properties: [:])!.write(to: output)
                exit(0)
            }
        }
    }
}

let svg = try String(contentsOf: input, encoding: .utf8)
let html = """
<!doctype html><html><head><style>html,body{margin:0;padding:0;background:transparent;overflow:hidden}
svg{display:block;width:\(size)px;height:\(size)px}</style></head><body>\(svg)</body></html>
"""
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let renderer = Renderer(size: size)
renderer.web.loadHTMLString(html, baseURL: nil)
DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
    FileHandle.standardError.write("timed out\n".data(using: .utf8)!)
    exit(1)
}
app.run()
