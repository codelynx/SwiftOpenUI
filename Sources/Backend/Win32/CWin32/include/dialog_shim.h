#pragma once

// TaskDialogIndirect for alerts and confirmation dialogs. Filled in C++:
// TASKDIALOGCONFIG is a packed struct with unions. comctl32 v6 is turned on
// at run time through an activation context (shim.h), so the function is
// looked up with GetProcAddress, not linked.

#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN

#ifdef __has_feature
#if __has_feature(modules)
#pragma clang module import WinSDK
#endif
#endif
#include <windows.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Show a task dialog owned by `owner` with `count` buttons, `labels[i]`
/// with id `ids[i]`, and `defaultId` as the Return button (0 for the first).
/// With `allowCancel`, Escape and the close button close it as IDCANCEL;
/// without, neither does. `instruction` is the bold first line; `content`
/// may be null. Returns 1 and the id pressed in `*pressed`, or 0 when task
/// dialogs aren't available (comctl32 v5).
int win32_TaskDialog(HWND owner, const wchar_t *windowTitle,
                     const wchar_t *instruction, const wchar_t *content,
                     int count, const wchar_t *const *labels, const int *ids,
                     int defaultId, int allowCancel, int *pressed);

#ifdef __cplusplus
}
#endif
