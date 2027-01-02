// Accessibility COM wrappers for Swift interop (see acc_shim.h).

#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN

#include <windows.h>
#include <ole2.h>
#include <oleacc.h>
#include <uiautomation.h>
#include "include/acc_shim.h"

// Defined here, so the shim doesn't depend on how the SDK libraries
// provide them. Values from oleacc.h.
//
// Annotating PROPID_ACC_NAME is enough for UI Automation too: the native
// UIA core (what Narrator uses) reads it through its MSAA proxy. The
// managed System.Windows.Automation client doesn't (its own client-side
// proxies), which is a limit of that client, not of the name.
static const CLSID kCLSID_AccPropServices =
    {0xb5f8350b, 0x0548, 0x48b1, {0xa6, 0xee, 0x88, 0xbd, 0x00, 0xb4, 0xa5, 0xe7}};
static const MSAAPROPID kPROPID_ACC_NAME =
    {0x608d3df8, 0x8128, 0x4aa7, {0xa4, 0x28, 0xf5, 0x5e, 0x49, 0x26, 0x72, 0x91}};

static const MSAAPROPID kPROPID_ACC_STATE =
    {0xa8d4d5b0, 0x0a21, 0x42d0, {0xa5, 0xc0, 0x51, 0x4e, 0x98, 0x4f, 0x45, 0x7b}};

// UI Automation's AutomationId property (UIAutomationCoreApi.h).
static const MSAAPROPID kAutomationId_Property_GUID =
    {0xc82c0500, 0xb60e, 0x4310, {0xa2, 0x67, 0x30, 0x3c, 0x53, 0x1f, 0x8e, 0xe5}};

static IAccPropServices *accPropServices(void) {
    static IAccPropServices *services = NULL;
    if (!services) {
        // Already initialized on the UI thread in the usual case (S_FALSE).
        CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
        CoCreateInstance(kCLSID_AccPropServices, NULL, CLSCTX_INPROC_SERVER,
                         __uuidof(IAccPropServices), reinterpret_cast<void **>(&services));
    }
    return services;
}

extern "C" int win32_SetAccessibleName(HWND hwnd, const wchar_t *name) {
    IAccPropServices *services = accPropServices();
    if (!services || !hwnd || !name) return 0;
    HRESULT hr = services->SetHwndPropStr(hwnd, (DWORD)OBJID_CLIENT, CHILDID_SELF,
                                          kPROPID_ACC_NAME, name);
    return SUCCEEDED(hr) ? 1 : 0;
}

extern "C" int win32_SetAccessibleInvisible(HWND hwnd) {
    IAccPropServices *services = accPropServices();
    if (!services || !hwnd) return 0;
    VARIANT state;
    VariantInit(&state);
    state.vt = VT_I4;
    state.lVal = STATE_SYSTEM_INVISIBLE;
    HRESULT hr = services->SetHwndProp(hwnd, (DWORD)OBJID_CLIENT, CHILDID_SELF,
                                       kPROPID_ACC_STATE, state);
    return SUCCEEDED(hr) ? 1 : 0;
}

extern "C" void win32_ClearAccessibleState(HWND hwnd) {
    IAccPropServices *services = accPropServices();
    if (!services || !hwnd) return;
    MSAAPROPID prop = kPROPID_ACC_STATE;
    services->ClearHwndProps(hwnd, (DWORD)OBJID_CLIENT, CHILDID_SELF, &prop, 1);
}

extern "C" int win32_IsAccessibleInvisible(HWND hwnd) {
    IAccessible *acc = NULL;
    if (!hwnd || FAILED(AccessibleObjectFromWindow(hwnd, (DWORD)OBJID_CLIENT, __uuidof(IAccessible),
                                                   reinterpret_cast<void **>(&acc))) || !acc) {
        return 0;
    }
    VARIANT self;
    VariantInit(&self);
    self.vt = VT_I4;
    self.lVal = CHILDID_SELF;
    VARIANT state;
    VariantInit(&state);
    HRESULT hr = acc->get_accState(self, &state);
    acc->Release();
    return SUCCEEDED(hr) && state.vt == VT_I4 && (state.lVal & STATE_SYSTEM_INVISIBLE) ? 1 : 0;
}

extern "C" int win32_SetAutomationId(HWND hwnd, const wchar_t *identifier) {
    IAccPropServices *services = accPropServices();
    if (!services || !hwnd || !identifier) return 0;
    HRESULT hr = services->SetHwndPropStr(hwnd, (DWORD)OBJID_CLIENT, CHILDID_SELF,
                                          kAutomationId_Property_GUID, identifier);
    return SUCCEEDED(hr) ? 1 : 0;
}

extern "C" void win32_ClearAccessibilityProps(HWND hwnd) {
    IAccPropServices *services = accPropServices();
    if (!services || !hwnd) return;
    MSAAPROPID props[3] = {kPROPID_ACC_NAME, kAutomationId_Property_GUID, kPROPID_ACC_STATE};
    services->ClearHwndProps(hwnd, (DWORD)OBJID_CLIENT, CHILDID_SELF, props, 3);
}

extern "C" int win32_GetAutomationId(HWND hwnd, wchar_t *buffer, int capacity) {
    if (!hwnd || !buffer || capacity <= 0) return -1;
    CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    IUIAutomation *automation = NULL;
    if (FAILED(CoCreateInstance(__uuidof(CUIAutomation), NULL, CLSCTX_INPROC_SERVER,
                                __uuidof(IUIAutomation), reinterpret_cast<void **>(&automation)))
        || !automation) {
        return -1;
    }
    IUIAutomationElement *element = NULL;
    HRESULT hr = automation->ElementFromHandle(hwnd, &element);
    automation->Release();
    if (FAILED(hr) || !element) return -1;
    BSTR id = NULL;
    hr = element->get_CurrentAutomationId(&id);
    element->Release();
    if (FAILED(hr)) return -1;
    int length = id ? (int)SysStringLen(id) : 0;
    int copied = length < capacity - 1 ? length : capacity - 1;
    for (int i = 0; i < copied; i++) buffer[i] = id[i];
    buffer[copied] = 0;
    if (id) SysFreeString(id);
    return length;
}

extern "C" int win32_GetAccessibleName(HWND hwnd, wchar_t *buffer, int capacity) {
    if (!hwnd || !buffer || capacity <= 0) return -1;
    IAccessible *acc = NULL;
    if (FAILED(AccessibleObjectFromWindow(hwnd, (DWORD)OBJID_CLIENT, __uuidof(IAccessible),
                                          reinterpret_cast<void **>(&acc))) || !acc) {
        return -1;
    }
    VARIANT self;
    VariantInit(&self);
    self.vt = VT_I4;
    self.lVal = CHILDID_SELF;
    BSTR name = NULL;
    HRESULT hr = acc->get_accName(self, &name);
    acc->Release();
    if (FAILED(hr) || !name) {
        buffer[0] = 0;
        return hr == S_FALSE ? 0 : -1;
    }
    int length = (int)SysStringLen(name);
    int copied = length < capacity - 1 ? length : capacity - 1;
    for (int i = 0; i < copied; i++) buffer[i] = name[i];
    buffer[copied] = 0;
    SysFreeString(name);
    return length;
}
