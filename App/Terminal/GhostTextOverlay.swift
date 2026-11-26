#if !RAIO_SKIP_GHOSTTY
import AppKit
import CoreText
import GhosttyKit

@MainActor
final class GhostTextOverlay {
    private let textLayer = CATextLayer()

    func render(_ suffix: String?, surface: ghostty_surface_t?, view: NSView) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let suffix, let surface, let parent = view.layer,
              let window = view.window, window.firstResponder === view
        else {
            textLayer.isHidden = true
            return
        }
        let size = ghostty_surface_size(surface)
        let cell = view.convertFromBacking(NSSize(width: Double(size.cell_width_px), height: Double(size.cell_height_px)))
        guard cell.width > 0, cell.height > 0 else {
            textLayer.isHidden = true
            return
        }
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        let left = x - cell.width / 2
        let bottom = parent.isGeometryFlipped ? y - cell.height : view.bounds.height - y
        guard left >= 0, left < view.bounds.width, bottom >= 0, bottom < view.bounds.height else {
            textLayer.isHidden = true
            return
        }
        if textLayer.superlayer !== parent {
            textLayer.removeFromSuperlayer()
            parent.addSublayer(textLayer)
        }
        textLayer.contentsScale = window.backingScaleFactor
        textLayer.truncationMode = .end
        textLayer.foregroundColor = GhosttyRuntime.shared.completionColor
        textLayer.frame = CGRect(x: left, y: bottom, width: view.bounds.width - left, height: cell.height)
        if let raw = ghostty_surface_quicklook_font(surface) {
            let font = Unmanaged<CTFont>.fromOpaque(raw).takeRetainedValue()
            textLayer.font = font
            textLayer.fontSize = CTFontGetSize(font)
        } else {
            textLayer.fontSize = cell.height * 0.68
            textLayer.font = NSFont.monospacedSystemFont(ofSize: textLayer.fontSize, weight: .regular)
        }
        textLayer.string = suffix
        textLayer.isHidden = false
    }
}
#endif
