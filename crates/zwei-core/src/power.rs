//! IOKit power assertions: the mechanism behind `caffeinate`.
use std::ffi::{c_char, c_void, CString};

type CFStringRef = *const c_void;
const UTF8: u32 = 0x0800_0100;
const LEVEL_ON: u32 = 255;

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFStringCreateWithCString(alloc: *const c_void, s: *const c_char, enc: u32) -> CFStringRef;
    fn CFRelease(p: *const c_void);
}

#[link(name = "IOKit", kind = "framework")]
extern "C" {
    fn IOPMAssertionCreateWithName(
        kind: CFStringRef,
        level: u32,
        name: CFStringRef,
        id: *mut u32,
    ) -> i32;
    fn IOPMAssertionRelease(id: u32) -> i32;
    fn IOPMAssertionDeclareUserActivity(name: CFStringRef, user_type: u32, id: *mut u32) -> i32;
}

struct CfStr(CFStringRef);

impl CfStr {
    fn new(s: &str) -> Option<CfStr> {
        let c = CString::new(s).ok()?;
        // SAFETY: `c` is a valid NUL-terminated UTF-8 buffer for the call.
        let p = unsafe { CFStringCreateWithCString(std::ptr::null(), c.as_ptr(), UTF8) };
        (!p.is_null()).then_some(CfStr(p))
    }
}

impl Drop for CfStr {
    fn drop(&mut self) {
        // SAFETY: created by CFStringCreateWithCString and released exactly once.
        unsafe { CFRelease(self.0) }
    }
}

/// `kind`: display | system | ac | disk, or a raw IOPM assertion type.
pub fn assert(kind: &str, reason: &str) -> Result<u32, String> {
    let raw = match kind {
        "display" => "PreventUserIdleDisplaySleep",
        "system" => "PreventUserIdleSystemSleep",
        "ac" => "PreventSystemSleep",
        "disk" => "PreventDiskIdle",
        other => other,
    };
    let (Some(k), Some(n)) = (CfStr::new(raw), CfStr::new(reason)) else {
        return Err("invalid assertion name".into());
    };
    let mut id = 0u32;
    // SAFETY: both CFStrings outlive the call; `id` is a valid out pointer.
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
    // SAFETY: `id` came from a successful IOPMAssertionCreateWithName.
    unsafe { IOPMAssertionRelease(id) == 0 }
}

/// Tell the system the user is active: wakes the display and resets idle timers.
pub fn user_active(reason: &str) -> bool {
    let Some(n) = CfStr::new(reason) else {
        return false;
    };
    let mut id = 0u32;
    // SAFETY: as above; the returned assertion times out on its own.
    unsafe { IOPMAssertionDeclareUserActivity(n.0, 0, &mut id) == 0 }
}
