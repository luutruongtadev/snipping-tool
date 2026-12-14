use snipping_tool::{Document, Point, Rect};
use std::io::Cursor;

#[test]
fn png_exports_only_the_cropped_pixels_and_preserves_markup() {
    let mut original = vec![255; 4 * 4 * 4];
    original[..4].copy_from_slice(&[1, 2, 3, 255]);
    let mut doc = Document::new(4, 4, &original).unwrap();
    doc.stroke(&[Point { x: 1.5, y: 1.5 }], 1.0, [240, 15, 50], false);
    assert!(doc.crop(Rect {
        x: 1,
        y: 1,
        width: 2,
        height: 2
    }));

    let mut encoded = Vec::new();
    doc.write_png(&mut encoded).unwrap();
    let mut decoder = png::Decoder::new(Cursor::new(encoded)).read_info().unwrap();
    let mut pixels = vec![0; decoder.output_buffer_size()];
    let frame = decoder.next_frame(&mut pixels).unwrap();

    assert_eq!((frame.width, frame.height), (2, 2));
    assert_eq!(&pixels[..4], &[240, 15, 50, 255]);
    assert_eq!(&pixels[12..16], &[255; 4]);
    assert_eq!(pixels, doc.render());

    assert!(doc.undo());
    assert_eq!(doc.size(), (4, 4));
    assert!(doc.undo());
    assert_eq!(doc.render(), original);
}

#[test]
fn highlight_blends_once_per_stroke_and_undo_reattaches_previous_crop() {
    let mut doc = Document::new(8, 8, &[255; 8 * 8 * 4]).unwrap();
    assert!(doc.crop(Rect {
        x: 1,
        y: 1,
        width: 6,
        height: 6
    }));
    let a = Point { x: 1.5, y: 1.5 };
    let b = Point { x: 4.5, y: 1.5 };
    doc.stroke(&[a, b, a, b], 1.0, [0, 0, 0], true);
    assert!(doc.crop(Rect {
        x: 1,
        y: 1,
        width: 4,
        height: 1
    }));
    assert_eq!(doc.render(), [166, 166, 166, 255].repeat(4));

    assert!(doc.undo());
    assert_eq!(doc.size(), (6, 6));
    assert!(doc.undo());
    assert_eq!(doc.render(), vec![255; 6 * 6 * 4]);
    assert!(doc.undo());
    assert_eq!(doc.size(), (8, 8));
    assert!(!doc.undo());
}

#[test]
fn translucent_text_layer_stays_aligned_through_crop_undo_and_redo() {
    let white = [255; 4];
    let mut doc = Document::new(4, 3, &[255; 4 * 3 * 4]).unwrap();
    let placement = Rect {
        x: 1,
        y: 1,
        width: 2,
        height: 1,
    };
    let crop = Rect {
        x: 1,
        y: 1,
        width: 2,
        height: 2,
    };
    assert!(doc.overlay(placement, &[128, 0, 0, 128, 0, 0, 0, 0]));
    assert!(doc.crop(crop));
    let edited = doc.render();
    assert_eq!(&edited[..4], &[255, 127, 127, 255]);
    assert_eq!(&edited[4..8], &white);
    assert!(doc.undo());
    assert!(doc.undo());
    assert_eq!(doc.render(), [255; 4 * 3 * 4]);
    assert!(doc.redo());
    assert!(doc.redo());
    assert_eq!(doc.render(), edited);
    assert!(!doc.can_redo());

    assert!(doc.undo());
    assert!(doc.can_redo());
    assert!(doc.overlay(placement, &[0, 0, 0, 255, 0, 0, 0, 0]));
    assert!(!doc.can_redo());
    assert_eq!(&doc.render()[20..24], &[0, 0, 0, 255]);
}
