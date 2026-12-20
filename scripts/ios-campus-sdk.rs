//! Link Apple's FFI and the same form encoder as the pinned campus SDK in one library.
use ahutong_rs::utils::des::DES;
use std::ffi::{CStr, CString, c_char};

/// # Safety
/// Input must be a valid NUL-terminated UTF-8 string for this call. The caller
/// releases a non-null result with the SDK's ahutong_free_string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ahutong_cas_form_value(input: *const c_char) -> *mut c_char {
    if input.is_null() {
        return std::ptr::null_mut();
    }
    let Ok(value) = (unsafe { CStr::from_ptr(input) }).to_str() else {
        return std::ptr::null_mut();
    };
    if value.is_empty() || value.len() > 8192 {
        return std::ptr::null_mut();
    }
    CString::new(DES::str_enc(value, "1", "2", "3"))
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}
