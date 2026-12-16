use std::ffi::{c_char, c_void, CString};

type CFStringRef = *const c_void;
const UTF8: u32 = 0x0800_0100;
const LEVEL_ON: u32 = 255;

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFStringCreateWithCString(alloc: *const c_void, s: *const c_char, enc: u32) -> CFStringRef;
    fn CFArrayGetCount(array: *const c_void) -> isize;
    fn CFArrayGetValueAtIndex(array: *const c_void, index: isize) -> *const c_void;
    fn CFDictionaryGetValue(dict: *const c_void, key: *const c_void) -> *const c_void;
    fn CFEqual(a: *const c_void, b: *const c_void) -> u8;
    fn CFRelease(p: *const c_void);
}

#[link(name = "IOKit", kind = "framework")]
extern "C" {
    fn IOPSCopyPowerSourcesInfo() -> *const c_void;
    fn IOPSCopyPowerSourcesList(info: *const c_void) -> *const c_void;
    fn IOPSGetPowerSourceDescription(info: *const c_void, source: *const c_void) -> *const c_void;
    fn IOPMAssertionCreateWithName(
        kind: CFStringRef,
        level: u32,
        name: CFStringRef,
        id: *mut u32,
    ) -> i32;
    fn IOPMAssertionRelease(id: u32) -> i32;
    fn IOPMAssertionDeclareUserActivity(name: CFStringRef, user_type: u32, id: *mut u32) -> i32;
}

struct Owned(*const c_void);

impl Owned {
    fn string(s: &str) -> Option<Self> {
        let c = CString::new(s).ok()?;
        let p = unsafe { CFStringCreateWithCString(std::ptr::null(), c.as_ptr(), UTF8) };
        (!p.is_null()).then(|| Self(p))
    }
}

impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { CFRelease(self.0) }
    }
}

pub fn has_battery() -> bool {
    let (Some(key), Some(kind)) = (Owned::string("Type"), Owned::string("InternalBattery")) else {
        return false;
    };
    unsafe {
        let info = IOPSCopyPowerSourcesInfo();
        if info.is_null() {
            return false;
        }
        let info = Owned(info);
        let list = IOPSCopyPowerSourcesList(info.0);
        if list.is_null() {
            return false;
        }
        let list = Owned(list);
        (0..CFArrayGetCount(list.0)).any(|i| {
            let source = CFArrayGetValueAtIndex(list.0, i);
            let desc = IOPSGetPowerSourceDescription(info.0, source);
            if desc.is_null() {
                return false;
            }
            let value = CFDictionaryGetValue(desc, key.0);
            !value.is_null() && CFEqual(value, kind.0) != 0
        })
    }
}

pub fn assert(kind: &str, reason: &str) -> Result<u32, String> {
    let raw = match kind {
        "display" => "PreventUserIdleDisplaySleep",
        "system" => "PreventUserIdleSystemSleep",
        "ac" => "PreventSystemSleep",
        "disk" => "PreventDiskIdle",
        other => other,
    };
    let (Some(k), Some(n)) = (Owned::string(raw), Owned::string(reason)) else {
        return Err("invalid assertion name".into());
    };
    let mut id = 0u32;
    let rc = unsafe { IOPMAssertionCreateWithName(k.0, LEVEL_ON, n.0, &mut id) };
    if rc == 0 {
        Ok(id)
    } else {
        Err(format!(
            "macOS refused the `{raw}` power assertion (IOReturn {rc:#x})"
        ))
    }
}

pub fn release(id: u32) -> bool {
    unsafe { IOPMAssertionRelease(id) == 0 }
}

pub fn user_active(reason: &str) -> bool {
    let Some(n) = Owned::string(reason) else {
        return false;
    };
    let mut id = 0u32;
    unsafe { IOPMAssertionDeclareUserActivity(n.0, 0, &mut id) == 0 }
}
