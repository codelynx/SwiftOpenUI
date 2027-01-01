#pragma once

// Include Direct2D shim
#include "d2d1_shim.h"
// Include accessibility shim
#include "acc_shim.h"
// Task dialogs (alerts, confirmation dialogs)
#include "dialog_shim.h"

// Win32 shim layer for Swift.
// Swift's C importer cannot handle Win32 macros. This header provides
// inline C functions that expand those macros so Swift can call them.

#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX

// Swift 6.4's WinSDK module map leaves windef.h to whichever submodule
// includes it first, so a plain `#include <windows.h>` here can leave HWND
// and the DPI_AWARENESS_CONTEXT macros declared but not visible. Importing
// the whole module makes them visible; with Swift 6.2 it changes nothing.
#ifdef __has_feature
#if __has_feature(modules)
#pragma clang module import WinSDK
#endif
#endif
#include <windows.h>
#include <stdbool.h>
#include <commctrl.h>
#include <uxtheme.h>
#include <windowsx.h>

// --- Macro expansions: word extraction ---

static inline WORD win32_LOWORD(DWORD_PTR value) {
    return LOWORD(value);
}

static inline WORD win32_HIWORD(DWORD_PTR value) {
    return HIWORD(value);
}

// --- Return-value reinterpretation ---

// TrackPopupMenu with TPM_RETURNCMD returns the chosen command id through
// its BOOL result, which Swift imports as Bool. Returns it as an int
// (0 = dismissed).
static inline int win32_TrackPopupMenuReturnCmd(HMENU menu, UINT flags, int x, int y, HWND owner) {
    return (int)TrackPopupMenu(menu, flags | TPM_RETURNCMD, x, y, 0, owner, NULL);
}

// --- Macro expansions: mouse coordinates from LPARAM ---

static inline int win32_GET_X_LPARAM(LPARAM lParam) {
    return GET_X_LPARAM(lParam);
}

static inline int win32_GET_Y_LPARAM(LPARAM lParam) {
    return GET_Y_LPARAM(lParam);
}

// --- Macro expansions: resource helpers ---

static inline LPCWSTR win32_MAKEINTRESOURCEW(WORD id) {
    return MAKEINTRESOURCEW(id);
}

// --- Macro expansions: color ---

/// Whether the taskbar is light: a setting apart from the one for apps.
static inline bool win32_TaskbarIsLight(void) {
    DWORD value = 0, size = sizeof(value);
    LSTATUS status = RegGetValueW(
        HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        L"SystemUsesLightTheme", RRF_RT_REG_DWORD, NULL, &value, &size);
    return status == ERROR_SUCCESS && value != 0;
}

static inline COLORREF win32_RGB(BYTE r, BYTE g, BYTE b) {
    return RGB(r, g, b);
}

static inline void win32_SetProgressBarColors(HWND hwnd, COLORREF color, COLORREF track) {
    SetWindowTheme(hwnd, L"", L"");
    SetWindowLongPtrW(hwnd, GWL_STYLE, GetWindowLongPtrW(hwnd, GWL_STYLE) | PBS_SMOOTH);
    SendMessageW(hwnd, PBM_SETBARCOLOR, 0, (LPARAM)color);
    SendMessageW(hwnd, PBM_SETBKCOLOR, 0, (LPARAM)track);
}

static inline BYTE win32_GetRValue(COLORREF color) {
    return GetRValue(color);
}

static inline BYTE win32_GetGValue(COLORREF color) {
    return GetGValue(color);
}

static inline BYTE win32_GetBValue(COLORREF color) {
    return GetBValue(color);
}

// --- Window class names as functions (Swift can't use L"" string literals) ---

static inline LPCWSTR win32_WC_BUTTON(void) {
    return WC_BUTTONW;
}

static inline LPCWSTR win32_WC_STATIC(void) {
    return WC_STATICW;
}

static inline LPCWSTR win32_WC_EDIT(void) {
    return WC_EDITW;
}

static inline LPCWSTR win32_WC_COMBOBOX(void) {
    return WC_COMBOBOXW;
}

// --- Standard cursor IDs ---

static inline LPCWSTR win32_IDC_ARROW(void) {
    return MAKEINTRESOURCEW(32512);
}

static inline LPCWSTR win32_IDC_SIZEWE(void) {
    return MAKEINTRESOURCEW(32644);
}

// --- Subclassing helpers ---

static inline BOOL win32_SetWindowSubclass(
    HWND hwnd, SUBCLASSPROC pfnSubclass, UINT_PTR uIdSubclass, DWORD_PTR dwRefData) {
    return SetWindowSubclass(hwnd, pfnSubclass, uIdSubclass, dwRefData);
}

static inline BOOL win32_RemoveWindowSubclass(
    HWND hwnd, SUBCLASSPROC pfnSubclass, UINT_PTR uIdSubclass) {
    return RemoveWindowSubclass(hwnd, pfnSubclass, uIdSubclass);
}

static inline LRESULT win32_DefSubclassProc(HWND hwnd, UINT uMsg, WPARAM wParam, LPARAM lParam) {
    return DefSubclassProc(hwnd, uMsg, wParam, lParam);
}

// --- Window property helpers ---

static inline LONG_PTR win32_GetWindowLongPtrW(HWND hwnd, int nIndex) {
    return GetWindowLongPtrW(hwnd, nIndex);
}

static inline LONG_PTR win32_SetWindowLongPtrW(HWND hwnd, int nIndex, LONG_PTR dwNewLong) {
    return SetWindowLongPtrW(hwnd, nIndex, dwNewLong);
}

// --- Common Controls initialization ---

static inline BOOL win32_InitCommonControlsEx(DWORD dwICC) {
    INITCOMMONCONTROLSEX icc;
    icc.dwSize = sizeof(icc);
    icc.dwICC = dwICC;
    return InitCommonControlsEx(&icc);
}

// --- Visual styles activation (ComCtl32 v6) ---
// Runtime workaround to enable ComCtl32 v6 without an embedded manifest.
// Uses shell32.dll resource 124 (undocumented but widely used compatibility
// hack — the proper solution is an application manifest, which SwiftPM
// doesn't support easily). Required for EM_SETCUEBANNER (placeholder text).
// Returns TRUE on success, FALSE if activation context could not be created.
static inline BOOL win32_EnableVisualStyles(void) {
    ACTCTXW actCtx = {0};
    actCtx.cbSize = sizeof(actCtx);
    actCtx.dwFlags = ACTCTX_FLAG_RESOURCE_NAME_VALID
                   | ACTCTX_FLAG_SET_PROCESS_DEFAULT
                   | ACTCTX_FLAG_ASSEMBLY_DIRECTORY_VALID;

    WCHAR sysDir[MAX_PATH];
    GetSystemDirectoryW(sysDir, MAX_PATH);
    actCtx.lpAssemblyDirectory = sysDir;
    actCtx.lpSource = L"shell32.dll";
    actCtx.lpResourceName = MAKEINTRESOURCEW(124);

    HANDLE hActCtx = CreateActCtxW(&actCtx);
    if (hActCtx == INVALID_HANDLE_VALUE) return FALSE;

    // ACTCTX_FLAG_SET_PROCESS_DEFAULT makes this process-wide.
    // We intentionally do not deactivate — the activation lives for
    // the process lifetime (same as a manifest). The creation handle
    // is released; the activated context stays alive independently.
    ULONG_PTR cookie = 0;
    BOOL ok = ActivateActCtx(hActCtx, &cookie);
    ReleaseActCtx(hActCtx);
    return ok;
}

// --- DPI awareness ---

static inline BOOL win32_SetProcessDpiAwarenessContextPerMonitorV2(void) {
    return SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
}

static inline UINT win32_GetDpiForWindow(HWND hwnd) {
    return GetDpiForWindow(hwnd);
}

// --- Text measurement ---

static inline BOOL win32_GetTextExtentPoint32W(HDC hdc, LPCWSTR text, int len, SIZE *size) {
    return GetTextExtentPoint32W(hdc, text, len, size);
}

// --- Convenience: Create a window with standard parameters ---

static inline HWND win32_CreateChildWindow(
    LPCWSTR className, LPCWSTR text, DWORD style,
    int x, int y, int width, int height,
    HWND parent, HMENU id, HINSTANCE hInstance) {
    return CreateWindowExW(0, className, text,
        WS_CHILD | WS_VISIBLE | style,
        x, y, width, height,
        parent, id, hInstance, NULL);
}
