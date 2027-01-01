import Foundation

public enum MenuEntry {
    case item(title: String, isDisabled: Bool, action: () -> Void)
    case divider
    case submenu(title: String, isDisabled: Bool, entries: [MenuEntry])
}

/// A `Button` seen as a menu item.
private protocol MenuButtonSource {
    var menuAction: () -> Void { get }
    var menuLabel: any View { get }
}

extension Button: MenuButtonSource {
    fileprivate var menuAction: () -> Void { action }
    fileprivate var menuLabel: any View { label }
}

/// A nested `Menu` seen as a submenu.
private protocol MenuSubmenuSource {
    var menuContent: any View { get }
    var menuLabel: any View { get }
}

extension Menu: MenuSubmenuSource {
    fileprivate var menuContent: any View { content }
    fileprivate var menuLabel: any View { label }
}

private protocol MenuDisabledSource {
    var menuContent: any View { get }
    var menuIsDisabled: Bool { get }
}

extension DisabledView: MenuDisabledSource {
    fileprivate var menuContent: any View { content }
    fileprivate var menuIsDisabled: Bool { isDisabled }
}

private protocol MenuSectionSource {
    var menuContent: any View { get }
    var menuHeader: String? { get }
}

extension Section: MenuSectionSource {
    fileprivate var menuContent: any View { content }
    fileprivate var menuHeader: String? {
        if let headerView, let title = menuTitle(of: headerView) { return title }
        return header
    }
}

private protocol MenuEnvironmentSource {
    var menuContent: any View { get }
    func applyMenuEnvironment(to environment: inout EnvironmentValues)
}

extension EnvironmentObjectModifierView: MenuEnvironmentSource {
    fileprivate var menuContent: any View { content }
    fileprivate func applyMenuEnvironment(to environment: inout EnvironmentValues) {
        environment.setObject(object)
    }
}

extension EnvironmentObservableModifierView: MenuEnvironmentSource {
    fileprivate var menuContent: any View { content }
    fileprivate func applyMenuEnvironment(to environment: inout EnvironmentValues) {
        environment.setObject(object)
    }
}

extension EnvironmentModifierView: MenuEnvironmentSource {
    fileprivate var menuContent: any View { content }
    fileprivate func applyMenuEnvironment(to environment: inout EnvironmentValues) {
        environment[keyPath: keyPath] = value
    }
}

/// Flattens menu content into entries, in the order written.
/// Actions are bound to the environment they were declared in, since they
/// run later from the click handler.
public func menuEntries(from content: any View) -> [MenuEntry] {
    var entries: [MenuEntry] = []
    walkMenuContent(content, isDisabled: false, into: &entries)
    return normalizedDividers(entries)
}

private func walkMenuContent(_ view: any View, isDisabled: Bool, into entries: inout [MenuEntry]) {
    if let button = view as? MenuButtonSource {
        entries.append(.item(
            title: menuTitle(of: button.menuLabel) ?? "",
            isDisabled: isDisabled,
            action: bindMenuAction(button.menuAction)
        ))
    } else if view is Divider {
        entries.append(.divider)
    } else if let submenu = view as? MenuSubmenuSource {
        var children: [MenuEntry] = []
        walkMenuContent(submenu.menuContent, isDisabled: isDisabled, into: &children)
        entries.append(.submenu(
            title: menuTitle(of: submenu.menuLabel) ?? "",
            isDisabled: isDisabled,
            entries: normalizedDividers(children)
        ))
    } else if let disabled = view as? MenuDisabledSource {
        walkMenuContent(disabled.menuContent,
                        isDisabled: isDisabled || disabled.menuIsDisabled, into: &entries)
    } else if let section = view as? MenuSectionSource {
        // SwiftUI separates sections with dividers and shows the header as
        // an inert title row.
        entries.append(.divider)
        if let header = section.menuHeader {
            entries.append(.item(title: header, isDisabled: true, action: {}))
        }
        walkMenuContent(section.menuContent, isDisabled: isDisabled, into: &entries)
        entries.append(.divider)
    } else if let scope = view as? MenuEnvironmentSource {
        let previous = getCurrentEnvironment()
        var environment = previous
        scope.applyMenuEnvironment(to: &environment)
        setCurrentEnvironment(environment)
        walkMenuContent(scope.menuContent, isDisabled: isDisabled, into: &entries)
        setCurrentEnvironment(previous)
    } else if let multi = view as? MultiChildView {
        // TupleView, Group, ForEach, if/else branches, Optional.
        for child in multi.children {
            walkMenuContent(child, isDisabled: isDisabled, into: &entries)
        }
    } else if let any = view as? AnyView {
        walkMenuContent(any.wrapped, isDisabled: isDisabled, into: &entries)
    } else if let title = leafTitle(of: view) {
        // A bare Text/Label in a menu is an inert row, as in SwiftUI.
        entries.append(.item(title: title, isDisabled: true, action: {}))
    } else if let body = compositeBody(of: view) {
        walkMenuContent(body, isDisabled: isDisabled, into: &entries)
    } else if let wrapped = wrappedContent(of: view) {
        // Other modifiers (.keyboardShortcut, .help, …) wrap the item.
        walkMenuContent(wrapped, isDisabled: isDisabled, into: &entries)
    }
}

private func bindMenuAction(_ action: @escaping () -> Void) -> () -> Void {
    let capturedEnvironment = getCurrentEnvironment()
    return {
        let previousEnvironment = getCurrentEnvironment()
        setCurrentEnvironment(capturedEnvironment)
        defer { setCurrentEnvironment(previousEnvironment) }
        action()
    }
}

/// The text a label view shows: a `Text`, a `Label`'s title, or the first
/// of those found inside stacks and modifier wrappers.
private func menuTitle(of view: any View) -> String? {
    if let title = leafTitle(of: view) { return title }
    if let multi = view as? MultiChildView {
        for child in multi.children {
            if let title = menuTitle(of: child) { return title }
        }
        return nil
    }
    if let any = view as? AnyView { return menuTitle(of: any.wrapped) }
    if let wrapped = wrappedContent(of: view) { return menuTitle(of: wrapped) }
    return nil
}

private func leafTitle(of view: any View) -> String? {
    if let text = view as? Text { return text.content }
    if let label = view as? Label { return label.title }
    return nil
}

private func compositeBody<V: View>(of view: V) -> (any View)? {
    V.Body.self == Never.self ? nil : view.body
}

/// A modifier view's wrapped `content`, found by reflection.
private func wrappedContent(of view: any View) -> (any View)? {
    Mirror(reflecting: view).children.first { $0.label == "content" }?.value as? any View
}

/// Drops leading, trailing and repeated dividers (sections produce them
/// back to back).
private func normalizedDividers(_ entries: [MenuEntry]) -> [MenuEntry] {
    var result: [MenuEntry] = []
    for entry in entries {
        if case .divider = entry {
            if result.isEmpty { continue }
            if case .divider = result.last! { continue }
        }
        result.append(entry)
    }
    if let last = result.last, case .divider = last { result.removeLast() }
    return result
}
