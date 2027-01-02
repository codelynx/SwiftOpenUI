#pragma once

#include <gtk/gtk.h>
#include <fontconfig/fontconfig.h>

// --- FontConfig process-local font shims ---

/// Register a font file for the current process only via FontConfig.
/// Used by SwiftOpenUI to load bundled fonts (Material Symbols) without
/// installing them to the user's system font directory. Returns non-zero
/// on success, 0 on failure. The file is added to the current FontConfig
/// context and made visible to Pango; it disappears when the process
/// exits.
static inline int
gtk_swift_fc_app_font_add_file(const char *path) {
    return (int)FcConfigAppFontAddFile(
        FcConfigGetCurrent(), (const FcChar8 *)path);
}

// --- CSS provider shims ---

static inline void
gtk_swift_add_css_provider_to_display(GdkDisplay *display,
                                      GtkCssProvider *provider,
                                      guint priority) {
    gtk_style_context_add_provider_for_display(
        display, GTK_STYLE_PROVIDER(provider), priority);
}

static inline void
gtk_swift_remove_css_provider_from_display(GdkDisplay *display,
                                           GtkCssProvider *provider) {
    gtk_style_context_remove_provider_for_display(
        display, GTK_STYLE_PROVIDER(provider));
}

/// A provider for one widget, without its children. Deprecated in GTK 4.10,
/// but nothing else changes the style of one widget on its own.
static inline void
gtk_swift_add_css_provider_to_widget(GtkWidget *widget,
                                     GtkCssProvider *provider,
                                     guint priority) {
    G_GNUC_BEGIN_IGNORE_DEPRECATIONS
    gtk_style_context_add_provider(gtk_widget_get_style_context(widget),
                                   GTK_STYLE_PROVIDER(provider), priority);
    G_GNUC_END_IGNORE_DEPRECATIONS
}

/// Remove a CSS provider using gpointer (Swift-friendly).
static inline void
gtk_swift_remove_css_provider_gp(gpointer display, gpointer provider) {
    gtk_style_context_remove_provider_for_display(
        GDK_DISPLAY(display), GTK_STYLE_PROVIDER(provider));
}

// --- Label shims ---

static inline void
gtk_swift_label_set_xalign(GtkWidget *label, float xalign) {
    gtk_label_set_xalign(GTK_LABEL(label), xalign);
}

static inline void
gtk_swift_label_set_yalign(GtkWidget *label, float yalign) {
    gtk_label_set_yalign(GTK_LABEL(label), yalign);
}

static inline void
gtk_swift_label_set_text(GtkWidget *label, const char *text) {
    gtk_label_set_text(GTK_LABEL(label), text);
}

/// Set label text preserving use-markup and use-underline state.
static inline void
gtk_swift_label_set_label(GtkWidget *label, const char *text) {
    gtk_label_set_label(GTK_LABEL(label), text);
}

static inline gboolean
gtk_swift_label_get_use_markup(GtkWidget *label) {
    return gtk_label_get_use_markup(GTK_LABEL(label));
}

/// Make a label's text user-selectable. Guarded with GTK_IS_LABEL so it
/// is a safe no-op when the wrapped widget isn't a GtkLabel (e.g. a Text
/// whose modifiers rendered to a container).
static inline void
gtk_swift_label_set_selectable(GtkWidget *label, gboolean selectable) {
    if (GTK_IS_LABEL(label)) {
        gtk_label_set_selectable(GTK_LABEL(label), selectable);
    }
}

/// Set the accessible label (GTK_ACCESSIBLE_PROPERTY_LABEL) on a widget,
/// so screen readers announce this text instead of the widget's raw
/// contents. Wraps the variadic gtk_accessible_update_property, which
/// can't be called from Swift directly. Every GtkWidget is a
/// GtkAccessible in GTK4; the guard is defensive.
static inline void
gtk_swift_accessible_set_label(GtkWidget *widget, const char *label) {
    if (GTK_IS_ACCESSIBLE(widget)) {
        gtk_accessible_update_property(GTK_ACCESSIBLE(widget),
                                       GTK_ACCESSIBLE_PROPERTY_LABEL, label,
                                       -1);
    }
}

static inline gboolean
gtk_swift_accessible_mark_hidden(gpointer widget) {
    gtk_accessible_update_state(GTK_ACCESSIBLE(widget),
                                GTK_ACCESSIBLE_STATE_HIDDEN, TRUE,
                                -1);
    return G_SOURCE_REMOVE;
}

static inline void
gtk_swift_accessible_hide_later(GtkWidget *widget, gpointer data) {
    g_idle_add_full(G_PRIORITY_HIGH_IDLE, gtk_swift_accessible_mark_hidden,
                    g_object_ref(widget), g_object_unref);
}

static inline void
gtk_swift_accessible_hide(GtkWidget *widget) {
    gtk_swift_accessible_mark_hidden(widget);
    g_signal_connect(widget, "map", G_CALLBACK(gtk_swift_accessible_hide_later), NULL);
}

static inline gboolean
gtk_swift_accessible_is_hidden(GtkWidget *widget) {
    char *mismatch = gtk_test_accessible_check_state(GTK_ACCESSIBLE(widget),
                                                     GTK_ACCESSIBLE_STATE_HIDDEN, TRUE);
    gboolean hidden = mismatch == NULL;
    g_free(mismatch);
    return hidden;
}

/// Set the widget's accessible identifier, the ID UI-test tools find it by
/// (`.accessibilityIdentifier`). GTK has no public setter: the identifier
/// is the GtkBuildable ID, which only GtkBuilder assigns.
/// gtk_builder_expose_object assigns it to an existing object; the ID stays
/// on the object after the builder is freed, and a later call replaces it.
/// GTK 4.22+ reports it as the accessible ID (gtk_accessible_get_accessible_id,
/// AT-SPI AccessibleId); older GTK keeps it as the buildable ID only (GTK
/// Inspector shows it).
static inline void
gtk_swift_accessible_set_identifier(GtkWidget *widget, const char *identifier) {
    if (widget == NULL || identifier == NULL || identifier[0] == '\0') return;
    GtkBuilder *builder = gtk_builder_new();
    gtk_builder_expose_object(builder, identifier, G_OBJECT(widget));
    g_object_unref(builder);
}

/// The widget's identifier as set above (its GtkBuildable ID), or NULL.
/// Owned by the widget.
static inline const char *
gtk_swift_accessible_get_identifier(GtkWidget *widget) {
    if (widget == NULL || !GTK_IS_BUILDABLE(widget)) return NULL;
    return gtk_buildable_get_buildable_id(GTK_BUILDABLE(widget));
}

/// 1 when this GTK reports the identifier as the widget's accessible ID
/// (GTK 4.22+), and then copies it into `out` (NUL-terminated, truncated
/// to `size`); 0 on older GTK. For tests.
static inline int
gtk_swift_accessible_copy_accessible_id(GtkWidget *widget, char *out, int size) {
#if GTK_CHECK_VERSION(4, 22, 0)
    if (size > 0) out[0] = '\0';
    char *id = gtk_accessible_get_accessible_id(GTK_ACCESSIBLE(widget));
    if (id != NULL && size > 0) { g_strlcpy(out, id, (gsize)size); }
    g_free(id);
    return 1;
#else
    (void)widget; (void)out; (void)size;
    return 0;
#endif
}

// --- Widget type shims ---

static inline gboolean
gtk_swift_is_widget(GtkWidget *widget) {
    return widget != NULL && GTK_IS_WIDGET(widget);
}

static inline gboolean
gtk_swift_is_label(GtkWidget *widget) {
    return widget != NULL && GTK_IS_LABEL(widget);
}

static inline GType
gtk_swift_get_widget_type(GtkWidget *widget) {
    return G_OBJECT_TYPE(widget);
}

static inline void
gtk_swift_widget_measure(GtkWidget *widget,
                         GtkOrientation orientation,
                         int for_size,
                         int *minimum,
                         int *natural) {
    int min = 0;
    int nat = 0;
    gtk_widget_measure(widget, orientation, for_size, &min, &nat, NULL, NULL);
    if (minimum) *minimum = min;
    if (natural) *natural = nat;
}

static inline GtkWidget *
gtk_swift_fixed_new(void) {
    // GtkFixed clips its children by default; SwiftUI layout containers
    // do not (an .offset() or a stroke can draw past the frame). Clipping
    // is opted into explicitly by .clipped() / .clipShape() / ScrollView.
    GtkWidget *fixed = gtk_fixed_new();
    gtk_widget_set_overflow(fixed, GTK_OVERFLOW_VISIBLE);
    return fixed;
}

static inline void
gtk_swift_fixed_put(GtkWidget *fixed, GtkWidget *child, double x, double y) {
    gtk_fixed_put(GTK_FIXED(fixed), child, x, y);
}

static inline void
gtk_swift_fixed_move(GtkWidget *fixed, GtkWidget *child, double x, double y) {
    gtk_fixed_move(GTK_FIXED(fixed), child, x, y);
}

static inline void
gtk_swift_fixed_get_child_position(GtkWidget *fixed,
                                   GtkWidget *child,
                                   double *x,
                                   double *y) {
    double child_x = 0;
    double child_y = 0;
    gtk_fixed_get_child_position(GTK_FIXED(fixed), child, &child_x, &child_y);
    if (x) *x = child_x;
    if (y) *y = child_y;
}

static inline GtkWidget *
gtk_swift_scrolled_window_new(void) {
    return gtk_scrolled_window_new();
}

static inline void
gtk_swift_scrolled_window_configure_clip(GtkWidget *scrolled,
                                         int width,
                                         int height) {
    GtkScrolledWindow *window = GTK_SCROLLED_WINDOW(scrolled);
    gtk_scrolled_window_set_policy(window, GTK_POLICY_EXTERNAL, GTK_POLICY_EXTERNAL);
    gtk_scrolled_window_set_has_frame(window, FALSE);
    // Clear the maximums first: a minimum above the current maximum is
    // rejected when an existing clip grows.
    gtk_scrolled_window_set_max_content_width(window, -1);
    gtk_scrolled_window_set_max_content_height(window, -1);
    gtk_scrolled_window_set_min_content_width(window, width);
    gtk_scrolled_window_set_min_content_height(window, height);
    gtk_scrolled_window_set_max_content_width(window, width);
    gtk_scrolled_window_set_max_content_height(window, height);
    gtk_scrolled_window_set_propagate_natural_width(window, FALSE);
    gtk_scrolled_window_set_propagate_natural_height(window, FALSE);
}

static inline void
gtk_swift_scrolled_window_set_child(GtkWidget *scrolled, GtkWidget *child) {
    gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scrolled), child);
}

// A scrolled window that clips `child` to width x height. The child is put in
// an explicit viewport, which scrolls a focused descendant into view.
static inline GtkWidget *
gtk_swift_clip_window_new(GtkWidget *child, int width, int height) {
    GtkWidget *scrolled = gtk_scrolled_window_new();
    gtk_swift_scrolled_window_configure_clip(scrolled, width, height);
    GtkWidget *viewport = gtk_viewport_new(NULL, NULL);
    gtk_viewport_set_child(GTK_VIEWPORT(viewport), child);
    gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scrolled), viewport);
    return scrolled;
}

// Once the clip window's viewport has been laid out, scroll the window's
// focus widget into view if it is inside. A viewport scrolls to a newly
// focused child itself, but not to one that had focus before the viewport
// was laid out. Gives up after 60 frames without a size.
static gboolean
gtk_swift_clip_window_reveal_tick(GtkWidget *viewport, GdkFrameClock *clock, gpointer data) {
    (void)clock;
    guint *frames = data;
    if (gtk_widget_get_width(viewport) <= 0 || gtk_widget_get_height(viewport) <= 0) {
        return ++*frames < 60 ? G_SOURCE_CONTINUE : G_SOURCE_REMOVE;
    }
    GtkRoot *root = gtk_widget_get_root(viewport);
    GtkWidget *focus = root ? gtk_root_get_focus(root) : NULL;
    if (focus && gtk_widget_is_ancestor(focus, viewport)) {
        gtk_viewport_scroll_to(GTK_VIEWPORT(viewport), focus, NULL);
    }
    return G_SOURCE_REMOVE;
}

static inline void
gtk_swift_clip_window_reveal_focus(GtkWidget *scrolled) {
    GtkWidget *viewport = gtk_scrolled_window_get_child(GTK_SCROLLED_WINDOW(scrolled));
    if (viewport == NULL) return;
    gtk_widget_add_tick_callback(viewport, gtk_swift_clip_window_reveal_tick,
                                 g_new0(guint, 1), g_free);
}

// Take `child` out of its parent, whether a box or a viewport.
static inline void
gtk_swift_detach_child(GtkWidget *child) {
    GtkWidget *parent = gtk_widget_get_parent(child);
    if (parent == NULL) return;
    if (GTK_IS_VIEWPORT(parent)) {
        gtk_viewport_set_child(GTK_VIEWPORT(parent), NULL);
    } else if (GTK_IS_BOX(parent)) {
        gtk_box_remove(GTK_BOX(parent), child);
    } else {
        gtk_widget_unparent(child);
    }
}

// The focus widget of the window `widget` is in, or NULL.
static inline GtkWidget *
gtk_swift_root_focus(GtkWidget *widget) {
    GtkRoot *root = gtk_widget_get_root(widget);
    return root ? gtk_root_get_focus(root) : NULL;
}

// --- Focus shims ---

static inline gboolean
gtk_swift_grab_focus(GtkWidget *widget) {
    return gtk_widget_grab_focus(widget);
}

static inline void
gtk_swift_clear_focus(GtkWidget *widget) {
    GtkRoot *root = gtk_widget_get_root(widget);
    if (root) {
        gtk_root_set_focus(root, NULL);
    }
}

// --- Editable type check ---

static inline gboolean
gtk_swift_widget_is_editable(GtkWidget *widget) {
    return GTK_IS_EDITABLE(widget) ? TRUE : FALSE;
}

// --- Property setter shim (variadic g_object_set is not callable from Swift) ---

static inline void
g_object_set_double(gpointer object, const char *property, double value) {
    g_object_set(object, property, value, NULL);
}

// --- Gesture controller shim (GtkGesture → GtkEventController) ---

static inline void
gtk_swift_add_gesture(GtkWidget *widget, GtkGesture *gesture) {
    gtk_widget_add_controller(widget, GTK_EVENT_CONTROLLER(gesture));
}

// --- Scale (Slider) type check ---

static inline gboolean
gtk_swift_widget_is_scale(GtkWidget *widget) {
    return GTK_IS_RANGE(widget) ? TRUE : FALSE;
}

// --- Image pixel size ---

static inline void
gtk_swift_image_set_pixel_size(GtkWidget *image, int size) {
    gtk_image_set_pixel_size(GTK_IMAGE(image), size);
}

// --- GtkPasswordEntry ---

static inline void
gtk_swift_password_entry_set_show_peek_icon(GtkWidget *entry, gboolean show) {
    gtk_password_entry_set_show_peek_icon(GTK_PASSWORD_ENTRY(entry), show);
}

// --- GtkGrid shims ---

static inline void
gtk_swift_grid_attach(GtkWidget *grid, GtkWidget *child,
                      gint col, gint row, gint width, gint height) {
    gtk_grid_attach(GTK_GRID(grid), child, col, row, width, height);
}

static inline void
gtk_swift_grid_set_row_spacing(GtkWidget *grid, guint spacing) {
    gtk_grid_set_row_spacing(GTK_GRID(grid), spacing);
}

static inline void
gtk_swift_grid_set_column_spacing(GtkWidget *grid, guint spacing) {
    gtk_grid_set_column_spacing(GTK_GRID(grid), spacing);
}

static inline void
gtk_swift_grid_set_column_homogeneous(GtkWidget *grid, gboolean homogeneous) {
    gtk_grid_set_column_homogeneous(GTK_GRID(grid), homogeneous);
}

// --- GtkPicture shims ---

static inline GtkWidget *
gtk_swift_picture_new_for_filename(const char *filename) {
    return gtk_picture_new_for_filename(filename);
}

// Build a GtkPicture from an in-memory pixel buffer (for Image(decoded:)).
// Copies `pixels` into a GdkTexture (via GBytes), wraps it in a GtkPicture.
// The GDK_PAINTABLE cast and GdkMemoryFormat live here because Swift can't
// express the type-cast macros. `pixels` need not outlive this call.
static inline GtkWidget *
gtk_swift_picture_new_for_pixels(const unsigned char *pixels, gsize length,
                                 int width, int height, int stride,
                                 GdkMemoryFormat format) {
    GBytes *bytes = g_bytes_new(pixels, length);
    GdkTexture *texture = gdk_memory_texture_new(width, height, format, bytes, (gsize)stride);
    g_bytes_unref(bytes);
    GtkWidget *picture = gtk_picture_new_for_paintable(GDK_PAINTABLE(texture));
    g_object_unref(texture);  // GtkPicture holds its own ref
    return picture;
}

static inline void
gtk_swift_picture_set_content_fit(GtkWidget *picture, GtkContentFit fit) {
    gtk_picture_set_content_fit(GTK_PICTURE(picture), fit);
}

static inline void
gtk_swift_picture_set_can_shrink(GtkWidget *picture, gboolean can_shrink) {
    gtk_picture_set_can_shrink(GTK_PICTURE(picture), can_shrink);
}

// --- GtkExpander shims ---

static inline GtkWidget *
gtk_swift_expander_new(const char *label) {
    return gtk_expander_new(label);
}

static inline void
gtk_swift_expander_set_child(GtkWidget *expander, GtkWidget *child) {
    gtk_expander_set_child(GTK_EXPANDER(expander), child);
}

static inline void
gtk_swift_expander_set_expanded(GtkWidget *expander, gboolean expanded) {
    gtk_expander_set_expanded(GTK_EXPANDER(expander), expanded);
}

static inline gboolean
gtk_swift_expander_get_expanded(GtkWidget *expander) {
    return gtk_expander_get_expanded(GTK_EXPANDER(expander));
}

static inline void
gtk_swift_expander_set_label_widget(GtkWidget *expander, GtkWidget *label) {
    gtk_expander_set_label_widget(GTK_EXPANDER(expander), label);
}

// --- Label markup ---

static inline void
gtk_swift_label_set_markup(GtkWidget *label, const char *markup) {
    gtk_label_set_markup(GTK_LABEL(label), markup);
}

// --- GtkStack / GtkStackSwitcher shims ---

static inline void
gtk_swift_stack_set_transition_type(GtkWidget *stack, GtkStackTransitionType type) {
    gtk_stack_set_transition_type(GTK_STACK(stack), type);
}

static inline GtkWidget *
gtk_swift_stack_add_titled(GtkWidget *stack, GtkWidget *child,
                           const char *name, const char *title) {
    GtkStackPage *page = gtk_stack_add_titled(GTK_STACK(stack), child, name, title);
    (void)page;
    return child;
}

static inline void
gtk_swift_stack_set_visible_child_name(GtkWidget *stack, const char *name) {
    gtk_stack_set_visible_child_name(GTK_STACK(stack), name);
}

static inline void
gtk_swift_stack_switcher_set_stack(GtkWidget *switcher, GtkWidget *stack) {
    gtk_stack_switcher_set_stack(GTK_STACK_SWITCHER(switcher), GTK_STACK(stack));
}

// --- Picker shims ---

static inline void
gtk_swift_toggle_button_set_group(GtkWidget *button, GtkWidget *group_member) {
    gtk_toggle_button_set_group(GTK_TOGGLE_BUTTON(button),
                                group_member ? GTK_TOGGLE_BUTTON(group_member) : NULL);
}

static inline void
gtk_swift_toggle_button_set_active(GtkWidget *button, gboolean active) {
    gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(button), active);
}

static inline gboolean
gtk_swift_toggle_button_get_active(GtkWidget *button) {
    return gtk_toggle_button_get_active(GTK_TOGGLE_BUTTON(button));
}

// --- Calendar shims ---

static inline void
gtk_swift_calendar_get_ymd(GtkWidget *calendar, int *year, int *month, int *day) {
    GDateTime *dt = gtk_calendar_get_date(GTK_CALENDAR(calendar));
    *year = g_date_time_get_year(dt);
    *month = g_date_time_get_month(dt);
    *day = g_date_time_get_day_of_month(dt);
    g_date_time_unref(dt);
}

static inline void
gtk_swift_calendar_select_ymd(GtkWidget *calendar, int year, int month, int day) {
    GDateTime *dt = g_date_time_new_local(year, month, day, 0, 0, 0);
    if (dt) {
        gtk_calendar_select_day(GTK_CALENDAR(calendar), dt);
        g_date_time_unref(dt);
    }
}

// --- Search entry shims ---

static inline GtkWidget *
gtk_swift_search_entry_new(void) {
    return gtk_search_entry_new();
}

static inline void
gtk_swift_editable_set_text(GtkWidget *widget, const char *text) {
    gtk_editable_set_text(GTK_EDITABLE(widget), text);
}

static inline const char *
gtk_swift_editable_get_text(GtkWidget *widget) {
    return gtk_editable_get_text(GTK_EDITABLE(widget));
}

// --- GObject property setter (variadic g_object_set not callable from Swift) ---

static inline void
g_object_set_property_string(GtkWidget *widget, const char *property, const char *value) {
    g_object_set(G_OBJECT(widget), property, value, NULL);
}

// --- Menu / Action system shims ---

static inline gpointer
gtk_swift_menu_new(void) {
    return (gpointer)g_menu_new();
}

static inline void
gtk_swift_menu_append(gpointer menu, const char *label, const char *action) {
    g_menu_append(G_MENU(menu), label, action);
}

static inline void
gtk_swift_menu_append_section(gpointer menu, const char *label, gpointer section) {
    g_menu_append_section(G_MENU(menu), label, G_MENU_MODEL(section));
}

static inline void
gtk_swift_menu_append_submenu(gpointer menu, const char *label, gpointer submenu) {
    g_menu_append_submenu(G_MENU(menu), label, G_MENU_MODEL(submenu));
}

static inline void
gtk_swift_action_map_add_action(gpointer group, gpointer action) {
    g_action_map_add_action(G_ACTION_MAP(group), G_ACTION(action));
}

static inline void
gtk_swift_widget_insert_action_group(GtkWidget *widget, const char *prefix,
                                     gpointer group) {
    gtk_widget_insert_action_group(widget, prefix, G_ACTION_GROUP(group));
}

static inline GtkWidget *
gtk_swift_popover_menu_new_from_model(gpointer menu) {
    return gtk_popover_menu_new_from_model(G_MENU_MODEL(menu));
}

static inline void
gtk_swift_menu_button_set_popover(GtkWidget *button, GtkWidget *popover) {
    gtk_menu_button_set_popover(GTK_MENU_BUTTON(button), popover);
}

static inline void
gtk_swift_menu_button_set_label(GtkWidget *button, const char *label) {
    gtk_menu_button_set_label(GTK_MENU_BUTTON(button), label);
}

/// Set an arbitrary widget as the menu button's trigger (SwiftUI's
/// `Menu { } label: { <view> }`), instead of a string label.
static inline void
gtk_swift_menu_button_set_child(GtkWidget *button, GtkWidget *child) {
    gtk_menu_button_set_child(GTK_MENU_BUTTON(button), child);
}

/// Show/hide the menu button's frame (chrome). `false` →
/// `.menuStyle(.borderlessButton)`.
static inline void
gtk_swift_menu_button_set_has_frame(GtkWidget *button, gboolean has_frame) {
    gtk_menu_button_set_has_frame(GTK_MENU_BUTTON(button), has_frame);
}

// --- GtkListView / GtkListItem / GtkStringObject shims ---

static inline gpointer
gtk_swift_signal_list_item_factory_new(void) {
    return (gpointer)gtk_signal_list_item_factory_new();
}

static inline gpointer
gtk_swift_string_list_new(void) {
    return (gpointer)gtk_string_list_new(NULL);
}

static inline void
gtk_swift_string_list_append(gpointer list, const char *string) {
    gtk_string_list_append(GTK_STRING_LIST(list), string);
}

static inline gpointer
gtk_swift_no_selection_new(gpointer model) {
    return (gpointer)gtk_no_selection_new(G_LIST_MODEL(model));
}

static inline GtkWidget *
gtk_swift_list_view_new(gpointer model, gpointer factory) {
    return gtk_list_view_new(GTK_SELECTION_MODEL(model),
                             GTK_LIST_ITEM_FACTORY(factory));
}

static inline void
gtk_swift_list_item_set_child(gpointer list_item, GtkWidget *child) {
    gtk_list_item_set_child(GTK_LIST_ITEM(list_item), child);
}

static inline GtkWidget *
gtk_swift_list_item_get_child(gpointer list_item) {
    return gtk_list_item_get_child(GTK_LIST_ITEM(list_item));
}

static inline gpointer
gtk_swift_list_item_get_item(gpointer list_item) {
    return gtk_list_item_get_item(GTK_LIST_ITEM(list_item));
}

static inline const char *
gtk_swift_string_object_get_string(gpointer string_object) {
    return gtk_string_object_get_string(GTK_STRING_OBJECT(string_object));
}

// --- GtkTreeListModel / GtkTreeListRow / GtkTreeExpander shims ---
//
// These back a lazily-realized tree (used by `OutlineGroup`): only the
// rows currently scrolled into view — and only the children of rows the
// user has actually expanded — are ever realized as widgets.
//
// `create_func` uses GTK's `GtkTreeListModelCreateModelFunc` signature
// `GListModel *(*)(gpointer item, gpointer user_data)` and is passed
// through as that exact typed function pointer (no bit-cast). GtkTreeListModel
// calls it lazily — once per row, only when that row is first expanded —
// to obtain the child model (or NULL for a leaf). The returned model is
// consumed with transfer-full, and `gtk_tree_list_model_new` also takes
// ownership of `root_model` (transfer full).
//
// `user_data` / `user_destroy` are GTK's own notified-lifetime hooks for
// the create-func data: the Swift side retains a `LazyTreeContext` and
// passes a destroy notify that releases it when the tree model is
// finalized, so the model owns its callback data independently of the
// factory (no reliance on factory-vs-model teardown order).

static inline gpointer
gtk_swift_tree_list_model_new(gpointer root_model,
                              GtkTreeListModelCreateModelFunc create_func,
                              gpointer user_data,
                              GDestroyNotify user_destroy) {
    return (gpointer)gtk_tree_list_model_new(
        G_LIST_MODEL(root_model),
        FALSE, // passthrough: list items are GtkTreeListRow wrappers
        FALSE, // autoexpand: keep everything collapsed initially
        create_func,
        user_data,
        user_destroy);
}

// The underlying user item (a GtkStringObject in our usage) wrapped by a
// GtkTreeListRow. Returns a NEW reference (transfer-full per the GTK
// annotation) — the caller must g_object_unref it after use.
static inline gpointer
gtk_swift_tree_list_row_get_item(gpointer row) {
    return (gpointer)gtk_tree_list_row_get_item(GTK_TREE_LIST_ROW(row));
}

static inline GtkWidget *
gtk_swift_tree_expander_new(void) {
    return gtk_tree_expander_new();
}

static inline void
gtk_swift_tree_expander_set_list_row(GtkWidget *expander, gpointer row) {
    gtk_tree_expander_set_list_row(GTK_TREE_EXPANDER(expander),
                                   row ? GTK_TREE_LIST_ROW(row) : NULL);
}

static inline void
gtk_swift_tree_expander_set_child(GtkWidget *expander, GtkWidget *child) {
    gtk_tree_expander_set_child(GTK_TREE_EXPANDER(expander), child);
}

static inline GtkWidget *
gtk_swift_tree_expander_get_child(GtkWidget *expander) {
    return gtk_tree_expander_get_child(GTK_TREE_EXPANDER(expander));
}

// --- GtkGridView shims ---

static inline GtkWidget *
gtk_swift_grid_view_new(gpointer model, gpointer factory) {
    return gtk_grid_view_new(GTK_SELECTION_MODEL(model),
                             GTK_LIST_ITEM_FACTORY(factory));
}

static inline void
gtk_swift_grid_view_set_min_columns(GtkWidget *view, guint min_columns) {
    gtk_grid_view_set_min_columns(GTK_GRID_VIEW(view), min_columns);
}

static inline void
gtk_swift_grid_view_set_max_columns(GtkWidget *view, guint max_columns) {
    gtk_grid_view_set_max_columns(GTK_GRID_VIEW(view), max_columns);
}

// --- GtkOrientable ---

static inline void
gtk_swift_orientable_set_orientation(GtkWidget *widget, GtkOrientation orientation) {
    gtk_orientable_set_orientation(GTK_ORIENTABLE(widget), orientation);
}

// --- GtkCustomLayout (flexible HStack equal-division) ---
//
// A GtkLayoutManager driven by plain C callbacks — no GObject subclass.
// The measure/allocate/request-mode funcs receive the container widget
// (not user_data); per-stack config is stashed on the widget via
// g_object_set_data and read back Swift-side. The func pointers are
// passed as their real GtkCustom*Func types (no bit-cast).

static inline gpointer
gtk_swift_custom_layout_new(GtkCustomRequestModeFunc request_mode,
                            GtkCustomMeasureFunc measure,
                            GtkCustomAllocateFunc allocate) {
    return (gpointer)gtk_custom_layout_new(request_mode, measure, allocate);
}

static inline void
gtk_swift_widget_set_layout_manager(GtkWidget *widget, gpointer manager) {
    // Takes ownership (transfer full) of the manager.
    gtk_widget_set_layout_manager(widget, GTK_LAYOUT_MANAGER(manager));
}

// Allocate a child at (x, y) with the given size. In GTK4 a child's
// position comes from a transform, not a GtkAllocation rect; a fresh
// translate is built per call and consumed transfer-full by
// gtk_widget_allocate.
static inline void
gtk_swift_allocate_child(GtkWidget *child, int x, int y,
                         int width, int height, int baseline) {
    graphene_point_t p = GRAPHENE_POINT_INIT((float)x, (float)y);
    GskTransform *t = gsk_transform_translate(NULL, &p);
    gtk_widget_allocate(child, width, height, baseline, t);
}

// Measure a GtkListView or GtkGridView for a size. They claim to be of
// constant size, so gtk_widget_measure() measures them for -1, whatever the
// size: as high as with every text wrapped to its least width, for one.
static inline void
gtk_swift_list_measure(GtkWidget *list, GtkOrientation orientation, int for_size,
                       int *minimum, int *natural) {
    GtkWidgetClass *klass = GTK_WIDGET_GET_CLASS(list);
    int css_min = 0, css_nat = 0, bare_min = 0, bare_nat = 0;
    int baseline = -1, natural_baseline = -1;
    // This also has GTK take note that the list has been measured.
    gtk_widget_measure(list, orientation, -1, &css_min, &css_nat, NULL, NULL);
    klass->measure(list, orientation, -1, &bare_min, &bare_nat, &baseline, &natural_baseline);
    klass->measure(list, orientation, for_size, minimum, natural, &baseline, &natural_baseline);
    // Its padding and margins.
    *minimum += css_min - bare_min;
    *natural += css_nat - bare_nat;
}

// Tell an adjustment's listeners its value again.
static inline void
gtk_swift_adjustment_value_changed(GtkAdjustment *adjustment) {
    g_signal_emit_by_name(adjustment, "value-changed");
}

// Whether a handler of `instance` with this data is connected and not blocked.
static inline gboolean
gtk_swift_signal_is_heard(gpointer instance, gpointer data) {
    return g_signal_handler_find(instance, G_SIGNAL_MATCH_DATA | G_SIGNAL_MATCH_UNBLOCKED,
                                 0, 0, NULL, NULL, data) != 0;
}

// Allocate a child at a fractional (x, y), as GtkFixed does.
static inline void
gtk_swift_allocate_child_at(GtkWidget *child, double x, double y,
                            int width, int height) {
    graphene_point_t p = GRAPHENE_POINT_INIT((float)x, (float)y);
    GskTransform *t = gsk_transform_translate(NULL, &p);
    gtk_widget_allocate(child, width, height, -1, t);
}

// --- GtkPaned shims ---

static inline void
gtk_swift_paned_set_start_child(GtkWidget *paned, GtkWidget *child) {
    gtk_paned_set_start_child(GTK_PANED(paned), child);
}

static inline void
gtk_swift_paned_set_end_child(GtkWidget *paned, GtkWidget *child) {
    gtk_paned_set_end_child(GTK_PANED(paned), child);
}

static inline void
gtk_swift_paned_set_position(GtkWidget *paned, int position) {
    gtk_paned_set_position(GTK_PANED(paned), position);
}

static inline void
gtk_swift_paned_set_shrink_start_child(GtkWidget *paned, gboolean shrink) {
    gtk_paned_set_shrink_start_child(GTK_PANED(paned), shrink);
}

static inline void
gtk_swift_paned_set_shrink_end_child(GtkWidget *paned, gboolean shrink) {
    gtk_paned_set_shrink_end_child(GTK_PANED(paned), shrink);
}

static inline int
gtk_swift_paned_get_position(GtkWidget *paned) {
    return gtk_paned_get_position(GTK_PANED(paned));
}

// --- GtkDrawingArea shims ---

static inline void
gtk_swift_drawing_area_set_content_width(GtkWidget *area, int width) {
    gtk_drawing_area_set_content_width(GTK_DRAWING_AREA(area), width);
}

static inline void
gtk_swift_drawing_area_set_content_height(GtkWidget *area, int height) {
    gtk_drawing_area_set_content_height(GTK_DRAWING_AREA(area), height);
}

typedef void (*GtkSwiftDrawFunc)(GtkWidget *widget, cairo_t *cr,
                                  int width, int height, gpointer user_data);

static inline void
gtk_swift_drawing_area_set_draw_func(GtkWidget *area,
                                      GtkSwiftDrawFunc func,
                                      gpointer user_data,
                                      GDestroyNotify destroy) {
    gtk_drawing_area_set_draw_func(
        GTK_DRAWING_AREA(area),
        (GtkDrawingAreaDrawFunc)func,
        user_data,
        destroy);
}

static inline void
gtk_swift_widget_queue_draw(GtkWidget *widget) {
    gtk_widget_queue_draw(widget);
}

// --- Cairo drawing shims ---

static inline void
gtk_swift_cairo_set_source_rgb(cairo_t *cr, double r, double g, double b) {
    cairo_set_source_rgb(cr, r, g, b);
}

static inline void
gtk_swift_cairo_set_source_rgba(cairo_t *cr, double r, double g, double b, double a) {
    cairo_set_source_rgba(cr, r, g, b, a);
}

static inline void
gtk_swift_cairo_set_line_width(cairo_t *cr, double width) {
    cairo_set_line_width(cr, width);
}

static inline void
gtk_swift_cairo_set_line_cap(cairo_t *cr, cairo_line_cap_t cap) {
    cairo_set_line_cap(cr, cap);
}

static inline void
gtk_swift_cairo_set_line_join(cairo_t *cr, cairo_line_join_t join) {
    cairo_set_line_join(cr, join);
}

static inline void
gtk_swift_cairo_move_to(cairo_t *cr, double x, double y) {
    cairo_move_to(cr, x, y);
}

static inline void
gtk_swift_cairo_line_to(cairo_t *cr, double x, double y) {
    cairo_line_to(cr, x, y);
}

static inline void
gtk_swift_cairo_rectangle(cairo_t *cr, double x, double y, double w, double h) {
    cairo_rectangle(cr, x, y, w, h);
}

static inline void
gtk_swift_cairo_arc(cairo_t *cr, double xc, double yc, double radius,
                     double angle1, double angle2) {
    cairo_arc(cr, xc, yc, radius, angle1, angle2);
}

static inline void
gtk_swift_cairo_stroke(cairo_t *cr) {
    cairo_stroke(cr);
}

/// Set the dash pattern on a Cairo context. Pass n=0 and NULL to clear
/// (solid stroke). `dashes` is an alternating array of on/off lengths.
/// `offset` is the starting position into the pattern.
static inline void
gtk_swift_cairo_set_dash(cairo_t *cr, const double *dashes, int n, double offset) {
    cairo_set_dash(cr, dashes, n, offset);
}

static inline void
gtk_swift_cairo_fill(cairo_t *cr) {
    cairo_fill(cr);
}

static inline void
gtk_swift_cairo_paint(cairo_t *cr) {
    cairo_paint(cr);
}

static inline void
gtk_swift_cairo_save(cairo_t *cr) {
    cairo_save(cr);
}

static inline void
gtk_swift_cairo_restore(cairo_t *cr) {
    cairo_restore(cr);
}

static inline void
gtk_swift_cairo_scale(cairo_t *cr, double sx, double sy) {
    cairo_scale(cr, sx, sy);
}

static inline void
gtk_swift_cairo_curve_to(cairo_t *cr, double x1, double y1,
                          double x2, double y2, double x3, double y3) {
    cairo_curve_to(cr, x1, y1, x2, y2, x3, y3);
}

static inline void
gtk_swift_cairo_close_path(cairo_t *cr) {
    cairo_close_path(cr);
}

static inline void
gtk_swift_cairo_arc_negative(cairo_t *cr, double xc, double yc, double radius,
                              double angle1, double angle2) {
    cairo_arc_negative(cr, xc, yc, radius, angle1, angle2);
}

static inline void
gtk_swift_cairo_new_path(cairo_t *cr) {
    cairo_new_path(cr);
}

static inline void
gtk_swift_cairo_set_source_surface(cairo_t *cr, cairo_surface_t *surface,
                                    double x, double y) {
    cairo_set_source_surface(cr, surface, x, y);
}

// --- Window titlebar helpers ---

/// Set or clear the window titlebar. Pass NULL to remove a custom titlebar.
static inline void
gtk_swift_set_root_window_titlebar(GtkWidget *widget, GtkWidget *titlebar) {
    GtkRoot *root = gtk_widget_get_root(widget);
    if (root && GTK_IS_WINDOW(root)) {
        gtk_window_set_titlebar(GTK_WINDOW(root), titlebar);
    }
}

// --- GtkSwitch shims ---

static inline GtkWidget *
gtk_swift_switch_new(void) {
    return gtk_switch_new();
}

static inline void
gtk_swift_switch_set_active(GtkWidget *sw, gboolean active) {
    gtk_switch_set_active(GTK_SWITCH(sw), active);
}

static inline gboolean
gtk_swift_switch_get_active(GtkWidget *sw) {
    return gtk_switch_get_active(GTK_SWITCH(sw));
}

// --- GtkGestureSingle shim ---

static inline void
gtk_swift_gesture_single_set_button(GtkGesture *gesture, guint button) {
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(gesture), button);
}

// --- GtkPopover shims ---

static inline void
gtk_swift_popover_set_pointing_to(GtkWidget *popover, int x, int y, int w, int h) {
    GdkRectangle rect = { x, y, w, h };
    gtk_popover_set_pointing_to(GTK_POPOVER(popover), &rect);
}

static inline void
gtk_swift_popover_popup(GtkWidget *popover) {
    gtk_popover_popup(GTK_POPOVER(popover));
}

// The layout of a popover's content: its one child fills it, as in
// GtkBinLayout, but its minimum size is never more than the size it has. GTK
// closes a popover whose content's minimum outgrows it, before giving it the
// new size; this way it gets its natural size instead, which has to be asked
// for once the layout at the old size is done.
static inline GtkSizeRequestMode
gtk_swift_popover_content_mode(GtkWidget *widget) {
    GtkWidget *child = gtk_widget_get_first_child(widget);
    return child ? gtk_widget_get_request_mode(child) : GTK_SIZE_REQUEST_CONSTANT_SIZE;
}

static inline void
gtk_swift_popover_content_measure(GtkWidget *widget, GtkOrientation orientation, int for_size,
                                  int *minimum, int *natural,
                                  int *minimum_baseline, int *natural_baseline) {
    GtkWidget *child = gtk_widget_get_first_child(widget);
    *minimum = *natural = 0;
    *minimum_baseline = *natural_baseline = -1;
    if (!child || !gtk_widget_should_layout(child)) return;
    if (for_size >= 0) {
        int across = 0;
        gtk_widget_measure(child, orientation == GTK_ORIENTATION_VERTICAL
                               ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL,
                           -1, &across, NULL, NULL, NULL);
        for_size = MAX(for_size, across);
    }
    gtk_widget_measure(child, orientation, for_size, minimum, natural, NULL, NULL);
    int current = orientation == GTK_ORIENTATION_VERTICAL
        ? gtk_widget_get_height(widget) : gtk_widget_get_width(widget);
    if (current > 0) *minimum = MIN(*minimum, current);
}

static inline gboolean
gtk_swift_popover_content_resize(gpointer data) {
    GtkWidget *widget = GTK_WIDGET(data);
    GtkWidget *popover = gtk_widget_get_ancestor(widget, GTK_TYPE_POPOVER);
    if (popover && gtk_widget_get_mapped(popover)) {
        gtk_widget_queue_resize(widget);
        gtk_popover_present(GTK_POPOVER(popover));
    } else {
        // Being moved to a rebuilt view's widget: ask when it's shown there.
        g_object_set_data(G_OBJECT(widget), "swift-natural-width", NULL);
    }
    return G_SOURCE_REMOVE;
}

static inline void
gtk_swift_popover_content_allocate(GtkWidget *widget, int width, int height, int baseline) {
    GtkWidget *child = gtk_widget_get_first_child(widget);
    if (!child || !gtk_widget_should_layout(child)) return;
    int min_width = 0, min_height = 0;
    gtk_widget_measure(child, GTK_ORIENTATION_HORIZONTAL, -1, &min_width, NULL, NULL, NULL);
    width = MAX(width, min_width);
    gtk_widget_measure(child, GTK_ORIENTATION_VERTICAL, width, &min_height, NULL, NULL, NULL);
    gtk_widget_allocate(child, width, MAX(height, min_height), baseline, NULL);

    // Once for each natural size: the screen may not have room for it.
    int natural_width = 0, natural_height = 0;
    gtk_widget_measure(child, GTK_ORIENTATION_HORIZONTAL, -1, NULL, &natural_width, NULL, NULL);
    gtk_widget_measure(child, GTK_ORIENTATION_VERTICAL, natural_width, NULL, &natural_height, NULL, NULL);
    GObject *object = G_OBJECT(widget);
    if (natural_width == GPOINTER_TO_INT(g_object_get_data(object, "swift-natural-width")) &&
        natural_height == GPOINTER_TO_INT(g_object_get_data(object, "swift-natural-height"))) return;
    g_object_set_data(object, "swift-natural-width", GINT_TO_POINTER(natural_width));
    g_object_set_data(object, "swift-natural-height", GINT_TO_POINTER(natural_height));
    if (natural_width != width || natural_height != height) {
        g_idle_add_full(G_PRIORITY_DEFAULT, gtk_swift_popover_content_resize,
                        g_object_ref(widget), g_object_unref);
    }
}

static inline GtkLayoutManager *
gtk_swift_popover_content_layout_new(void) {
    return gtk_custom_layout_new(gtk_swift_popover_content_mode,
                                 gtk_swift_popover_content_measure,
                                 gtk_swift_popover_content_allocate);
}

static inline void
gtk_swift_popover_set_child(GtkWidget *popover, GtkWidget *child) {
    gtk_popover_set_child(GTK_POPOVER(popover), child);
}

static inline void
gtk_swift_popover_popdown(GtkWidget *popover) {
    // GTK_IS_POPOVER guards against a stale pointer (e.g. a menu-item tap
    // that triggers a synchronous rebuild freeing the popover before the
    // deferred popdown handler runs).
    if (GTK_IS_POPOVER(popover)) {
        gtk_popover_popdown(GTK_POPOVER(popover));
    }
}

// --- GtkWindow shims ---

static inline void
gtk_swift_window_set_modal(GtkWidget *window, gboolean modal) {
    gtk_window_set_modal(GTK_WINDOW(window), modal);
}

static inline void
gtk_swift_window_set_transient_for(GtkWidget *window, GtkWidget *parent) {
    gtk_window_set_transient_for(GTK_WINDOW(window), GTK_WINDOW(parent));
}

static inline void
gtk_swift_window_set_child(GtkWidget *window, GtkWidget *child) {
    gtk_window_set_child(GTK_WINDOW(window), child);
}

static inline void
gtk_swift_window_fullscreen(GtkWidget *window) {
    gtk_window_fullscreen(GTK_WINDOW(window));
}

static inline void
gtk_swift_window_destroy(GtkWidget *window) {
    gtk_window_destroy(GTK_WINDOW(window));
}

// --- Pango attribute shims for GtkLabel ---

static inline void
gtk_swift_label_set_underline(GtkWidget *label, gboolean underline) {
    PangoAttrList *attrs = gtk_label_get_attributes(GTK_LABEL(label));
    PangoAttrList *newAttrs = attrs ? pango_attr_list_copy(attrs) : pango_attr_list_new();
    pango_attr_list_change(newAttrs,
        pango_attr_underline_new(underline ? PANGO_UNDERLINE_SINGLE : PANGO_UNDERLINE_NONE));
    gtk_label_set_attributes(GTK_LABEL(label), newAttrs);
    pango_attr_list_unref(newAttrs);
}

static inline void
gtk_swift_label_set_strikethrough(GtkWidget *label, gboolean strikethrough) {
    PangoAttrList *attrs = gtk_label_get_attributes(GTK_LABEL(label));
    PangoAttrList *newAttrs = attrs ? pango_attr_list_copy(attrs) : pango_attr_list_new();
    pango_attr_list_change(newAttrs, pango_attr_strikethrough_new(strikethrough));
    gtk_label_set_attributes(GTK_LABEL(label), newAttrs);
    pango_attr_list_unref(newAttrs);
}

/// Set a label's text size in device units (px), over the size its CSS
/// gives it. Keeps the label's other attributes.
static inline void
gtk_swift_label_set_absolute_size(GtkWidget *label, double px) {
    PangoAttrList *attrs = gtk_label_get_attributes(GTK_LABEL(label));
    PangoAttrList *newAttrs = attrs ? pango_attr_list_copy(attrs) : pango_attr_list_new();
    pango_attr_list_change(newAttrs,
        pango_attr_size_new_absolute((int)(px * PANGO_SCALE + 0.5)));
    gtk_label_set_attributes(GTK_LABEL(label), newAttrs);
    pango_attr_list_unref(newAttrs);
}

// --- GtkAlertDialog shims (GTK 4.10+) ---

static inline gpointer
gtk_swift_alert_dialog_new(const char *message) {
    return (gpointer)gtk_alert_dialog_new("%s", message);
}

static inline void
gtk_swift_alert_dialog_set_detail(gpointer dialog, const char *detail) {
    gtk_alert_dialog_set_detail(GTK_ALERT_DIALOG(dialog), detail);
}

static inline void
gtk_swift_alert_dialog_set_buttons(gpointer dialog,
                                    const char * const *labels) {
    gtk_alert_dialog_set_buttons(GTK_ALERT_DIALOG(dialog), labels);
}

static inline void
gtk_swift_alert_dialog_set_cancel_button(gpointer dialog, int button) {
    gtk_alert_dialog_set_cancel_button(GTK_ALERT_DIALOG(dialog), button);
}

static inline void
gtk_swift_alert_dialog_set_default_button(gpointer dialog, int button) {
    gtk_alert_dialog_set_default_button(GTK_ALERT_DIALOG(dialog), button);
}

static inline void
gtk_swift_alert_dialog_choose(gpointer dialog,
                               GtkWindow *parent,
                               GCancellable *cancellable,
                               GAsyncReadyCallback callback,
                               gpointer user_data) {
    gtk_alert_dialog_choose(GTK_ALERT_DIALOG(dialog), parent,
                            cancellable, callback, user_data);
}

static inline int
gtk_swift_alert_dialog_choose_finish(gpointer dialog,
                                      GAsyncResult *result,
                                      GError **error) {
    return gtk_alert_dialog_choose_finish(GTK_ALERT_DIALOG(dialog),
                                          result, error);
}

// --- GtkFileDialog shims (GTK 4.10+) ---

static inline gpointer
gtk_swift_file_dialog_new(void) {
    return (gpointer)gtk_file_dialog_new();
}

static inline void
gtk_swift_file_dialog_set_title(gpointer dialog, const char *title) {
    gtk_file_dialog_set_title(GTK_FILE_DIALOG(dialog), title);
}

static inline void
gtk_swift_file_dialog_set_initial_name(gpointer dialog, const char *name) {
    gtk_file_dialog_set_initial_name(GTK_FILE_DIALOG(dialog), name);
}

static inline void
gtk_swift_file_dialog_set_initial_folder(gpointer dialog, gpointer folder) {
    gtk_file_dialog_set_initial_folder(GTK_FILE_DIALOG(dialog), G_FILE(folder));
}

static inline void
gtk_swift_file_dialog_set_filters(gpointer dialog, gpointer filters) {
    gtk_file_dialog_set_filters(GTK_FILE_DIALOG(dialog), G_LIST_MODEL(filters));
}

static inline void
gtk_swift_file_dialog_select_folder(gpointer dialog,
                                     GtkWindow *parent,
                                     GCancellable *cancellable,
                                     GAsyncReadyCallback callback,
                                     gpointer user_data) {
    gtk_file_dialog_select_folder(GTK_FILE_DIALOG(dialog), parent,
                                  cancellable, callback, user_data);
}

static inline gpointer
gtk_swift_file_dialog_select_folder_finish(gpointer dialog,
                                            GAsyncResult *result,
                                            GError **error) {
    return (gpointer)gtk_file_dialog_select_folder_finish(
        GTK_FILE_DIALOG(dialog), result, error);
}

static inline void
gtk_swift_file_dialog_open(gpointer dialog,
                            GtkWindow *parent,
                            GCancellable *cancellable,
                            GAsyncReadyCallback callback,
                            gpointer user_data) {
    gtk_file_dialog_open(GTK_FILE_DIALOG(dialog), parent,
                         cancellable, callback, user_data);
}

static inline gpointer
gtk_swift_file_dialog_open_finish(gpointer dialog,
                                   GAsyncResult *result,
                                   GError **error) {
    return (gpointer)gtk_file_dialog_open_finish(
        GTK_FILE_DIALOG(dialog), result, error);
}

static inline void
gtk_swift_file_dialog_save(gpointer dialog,
                            GtkWindow *parent,
                            GCancellable *cancellable,
                            GAsyncReadyCallback callback,
                            gpointer user_data) {
    gtk_file_dialog_save(GTK_FILE_DIALOG(dialog), parent,
                         cancellable, callback, user_data);
}

static inline gpointer
gtk_swift_file_dialog_save_finish(gpointer dialog,
                                   GAsyncResult *result,
                                   GError **error) {
    return (gpointer)gtk_file_dialog_save_finish(
        GTK_FILE_DIALOG(dialog), result, error);
}

// Return 1 if `error` is a user cancel/dismiss
// (GTK_DIALOG_ERROR_DISMISSED or G_IO_ERROR_CANCELLED), 0 otherwise; a NULL
// error returns 0. Lets Swift tell a cancel apart from a genuine failure,
// since gtk_file_dialog_*_finish signals both by returning NULL.
static inline int
gtk_swift_file_dialog_error_is_cancel(GError *error) {
    if (error == NULL) return 0;
    if (error->domain == gtk_dialog_error_quark() &&
        error->code == GTK_DIALOG_ERROR_DISMISSED) return 1;
    if (error->domain == g_io_error_quark() &&
        error->code == G_IO_ERROR_CANCELLED) return 1;
    return 0;
}

// Emit `msg` on GTK's warning log domain (g_warning is a variadic macro and
// isn't callable from Swift).
static inline void
gtk_swift_file_dialog_log_warning(const char *msg) {
    g_warning("%s", msg);
}

// --- GtkFileFilter shims ---

static inline gpointer
gtk_swift_file_filter_new(void) {
    return (gpointer)gtk_file_filter_new();
}

static inline void
gtk_swift_file_filter_set_name(gpointer filter, const char *name) {
    gtk_file_filter_set_name(GTK_FILE_FILTER(filter), name);
}

static inline void
gtk_swift_file_filter_add_suffix(gpointer filter, const char *suffix) {
    gtk_file_filter_add_suffix(GTK_FILE_FILTER(filter), suffix);
}

// --- GListStore shims (for file filter lists) ---

static inline gpointer
gtk_swift_list_store_new_for_file_filters(void) {
    return (gpointer)g_list_store_new(GTK_TYPE_FILE_FILTER);
}

static inline void
gtk_swift_list_store_append_object(gpointer store, gpointer object) {
    g_list_store_append(G_LIST_STORE(store), object);
}

// --- GFile shims ---

static inline const char *
gtk_swift_gfile_get_path(gpointer file) {
    return g_file_get_path(G_FILE(file));
}

static inline char *
gtk_swift_gfile_get_uri(gpointer file) {
    return g_file_get_uri(G_FILE(file));
}

static inline gpointer
gtk_swift_gfile_new_for_path(const char *path) {
    return (gpointer)g_file_new_for_path(path);
}

// --- Window activation shim ---

static inline gboolean
gtk_swift_window_is_active(GtkWidget *window) {
    return gtk_window_is_active(GTK_WINDOW(window));
}

// --- Menu bar shims ---

static inline GtkWidget *
gtk_swift_popover_menu_bar_new_from_model(gpointer menu_model) {
    return gtk_popover_menu_bar_new_from_model(G_MENU_MODEL(menu_model));
}

static inline void
gtk_swift_action_set_enabled(gpointer action, gboolean enabled) {
    g_simple_action_set_enabled(G_SIMPLE_ACTION(action), enabled);
}

// --- Drop target shims ---

/// Create a GtkDropTarget for file list drops.
/// GDK_TYPE_FILE_LIST is a boxed type that wraps a GSList of GFile*.
static inline GtkDropTarget *
gtk_swift_drop_target_new_for_file_list(void) {
    return gtk_drop_target_new(GDK_TYPE_FILE_LIST, GDK_ACTION_COPY);
}

/// Get the GValue from a GtkDropTarget drop signal's GdkDrop.
/// The value is valid only during the "drop" signal handler.
static inline const GValue *
gtk_swift_drop_target_get_value(GtkDropTarget *target) {
    return gtk_drop_target_get_value(target);
}

/// Extract the GSList of GFile* from a GdkFileList boxed value.
static inline GSList *
gtk_swift_file_list_get_gslist(const GValue *value) {
    GdkFileList *file_list = (GdkFileList *)g_value_get_boxed(value);
    if (!file_list) return NULL;
    return gdk_file_list_get_files(file_list);
}

/// Get the number of items in a GSList.
static inline guint
gtk_swift_gslist_length(GSList *list) {
    return g_slist_length(list);
}

/// Get the nth data pointer from a GSList (for iteration).
static inline gpointer
gtk_swift_gslist_nth_data(GSList *list, guint n) {
    return g_slist_nth_data(list, n);
}

/// Get the widget attached to a GtkEventController (or subclass like
/// GtkDropTarget). Returns NULL if not attached. Used by the drop-target
/// Swift wrapper to ref the controlled widget for the duration of a drop
/// dispatch so SwiftOpenUI's @State-triggered view rebuild can't destroy
/// the widget before GTK's post-drop state-flag cleanup runs on it.
static inline GtkWidget *
gtk_swift_event_controller_get_widget(gpointer controller) {
    return gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(controller));
}

/// Return the currently active GtkWindow for the default GApplication, or
/// NULL if there is no default application or no active window. Used to
/// supply a parent window to GtkFileDialog / GtkAlertDialog — without a
/// parent, GTK's internal dialog widgets (sidebar GtkListBox, trash
/// monitor icon, etc.) aren't properly rooted and emit Gtk-CRITICAL
/// assertions during dialog realization on GTK 4.14.
static inline GtkWindow *
gtk_swift_get_active_window(void) {
    GApplication *app = g_application_get_default();
    if (!app || !GTK_IS_APPLICATION(app)) return NULL;
    return gtk_application_get_active_window(GTK_APPLICATION(app));
}

// A widget's own layout, for one that has a layout manager on top of it.
static inline GtkSizeRequestMode
gtk_swift_class_request_mode(GtkWidget *widget) {
    return GTK_WIDGET_GET_CLASS(widget)->get_request_mode(widget);
}

static inline void
gtk_swift_class_measure(GtkWidget *widget, GtkOrientation orientation, int for_size,
                        int *minimum, int *natural, int *minimum_baseline, int *natural_baseline) {
    GTK_WIDGET_GET_CLASS(widget)->measure(widget, orientation, for_size, minimum, natural,
                                          minimum_baseline, natural_baseline);
}

static inline void
gtk_swift_class_allocate(GtkWidget *widget, int width, int height, int baseline) {
    GTK_WIDGET_GET_CLASS(widget)->size_allocate(widget, width, height, baseline);
}

/// Return the process default GApplication cast to GtkApplication, or NULL if
/// there is no default application or it is not a GtkApplication. Used to
/// parent an imperatively-opened standalone window (via
/// GTK4Backend.openStandaloneWindow) to the GtkApplication started by
/// GTK4Backend.run(_:), so a window can be opened at runtime from outside the
/// App/Scene tree.
static inline GtkApplication *
gtk_swift_get_default_gtk_application(void) {
    GApplication *app = g_application_get_default();
    if (!app || !GTK_IS_APPLICATION(app)) return NULL;
    return GTK_APPLICATION(app);
}

// --- A box that clips to a path ---

/// Makes the path for a size the current path of `cr`.
typedef void (*GtkSwiftPathFunc)(cairo_t *cr, int width, int height, gpointer data);

#if GTK_CHECK_VERSION(4, 14, 0)

typedef struct {
    GtkSwiftPathFunc func;
    gpointer data;
    GDestroyNotify destroy;
    /// Lays the box out as any other one.
    GtkLayoutManager *layout;
    /// For the box's size. NULL if there is nothing in it.
    GskPath *path;
    /// A corner radius around it clips to the box too.
    gboolean stays_inside;
} GtkSwiftClip;

static inline void
gtk_swift_clip_free(gpointer data) {
    GtkSwiftClip *clip = data;
    clip->destroy(clip->data);
    g_object_unref(clip->layout);
    if (clip->path) gsk_path_unref(clip->path);
    g_free(clip);
}

static inline GtkSwiftClip *
gtk_swift_clip_of(GtkWidget *widget) {
    return g_object_get_data(G_OBJECT(widget), "swift-clip");
}

static inline GtkSizeRequestMode
gtk_swift_clip_mode(GtkWidget *widget) {
    GtkWidget *child = gtk_widget_get_first_child(widget);
    return child ? gtk_widget_get_request_mode(child) : GTK_SIZE_REQUEST_CONSTANT_SIZE;
}

static inline void
gtk_swift_clip_measure(GtkWidget *widget, GtkOrientation orientation, int for_size,
                       int *minimum, int *natural, int *minimum_baseline, int *natural_baseline) {
    gtk_layout_manager_measure(gtk_swift_clip_of(widget)->layout, widget, orientation, for_size,
                               minimum, natural, minimum_baseline, natural_baseline);
}

static inline void
gtk_swift_clip_allocate(GtkWidget *widget, int width, int height, int baseline) {
    GtkSwiftClip *clip = gtk_swift_clip_of(widget);
    gtk_layout_manager_allocate(clip->layout, widget, width, height, baseline);

    g_clear_pointer(&clip->path, gsk_path_unref);
    cairo_surface_t *surface = cairo_image_surface_create(CAIRO_FORMAT_A8, 1, 1);
    cairo_t *cr = cairo_create(surface);
    clip->func(cr, width, height, clip->data);
    // Of the area that a fill covers: none for a line.
    double x1, y1, x2, y2;
    cairo_fill_extents(cr, &x1, &y1, &x2, &y2);
    if (x2 > x1 && y2 > y1) {
        cairo_path_t *path = cairo_copy_path(cr);
        GskPathBuilder *builder = gsk_path_builder_new();
        gsk_path_builder_add_cairo_path(builder, path);
        clip->path = gsk_path_builder_free_to_path(builder);
        cairo_path_destroy(path);
    }
    cairo_destroy(cr);
    cairo_surface_destroy(surface);

    // What is clipped away outside the box takes no clicks if the box clips
    // too. GTK has no way to ask a widget whether its children do. An arc of
    // Cairo's can be a little outside its circle.
    gboolean is_inside = clip->stays_inside ||
        (x1 > -0.5 && y1 > -0.5 && x2 < width + 0.5 && y2 < height + 0.5);
    gtk_widget_set_overflow(widget, is_inside ? GTK_OVERFLOW_HIDDEN : GTK_OVERFLOW_VISIBLE);
    gtk_widget_queue_draw(widget);
}

static inline void
gtk_swift_clip_snapshot(GtkWidget *widget, GtkSnapshot *snapshot) {
    GskPath *path = gtk_swift_clip_of(widget)->path;
    if (!path) return;
    gtk_snapshot_push_fill(snapshot, path, GSK_FILL_RULE_WINDING);
    // Of a single color, GTK's Cairo renderer fills the whole path, also
    // where the color isn't. So there is always something else.
    GdkRGBA none = { 0, 0, 0, 0 };
    graphene_rect_t point = GRAPHENE_RECT_INIT(0, 0, 1, 1);
    gtk_snapshot_append_color(snapshot, &none, &point);
    for (GtkWidget *child = gtk_widget_get_first_child(widget); child; child = gtk_widget_get_next_sibling(child)) {
        gtk_widget_snapshot_child(widget, child, snapshot);
    }
    gtk_snapshot_pop(snapshot);
}

static inline void
gtk_swift_clip_class_init(gpointer klass, gpointer data) {
    (void)data;
    GTK_WIDGET_CLASS(klass)->snapshot = gtk_swift_clip_snapshot;
}

/// A vertical box that shows its children inside the path only, which `func`
/// makes whenever the box gets a size.
static inline GtkWidget *
gtk_swift_clip_box_new(GtkSwiftPathFunc func, gpointer data, GDestroyNotify destroy) {
    // By name: each Swift file that uses this has its own copy of it.
    GType type = g_type_from_name("SwiftOpenUIClipBox");
    if (type == 0) {
        type = g_type_register_static_simple(GTK_TYPE_BOX, "SwiftOpenUIClipBox", sizeof(GtkBoxClass),
                                             gtk_swift_clip_class_init, sizeof(GtkBox), NULL, (GTypeFlags)0);
    }
    GtkWidget *box = g_object_new(type, "orientation", GTK_ORIENTATION_VERTICAL, NULL);
    GtkSwiftClip *clip = g_new0(GtkSwiftClip, 1);
    clip->func = func;
    clip->data = data;
    clip->destroy = destroy;
    clip->layout = gtk_box_layout_new(GTK_ORIENTATION_VERTICAL);
    g_object_set_data_full(G_OBJECT(box), "swift-clip", clip, gtk_swift_clip_free);
    gtk_widget_set_layout_manager(box, gtk_custom_layout_new(gtk_swift_clip_mode, gtk_swift_clip_measure,
                                                             gtk_swift_clip_allocate));
    return box;
}

/// Show nothing outside the bounds of `widget` either, if it is such a box.
static inline void
gtk_swift_clip_box_keep_inside(GtkWidget *widget) {
    GtkSwiftClip *clip = gtk_swift_clip_of(widget);
    if (!clip) return;
    clip->stays_inside = TRUE;
    gtk_widget_set_overflow(widget, GTK_OVERFLOW_HIDDEN);
}

#else

/// Without GskPath: a box that clips to its own rectangle.
static inline GtkWidget *
gtk_swift_clip_box_new(GtkSwiftPathFunc func, gpointer data, GDestroyNotify destroy) {
    (void)func;
    destroy(data);
    GtkWidget *box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_widget_set_overflow(box, GTK_OVERFLOW_HIDDEN);
    return box;
}

static inline void
gtk_swift_clip_box_keep_inside(GtkWidget *widget) { (void)widget; }

#endif
