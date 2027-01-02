import SwiftOpenUI
import SwiftOpenUISymbols

// MARK: - Image

/// A symbol is a "symbol" node: a Material Symbols glyph, which Compose draws
/// from the fonts in the app's assets. A file is an "image" node.
extension SwiftOpenUI.Image: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node: RenderNode
        switch source {
        case .systemName(let name):
            // An unknown name draws the placeholder, outlined, as elsewhere.
            let material = SFSymbolCompatibility.materialName(for: name)
            node = androidSymbolNode(material ?? SFSymbolCompatibility.missingSymbolPlaceholderName,
                                     filled: material != nil && SFSymbolCompatibility.isFilled(name),
                                     label: name, scale: scale)
        case .materialSymbol(let name):
            node = androidSymbolNode(name, filled: false, label: name, scale: scale)
        case .filePath(let path):
            node = RenderNode(type: "image")
            node.props["path"] = path
        case .decoded:
            // Pixels don't go through JSON: a placeholder, as on Win32 and Web.
            node = androidSymbolNode("image", filled: false, label: "image", scale: scale)
        }
        if isResizable { node.props["resizable"] = "true" }
        return node
    }
}

/// `emScale`: the glyph's em is the font size times this, the same factor as
/// on Win32, GTK4 and Web (20 at a 14 point font, for `.medium`).
private func androidSymbolNode(_ name: String, filled: Bool, label: String, scale: ImageScale) -> RenderNode {
    let node = RenderNode(type: "symbol")
    node.props["name"] = name
    node.props["filled"] = "\(filled)"
    node.props["label"] = label
    node.props["emScale"] = "\(Double(scale.pointSize) / 14)"
    return node
}

/// Only a resizable image gets the ratio; other content shows as it is.
extension AspectRatioView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        if node.type == "image", node.props["resizable"] != nil, node.props["contentMode"] == nil {
            node.props["contentMode"] = contentMode == .fit ? "fit" : "fill"
            if let ratio { node.props["ratio"] = "\(ratio)" }
        }
        return node
    }
}

// MARK: - Label

/// The icon and the title beside each other, as wide as they are.
extension SwiftOpenUI.Label: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        if let customContent { return androidRenderView(customContent) }
        let node = RenderNode(type: "label")
        if let imagePath {
            node.children.append(androidRenderView(Image(filePath: imagePath).resizable().scaledToFit().frame(width: 16, height: 16)))
        } else if let systemImage {
            node.children.append(androidRenderView(Image(systemName: systemImage)))
        }
        node.children.append(androidRenderView(Text(title)))
        return node
    }
}

// MARK: - Picker

/// Each option is a child with an id of its own; picking one is a click on it.
extension Picker: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "picker")
        androidSetEnabled(node)
        node.props["label"] = label
        node.props["selected"] = "\(selected)"
        node.props["style"] = style == .automatic ? "menu" : "segmented"
        node.children = options.enumerated().map { index, title in
            let option = RenderNode(type: "option")
            option.id = androidPushChild(typeTag: "option")
            androidPopChild()
            option.props["label"] = title
            if let onChanged {
                androidButtonActions[option.id] = androidBindingRenderEnvironment { onChanged(index) }
            }
            return option
        }
        return node
    }
}
