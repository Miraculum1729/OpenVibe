import AppKit
import Foundation

enum MenuBarIconLoader {
    static func loadIcon() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png") else {
            return nil
        }
        guard let image = NSImage(contentsOf: url) else {
            return nil
        }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = false
        return image
    }
}
