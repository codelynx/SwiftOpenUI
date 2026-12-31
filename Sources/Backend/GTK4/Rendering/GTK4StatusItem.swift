import CGTK
import CGTKBridge
import SwiftOpenUI
import Foundation
#if canImport(Observation)
import Observation
#endif


private let statusWatcherName = "org.kde.StatusNotifierWatcher"
private let statusItemInterface = "org.kde.StatusNotifierItem"
private let statusMenuInterface = "com.canonical.dbusmenu"

private let statusInterfacesXML = """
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
    <method name="Activate">
      <arg type="i" direction="in"/>
      <arg type="i" direction="in"/>
    </method>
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
    <signal name="LayoutUpdated">
      <arg type="u"/>
      <arg type="i"/>
    </signal>
  </interface>
</node>
"""

struct GTK4StatusMenuNode {
    var label: String?
    var isDisabled = false
    var isSubmenu = false
    var action: () -> Void = {}
    var children: [Int] = []
}

func gtkStatusMenuNodes(_ entries: [MenuEntry]) -> [GTK4StatusMenuNode] {
    var nodes = [GTK4StatusMenuNode(isSubmenu: true)]
    func append(_ entries: [MenuEntry], to parent: Int) {
        for entry in entries {
            let index = nodes.count
            nodes[parent].children.append(index)
            switch entry {
            case .item(let title, let isDisabled, let action):
                nodes.append(GTK4StatusMenuNode(label: title, isDisabled: isDisabled, action: action))
            case .divider:
                nodes.append(GTK4StatusMenuNode())
            case .submenu(let title, let isDisabled, let children):
                nodes.append(GTK4StatusMenuNode(label: title, isDisabled: isDisabled, isSubmenu: true))
                append(children, to: index)
            }
        }
    }
    append(entries, to: 0)
    return nodes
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
    var properties: [(String, OpaquePointer)] = []
    if let label = node.label {
        properties.append(("label", g_variant_new_string(label.replacingOccurrences(of: "_", with: "__"))))
        if node.isDisabled {
            properties.append(("enabled", g_variant_new_boolean(0)))
        }
    } else if !isRoot {
        properties.append(("type", g_variant_new_string("separator")))
    }
    if node.isSubmenu {
        properties.append(("children-display", g_variant_new_string("submenu")))
    }
    return gtkStatusArray("{sv}", properties.map { name, value in
        g_variant_new_dict_entry(g_variant_new_string(name), g_variant_new_variant(value))
    })
}

func gtkStatusLayout(_ nodes: [GTK4StatusMenuNode], at index: Int) -> OpaquePointer {
    let children: [OpaquePointer?] = nodes[index].children.map {
        g_variant_new_variant(gtkStatusLayout(nodes, at: $0))
    }
    return gtkStatusTuple([
        g_variant_new_int32(gint32(index)),
        gtkStatusProperties(nodes[index], isRoot: index == 0),
        gtkStatusArray("v", children),
    ])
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
    let byteType = g_variant_type_new("y")
    defer { g_variant_type_free(byteType) }
    let data = g_variant_new_fixed_array(byteType, bytes, gsize(bytes.count), 1)
    return gtkStatusArray("(iiay)", [
        gtkStatusTuple([g_variant_new_int32(gint32(width)), g_variant_new_int32(gint32(height)), data])
    ])
}

final class GTK4StatusItem {
    private static var items: [String: GTK4StatusItem] = [:]

    private let app: OpaquePointer
    private let title: String
    private let imagePath: String
    private let itemPath: String
    private let menuPath: String
    private let isWindowStyle: Bool
    private let windowID: String
    private let entries: () -> [MenuEntry]
    private var connection: OpaquePointer?
    private var nodes: [GTK4StatusMenuNode] = []
    private var revision: guint32 = 0
    private var generation = 0
    private var isHolding = false
    private var isAvailable = false

    static func install(
        app: OpaquePointer,
        title: String,
        imagePath: String,
        isWindowStyle: Bool,
        windowID: String,
        entries: @escaping () -> [MenuEntry]
    ) {
        // Keyed by the scene's window ID: two extras may share a title.
        guard items[windowID] == nil else { return }
        let item = GTK4StatusItem(
            app: app, title: title, imagePath: imagePath, index: items.count,
            isWindowStyle: isWindowStyle, windowID: windowID, entries: entries
        )
        items[windowID] = item
        item.start()
    }

    private init(
        app: OpaquePointer,
        title: String,
        imagePath: String,
        index: Int,
        isWindowStyle: Bool,
        windowID: String,
        entries: @escaping () -> [MenuEntry]
    ) {
        self.app = app
        self.title = title
        self.imagePath = imagePath
        self.itemPath = "/StatusNotifierItem/\(index)"
        self.menuPath = "/StatusNotifierMenu/\(index)"
        self.isWindowStyle = isWindowStyle
        self.windowID = windowID
        self.entries = entries
    }

    private func start() {
        setHolding(true)
        rebuild()
        guard let connection = g_bus_get_sync(GBusType(rawValue: 2), nil, nil) else {
            setAvailable(false)
            return
        }
        self.connection = connection
        register(connection, path: itemPath, interface: statusItemInterface)
        register(connection, path: menuPath, interface: statusMenuInterface)
        g_bus_watch_name_on_connection(
            connection, statusWatcherName, GBusNameWatcherFlags(rawValue: 0),
            { _, _, _, userData in
                Unmanaged<GTK4StatusItem>.fromOpaque(userData!).takeUnretainedValue().setAvailable(true)
            },
            { _, _, userData in
                Unmanaged<GTK4StatusItem>.fromOpaque(userData!).takeUnretainedValue().setAvailable(false)
            },
            Unmanaged.passUnretained(self).toOpaque(), nil
        )
    }

    private func register(_ connection: OpaquePointer, path: String, interface: String) {
        let node = g_dbus_node_info_new_for_xml(statusInterfacesXML, nil)!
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

    private func setAvailable(_ available: Bool) {
        isAvailable = available
        if available {
            g_dbus_connection_call(
                connection, statusWatcherName, "/StatusNotifierWatcher", statusWatcherName,
                "RegisterStatusNotifierItem", gtkStatusTuple([g_variant_new_string(itemPath)]),
                nil, GDBusCallFlags(rawValue: 0), -1, nil, nil, nil
            )
        }
        // With no watcher there is no icon, so every style falls back to a window.
        if !available {
            openWindow()
        }
        if let window = GTK4WindowRegistry.shared.liveWindow(id: windowID) {
            gtk_window_set_hide_on_close(window, available ? 1 : 0)
        }
        setHolding(available)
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
            gtk_window_set_hide_on_close(window, isAvailable ? 1 : 0)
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

    private func rebuild() {
        generation += 1
        revision += 1
        let current = generation
        #if canImport(Observation)
        if #available(macOS 14.0, iOS 17.0, *) {
            withObservationTracking {
                nodes = gtkStatusMenuNodes(menuContent())
            } onChange: { [weak self] in
                self?.scheduleUpdate(generation: current)
            }
            return
        }
        #endif
        nodes = gtkStatusMenuNodes(menuContent())
    }

    private func menuContent() -> [MenuEntry] {
        guard isWindowStyle else { return entries() }
        return [.item(title: title, isDisabled: false, action: { [weak self] in self?.openWindow() })]
    }

    private func scheduleUpdate(generation: Int) {
        runOnIdle { [weak self] in
            guard let self, self.generation == generation else { return }
            self.rebuild()
            g_dbus_connection_emit_signal(
                self.connection, nil, self.menuPath, statusMenuInterface, "LayoutUpdated",
                gtkStatusTuple([g_variant_new_uint32(self.revision), g_variant_new_int32(0)]), nil
            )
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
        case "IconPixmap": gtkStatusPixmap(path: imagePath)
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
                g_variant_new_uint32(revision),
                gtkStatusLayout(nodes, at: nodes.indices.contains(parent) ? parent : 0),
            ])
        case "GetGroupProperties":
            let requested = g_variant_get_child_value(parameters, 0)
            defer { g_variant_unref(requested) }
            var ids = (0..<g_variant_n_children(requested)).map { int32(requested!, at: $0) }
            if ids.isEmpty {
                ids = Array(nodes.indices)
            }
            reply = gtkStatusTuple([
                gtkStatusArray("(ia{sv})", ids.filter(nodes.indices.contains).map {
                    gtkStatusTuple([
                        g_variant_new_int32(gint32($0)),
                        gtkStatusProperties(nodes[$0], isRoot: $0 == 0),
                    ])
                })
            ])
        case "AboutToShow":
            rebuild()
            reply = gtkStatusTuple([g_variant_new_boolean(1)])
        case "Event":
            let id = int32(parameters, at: 0)
            let event = g_variant_get_child_value(parameters, 1)
            defer { g_variant_unref(event) }
            if String(cString: g_variant_get_string(event, nil)) == "clicked", nodes.indices.contains(id) {
                runOnIdle(nodes[id].action)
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
    func gtkRender(app: OpaquePointer) {
        // Registered for the menu style too, for the fallback window.
        let scene = window(scenePath: gtkScenePath)
        scene.gtkRender(app: app)
        let environment = getCurrentEnvironment()
        GTK4StatusItem.install(
            app: app, title: title, imagePath: imagePath, isWindowStyle: isWindowStyle,
            windowID: scene.id
        ) {
            let previous = getCurrentEnvironment()
            setCurrentEnvironment(environment)
            defer { setCurrentEnvironment(previous) }
            return menuEntries(from: content)
        }
    }
}
