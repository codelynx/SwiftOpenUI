import CGTK
import CGTKBridge
import SwiftOpenUI
import SwiftOpenUISymbols
import Foundation
#if canImport(Observation)
import Observation
#endif

private let statusWatcherName = "org.kde.StatusNotifierWatcher"
private let statusItemInterface = "org.kde.StatusNotifierItem"
private let statusMenuInterface = "com.canonical.dbusmenu"

/// The menu style leaves `Activate` out: a tray that finds it waits for a
/// double click before it opens the menu.
private func gtkStatusInterfacesXML(canActivate: Bool) -> String {
    let activate = """
        <method name="Activate">
          <arg type="i" direction="in"/>
          <arg type="i" direction="in"/>
        </method>
        """
    return """
        <node>
          <interface name="org.kde.StatusNotifierItem">
            <property name="Category" type="s" access="read"/>
            <property name="Id" type="s" access="read"/>
            <property name="Title" type="s" access="read"/>
            <property name="Status" type="s" access="read"/>
            <property name="IconName" type="s" access="read"/>
            <property name="IconPixmap" type="a(iiay)" access="read"/>
            <property name="ItemIsMenu" type="b" access="read"/>
            <property name="Menu" type="o" access="read"/>
            \(canActivate ? activate : "")
            <method name="SecondaryActivate">
              <arg type="i" direction="in"/>
              <arg type="i" direction="in"/>
            </method>
            <method name="ContextMenu">
              <arg type="i" direction="in"/>
              <arg type="i" direction="in"/>
            </method>
            <method name="Scroll">
              <arg type="i" direction="in"/>
              <arg type="s" direction="in"/>
            </method>
          </interface>
          <interface name="com.canonical.dbusmenu">
            <property name="Version" type="u" access="read"/>
            <property name="Status" type="s" access="read"/>
            <method name="GetLayout">
              <arg type="i" direction="in"/>
              <arg type="i" direction="in"/>
              <arg type="as" direction="in"/>
              <arg type="u" direction="out"/>
              <arg type="(ia{sv}av)" direction="out"/>
            </method>
            <method name="GetGroupProperties">
              <arg type="ai" direction="in"/>
              <arg type="as" direction="in"/>
              <arg type="a(ia{sv})" direction="out"/>
            </method>
            <method name="AboutToShow">
              <arg type="i" direction="in"/>
              <arg type="b" direction="out"/>
            </method>
            <method name="Event">
              <arg type="i" direction="in"/>
              <arg type="s" direction="in"/>
              <arg type="v" direction="in"/>
              <arg type="u" direction="in"/>
            </method>
            <signal name="ItemsPropertiesUpdated">
              <arg type="a(ia{sv})"/>
              <arg type="a(ias)"/>
            </signal>
            <signal name="LayoutUpdated">
              <arg type="u"/>
              <arg type="i"/>
            </signal>
          </interface>
        </node>
        """
}

struct GTK4StatusMenuNode {
    var label: String?
    var isDisabled = false
    var isSubmenu = false
    var action: () -> Void = {}
    var children: [Int] = []

    func hasSameShape(as other: Self) -> Bool {
        (label == nil) == (other.label == nil) && isSubmenu == other.isSubmenu && children == other.children
    }

    func looksSame(as other: Self) -> Bool {
        hasSameShape(as: other) && label == other.label && isDisabled == other.isDisabled
    }
}

/// The tray's menu: its rows by id, the root being 0.
///
/// A tray keeps what it knows about an id, so an id always means the same
/// row. The rows keep their ids while only titles and disabled states change.
/// When rows come, go or move, all get ids that were never used.
struct GTK4StatusMenu {
    private(set) var nodes: [Int: GTK4StatusMenuNode] = [0: GTK4StatusMenuNode(isSubmenu: true)]
    private(set) var revision: guint32 = 0
    /// The rows before the last change of ids: a click on a menu that is just
    /// being replaced still runs its own action.
    private var previousNodes: [Int: GTK4StatusMenuNode] = [:]
    private var firstID = 1

    enum Change: Equatable {
        case none
        /// Titles or disabled states, of the rows with these ids.
        case rows([Int])
        /// Rows came, went or moved.
        case layout
    }

    mutating func update(_ entries: [MenuEntry]) -> Change {
        let old = nodes
        let new = Self.nodes(entries, firstID: firstID)
        if old.count == new.count, old.allSatisfy({ new[$0.key]?.hasSameShape(as: $0.value) ?? false }) {
            nodes = new
            let changed = old.keys.filter { !new[$0]!.looksSame(as: old[$0]!) }.sorted()
            return changed.isEmpty ? .none : .rows(changed)
        }
        previousNodes = old
        firstID += old.count - 1
        nodes = Self.nodes(entries, firstID: firstID)
        revision += 1
        return .layout
    }

    /// What a click on a row does. Nothing if it's disabled or gone.
    func action(for id: Int) -> (() -> Void)? {
        guard let node = nodes[id] ?? previousNodes[id], !node.isDisabled else { return nil }
        return node.action
    }

    func layout(at id: Int = 0) -> OpaquePointer {
        let node = nodes[id]!
        return gtkStatusTuple([
            g_variant_new_int32(gint32(id)),
            gtkStatusProperties(node, isRoot: id == 0),
            gtkStatusArray("v", node.children.map { g_variant_new_variant(layout(at: $0)) }),
        ])
    }

    /// The new titles and disabled states of some rows, for the tray. Without
    /// "children-display": a tray that gets it closes the open submenu.
    func rowUpdate(_ ids: [Int]) -> OpaquePointer {
        gtkStatusTuple([
            gtkStatusArray("(ia{sv})", ids.map {
                gtkStatusTuple([g_variant_new_int32(gint32($0)), gtkStatusDictionary(gtkStatusRowProperties(nodes[$0]!))])
            }),
            gtkStatusArray("(ias)", []),
        ])
    }

    private static func nodes(_ entries: [MenuEntry], firstID: Int) -> [Int: GTK4StatusMenuNode] {
        var nodes = [0: GTK4StatusMenuNode(isSubmenu: true)]
        func append(_ entries: [MenuEntry], to parent: Int) {
            for entry in entries {
                let id = firstID + nodes.count - 1
                nodes[parent]!.children.append(id)
                switch entry {
                case .item(let title, let isDisabled, let action):
                    nodes[id] = GTK4StatusMenuNode(label: title, isDisabled: isDisabled, action: action)
                case .divider:
                    nodes[id] = GTK4StatusMenuNode()
                case .submenu(let title, let isDisabled, let children):
                    nodes[id] = GTK4StatusMenuNode(label: title, isDisabled: isDisabled, isSubmenu: true)
                    append(children, to: id)
                }
            }
        }
        append(entries, to: 0)
        return nodes
    }
}

private func gtkStatusArray(_ type: String, _ children: [OpaquePointer?]) -> OpaquePointer {
    let childType = g_variant_type_new(type)
    defer { g_variant_type_free(childType) }
    return g_variant_new_array(childType, children, gsize(children.count))
}

private func gtkStatusTuple(_ children: [OpaquePointer?]) -> OpaquePointer {
    g_variant_new_tuple(children, gsize(children.count))
}

private func gtkStatusProperties(_ node: GTK4StatusMenuNode, isRoot: Bool) -> OpaquePointer {
    var properties = gtkStatusRowProperties(node)
    if node.label == nil, !isRoot {
        properties.append(("type", g_variant_new_string("separator")))
    }
    if node.isSubmenu {
        properties.append(("children-display", g_variant_new_string("submenu")))
    }
    return gtkStatusDictionary(properties)
}

/// What can change about a row that stays.
private func gtkStatusRowProperties(_ node: GTK4StatusMenuNode) -> [(String, OpaquePointer)] {
    guard let label = node.label else { return [] }
    return [
        ("label", g_variant_new_string(label.replacingOccurrences(of: "_", with: "__"))),
        // Also when true: a tray keeps the last value it got.
        ("enabled", g_variant_new_boolean(node.isDisabled ? 0 : 1)),
    ]
}

private func gtkStatusDictionary(_ properties: [(String, OpaquePointer)]) -> OpaquePointer {
    gtkStatusArray("{sv}", properties.map { name, value in
        g_variant_new_dict_entry(g_variant_new_string(name), g_variant_new_variant(value))
    })
}

private func gtkStatusPixmap(path: String) -> OpaquePointer {
    guard let loaded = gdk_pixbuf_new_from_file_at_size(path, 64, 64, nil) else {
        return gtkStatusArray("(iiay)", [])
    }
    defer { g_object_unref(gpointer(loaded)) }
    let pixbuf = gdk_pixbuf_add_alpha(loaded, 0, 0, 0, 0)!
    defer { g_object_unref(gpointer(pixbuf)) }
    let width = Int(gdk_pixbuf_get_width(pixbuf))
    let height = Int(gdk_pixbuf_get_height(pixbuf))
    let stride = Int(gdk_pixbuf_get_rowstride(pixbuf))
    let pixels = gdk_pixbuf_read_pixels(pixbuf)!
    var bytes: [UInt8] = []
    bytes.reserveCapacity(width * height * 4)
    for row in 0..<height {
        for column in 0..<width {
            let offset = row * stride + column * 4
            bytes += [pixels[offset + 3], pixels[offset], pixels[offset + 1], pixels[offset + 2]]
        }
    }
    return gtkStatusPixmap(bytes: bytes, width: width, height: height)
}

private func gtkStatusPixmap(bytes: [UInt8], width: Int, height: Int) -> OpaquePointer {
    let byteType = g_variant_type_new("y")
    defer { g_variant_type_free(byteType) }
    let data = g_variant_new_fixed_array(byteType, bytes, gsize(bytes.count), 1)
    return gtkStatusArray("(iiay)", [
        gtkStatusTuple([g_variant_new_int32(gint32(width)), g_variant_new_int32(gint32(height)), data])
    ])
}

/// A symbol as ARGB bytes, `size` px square, drawn white with a thin dark
/// outline: a tray doesn't tell whether its panel is light or dark.
func gtkStatusSymbolBytes(systemImage: String, size: Int = 64) -> [UInt8] {
    let materialName = SFSymbolCompatibility.materialName(for: systemImage)
    let surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32(size), Int32(size))!
    defer { cairo_surface_destroy(surface) }
    let cr = cairo_create(surface)!
    let layout = pango_cairo_create_layout(cr)!
    pango_layout_set_markup(layout, gtkMaterialSymbolMarkup(
        materialName ?? SFSymbolCompatibility.missingSymbolPlaceholderName,
        filled: materialName != nil && SFSymbolCompatibility.isFilled(systemImage)), -1)
    let font = pango_font_description_new()!
    pango_font_description_set_absolute_size(font, Double(size) * 1024)  // PANGO_SCALE
    pango_layout_set_font_description(layout, font)
    pango_font_description_free(font)

    var ink = PangoRectangle()
    pango_layout_get_pixel_extents(layout, &ink, nil)
    cairo_move_to(cr, Double(size) / 2 - Double(ink.x) - Double(ink.width) / 2,
                  Double(size) / 2 - Double(ink.y) - Double(ink.height) / 2)
    pango_cairo_layout_path(cr, layout)
    cairo_set_source_rgba(cr, 0, 0, 0, 0.6)
    cairo_set_line_width(cr, Double(size) / 16)
    cairo_stroke_preserve(cr)
    cairo_set_source_rgba(cr, 1, 1, 1, 1)
    cairo_fill(cr)
    g_object_unref(gpointer(layout))
    cairo_destroy(cr)
    cairo_surface_flush(surface)

    // Cairo multiplies the colors by the alpha; the tray expects them plain.
    let stride = Int(cairo_image_surface_get_stride(surface))
    guard let data = cairo_image_surface_get_data(surface) else { return [] }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(size * size * 4)
    for row in 0..<size {
        for column in 0..<size {
            let pixel = UnsafeRawPointer(data).load(fromByteOffset: row * stride + column * 4, as: UInt32.self)
            let alpha = pixel >> 24
            func plain(_ shift: UInt32) -> UInt8 {
                alpha == 0 ? 0 : UInt8(min(255, ((pixel >> shift) & 0xFF) * 255 / alpha))
            }
            bytes += [UInt8(alpha), plain(16), plain(8), plain(0)]
        }
    }
    return bytes
}

final class GTK4StatusItem {
    private static var items: [String: GTK4StatusItem] = [:]

    private let app: OpaquePointer
    private let title: String
    private let imagePath: String
    private let systemImage: String?
    private let itemPath: String
    private let menuPath: String
    private let isWindowStyle: Bool
    private let windowID: String
    private let entries: () -> [MenuEntry]
    private var connection: OpaquePointer?
    private var menu = GTK4StatusMenu()
    private var generation = 0
    private var isHolding = false
    private var hasTray = false

    static func install(
        app: OpaquePointer,
        title: String,
        imagePath: String,
        systemImage: String?,
        isWindowStyle: Bool,
        windowID: String,
        entries: @escaping () -> [MenuEntry]
    ) {
        // Keyed by the scene's window ID: two extras may share a title.
        guard items[windowID] == nil else { return }
        let item = GTK4StatusItem(
            app: app, title: title, imagePath: imagePath, systemImage: systemImage, index: items.count,
            isWindowStyle: isWindowStyle, windowID: windowID, entries: entries
        )
        items[windowID] = item
        item.start()
    }

    init(
        app: OpaquePointer,
        title: String,
        imagePath: String,
        systemImage: String?,
        index: Int,
        isWindowStyle: Bool,
        windowID: String,
        entries: @escaping () -> [MenuEntry]
    ) {
        self.app = app
        self.title = title
        self.imagePath = imagePath
        self.systemImage = systemImage
        self.itemPath = "/StatusNotifierItem/\(index)"
        self.menuPath = "/StatusNotifierMenu/\(index)"
        self.isWindowStyle = isWindowStyle
        self.windowID = windowID
        self.entries = entries
    }

    private func start() {
        setHolding(true)
        _ = rebuild()
        guard let connection = g_bus_get_sync(GBusType(rawValue: 2), nil, nil) else {
            trayVanished()
            return
        }
        self.connection = connection
        register(connection, path: itemPath, interface: statusItemInterface)
        register(connection, path: menuPath, interface: statusMenuInterface)
        g_bus_watch_name_on_connection(
            connection, statusWatcherName, GBusNameWatcherFlags(rawValue: 0),
            { _, _, _, userData in
                Unmanaged<GTK4StatusItem>.fromOpaque(userData!).takeUnretainedValue().trayAppeared()
            },
            { _, _, userData in
                Unmanaged<GTK4StatusItem>.fromOpaque(userData!).takeUnretainedValue().trayVanished()
            },
            Unmanaged.passUnretained(self).toOpaque(), nil
        )
    }

    private func register(_ connection: OpaquePointer, path: String, interface: String) {
        let node = g_dbus_node_info_new_for_xml(gtkStatusInterfacesXML(canActivate: isWindowStyle), nil)!
        defer { g_dbus_node_info_unref(node) }
        var vtable = GDBusInterfaceVTable()
        vtable.method_call = { _, _, _, _, method, parameters, invocation, userData in
            Unmanaged<GTK4StatusItem>.fromOpaque(userData!).takeUnretainedValue()
                .call(String(cString: method!), parameters!, invocation!)
        }
        vtable.get_property = { _, _, _, interface, property, _, userData in
            Unmanaged<GTK4StatusItem>.fromOpaque(userData!).takeUnretainedValue()
                .property(String(cString: property!), of: String(cString: interface!))
        }
        g_dbus_connection_register_object(
            connection, path, g_dbus_node_info_lookup_interface(node, interface), &vtable,
            Unmanaged.passUnretained(self).toOpaque(), nil, nil
        )
    }

    func trayAppeared() {
        hasTray = true
        if let connection {
            g_dbus_connection_call(
                connection, statusWatcherName, "/StatusNotifierWatcher", statusWatcherName,
                "RegisterStatusNotifierItem", gtkStatusTuple([g_variant_new_string(itemPath)]),
                nil, GDBusCallFlags(rawValue: 0), -1, nil, nil, nil
            )
        }
        if let window = GTK4WindowRegistry.shared.liveWindow(id: windowID) {
            gtk_window_set_hide_on_close(window, 1)
        }
        setHolding(true)
    }

    /// With no tray at launch there is no icon, so every style falls back to
    /// a window, and closing it quits. A tray that goes away later is
    /// expected back: GNOME takes its own away while the screen is locked.
    func trayVanished() {
        guard !hasTray else { return }
        openWindow()
        setHolding(false)
    }

    private func setHolding(_ hold: Bool) {
        guard hold != isHolding else { return }
        isHolding = hold
        if hold {
            g_application_hold(applicationPointer(app))
        } else {
            g_application_release(applicationPointer(app))
        }
    }

    private func openWindow() {
        GTK4WindowRegistry.shared.open(id: windowID)
        if let window = GTK4WindowRegistry.shared.liveWindow(id: windowID) {
            gtk_window_set_hide_on_close(window, hasTray ? 1 : 0)
        }
    }

    private func toggleWindow() {
        if let window = GTK4WindowRegistry.shared.liveWindow(id: windowID),
           gtk_widget_get_visible(widgetPointer(window)) != 0 {
            gtk_widget_set_visible(widgetPointer(window), 0)
        } else {
            openWindow()
        }
    }

    private func rebuild() -> GTK4StatusMenu.Change {
        generation += 1
        let current = generation
        #if canImport(Observation)
        if #available(macOS 14.0, iOS 17.0, *) {
            let entries = withObservationTracking {
                menuContent()
            } onChange: { [weak self] in
                self?.scheduleUpdate(generation: current)
            }
            return menu.update(entries)
        }
        #endif
        return menu.update(menuContent())
    }

    /// Rebuilds the menu and tells the tray what changed. Returns whether the
    /// tray must load the menu again, which closes an open submenu.
    @discardableResult
    private func updateMenu() -> Bool {
        switch rebuild() {
        case .none:
            return false
        case .rows(let ids):
            emitMenuSignal("ItemsPropertiesUpdated", menu.rowUpdate(ids))
            return false
        case .layout:
            emitMenuSignal("LayoutUpdated",
                           gtkStatusTuple([g_variant_new_uint32(menu.revision), g_variant_new_int32(0)]))
            return true
        }
    }

    private func emitMenuSignal(_ name: String, _ parameters: OpaquePointer) {
        guard let connection else {
            g_variant_unref(g_variant_ref_sink(parameters))
            return
        }
        g_dbus_connection_emit_signal(connection, nil, menuPath, statusMenuInterface, name, parameters, nil)
    }

    private func menuContent() -> [MenuEntry] {
        guard isWindowStyle else { return entries() }
        return [.item(title: title, isDisabled: false, action: { [weak self] in self?.toggleWindow() })]
    }

    private func scheduleUpdate(generation: Int) {
        runOnIdle { [weak self] in
            guard let self, self.generation == generation else { return }
            self.updateMenu()
        }
    }

    private func runOnIdle(_ action: @escaping () -> Void) {
        let box = Unmanaged.passRetained(ClosureBox(action)).toOpaque()
        g_idle_add({ userData in
            Unmanaged<ClosureBox>.fromOpaque(userData!).takeRetainedValue().closure()
            return 0
        }, box)
    }

    private func property(_ name: String, of interface: String) -> OpaquePointer? {
        switch name {
        case "Category": g_variant_new_string("ApplicationStatus")
        case "Id", "Title": g_variant_new_string(title)
        case "Status": g_variant_new_string(interface == statusMenuInterface ? "normal" : "Active")
        case "IconName": g_variant_new_string("")
        case "IconPixmap":
            if let systemImage {
                gtkStatusPixmap(bytes: gtkStatusSymbolBytes(systemImage: systemImage), width: 64, height: 64)
            } else {
                gtkStatusPixmap(path: imagePath)
            }
        case "ItemIsMenu": g_variant_new_boolean(isWindowStyle ? 0 : 1)
        case "Menu": g_variant_new_object_path(menuPath)
        case "Version": g_variant_new_uint32(2)
        default: nil
        }
    }

    private func int32(_ parameters: OpaquePointer, at index: gsize) -> Int {
        let value = g_variant_get_child_value(parameters, index)
        defer { g_variant_unref(value) }
        return Int(g_variant_get_int32(value))
    }

    private func call(_ method: String, _ parameters: OpaquePointer, _ invocation: OpaquePointer) {
        var reply: OpaquePointer?
        switch method {
        case "GetLayout":
            let parent = int32(parameters, at: 0)
            reply = gtkStatusTuple([
                g_variant_new_uint32(menu.revision),
                menu.layout(at: menu.nodes[parent] == nil ? 0 : parent),
            ])
        case "GetGroupProperties":
            let requested = g_variant_get_child_value(parameters, 0)
            defer { g_variant_unref(requested) }
            var ids = (0..<g_variant_n_children(requested)).map { int32(requested!, at: $0) }
            if ids.isEmpty {
                ids = menu.nodes.keys.sorted()
            }
            reply = gtkStatusTuple([
                gtkStatusArray("(ia{sv})", ids.compactMap { id in
                    menu.nodes[id].map {
                        gtkStatusTuple([g_variant_new_int32(gint32(id)), gtkStatusProperties($0, isRoot: id == 0)])
                    }
                })
            ])
        case "AboutToShow":
            reply = gtkStatusTuple([g_variant_new_boolean(updateMenu() ? 1 : 0)])
        case "Event":
            let id = int32(parameters, at: 0)
            let event = g_variant_get_child_value(parameters, 1)
            defer { g_variant_unref(event) }
            if String(cString: g_variant_get_string(event, nil)) == "clicked", let action = menu.action(for: id) {
                runOnIdle(action)
            }
        case "Activate":
            if isWindowStyle {
                runOnIdle { [weak self] in self?.toggleWindow() }
            }
        default:
            break
        }
        g_dbus_method_invocation_return_value(invocation, reply)
    }
}

extension MenuBarExtra: GTKWindowRenderable {
    func gtkRender(app: OpaquePointer, opensAtLaunch: Bool) {
        // Registered for the menu style too, for the fallback window.
        let scene = window(scenePath: gtkScenePath)
        scene.gtkRender(app: app, opensAtLaunch: false)
        let environment = getCurrentEnvironment()
        GTK4StatusItem.install(
            app: app, title: title, imagePath: imagePath, systemImage: systemImage,
            isWindowStyle: isWindowStyle, windowID: scene.id
        ) {
            let previous = getCurrentEnvironment()
            setCurrentEnvironment(environment)
            defer { setCurrentEnvironment(previous) }
            return menuEntries(from: content)
        }
    }
}
