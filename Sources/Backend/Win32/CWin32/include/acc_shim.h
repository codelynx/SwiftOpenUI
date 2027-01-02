#pragma once

// Accessibility (MSAA / UI Automation) wrappers for Swift.
// Compiled as C++ for COM vtable dispatch, like d2d1_shim.

#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN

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

#ifdef __cplusplus
extern "C" {
#endif

/// Set the accessible name screen readers announce for `hwnd`'s client
/// object, through Dynamic Annotation (IAccPropServices::SetHwndPropStr,
/// PROPID_ACC_NAME). UI Automation reads it too. Returns 1 on success.
int win32_SetAccessibleName(HWND hwnd, const wchar_t *name);

/// Set `hwnd`'s UI Automation AutomationId, by Dynamic Annotation
/// (AutomationId_Property_GUID). Returns 1 on success.
int win32_SetAutomationId(HWND hwnd, const wchar_t *identifier);

int win32_SetAccessibleInvisible(HWND hwnd);

int win32_IsAccessibleInvisible(HWND hwnd);

void win32_ClearAccessibleState(HWND hwnd);

/// Remove the name and AutomationId set above (call before the window
/// goes, as Microsoft recommends).
void win32_ClearAccessibilityProps(HWND hwnd);

/// `hwnd`'s AutomationId as UI Automation reports it (native client,
/// IUIAutomationElement::get_CurrentAutomationId). Returns its length,
/// or -1.
int win32_GetAutomationId(HWND hwnd, wchar_t *buffer, int capacity);

/// The accessible name of `hwnd`'s client object, as a screen reader
/// gets it (IAccessible::get_accName). Returns its length, or -1.
int win32_GetAccessibleName(HWND hwnd, wchar_t *buffer, int capacity);

#ifdef __cplusplus
}
#endif
