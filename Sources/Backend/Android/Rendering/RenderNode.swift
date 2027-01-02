import SwiftOpenUI

/// A serializable render tree node for the Android host.
/// Swift walks the SwiftOpenUI view tree and produces a RenderNode tree.
/// The tree is serialized to JSON and sent to Kotlin via JNI.
public class RenderNode {
    public let type: String
    /// Stable structural identity — Int64 hash of the node's position in the view tree.
    public var id: Int64 = 0
    public var props: [String: String] = [:]
    public var layout: [String: Double]? = nil
    public var children: [RenderNode] = []

    public init(type: String) {
        self.type = type
    }
}

/// The tree as JSON, with the keys in order. Every step of a drag sends it, so
/// it's written as bytes, without a dictionary in between.
public func renderNodeToJSON(_ node: RenderNode) -> String {
    // Emit clearFocus on the root window node when programmatic focus was cleared
    if node.type == "window" && androidShouldClearFocus {
        node.props["clearFocus"] = "true"
    }
    var out: [UInt8] = []
    out.reserveCapacity(32 * 1024)
    appendJSON(node, to: &out)
    return String(decoding: out, as: UTF8.self)
}

private func appendJSON(_ node: RenderNode, to out: inout [UInt8]) {
    out.append(UInt8(ascii: "{"))
    if !node.children.isEmpty {
        out += "\"children\":[".utf8
        for (index, child) in node.children.enumerated() {
            if index > 0 { out.append(UInt8(ascii: ",")) }
            appendJSON(child, to: &out)
        }
        out += "],".utf8
    }
    // As a string: a JSON number loses digits on the Kotlin side.
    if node.id != 0 { out += "\"id\":\"\(node.id)\",".utf8 }
    if let layout = node.layout {
        appendJSON("layout", layout, to: &out) { $1 += "\($0)".utf8 }
    }
    if !node.props.isEmpty {
        appendJSON("props", node.props, to: &out) { appendJSON($0, to: &$1) }
    }
    out += "\"type\":".utf8
    appendJSON(node.type, to: &out)
    out.append(UInt8(ascii: "}"))
}

private func appendJSON<Value>(_ name: String, _ values: [String: Value], to out: inout [UInt8],
                               _ appendValue: (Value, inout [UInt8]) -> Void) {
    appendJSON(name, to: &out)
    out += ":{".utf8
    for (index, (key, value)) in values.sorted(by: { $0.key < $1.key }).enumerated() {
        if index > 0 { out.append(UInt8(ascii: ",")) }
        appendJSON(key, to: &out)
        out.append(UInt8(ascii: ":"))
        appendValue(value, &out)
    }
    out += "},".utf8
}

private func appendJSON(_ string: String, to out: inout [UInt8]) {
    out.append(UInt8(ascii: "\""))
    for byte in string.utf8 {
        switch byte {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"): out += [UInt8(ascii: "\\"), byte]
        case UInt8(ascii: "\n"): out += "\\n".utf8
        case UInt8(ascii: "\t"): out += "\\t".utf8
        case 0..<0x20: out += "\\u00\(byte < 0x10 ? "0" : "")\(String(byte, radix: 16))".utf8
        default: out.append(byte)
        }
    }
    out.append(UInt8(ascii: "\""))
}
