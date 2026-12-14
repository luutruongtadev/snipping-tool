#import <AppKit/AppKit.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "Bridge.h"
#include <math.h>

typedef NS_ENUM(NSInteger, SnipTool) { SnipPen, SnipHighlight, SnipCrop };
static const uint32_t penColor = 0xF04468;
static const uint32_t highlightColor = 0xFFE04B;

static NSColor *Ink(uint32_t rgb, CGFloat alpha) {
    return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0
                               green:((rgb >> 8) & 255) / 255.0
                                blue:(rgb & 255) / 255.0 alpha:alpha];
}

static NSImage *WrapImage(CGImageRef image) {
    return [[NSImage alloc] initWithCGImage:image
                                     size:NSMakeSize(CGImageGetWidth(image), CGImageGetHeight(image))];
}

static NSImage *Preview(SnipDocument *document, uint32_t *width, uint32_t *height) {
    SnipBuffer buffer = snip_render(document, width, height);
    NSData *pixels = [[NSData alloc] initWithBytesNoCopy:buffer.bytes length:buffer.len
                                    deallocator:^(__unused void *bytes, __unused NSUInteger length) {
        snip_buffer_free(buffer);
    }];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(*width, *height, 8, 32, (size_t)*width * 4, space,
                                     kCGImageAlphaLast | kCGBitmapByteOrder32Big,
                                     provider, NULL, true, kCGRenderingIntentDefault);
    NSImage *preview = image ? WrapImage(image) : nil;
    if (image) CGImageRelease(image);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return preview;
}

static SnipDocument *NewDocument(CGImageRef image) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (width > UINT32_MAX || height > UINT32_MAX) return NULL;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, width * 4, space,
                                                   kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) return NULL;
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
    uint8_t *pixels = CGBitmapContextGetData(context);
    for (size_t i = 3; i < width * height * 4; i += 4) pixels[i] = 255;
    SnipDocument *document = snip_new((uint32_t)width, (uint32_t)height, pixels);
    CGContextRelease(context);
    return document;
}

static NSRect DragRect(NSPoint start, NSPoint end) {
    return NSMakeRect(MIN(start.x, end.x), MIN(start.y, end.y),
                      fabs(start.x - end.x), fabs(start.y - end.y));
}

static NSPoint ClampToRect(NSPoint point, NSRect rect) {
    return NSMakePoint(MAX(NSMinX(rect), MIN(point.x, NSMaxX(rect))),
                       MAX(NSMinY(rect), MIN(point.y, NSMaxY(rect))));
}

static void DrawSelection(NSRect selection, NSRect bounds) {
    NSBezierPath *shade = [NSBezierPath bezierPathWithRect:bounds];
    [shade appendBezierPathWithRect:selection];
    shade.windingRule = NSWindingRuleEvenOdd;
    [[[NSColor blackColor] colorWithAlphaComponent:0.42] setFill];
    [shade fill];
    if (!NSIsEmptyRect(selection)) {
        [Ink(0x83ACFF, 1) setStroke];
        [NSBezierPath strokeRect:selection];
    }
}

@interface SnipCanvas : NSView
@property(nonatomic) NSImage *image;
@property(nonatomic) SnipTool tool;
@property(nonatomic, copy) void (^commit)(SnipTool tool, NSArray<NSValue *> *points, NSRect imageRect);
@end

@implementation SnipCanvas {
    NSMutableArray<NSValue *> *_points;
}

- (BOOL)isFlipped { return YES; }

- (void)setImage:(NSImage *)image {
    _image = image;
    _points = nil;
    [self.window invalidateCursorRectsForView:self];
    [self setNeedsDisplay:YES];
}

- (void)setTool:(SnipTool)tool {
    _tool = tool;
    _points = nil;
    [self setNeedsDisplay:YES];
}

- (NSRect)imageRect {
    if (!self.image) return NSZeroRect;
    NSSize size = self.image.size;
    CGFloat scale = MIN(MAX(0, self.bounds.size.width - 48) / size.width,
                        MAX(0, self.bounds.size.height - 48) / size.height);
    scale = MIN(scale, 2);
    NSSize scaled = NSMakeSize(size.width * scale, size.height * scale);
    return NSMakeRect(NSMidX(self.bounds) - scaled.width / 2, NSMidY(self.bounds) - scaled.height / 2,
                      scaled.width, scaled.height);
}

- (void)resetCursorRects {
    if (self.image) [self addCursorRect:[self imageRect] cursor:NSCursor.crosshairCursor];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self.window invalidateCursorRectsForView:self];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    [Ink(0x11141D, 1) setFill];
    NSRectFill(dirtyRect);
    if (!self.image) {
        NSImage *symbol = [NSImage imageWithSystemSymbolName:@"viewfinder" accessibilityDescription:nil];
        NSImageSymbolConfiguration *configuration = [NSImageSymbolConfiguration
            configurationWithPointSize:42 weight:NSFontWeightLight];
        configuration = [configuration configurationByApplyingConfiguration:
            [NSImageSymbolConfiguration configurationWithPaletteColors:@[Ink(0x96B6FB, 1)]]];
        symbol = [symbol imageWithSymbolConfiguration:configuration];
        NSRect iconRect = NSMakeRect(NSMidX(self.bounds) - 26, NSMidY(self.bounds) - 68, 52, 52);
        [NSGraphicsContext saveGraphicsState];
        [symbol drawInRect:iconRect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                 fraction:0.8 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
        NSDictionary *titleStyle = @{NSFontAttributeName: [NSFont systemFontOfSize:23 weight:NSFontWeightSemibold],
                                     NSForegroundColorAttributeName: Ink(0xF0F3FF, 1)};
        NSDictionary *helpStyle = @{NSFontAttributeName: [NSFont systemFontOfSize:13],
                                    NSForegroundColorAttributeName: Ink(0xADB6CC, 1)};
        NSString *title = @"Ready to capture";
        NSString *help = @"Click New Snip, then drag to select an area.";
        [title drawAtPoint:NSMakePoint(NSMidX(self.bounds) - [title sizeWithAttributes:titleStyle].width / 2,
                                       NSMidY(self.bounds) + 2) withAttributes:titleStyle];
        [help drawAtPoint:NSMakePoint(NSMidX(self.bounds) - [help sizeWithAttributes:helpStyle].width / 2,
                                      NSMidY(self.bounds) + 36) withAttributes:helpStyle];
        return;
    }

    NSRect imageRect = [self imageRect];
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(imageRect);
    [self.image drawInRect:imageRect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                  fraction:1 respectFlipped:YES hints:nil];
    if (_points.count) {
        NSPoint start = _points.firstObject.pointValue;
        if (self.tool == SnipCrop) {
            DrawSelection(DragRect(start, _points.lastObject.pointValue), imageRect);
        } else {
            BOOL highlight = self.tool == SnipHighlight;
            CGFloat width = highlight ? 14 : 4;
            NSColor *ink = Ink(highlight ? highlightColor : penColor, highlight ? 0.35 : 1);
            if (_points.count == 1) {
                [ink setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(start.x - width / 2, start.y - width / 2,
                                                                    width, width)] fill];
            } else {
                [ink setStroke];
                NSBezierPath *path = [NSBezierPath bezierPath];
                path.lineWidth = width;
                path.lineCapStyle = NSLineCapStyleRound;
                path.lineJoinStyle = NSLineJoinStyleRound;
                [path moveToPoint:start];
                for (NSUInteger index = 1; index < _points.count; index++) {
                    [path lineToPoint:_points[index].pointValue];
                }
                [path stroke];
            }
        }
    }
    [NSGraphicsContext restoreGraphicsState];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(point, [self imageRect])) return;
    [self.window makeFirstResponder:self];
    _points = [NSMutableArray arrayWithObject:[NSValue valueWithPoint:point]];
    [self setNeedsDisplay:YES];
}

- (BOOL)acceptsFirstResponder { return YES; }

- (void)keyDown:(NSEvent *)event {
    if (event.keyCode == 53) [self cancelOperation:nil]; // Escape
    else [super keyDown:event];
}

- (void)cancelOperation:(__unused id)sender {
    _points = nil;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event {
    NSPoint point = ClampToRect([self convertPoint:event.locationInWindow fromView:nil], [self imageRect]);
    if (_points && self.tool == SnipCrop && _points.count == 2) [_points removeLastObject];
    if (_points && !NSEqualPoints(_points.lastObject.pointValue, point)) {
        [_points addObject:[NSValue valueWithPoint:point]];
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    if (!_points.count) return;
    [self mouseDragged:event];
    NSArray *points = _points;
    _points = nil;
    if (self.commit) self.commit(self.tool, points, [self imageRect]);
    [self setNeedsDisplay:YES];
}
@end

@interface SnipOverlayWindow : NSWindow
@end
@implementation SnipOverlayWindow
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@interface SnipSelection : NSView
@property(nonatomic) NSImage *snapshot;
@property(nonatomic, copy) void (^finish)(NSRect selection);
@end

@implementation SnipSelection {
    BOOL _dragging;
    NSPoint _start;
    NSPoint _end;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)keyDown:(NSEvent *)event {
    if (event.keyCode == 53) [self cancelOperation:nil]; // Escape
    else [super keyDown:event];
}
- (BOOL)acceptsFirstMouse:(__unused NSEvent *)event { return YES; }

- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor];
}

- (void)drawRect:(__unused NSRect)dirtyRect {
    [self.snapshot drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationCopy
                     fraction:1 respectFlipped:YES hints:nil];
    if (_dragging) {
        DrawSelection(DragRect(_start, _end), self.bounds);
    } else {
        [[[NSColor blackColor] colorWithAlphaComponent:0.27] setFill];
        NSRectFillUsingOperation(self.bounds, NSCompositingOperationSourceOver);
        NSString *title = @"Drag to capture an area   ·   Esc to cancel";
        NSDictionary *style = @{NSFontAttributeName: [NSFont systemFontOfSize:14 weight:NSFontWeightMedium],
                                NSForegroundColorAttributeName: NSColor.whiteColor};
        NSSize size = [title sizeWithAttributes:style];
        NSRect pill = NSMakeRect(NSMidX(self.bounds) - size.width / 2 - 18, 54, size.width + 36, 36);
        [Ink(0x171C29, 0.96) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:10 yRadius:10] fill];
        [title drawAtPoint:NSMakePoint(NSMinX(pill) + 18, NSMidY(pill) - size.height / 2)
            withAttributes:style];
    }
}

- (void)mouseDown:(NSEvent *)event {
    _start = _end = [self convertPoint:event.locationInWindow fromView:nil];
    _dragging = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event {
    _end = ClampToRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds);
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    if (!_dragging) return;
    [self mouseDragged:event];
    _dragging = NO;
    NSRect selection = DragRect(_start, _end);
    if (selection.size.width >= 2 && selection.size.height >= 2 && self.finish) self.finish(selection);
}

- (void)cancelOperation:(__unused id)sender {
    if (self.finish) self.finish(NSZeroRect);
}

- (void)rightMouseDown:(__unused NSEvent *)event {
    [self cancelOperation:nil];
}
@end

static NSRect ImagePixels(NSRect selection, NSRect bounds, size_t width, size_t height) {
    CGFloat scaleX = width / NSWidth(bounds);
    CGFloat scaleY = height / NSHeight(bounds);
    CGFloat x = floor((NSMinX(selection) - NSMinX(bounds)) * scaleX);
    CGFloat y = floor((NSMinY(selection) - NSMinY(bounds)) * scaleY);
    CGFloat right = ceil((NSMaxX(selection) - NSMinX(bounds)) * scaleX);
    CGFloat bottom = ceil((NSMaxY(selection) - NSMinY(bounds)) * scaleY);
    return NSIntersectionRect(NSMakeRect(x, y, right - x, bottom - y), NSMakeRect(0, 0, width, height));
}

@interface SnipApp : NSObject <NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation>
- (instancetype)initWithIcon:(NSImage *)icon;
@end

@implementation SnipApp {
    NSImage *_appIcon;
    NSWindow *_window;
    SnipOverlayWindow *_overlay;
    SnipCanvas *_canvas;
    NSStatusItem *_statusItem;
    NSTextField *_status;
    NSTextField *_size;
    NSButton *_newSnip, *_undo, *_save, *_copy, *_copyDelete, *_delete;
    NSButton *_pen, *_highlight, *_crop;
    NSPopUpButton *_captureMode;
    SnipDocument *_document;
    uint32_t _width, _height;
    BOOL _capturing, _saving;
}

- (instancetype)initWithIcon:(NSImage *)icon {
    self = [super init];
    if (self) _appIcon = icon;
    return self;
}

- (void)dealloc {
    snip_free(_document);
}

- (NSMenuItem *)item:(NSString *)title action:(SEL)action key:(NSString *)key {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key];
    item.target = self;
    return item;
}

- (void)installMenus {
    NSMenu *main = [NSMenu new];
    NSMenu *app = [[NSMenu alloc] initWithTitle:@"Snipping Tool"];
    NSMenuItem *appItem = [NSMenuItem new];
    appItem.submenu = app;
    [main addItem:appItem];
    [app addItemWithTitle:@"About Snipping Tool" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Quit Snipping Tool" action:@selector(terminate:) keyEquivalent:@"q"];

    NSMenu *file = [[NSMenu alloc] initWithTitle:@"File"];
    NSMenuItem *fileItem = [NSMenuItem new];
    fileItem.submenu = file;
    [main addItem:fileItem];
    [file addItem:[self item:@"New Snip" action:@selector(captureRegion:) key:@"n"]];
    NSMenuItem *display = [self item:@"Capture Display" action:@selector(captureDisplay:) key:@"n"];
    display.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [file addItem:display];
    [file addItem:[self item:@"Save PNG…" action:@selector(save:) key:@"s"]];
    [file addItem:[self item:@"Close Window" action:@selector(closeEditor:) key:@"w"]];

    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
    NSMenuItem *editItem = [NSMenuItem new];
    editItem.submenu = edit;
    [main addItem:editItem];
    [edit addItem:[self item:@"Undo" action:@selector(undo:) key:@"z"]];
    [edit addItem:[self item:@"Copy Only" action:@selector(copyImage:) key:@"c"]];
    NSMenuItem *copyDelete = [self item:@"Copy & Delete" action:@selector(copyAndDelete:) key:@"c"];
    copyDelete.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [edit addItem:copyDelete];
    [edit addItem:[self item:@"Delete Snip" action:@selector(deleteImage:) key:@""]];
    NSApp.mainMenu = main;

    _statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    _statusItem.button.image = [NSImage imageWithSystemSymbolName:@"viewfinder" accessibilityDescription:@"Snipping Tool"];
    _statusItem.button.toolTip = @"Snipping Tool";
    NSMenu *statusMenu = [NSMenu new];
    [statusMenu addItem:[self item:@"New Snip" action:@selector(captureRegion:) key:@""]];
    [statusMenu addItem:[self item:@"Capture Display" action:@selector(captureDisplay:) key:@""]];
    [statusMenu addItem:[self item:@"Open Editor" action:@selector(showEditor:) key:@""]];
    [statusMenu addItem:NSMenuItem.separatorItem];
    [statusMenu addItemWithTitle:@"Quit Snipping Tool" action:@selector(terminate:) keyEquivalent:@""];
    _statusItem.menu = statusMenu;
}

- (NSButton *)button:(NSString *)title symbol:(NSString *)symbol action:(SEL)action {
    NSButton *button = [NSButton buttonWithTitle:title target:self action:action];
    button.bezelStyle = NSBezelStyleRounded;
    button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
    button.imagePosition = NSImageLeading;
    return button;
}

- (void)createWindow {
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 880, 590)
                                        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                  NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                          backing:NSBackingStoreBuffered defer:NO];
    _window.title = @"Snipping Tool";
    _window.minSize = NSMakeSize(790, 410);
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    [_window center];

    NSView *content = _window.contentView;
    _newSnip = [self button:@"New Snip" symbol:@"viewfinder" action:@selector(captureSelected:)];
    _newSnip.bezelColor = NSColor.controlAccentColor;
    _captureMode = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [_captureMode addItemsWithTitles:@[@"Region", @"Display"]];
    _captureMode.toolTip = @"Choose the capture mode";
    _pen = [self button:@"Pen" symbol:@"pencil.tip" action:@selector(selectPen:)];
    _highlight = [self button:@"Highlight" symbol:@"highlighter" action:@selector(selectHighlight:)];
    _crop = [self button:@"Crop" symbol:@"crop" action:@selector(selectCrop:)];
    for (NSButton *tool in @[_pen, _highlight, _crop]) [tool setButtonType:NSButtonTypePushOnPushOff];
    _undo = [self button:@"Undo" symbol:@"arrow.uturn.backward" action:@selector(undo:)];
    _save = [self button:@"Save PNG…" symbol:@"square.and.arrow.down" action:@selector(save:)];
    _copy = [self button:@"Copy Only" symbol:@"doc.on.doc" action:@selector(copyImage:)];
    NSButton *copyDelete = [self button:@"Copy & Delete" symbol:@"doc.on.clipboard" action:@selector(copyAndDelete:)];
    _delete = [self button:@"Delete" symbol:@"trash" action:@selector(deleteImage:)];

    NSStackView *bar = [NSStackView stackViewWithViews:@[_newSnip, _captureMode, _pen, _highlight, _crop, _undo]];
    [bar setCustomSpacing:20 afterView:_captureMode];
    bar.spacing = 8;
    NSStackView *actions = [NSStackView stackViewWithViews:@[_save, _copy, copyDelete, _delete]];
    actions.spacing = 8;

    _status = [NSTextField labelWithString:@"Choose a region or capture the display under your pointer."];
    _status.textColor = NSColor.secondaryLabelColor;
    _status.lineBreakMode = NSLineBreakByTruncatingTail;
    [_status setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    _size = [NSTextField labelWithString:@""];
    _size.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    _size.textColor = NSColor.secondaryLabelColor;
    [_size setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    _canvas = [SnipCanvas new];
    _canvas.accessibilityLabel = @"Screenshot editor";
    __weak typeof(self) weakSelf = self;
    _canvas.commit = ^(SnipTool tool, NSArray<NSValue *> *points, NSRect imageRect) {
        [weakSelf commitTool:tool points:points imageRect:imageRect];
    };

    for (NSView *view in @[bar, actions, _status, _size, _canvas]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [bar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
        [bar.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [bar.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-16],
        [_canvas.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:12],
        [_canvas.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [_canvas.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [actions.topAnchor constraintEqualToAnchor:_canvas.bottomAnchor constant:12],
        [actions.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [actions.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-12],
        [_size.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [_size.centerYAnchor constraintEqualToAnchor:actions.centerYAnchor],
        [_status.leadingAnchor constraintEqualToAnchor:actions.trailingAnchor constant:18],
        [_status.trailingAnchor constraintLessThanOrEqualToAnchor:_size.leadingAnchor constant:-12],
        [_status.centerYAnchor constraintEqualToAnchor:actions.centerYAnchor],
    ]];
    _copyDelete = copyDelete;
    [self refreshControls];
}

- (void)applicationDidFinishLaunching:(__unused NSNotification *)notification {
    if (_appIcon) NSApp.applicationIconImage = _appIcon;
    [self installMenus];
    [self createWindow];
    [self showEditor:nil];
}

- (BOOL)applicationShouldHandleReopen:(__unused NSApplication *)app hasVisibleWindows:(__unused BOOL)visible {
    [self showEditor:nil];
    return YES;
}

- (void)showEditor:(__unused id)sender {
    if (_capturing) return;
    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
}

- (void)closeEditor:(__unused id)sender {
    [_window performClose:nil];
}

- (void)refreshControls {
    BOOL editable = _document && !_capturing && !_saving;
    for (NSButton *button in @[_save, _copy, _copyDelete, _delete, _pen, _highlight, _crop]) {
        button.enabled = editable;
    }
    _undo.enabled = editable && snip_has_edits(_document);
    _newSnip.enabled = !_capturing && !_saving;
    _captureMode.enabled = _newSnip.enabled;
    _pen.state = _canvas.tool == SnipPen && editable ? NSControlStateValueOn : NSControlStateValueOff;
    _highlight.state = _canvas.tool == SnipHighlight && editable ? NSControlStateValueOn : NSControlStateValueOff;
    _crop.state = _canvas.tool == SnipCrop && editable ? NSControlStateValueOn : NSControlStateValueOff;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = item.action;
    if (action == @selector(captureRegion:) || action == @selector(captureDisplay:) ||
        action == @selector(showEditor:)) return !_capturing && !_saving;
    if (action == @selector(undo:)) return _undo.enabled;
    if (action == @selector(save:) || action == @selector(copyImage:) ||
        action == @selector(copyAndDelete:) || action == @selector(deleteImage:)) return _save.enabled;
    return YES;
}

- (void)refreshPreview {
    _canvas.image = _document ? Preview(_document, &_width, &_height) : nil;
    _size.stringValue = _document ? [NSString stringWithFormat:@"%u × %u", _width, _height] : @"";
    [self refreshControls];
}

- (void)captureSelected:(id)sender {
    if (_captureMode.indexOfSelectedItem == 1) [self captureDisplay:sender];
    else [self captureRegion:sender];
}

- (void)captureRegion:(__unused id)sender { [self capture:YES]; }
- (void)captureDisplay:(__unused id)sender { [self capture:NO]; }

- (void)capture:(BOOL)region {
    if (_capturing || _saving) return;
    if (!CGPreflightScreenCaptureAccess()) {
        BOOL allowed = CGRequestScreenCaptureAccess();
        if (!allowed) {
            [self showError:@"Screen recording permission needed"
                    detail:@"Allow Snipping Tool in System Settings → Privacy & Security → Screen & System Audio Recording. Then reopen the app and try again."];
            return;
        }
    }

    NSPoint pointer = NSEvent.mouseLocation;
    NSScreen *screen = NSScreen.mainScreen;
    for (NSScreen *candidate in NSScreen.screens) {
        if (NSPointInRect(pointer, candidate.frame)) {
            screen = candidate;
            break;
        }
    }
    NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
    if (!number) {
        [self showError:@"No display found" detail:@"Connect a display and try again."];
        return;
    }
    CGDirectDisplayID displayID = number.unsignedIntValue;
    _capturing = YES;
    _status.stringValue = @"Capturing…";
    [self refreshControls];
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES
                                                  completionHandler:^(SCShareableContent *content, NSError *error) {
        if (error) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self captureFailed:error.localizedDescription]; });
            return;
        }
        SCDisplay *display = nil;
        for (SCDisplay *candidate in content.displays) {
            if (candidate.displayID == displayID) { display = candidate; break; }
        }
        if (!display) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self captureFailed:@"The selected display is no longer available."]; });
            return;
        }
        NSMutableArray<SCRunningApplication *> *excluded = [NSMutableArray array];
        for (SCRunningApplication *application in content.applications) {
            if (application.processID == NSProcessInfo.processInfo.processIdentifier) {
                [excluded addObject:application];
            }
        }
        SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display
                                                   excludingApplications:excluded exceptingWindows:@[]];
        SCStreamConfiguration *config = [SCStreamConfiguration new];
        config.width = (size_t)llround(filter.contentRect.size.width * filter.pointPixelScale);
        config.height = (size_t)llround(filter.contentRect.size.height * filter.pointPixelScale);
        config.showsCursor = NO;
        [SCScreenshotManager captureImageWithFilter:filter configuration:config
                                  completionHandler:^(CGImageRef image, NSError *captureError) {
            if (image) CGImageRetain(image);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!image || captureError) {
                    [self captureFailed:captureError.localizedDescription ?: @"macOS did not return an image."];
                } else if (region) {
                    [self selectRegionOnScreen:screen image:image];
                } else {
                    [self acceptImage:image];
                }
                if (image) CGImageRelease(image);
            });
        }];
    }];
}

- (void)selectRegionOnScreen:(NSScreen *)screen image:(CGImageRef)image {
    BOOL available = NO;
    NSNumber *selected = screen.deviceDescription[@"NSScreenNumber"];
    for (NSScreen *candidate in NSScreen.screens) {
        if ([candidate.deviceDescription[@"NSScreenNumber"] isEqual:selected]) {
            screen = candidate;
            available = YES;
            break;
        }
    }
    if (!available) {
        [self captureFailed:@"The selected display is no longer available."];
        return;
    }
    NSRect frame = screen.frame;
    _overlay = [[SnipOverlayWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless
                                                     backing:NSBackingStoreBuffered defer:NO];
    _overlay.releasedWhenClosed = NO;
    _overlay.level = NSScreenSaverWindowLevel;
    _overlay.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                  NSWindowCollectionBehaviorFullScreenAuxiliary;
    SnipSelection *view = [[SnipSelection alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    view.snapshot = WrapImage(image);
    view.accessibilityLabel = @"Drag to select a screenshot region. Press Escape to cancel.";
    // Keep the original pixels for cropping, independent of the preview representation.
    id snapshot = (__bridge id)image;
    __weak typeof(self) weakSelf = self;
    __weak SnipSelection *weakView = view;
    view.finish = ^(NSRect selection) {
        SnipApp *app = weakSelf;
        SnipSelection *selectionView = weakView;
        if (!app || !selectionView) return;
        if (NSIsEmptyRect(selection)) {
            [app cancelSelection];
            return;
        }
        CGImageRef source = (__bridge CGImageRef)snapshot;
        CGRect pixels = NSRectToCGRect(ImagePixels(selection, selectionView.bounds,
                                                     CGImageGetWidth(source), CGImageGetHeight(source)));
        CGImageRef cropped = CGImageCreateWithImageInRect(source, pixels);
        if (cropped) {
            [app acceptImage:cropped];
            CGImageRelease(cropped);
        } else {
            [app captureFailed:@"The selected region could not be read."];
        }
    };
    _overlay.contentView = view;
    [NSApp activateIgnoringOtherApps:YES];
    [_overlay makeKeyAndOrderFront:nil];
    [_overlay makeFirstResponder:view];
}

- (void)closeOverlay {
    [_overlay orderOut:nil];
    _overlay = nil;
    _capturing = NO;
}

- (void)cancelSelection {
    [self closeOverlay];
    _status.stringValue = @"Capture canceled.";
    [self refreshControls];
    [self showEditor:nil];
}

- (void)captureFailed:(NSString *)detail {
    [self closeOverlay];
    _status.stringValue = @"Capture failed.";
    [self refreshControls];
    [self showError:@"Couldn’t capture the display" detail:detail];
}

- (void)acceptImage:(CGImageRef)image {
    SnipDocument *next = NewDocument(image);
    if (!next) {
        [self captureFailed:@"There was not enough memory to open the capture."];
        return;
    }
    [self closeOverlay];
    snip_free(_document);
    _document = next;
    _canvas.tool = SnipPen;
    _status.stringValue = @"Snip in memory";
    [self refreshPreview];
    [self showEditor:nil];
}

- (void)selectPen:(__unused id)sender { _canvas.tool = SnipPen; [self refreshControls]; }
- (void)selectHighlight:(__unused id)sender { _canvas.tool = SnipHighlight; [self refreshControls]; }
- (void)selectCrop:(__unused id)sender { _canvas.tool = SnipCrop; [self refreshControls]; }

- (void)commitTool:(SnipTool)tool points:(NSArray<NSValue *> *)points imageRect:(NSRect)imageRect {
    if (!_document || _capturing || _saving || NSIsEmptyRect(imageRect)) return;
    if (tool == SnipCrop) {
        NSRect rect = DragRect(points.firstObject.pointValue, points.lastObject.pointValue);
        if (rect.size.width < 2 || rect.size.height < 2) return;
        NSRect pixels = ImagePixels(rect, imageRect, _width, _height);
        if (!snip_crop(_document, (uint32_t)pixels.origin.x, (uint32_t)pixels.origin.y,
                       (uint32_t)pixels.size.width, (uint32_t)pixels.size.height)) return;
        _status.stringValue = @"Cropped";
    } else {
        CGFloat scaleX = _width / NSWidth(imageRect);
        CGFloat scaleY = _height / NSHeight(imageRect);
        NSMutableData *data = [NSMutableData dataWithLength:points.count * sizeof(SnipPoint)];
        SnipPoint *path = data.mutableBytes;
        for (NSUInteger index = 0; index < points.count; index++) {
            NSPoint point = points[index].pointValue;
            path[index] = (SnipPoint){(point.x - NSMinX(imageRect)) * scaleX,
                                      (point.y - NSMinY(imageRect)) * scaleY};
        }
        BOOL highlight = tool == SnipHighlight;
        snip_stroke(_document, path, points.count, scaleX * (highlight ? 7 : 2),
                    highlight ? highlightColor : penColor, highlight);
        _status.stringValue = @"Edited";
    }
    [self refreshPreview];
}

- (void)undo:(__unused id)sender {
    if (_undo.enabled && snip_undo(_document)) {
        _status.stringValue = @"Edit undone";
        [self refreshPreview];
    }
}

- (NSData *)png {
    SnipBuffer buffer = snip_png(_document);
    if (!buffer.bytes) return nil;
    return [[NSData alloc] initWithBytesNoCopy:buffer.bytes length:buffer.len
                           deallocator:^(__unused void *bytes, __unused NSUInteger length) {
        snip_buffer_free(buffer);
    }];
}

- (BOOL)copyPNG {
    if (!_copy.enabled) return NO;
    NSData *data = [self png];
    NSPasteboardItem *item = [NSPasteboardItem new];
    if (!data || ![item setData:data forType:NSPasteboardTypePNG]) {
        [self showError:@"Couldn’t prepare the image" detail:@"Try copying the snip again."];
        return NO;
    }
    NSPasteboard *clipboard = NSPasteboard.generalPasteboard;
    [clipboard clearContents];
    if (![clipboard writeObjects:@[item]]) {
        [self showError:@"Couldn’t copy the image" detail:@"Try copying the snip again."];
        return NO;
    }
    return YES;
}

- (void)copyImage:(__unused id)sender {
    if ([self copyPNG]) _status.stringValue = @"Copied to clipboard";
}

- (void)copyAndDelete:(__unused id)sender {
    if (![self copyPNG]) return;
    [self clearImageWithStatus:@"Copied · Cache cleared"];
}

- (void)deleteImage:(__unused id)sender {
    if (_delete.enabled) [self clearImageWithStatus:@"Snip deleted"];
}

- (void)clearImageWithStatus:(NSString *)status {
    snip_free(_document);
    _document = NULL;
    _status.stringValue = status;
    [self refreshPreview];
}

- (void)save:(__unused id)sender {
    if (!_save.enabled) return;
    [self showEditor:nil];
    NSData *data = [self png];
    if (!data) {
        [self showError:@"Couldn’t prepare the image" detail:@"Try saving the snip again."];
        return;
    }
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.allowedContentTypes = @[UTTypePNG];
    panel.nameFieldStringValue = @"Snip.png";
    _saving = YES;
    [self refreshControls];
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse result) {
        self->_saving = NO;
        [self refreshControls];
        if (result != NSModalResponseOK) return;
        NSError *error = nil;
        if ([data writeToURL:panel.URL options:NSDataWritingAtomic error:&error]) {
            self->_status.stringValue = [NSString stringWithFormat:@"Saved %@", panel.URL.lastPathComponent];
        } else {
            [self showError:@"Couldn’t save the snip" detail:error.localizedDescription];
        }
    }];
}

- (void)showError:(NSString *)title detail:(NSString *)detail {
    [self showEditor:nil];
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = detail ?: @"Try again.";
    [alert addButtonWithTitle:@"OK"];
    [alert beginSheetModalForWindow:_window completionHandler:nil];
}

@end

void snip_run_app(const uint8_t *icon_bytes, size_t icon_len) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSData *iconData = [NSData dataWithBytes:icon_bytes length:icon_len];
        NSImage *icon = [[NSImage alloc] initWithData:iconData];
        __attribute__((objc_precise_lifetime)) SnipApp *delegate = [[SnipApp alloc] initWithIcon:icon];
        app.delegate = delegate;
        [app run];
        app.delegate = nil;
    }
}
