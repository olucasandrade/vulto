import AppKit
import SwiftUI

@MainActor
enum AgentReplyMarkdown {
    static func render(_ source: String, appearance: TerminalAppearance) -> NSAttributedString {
        let font = appearance.fontName.flatMap { NSFont(name: $0, size: appearance.fontSize) }
            ?? NSFont.monospacedSystemFont(ofSize: appearance.fontSize, weight: .regular)
        let foreground = NSColor(appearance.foreground)
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: foreground]
        guard let markdown = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)),
              !markdown.characters.isEmpty
        else { return NSAttributedString(string: source, attributes: base) }

        let result = NSMutableAttributedString()
        let fonts = NSFontManager.shared
        var block: Int?
        var list: Int?
        var wasCode = false
        for run in markdown.runs {
            let components = run.presentationIntent?.components ?? []
            let identity = components.first?.identity
            var attributes = base
            var runFont = font
            var marker = ""
            var isCodeBlock = false
            var listID: Int?
            for component in components {
                switch component.kind {
                case .header(let level):
                    let size = font.pointSize + (level == 1 ? 4 : 2)
                    runFont = fonts.convert(fonts.convert(font, toSize: size), toHaveTrait: .boldFontMask)
                case .codeBlock:
                    isCodeBlock = true
                case .unorderedList, .orderedList:
                    listID = component.identity
                case .listItem(let ordinal):
                    let ordered = components.contains { if case .orderedList = $0.kind { return true }; return false }
                    marker = ordered ? "\(ordinal). " : "• "
                case .blockQuote:
                    marker = "│ " + marker
                default:
                    break
                }
            }
            if identity != block, result.length > 0 {
                result.append(NSAttributedString(string: listID != nil && listID == list || (isCodeBlock && wasCode) ? "\n" : "\n\n", attributes: base))
            }
            if identity != block, !marker.isEmpty {
                result.append(NSAttributedString(string: marker, attributes: base))
            }
            let inline = run.inlinePresentationIntent ?? []
            if inline.contains(.stronglyEmphasized) { runFont = fonts.convert(runFont, toHaveTrait: .boldFontMask) }
            if inline.contains(.emphasized) { runFont = fonts.convert(runFont, toHaveTrait: .italicFontMask) }
            if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if inline.contains(.code) || isCodeBlock {
                attributes[.backgroundColor] = foreground.withAlphaComponent(0.09)
            }
            if let url = run.link, let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) {
                attributes[.link] = url
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            attributes[.font] = runFont
            result.append(NSAttributedString(string: String(markdown[run.range].characters), attributes: attributes))
            block = identity
            list = listID
            wasCode = isCodeBlock
        }
        return result
    }
}
