use snipping_tool::{Document, Point, Rect, rgba_len};
use std::slice;

// AppKit owns each opaque document. Borrowed pointers are valid only during
// the call. Returned buffers are released through snip_buffer_free.
#[repr(C)]
pub struct Buffer {
    bytes: *mut u8,
    len: usize,
}

impl Buffer {
    fn from_vec(bytes: Vec<u8>) -> Self {
        let mut bytes = bytes.into_boxed_slice();
        let result = Self {
            bytes: bytes.as_mut_ptr(),
            len: bytes.len(),
        };
        std::mem::forget(bytes);
        result
    }

    fn empty() -> Self {
        Self {
            bytes: std::ptr::null_mut(),
            len: 0,
        }
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_new(width: u32, height: u32, bytes: *const u8) -> *mut Document {
    let Some(len) = rgba_len(width, height) else {
        return std::ptr::null_mut();
    };
    if bytes.is_null() {
        return std::ptr::null_mut();
    }
    let rgba = unsafe { slice::from_raw_parts(bytes, len) };
    Document::new(width, height, rgba)
        .map_or(std::ptr::null_mut(), |doc| Box::into_raw(Box::new(doc)))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_free(doc: *mut Document) {
    if !doc.is_null() {
        drop(unsafe { Box::from_raw(doc) });
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_render(doc: &Document, width: &mut u32, height: &mut u32) -> Buffer {
    (*width, *height) = doc.size();
    Buffer::from_vec(doc.render())
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_png(doc: &Document) -> Buffer {
    let mut png = Vec::new();
    if doc.write_png(&mut png).is_err() {
        Buffer::empty()
    } else {
        Buffer::from_vec(png)
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_buffer_free(buffer: Buffer) {
    if !buffer.bytes.is_null() {
        drop(unsafe {
            Box::from_raw(std::ptr::slice_from_raw_parts_mut(buffer.bytes, buffer.len))
        });
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_stroke(
    doc: &mut Document,
    points: *const Point,
    count: usize,
    radius: f64,
    rgb: u32,
    highlight: bool,
) {
    if !points.is_null() && count > 0 && count <= isize::MAX as usize / size_of::<Point>() {
        let points = unsafe { slice::from_raw_parts(points, count) };
        let [_, red, green, blue] = rgb.to_be_bytes();
        doc.stroke(points, radius, [red, green, blue], highlight);
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_crop(
    doc: &mut Document,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
) -> bool {
    doc.crop(Rect {
        x,
        y,
        width,
        height,
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_has_edits(doc: &Document) -> bool {
    doc.can_undo()
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_undo(doc: &mut Document) -> bool {
    doc.undo()
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_overlay(
    doc: &mut Document,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    bytes: *const u8,
) -> bool {
    let Some(len) = rgba_len(width, height) else {
        return false;
    };
    if bytes.is_null() {
        return false;
    }
    let pixels = unsafe { slice::from_raw_parts(bytes, len) };
    doc.overlay(
        Rect {
            x,
            y,
            width,
            height,
        },
        pixels,
    )
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_can_redo(doc: &Document) -> bool {
    doc.can_redo()
}

#[unsafe(no_mangle)]
unsafe extern "C" fn snip_redo(doc: &mut Document) -> bool {
    doc.redo()
}
