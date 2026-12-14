use std::io;

#[derive(Clone, Copy, Debug, PartialEq)]
#[repr(C)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Rect {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

enum Edit {
    Crop(Rect),
    Overlay {
        rect: Rect,
        pixels: Vec<u8>,
    },
    Stroke {
        points: Vec<Point>,
        radius: f64,
        color: [u8; 3],
        highlight: bool,
    },
}

pub struct Document {
    original: Vec<u8>,
    bounds: Rect,
    visible: Rect,
    edits: Vec<Edit>,
    undone: Vec<Edit>,
}

pub fn rgba_len(width: u32, height: u32) -> Option<usize> {
    let len = (width as usize)
        .checked_mul(height as usize)?
        .checked_mul(4)?;
    (len > 0 && len <= isize::MAX as usize).then_some(len)
}

impl Document {
    pub fn new(width: u32, height: u32, rgba: &[u8]) -> Option<Self> {
        if rgba_len(width, height)? != rgba.len() {
            return None;
        }
        let bounds = Rect {
            x: 0,
            y: 0,
            width,
            height,
        };
        Some(Self {
            original: rgba.to_vec(),
            bounds,
            visible: bounds,
            edits: Vec::new(),
            undone: Vec::new(),
        })
    }

    pub fn size(&self) -> (u32, u32) {
        (self.visible.width, self.visible.height)
    }

    pub fn can_undo(&self) -> bool {
        !self.edits.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.undone.is_empty()
    }

    fn apply(&mut self, edit: Edit) {
        self.undone.clear();
        self.reapply(edit);
    }

    fn reapply(&mut self, edit: Edit) {
        if let Edit::Crop(rect) = edit {
            self.visible = rect;
        }
        self.edits.push(edit);
    }

    fn clipped_rect(&self, rect: Rect) -> Option<Rect> {
        let view = self.visible;
        let right = rect.x.saturating_add(rect.width).min(view.width);
        let bottom = rect.y.saturating_add(rect.height).min(view.height);
        (right > rect.x && bottom > rect.y).then(|| Rect {
            x: view.x + rect.x,
            y: view.y + rect.y,
            width: right - rect.x,
            height: bottom - rect.y,
        })
    }

    pub fn crop(&mut self, rect: Rect) -> bool {
        let Some(rect) = self.clipped_rect(rect) else {
            return false;
        };
        if rect == self.visible {
            return false;
        }
        self.apply(Edit::Crop(rect));
        true
    }

    pub fn stroke(&mut self, points: &[Point], radius: f64, color: [u8; 3], highlight: bool) {
        let view = self.visible;
        if points.is_empty() || !radius.is_finite() {
            return;
        }
        let points: Vec<_> = points
            .iter()
            .filter(|point| point.x.is_finite() && point.y.is_finite())
            .map(|p| Point {
                x: p.x.clamp(0.0, view.width as f64) + view.x as f64,
                y: p.y.clamp(0.0, view.height as f64) + view.y as f64,
            })
            .collect();
        if !points.is_empty() {
            self.apply(Edit::Stroke {
                points,
                radius: radius.clamp(1.0, 128.0),
                color,
                highlight,
            });
        }
    }

    /// Adds a premultiplied RGBA bitmap at a position in the visible image.
    pub fn overlay(&mut self, rect: Rect, pixels: &[u8]) -> bool {
        if rgba_len(rect.width, rect.height) != Some(pixels.len()) {
            return false;
        }
        let Some(clipped) = self.clipped_rect(rect) else {
            return false;
        };
        let stride = rect.width as usize * 4;
        let width = clipped.width as usize * 4;
        let mut clipped_pixels = Vec::with_capacity(width * clipped.height as usize);
        for row in pixels.chunks_exact(stride).take(clipped.height as usize) {
            clipped_pixels.extend_from_slice(&row[..width]);
        }
        self.apply(Edit::Overlay {
            rect: clipped,
            pixels: clipped_pixels,
        });
        true
    }

    pub fn undo(&mut self) -> bool {
        let Some(edit) = self.edits.pop() else {
            return false;
        };
        if matches!(edit, Edit::Crop(_)) {
            self.visible = self
                .edits
                .iter()
                .rev()
                .find_map(|edit| match edit {
                    Edit::Crop(rect) => Some(*rect),
                    _ => None,
                })
                .unwrap_or(self.bounds);
        }
        self.undone.push(edit);
        true
    }

    pub fn redo(&mut self) -> bool {
        let Some(edit) = self.undone.pop() else {
            return false;
        };
        self.reapply(edit);
        true
    }

    pub fn render(&self) -> Vec<u8> {
        let view = self.visible;
        let width = view.width as usize;
        let mut rgba = Vec::with_capacity(rgba_len(view.width, view.height).unwrap());
        for y in view.y..view.y + view.height {
            let start = (y as usize * self.bounds.width as usize + view.x as usize) * 4;
            rgba.extend_from_slice(&self.original[start..start + width * 4]);
        }

        let mut coverage = Vec::new();
        for edit in &self.edits {
            if let Edit::Overlay { rect, pixels } = edit {
                composite(&mut rgba, view, *rect, pixels);
                continue;
            }
            let Edit::Stroke {
                points,
                radius,
                color,
                highlight,
            } = edit
            else {
                continue;
            };
            if *highlight {
                coverage.resize(rgba.len() / 4, false);
                coverage.fill(false);
            }
            stamp(points[0], *radius, view, |pixel| {
                draw_pixel(&mut rgba, &mut coverage, pixel, *color, *highlight)
            });
            for segment in points.windows(2) {
                let [start, end] = [segment[0], segment[1]];
                let dx = end.x - start.x;
                let dy = end.y - start.y;
                let steps = (dx.hypot(dy) / (*radius * 0.5)).ceil() as u32;
                for step in 1..=steps {
                    let t = f64::from(step) / f64::from(steps);
                    stamp(
                        Point {
                            x: start.x + dx * t,
                            y: start.y + dy * t,
                        },
                        *radius,
                        view,
                        |pixel| draw_pixel(&mut rgba, &mut coverage, pixel, *color, *highlight),
                    );
                }
            }
        }
        rgba
    }

    pub fn write_png(&self, output: impl io::Write) -> Result<(), png::EncodingError> {
        let (width, height) = self.size();
        let mut encoder = png::Encoder::new(output, width, height);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_source_srgb(png::SrgbRenderingIntent::Perceptual);
        let mut writer = encoder.write_header()?;
        writer.write_image_data(&self.render())?;
        writer.finish()
    }
}

fn composite(rgba: &mut [u8], view: Rect, overlay: Rect, pixels: &[u8]) {
    let left = view.x.max(overlay.x);
    let top = view.y.max(overlay.y);
    let right = (view.x + view.width).min(overlay.x + overlay.width);
    let bottom = (view.y + view.height).min(overlay.y + overlay.height);
    for y in top..bottom {
        for x in left..right {
            let src =
                ((y - overlay.y) as usize * overlay.width as usize + (x - overlay.x) as usize) * 4;
            let dst = ((y - view.y) as usize * view.width as usize + (x - view.x) as usize) * 4;
            let alpha = u32::from(pixels[src + 3]);
            if alpha == 0 {
                continue;
            }
            let background_alpha = u32::from(rgba[dst + 3]) * (255 - alpha);
            let out_alpha = alpha * 255 + background_alpha;
            for channel in 0..3 {
                let foreground = u32::from(pixels[src + channel]) * 255 * 255;
                let background = u32::from(rgba[dst + channel]) * background_alpha;
                rgba[dst + channel] =
                    ((foreground + background + out_alpha / 2) / out_alpha).min(255) as u8;
            }
            rgba[dst + 3] = ((out_alpha + 127) / 255) as u8;
        }
    }
}

fn stamp(point: Point, radius: f64, view: Rect, mut draw: impl FnMut(usize)) {
    let x = point.x - f64::from(view.x);
    let y = point.y - f64::from(view.y);
    let left = (x - radius).floor().clamp(0.0, view.width as f64) as u32;
    let right = (x + radius).ceil().clamp(0.0, view.width as f64) as u32;
    let top = (y - radius).floor().clamp(0.0, view.height as f64) as u32;
    let bottom = (y + radius).ceil().clamp(0.0, view.height as f64) as u32;
    for row in top..bottom {
        for col in left..right {
            let dx = f64::from(col) + 0.5 - x;
            let dy = f64::from(row) + 0.5 - y;
            if dx * dx + dy * dy <= radius * radius {
                draw(row as usize * view.width as usize + col as usize);
            }
        }
    }
}

fn draw_pixel(
    rgba: &mut [u8],
    coverage: &mut [bool],
    index: usize,
    color: [u8; 3],
    highlight: bool,
) {
    let pixel = &mut rgba[index * 4..][..4];
    if highlight {
        // Blend each pixel once per gesture, even where brush stamps overlap.
        if coverage[index] {
            return;
        }
        coverage[index] = true;
        for (base, ink) in pixel[..3].iter_mut().zip(color) {
            *base = ((u16::from(*base) * 65 + u16::from(ink) * 35 + 50) / 100) as u8;
        }
    } else {
        pixel[..3].copy_from_slice(&color);
        pixel[3] = 255;
    }
}
