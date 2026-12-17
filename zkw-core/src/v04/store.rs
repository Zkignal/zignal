//! Helpers for writing and reading saved state as JSON. Reading refuses anything that is not
//! exactly what writing produces; it never panics on a damaged file.

use serde_json::Value;

use crate::error::{Error, Result};

pub(crate) fn bad() -> Error {
    Error::Crypto("bad saved state")
}

pub(crate) fn h(b: &[u8]) -> Value {
    Value::String(hex::encode(b))
}

pub(crate) fn oh(b: Option<&[u8]>) -> Value {
    b.map_or(Value::Null, h)
}

pub(crate) fn hx(v: &Value) -> Result<Vec<u8>> {
    hex::decode(v.as_str().ok_or_else(bad)?).map_err(|_| bad())
}

pub(crate) fn arr<const N: usize>(v: &Value) -> Result<[u8; N]> {
    hx(v)?.try_into().map_err(|_| bad())
}

pub(crate) fn opt_arr<const N: usize>(v: &Value) -> Result<Option<[u8; N]>> {
    if v.is_null() { Ok(None) } else { arr(v).map(Some) }
}

pub(crate) fn opt_vec(v: &Value, len: usize) -> Result<Option<Vec<u8>>> {
    if v.is_null() {
        return Ok(None);
    }
    let b = hx(v)?;
    if b.len() != len {
        return Err(bad());
    }
    Ok(Some(b))
}

pub(crate) fn num(v: &Value) -> Result<u64> {
    v.as_u64().ok_or_else(bad)
}

pub(crate) fn num32(v: &Value) -> Result<u32> {
    u32::try_from(num(v)?).map_err(|_| bad())
}

/// A count or position that may be at most `max`.
pub(crate) fn upto(v: &Value, max: usize) -> Result<usize> {
    let n = usize::try_from(num(v)?).map_err(|_| bad())?;
    if n > max {
        return Err(bad());
    }
    Ok(n)
}

pub(crate) fn flag(v: &Value) -> Result<bool> {
    v.as_bool().ok_or_else(bad)
}

pub(crate) fn list(v: &Value) -> Result<&Vec<Value>> {
    v.as_array().ok_or_else(bad)
}
