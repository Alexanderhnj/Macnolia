// Renders an HTML file to a PNG at 2x.
// Usage: swift render.swift page.html out.png width height
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count == 5, let width = Double(args[3]), let height = Double(args[4]) else {
    print("usage: swift render.swift page.html out.png width height")
    exit(1)
}
let page = URL(fileURLWithPath: args[1])
let out = URL(fileURLWithPath: args[2])

final class Renderer: NSObject, WKNavigationDelegate {
    let web: WKWebView
    let out: URL

    init(size: CGSize, out: URL) {
        web = WKWebView(frame: CGRect(origin: .zero, size: size))
        self.out = out
        super.init()
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = NSNumber(value: Double(webView.bounds.width))
            webView.takeSnapshot(with: config) { image, _ in
                guard let image, let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
                try? png.write(to: self.out)
                exit(0)
            }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                      styleMask: [.borderless], backing: .buffered, defer: false)
let renderer = Renderer(size: CGSize(width: width, height: height), out: out)
window.contentView = renderer.web
renderer.web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent().deletingLastPathComponent())
app.run()
