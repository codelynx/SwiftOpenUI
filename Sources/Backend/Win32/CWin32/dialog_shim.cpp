#include "include/dialog_shim.h"
#include <commctrl.h>
#include <stdlib.h>

typedef HRESULT (WINAPI *TaskDialogIndirectProc)(const TASKDIALOGCONFIG *, int *, int *, BOOL *);

// A task dialog without TDF_ALLOW_DIALOG_CANCELLATION still takes Escape as
// its only button. While one that can't be cancelled is open, this thread's
// dialog loop drops Escape.
static LRESULT CALLBACK dropEscape(int code, WPARAM wParam, LPARAM lParam) {
    MSG *msg = (MSG *)lParam;
    if (code == MSGF_DIALOGBOX && msg &&
        (msg->message == WM_KEYDOWN || msg->message == WM_KEYUP || msg->message == WM_CHAR) &&
        msg->wParam == VK_ESCAPE) {
        return 1;
    }
    return CallNextHookEx(NULL, code, wParam, lParam);
}

// The comctl32 v6 activation context (shell32's manifest, as
// win32_EnableVisualStyles), made once.
static HANDLE commonControlsV6(void) {
    static HANDLE context = NULL;
    if (context) return context;
    ACTCTXW actCtx = {};
    actCtx.cbSize = sizeof(actCtx);
    actCtx.dwFlags = ACTCTX_FLAG_RESOURCE_NAME_VALID | ACTCTX_FLAG_ASSEMBLY_DIRECTORY_VALID;
    static WCHAR sysDir[MAX_PATH];
    GetSystemDirectoryW(sysDir, MAX_PATH);
    actCtx.lpAssemblyDirectory = sysDir;
    actCtx.lpSource = L"shell32.dll";
    actCtx.lpResourceName = MAKEINTRESOURCEW(124);
    context = CreateActCtxW(&actCtx);
    return context;
}

extern "C" int win32_TaskDialog(HWND owner, const wchar_t *windowTitle,
                                const wchar_t *instruction, const wchar_t *content,
                                int count, const wchar_t *const *labels, const int *ids,
                                int defaultId, int allowCancel, int *pressed) {
    // comctl32 v6 for this call, whatever the process default is (the app
    // sets it in run(); tests don't): its loader follows the active context.
    ULONG_PTR cookie = 0;
    BOOL activated = FALSE;
    HANDLE context = commonControlsV6();
    if (context != INVALID_HANDLE_VALUE) activated = ActivateActCtx(context, &cookie);
    HMODULE comctl = LoadLibraryW(L"comctl32.dll");
    TaskDialogIndirectProc show = comctl
        ? (TaskDialogIndirectProc)GetProcAddress(comctl, "TaskDialogIndirect") : NULL;
    if (!show) {
        if (comctl) FreeLibrary(comctl);
        if (activated) DeactivateActCtx(0, cookie);
        return 0;
    }

    TASKDIALOG_BUTTON *buttons = (TASKDIALOG_BUTTON *)calloc(count > 0 ? count : 1, sizeof(TASKDIALOG_BUTTON));
    if (!buttons) {
        FreeLibrary(comctl);
        if (activated) DeactivateActCtx(0, cookie);
        return 0;
    }
    for (int i = 0; i < count; i++) {
        buttons[i].nButtonID = ids[i];
        buttons[i].pszButtonText = labels[i];
    }
    TASKDIALOGCONFIG config = {};
    config.cbSize = sizeof(config);
    config.hwndParent = owner;
    config.dwFlags = TDF_POSITION_RELATIVE_TO_WINDOW | (allowCancel ? TDF_ALLOW_DIALOG_CANCELLATION : 0);
    config.pszWindowTitle = windowTitle;
    config.pszMainInstruction = instruction;
    config.pszContent = content;
    config.cButtons = (UINT)count;
    config.pButtons = buttons;
    config.nDefaultButton = defaultId;

    HHOOK hook = allowCancel ? NULL : SetWindowsHookExW(WH_MSGFILTER, dropEscape, NULL, GetCurrentThreadId());
    int chosen = 0;
    HRESULT hr = show(&config, &chosen, NULL, NULL);
    if (hook) UnhookWindowsHookEx(hook);
    free(buttons);
    FreeLibrary(comctl);
    if (activated) DeactivateActCtx(0, cookie);
    if (FAILED(hr)) return 0;
    *pressed = chosen;
    return 1;
}
