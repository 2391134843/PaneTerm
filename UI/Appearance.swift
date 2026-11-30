import AppKit

enum PaneStyle {
    static func label(_ value: String, size: CGFloat = 12, color: NSColor = .labelColor, mono: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: value)
        field.font = mono ? .monospacedSystemFont(ofSize: size, weight: .medium) : .systemFont(ofSize: size, weight: .medium)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    static func button(_ title: String = "", icon: String, tip: String, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        button.bezelStyle = .texturedRounded
        button.toolTip = tip
        button.setAccessibilityLabel(tip)
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    static func row(in parent: NSView, views: [NSView], inset: CGFloat = 12, spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            stack.centerYAnchor.constraint(equalTo: parent.centerYAnchor)
        ])
        return stack
    }

    static func fill(_ view: NSView, _ color: NSColor) {
        view.wantsLayer = true
        view.layer?.backgroundColor = color.cgColor
    }
}

final class PaneSplitView: NSSplitView {
    override var dividerColor: NSColor { PaneTheme.current.workspace }
    override var dividerThickness: CGFloat { 8 }

    init(vertical: Bool) {
        super.init(frame: .zero)
        isVertical = vertical
        dividerStyle = .thin
        autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { fatalError() }
}
