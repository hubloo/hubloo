import AppKit

/// ScratchElement finds and acts on the accessibility elements of a window, from inside the app. The
/// elements of SwiftUI answer the methods of NSAccessibility without declaring the protocol, so they
/// are asked by name.
@MainActor
enum ScratchElement {
    /// Prints the tree of the elements of window, one per line, indented by depth.
    static func dump(of window: NSWindow, depth maxDepth: Int) -> String {
        var lines: [String] = []
        func walk(_ element: NSObject, depth: Int) {
            lines.append(String(repeating: "  ", count: depth) + summary(of: element, in: window))
            guard depth < maxDepth else { return }
            for child in children(of: element) { walk(child, depth: depth + 1) }
        }
        walk(window, depth: 0)
        return lines.joined(separator: "\n")
    }

    /// Presses the first element query names, as a click does.
    static func press(_ query: String, in window: NSWindow) throws {
        try press(find(query, in: window))
    }

    /// Presses element, as a click does.
    static func press(_ element: NSObject) throws {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard element.responds(to: selector) else { throw ScratchError("\(summary(of: element)) does not press") }
        typealias Press = @convention(c) (NSObject, Selector) -> Bool
        guard unsafeBitCast(element.method(for: selector), to: Press.self)(element, selector) else {
            throw ScratchError("\(summary(of: element)) did not press")
        }
    }

    /// Whether element opens and closes something, as the line of a tool and its details: a button
    /// that says whether it is expanded.
    static func isToggle(_ element: NSObject) -> Bool {
        guard string(element, "accessibilityRole") == NSAccessibility.Role.button.rawValue else { return false }
        let selector = NSSelectorFromString("isAccessibilityExpanded")
        guard element.responds(to: selector), string(element, "accessibilityValue") != nil else { return false }
        return true
    }

    /// Sets the value of the first element query names, as typing it does.
    static func setValue(_ value: String, of query: String, in window: NSWindow) throws {
        let element = try find(query, in: window)
        let selector = NSSelectorFromString("setAccessibilityValue:")
        guard element.responds(to: selector) else { throw ScratchError("\(query) takes no value") }
        element.perform(selector, with: value)
    }

    /// The first element, breadth first, that query names: its identifier, or a label, title, help,
    /// value or placeholder holding query, case ignored. `role:AXButton text` narrows to a role, and
    /// a trailing `#n` takes the n-th match.
    static func find(_ query: String, in window: NSWindow) throws -> NSObject {
        var text = query
        var index = 1
        if let hash = text.lastIndex(of: "#"), let number = Int(text[text.index(after: hash)...]), number > 0 {
            index = number
            text = String(text[..<hash])
        }
        var role: String?
        if text.hasPrefix("role:") {
            let parts = text.dropFirst("role:".count).split(separator: " ", maxSplits: 1).map(String.init)
            role = parts.first
            text = parts.count > 1 ? parts[1] : ""
        }
        let needle = text.lowercased()
        var queue: [NSObject] = [window]
        var head = 0
        var found = 0
        while head < queue.count, head < 50_000 {
            let element = queue[head]
            head += 1
            if matches(element, role: role, text: needle) {
                found += 1
                if found == index { return element }
            }
            queue.append(contentsOf: children(of: element))
        }
        throw ScratchError("nothing in the window matches \(query)")
    }

    /// Control is an element a click acts on: its role, its label and its frame on the screen.
    struct Control {
        let element: NSObject
        let role: String
        let label: String
        let frame: CGRect
    }

    /// Whether root offers any element to accessibility: the views of SwiftUI offer none until a
    /// client of accessibility asked the app something.
    static func hasElements(under root: NSObject) -> Bool {
        !children(of: root).isEmpty
    }

    /// The controls under root, at any depth.
    static func controls(under root: NSObject) -> [Control] {
        let roles: Set<String> = [
            NSAccessibility.Role.button.rawValue, NSAccessibility.Role.link.rawValue,
            NSAccessibility.Role.checkBox.rawValue, NSAccessibility.Role.disclosureTriangle.rawValue,
        ]
        var found: [Control] = []
        var queue = children(of: root)
        var head = 0
        while head < queue.count, head < 5_000 {
            let element = queue[head]
            head += 1
            if let role = string(element, "accessibilityRole"), roles.contains(role) {
                let label = string(element, "accessibilityLabel") ?? string(element, "accessibilityTitle") ?? ""
                found.append(Control(element: element, role: role, label: label, frame: frame(of: element)))
            }
            queue.append(contentsOf: children(of: element))
        }
        return found
    }

    private static func matches(_ element: NSObject, role: String?, text: String) -> Bool {
        if let role, string(element, "accessibilityRole") != role { return false }
        guard !text.isEmpty else { return true }
        if string(element, "accessibilityIdentifier")?.lowercased() == text { return true }
        let names = [
            "accessibilityLabel", "accessibilityTitle", "accessibilityHelp", "accessibilityValue",
            "accessibilityPlaceholderValue",
        ]
        return names.contains { string(element, $0)?.lowercased().contains(text) == true }
    }

    private static func object(_ element: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard element.responds(to: selector) else { return nil }
        return element.perform(selector)?.takeUnretainedValue()
    }

    private static func string(_ element: NSObject, _ name: String) -> String? {
        object(element, name) as? String
    }

    private static func children(of element: NSObject) -> [NSObject] {
        (object(element, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
    }

    private static func frame(of element: NSObject) -> CGRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard element.responds(to: selector) else { return .zero }
        typealias Frame = @convention(c) (NSObject, Selector) -> CGRect
        return unsafeBitCast(element.method(for: selector), to: Frame.self)(element, selector)
    }

    /// The role and label of element, to name it in an error.
    private static func summary(of element: NSObject) -> String {
        [string(element, "accessibilityRole"), string(element, "accessibilityLabel")].compactMap { $0 }
            .joined(separator: " ")
    }

    private static func summary(of element: NSObject, in window: NSWindow) -> String {
        var line = string(element, "accessibilityRole") ?? "?"
        if let subrole = string(element, "accessibilitySubrole") { line += "/\(subrole)" }
        let names = [
            ("id", "accessibilityIdentifier"), ("label", "accessibilityLabel"), ("title", "accessibilityTitle"),
            ("help", "accessibilityHelp"), ("placeholder", "accessibilityPlaceholderValue"),
            ("value", "accessibilityValue"),
        ]
        for (name, method) in names {
            if let text = string(element, method), !text.isEmpty {
                line += " \(name)=\(String(text.prefix(60)).debugDescription)"
            }
        }
        // The frame from the top left corner of the window, as the harness places and reads it.
        let frame = frame(of: element)
        line += " @\(Int(frame.minX - window.frame.minX)),\(Int(window.frame.maxY - frame.maxY))"
        line += " \(Int(frame.width))x\(Int(frame.height))"
        return line
    }
}
