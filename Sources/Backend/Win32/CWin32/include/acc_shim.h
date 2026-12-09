#pragma once

// Accessibility (MSAA / UI Automation) wrappers for Swift.
// Compiled as C++ for COM vtable dispatch, like d2d1_shim.

#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN

#include <windows.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Set the accessible name screen readers announce for `hwnd`'s client
/// object, through Dynamic Annotation (IAccPropServices::SetHwndPropStr,
/// PROPID_ACC_NAME). UI Automation reads it too. Returns 1 on success.
int win32_SetAccessibleName(HWND hwnd, const wchar_t *name);

/// Remove the name set by `win32_SetAccessibleName` (call before the
/// window goes, as Microsoft recommends).
void win32_ClearAccessibleName(HWND hwnd);

/// The accessible name of `hwnd`'s client object, as a screen reader
/// gets it (IAccessible::get_accName). Returns its length, or -1.
int win32_GetAccessibleName(HWND hwnd, wchar_t *buffer, int capacity);

#ifdef __cplusplus
}
#endif
