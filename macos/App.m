#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <CoreText/CoreText.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "Bridge.h"
#include <math.h>

typedef NS_ENUM(NSInteger, SnipTool) { SnipPen, SnipHighlight, SnipArrow, SnipRectangle, SnipText, SnipCrop };
static const uint32_t inkColors[] = {0xF04468, 0x468CFF, 0x36C998, 0xFFE04B, 0xFFFFFF, 0x181B25};
static const NSInteger defaultHighlightIndex = 3;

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

static NSArray<NSValue *> *StrokePath(SnipTool tool, NSArray<NSValue *> *points, NSRect bounds) {
    if (tool != SnipRectangle && tool != SnipArrow) return points;

    NSPoint start = points.firstObject.pointValue;
    NSPoint end = points.lastObject.pointValue;
    if (tool == SnipRectangle) {
        if (fabs(end.x - start.x) < 2 || fabs(end.y - start.y) < 2) return @[];
        return @[points.firstObject, [NSValue valueWithPoint:NSMakePoint(end.x, start.y)],
                 points.lastObject, [NSValue valueWithPoint:NSMakePoint(start.x, end.y)], points.firstObject];
    }

    CGFloat dx = end.x - start.x;
    CGFloat dy = end.y - start.y;
    CGFloat length = hypot(dx, dy);
    if (length < 4) return @[];
    CGFloat head = MIN(length * 0.4, 17);
    NSPoint base = NSMakePoint(end.x - head * dx / length, end.y - head * dy / length);
    CGFloat wingX = -head * 0.53 * dy / length;
    CGFloat wingY = head * 0.53 * dx / length;
    NSPoint left = ClampToRect(NSMakePoint(base.x + wingX, base.y + wingY), bounds);
    NSPoint right = ClampToRect(NSMakePoint(base.x - wingX, base.y - wingY), bounds);
    return @[points.firstObject, points.lastObject, [NSValue valueWithPoint:left],
             points.lastObject, [NSValue valueWithPoint:right]];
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
@property(nonatomic) uint32_t inkColor;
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
    [self.window invalidateCursorRectsForView:self];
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
    if (self.image) {
        NSCursor *cursor = self.tool == SnipText ? NSCursor.IBeamCursor : NSCursor.crosshairCursor;
        [self addCursorRect:[self imageRect] cursor:cursor];
    }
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
        } else if (self.tool != SnipText) {
            NSArray<NSValue *> *stroke = StrokePath(self.tool, _points, imageRect);
            BOOL highlight = self.tool == SnipHighlight;
            CGFloat width = highlight ? 14 : 4;
            NSColor *ink = Ink(self.inkColor, highlight ? 0.35 : 1);
            if (stroke.count == 1) {
                [ink setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(start.x - width / 2, start.y - width / 2,
                                                                    width, width)] fill];
            } else if (stroke.count > 1) {
                [ink setStroke];
                NSBezierPath *path = [NSBezierPath bezierPath];
                path.lineWidth = width;
                path.lineCapStyle = NSLineCapStyleRound;
                path.lineJoinStyle = NSLineJoinStyleRound;
                [path moveToPoint:start];
                for (NSUInteger index = 1; index < stroke.count; index++) {
                    [path lineToPoint:stroke[index].pointValue];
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
    if (self.tool == SnipText) return;
    if (self.tool != SnipPen && self.tool != SnipHighlight && _points.count == 2) {
        [_points removeLastObject];
    }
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
- (void)captureRegion:(id)sender;
@end

static const EventHotKeyID CaptureHotKeyID = {0x536E6970, 1}; // Snip

static OSStatus CaptureHotKey(__unused EventHandlerCallRef next, EventRef event, void *context) {
    EventHotKeyID hotKey = {0};
    OSStatus status = GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID,
                                        NULL, sizeof(hotKey), NULL, &hotKey);
    if (status != noErr || hotKey.signature != CaptureHotKeyID.signature || hotKey.id != CaptureHotKeyID.id) {
        return eventNotHandledErr;
    }
    SnipApp *app = (__bridge SnipApp *)context;
    [app captureRegion:nil];
    return noErr;
}

// Keep the controls in dedicated rows, separate from the resizable canvas.
static NSView *ControlRow(NSArray<NSView *> *controls) {
    NSView *row = [NSView new];
    NSView *previous = nil;
    for (NSView *control in controls) {
        control.translatesAutoresizingMaskIntoConstraints = NO;
        [row addSubview:control];
        NSLayoutConstraint *leading = previous
            ? [control.leadingAnchor constraintEqualToAnchor:previous.trailingAnchor constant:8]
            : [control.leadingAnchor constraintEqualToAnchor:row.leadingAnchor];
        [NSLayoutConstraint activateConstraints:@[
            leading,
            [control.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        ]];
        previous = control;
    }
    [NSLayoutConstraint activateConstraints:@[
        [row.heightAnchor constraintEqualToConstant:30],
        [previous.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
    ]];
    return row;
}

@implementation SnipApp {
    NSImage *_appIcon;
    NSWindow *_window;
    SnipOverlayWindow *_overlay;
    SnipCanvas *_canvas;
    NSStatusItem *_statusItem;
    NSTextField *_status;
    NSTextField *_size;
    NSTextField *_toolHint;
    NSButton *_newSnip, *_undo, *_redo, *_save, *_copy, *_copyDelete, *_delete;
    NSArray<NSButton *> *_tools;
    NSPopUpButton *_captureMode, *_ink;
    NSInteger _inkIndex, _highlightIndex;
    EventHandlerRef _hotKeyHandler;
    EventHotKeyRef _hotKey;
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
    if (_hotKey) UnregisterEventHotKey(_hotKey);
    if (_hotKeyHandler) RemoveEventHandler(_hotKeyHandler);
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
    NSMenuItem *redo = [self item:@"Redo" action:@selector(redo:) key:@"z"];
    redo.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [edit addItem:redo];
    [edit addItem:NSMenuItem.separatorItem];
    for (NSButton *tool in _tools) {
        NSMenuItem *item = [self item:tool.title action:@selector(selectTool:) key:@""];
        item.tag = tool.tag;
        [edit addItem:item];
    }
    NSMenuItem *color = [[NSMenuItem alloc] initWithTitle:@"Color" action:NULL keyEquivalent:@""];
    color.submenu = [[NSMenu alloc] initWithTitle:@"Color"];
    for (NSInteger index = 0; index < _ink.numberOfItems; index++) {
        NSMenuItem *source = [_ink itemAtIndex:index];
        NSMenuItem *item = [self item:source.title action:@selector(selectMenuInk:) key:@""];
        item.tag = index;
        item.image = source.image;
        [color.submenu addItem:item];
    }
    [edit addItem:color];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItem:[self item:@"Copy Only" action:@selector(copyImage:) key:@"c"]];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [edit addItem:NSMenuItem.separatorItem];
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

- (NSButton *)tool:(SnipTool)tool title:(NSString *)title symbol:(NSString *)symbol {
    NSButton *button = [self button:title symbol:symbol action:@selector(selectTool:)];
    [button setButtonType:NSButtonTypePushOnPushOff];
    button.tag = tool;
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
    _tools = @[
        [self tool:SnipPen title:@"Pen" symbol:@"pencil.tip"],
        [self tool:SnipHighlight title:@"Highlight" symbol:@"highlighter"],
        [self tool:SnipArrow title:@"Arrow" symbol:@"arrow.up.right"],
        [self tool:SnipRectangle title:@"Rectangle" symbol:@"rectangle"],
        [self tool:SnipText title:@"Add Text" symbol:@"textformat"],
        [self tool:SnipCrop title:@"Crop" symbol:@"crop"],
    ];
    _ink = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [_ink addItemsWithTitles:@[@"Pink", @"Blue", @"Green", @"Yellow", @"White", @"Black"]];
    for (NSInteger index = 0; index < _ink.numberOfItems; index++) {
        NSImage *swatch = [NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:nil];
        NSImageSymbolConfiguration *tint = [NSImageSymbolConfiguration
            configurationWithPaletteColors:@[Ink(inkColors[index], 1)]];
        [_ink itemAtIndex:index].image = [swatch imageWithSymbolConfiguration:tint];
    }
    _ink.target = self;
    _ink.action = @selector(selectInk:);
    _ink.toolTip = @"Choose the color for the next annotation";
    _ink.accessibilityLabel = @"Annotation color";
    _highlightIndex = defaultHighlightIndex;
    NSTextField *colorLabel = [NSTextField labelWithString:@"Color"];
    colorLabel.textColor = NSColor.secondaryLabelColor;
    _undo = [self button:@"Undo" symbol:@"arrow.uturn.backward" action:@selector(undo:)];
    _redo = [self button:@"Redo" symbol:@"arrow.uturn.forward" action:@selector(redo:)];
    _save = [self button:@"Save PNG…" symbol:@"square.and.arrow.down" action:@selector(save:)];
    _copy = [self button:@"Copy Only" symbol:@"doc.on.doc" action:@selector(copyImage:)];
    NSButton *copyDelete = [self button:@"Copy & Delete" symbol:@"doc.on.clipboard" action:@selector(copyAndDelete:)];
    _delete = [self button:@"Delete" symbol:@"trash" action:@selector(deleteImage:)];

    _toolHint = [NSTextField labelWithString:@""];
    _toolHint.textColor = NSColor.secondaryLabelColor;
    _toolHint.lineBreakMode = NSLineBreakByTruncatingTail;
    [_toolHint setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                         forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSView *bar = ControlRow(@[_newSnip, _captureMode, _undo, _redo, _toolHint]);
    NSMutableArray<NSView *> *toolControls = [NSMutableArray array];
    [toolControls addObjectsFromArray:_tools];
    [toolControls addObjectsFromArray:@[colorLabel, _ink]];
    NSView *tools = ControlRow(toolControls);
    NSView *actions = ControlRow(@[_save, _copy, copyDelete, _delete]);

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

    for (NSView *view in @[bar, tools, actions, _status, _size, _canvas]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [bar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
        [bar.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [bar.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-16],
        [tools.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:7],
        [tools.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [tools.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-16],
        [_canvas.topAnchor constraintEqualToAnchor:tools.bottomAnchor constant:12],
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
    [self createWindow];
    [self installMenus];
    [self installCaptureHotKey];
    [self showEditor:nil];
}

- (void)installCaptureHotKey {
    EventTypeSpec event = {kEventClassKeyboard, kEventHotKeyPressed};
    EventTargetRef target = GetApplicationEventTarget();
    OSStatus status = InstallEventHandler(target, CaptureHotKey, 1, &event, (__bridge void *)self, &_hotKeyHandler);
    if (status == noErr) {
        status = RegisterEventHotKey(kVK_ANSI_S, cmdKey | shiftKey, CaptureHotKeyID, target,
                                     kEventHotKeyExclusive, &_hotKey);
    }
    if (status == noErr) {
        _newSnip.toolTip = @"Press ⌘⇧S from any app to capture a region";
        _statusItem.button.toolTip = @"Snipping Tool · ⌘⇧S";
    } else {
        _status.stringValue = @"Couldn’t register ⌘⇧S.";
        _newSnip.toolTip = @"The global ⌘⇧S shortcut is unavailable";
        _statusItem.button.toolTip = _newSnip.toolTip;
    }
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
    for (NSButton *button in @[_save, _copy, _copyDelete, _delete]) button.enabled = editable;
    for (NSButton *button in _tools) {
        button.enabled = editable;
        button.state = editable && button.tag == _canvas.tool ? NSControlStateValueOn : NSControlStateValueOff;
    }
    _ink.enabled = editable && _canvas.tool != SnipCrop;
    NSInteger inkIndex = _canvas.tool == SnipHighlight ? _highlightIndex : _inkIndex;
    [_ink selectItemAtIndex:inkIndex];
    _canvas.inkColor = inkColors[inkIndex];
    if (!_document) {
        _toolHint.stringValue = @"Take a snip to enable editing";
    } else if (_canvas.tool == SnipText) {
        _toolHint.stringValue = @"Click the image where the text should go";
    } else if (_canvas.tool == SnipCrop) {
        _toolHint.stringValue = @"Drag to select the area to keep";
    } else {
        _toolHint.stringValue = @"Choose a color, then drag on the image";
    }
    _undo.enabled = editable && snip_has_edits(_document);
    _redo.enabled = editable && snip_can_redo(_document);
    _newSnip.enabled = !_capturing && !_saving;
    _captureMode.enabled = _newSnip.enabled;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = item.action;
    if (action == @selector(captureRegion:) || action == @selector(captureDisplay:) ||
        action == @selector(showEditor:)) return !_capturing && !_saving;
    NSResponder *sheetResponder = _window.attachedSheet.firstResponder;
    if (sheetResponder) {
        if (action == @selector(undo:)) return sheetResponder.undoManager.canUndo;
        if (action == @selector(redo:)) return sheetResponder.undoManager.canRedo;
        if (action == @selector(copyImage:)) return [sheetResponder respondsToSelector:@selector(copy:)];
        return NO;
    }
    if (action == @selector(undo:)) return _undo.enabled;
    if (action == @selector(redo:)) return _redo.enabled;
    if (action == @selector(selectTool:)) {
        item.state = item.tag == _canvas.tool ? NSControlStateValueOn : NSControlStateValueOff;
        return _save.enabled;
    }
    if (action == @selector(selectMenuInk:)) {
        item.state = item.tag == _ink.indexOfSelectedItem ? NSControlStateValueOn : NSControlStateValueOff;
        return _ink.enabled;
    }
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
    if (_capturing || _saving || _window.attachedSheet) return;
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
            dispatch_async(dispatch_get_main_queue(), ^{ [self handleCaptureError:error]; });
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
                if (captureError) {
                    [self handleCaptureError:captureError];
                } else if (!image) {
                    [self captureFailed:@"macOS did not return an image."];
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

- (void)handleCaptureError:(NSError *)error {
    if (![error.domain isEqualToString:SCStreamErrorDomain] || error.code != SCStreamErrorUserDeclined) {
        NSString *detail = [NSString stringWithFormat:@"%@ (%@ %ld)", error.localizedDescription,
                            error.domain, (long)error.code];
        [self captureFailed:detail];
        return;
    }
    [self closeOverlay];
    _status.stringValue = @"Screen recording access needed.";
    [self refreshControls];
    [self showError:@"macOS declined the screen capture"
            detail:@"Open Screen Recording settings and allow Snipping Tool. If it is already on, quit this app, turn its permission off and back on, then reopen the same .app."
      openSettings:YES];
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

- (void)selectTool:(id)sender {
    if (!_save.enabled) return;
    _canvas.tool = (SnipTool)[sender tag];
    [self refreshControls];
}

- (void)selectInk:(NSPopUpButton *)sender {
    [self setInkIndex:sender.indexOfSelectedItem];
}

- (void)selectMenuInk:(NSMenuItem *)sender {
    [self setInkIndex:sender.tag];
}

- (void)setInkIndex:(NSInteger)index {
    if (!_ink.enabled || index < 0 || index >= _ink.numberOfItems) return;
    if (_canvas.tool == SnipHighlight) _highlightIndex = index;
    else _inkIndex = index;
    [self refreshControls];
}

- (void)commitTool:(SnipTool)tool points:(NSArray<NSValue *> *)points imageRect:(NSRect)imageRect {
    if (!_document || _capturing || _saving || _window.attachedSheet || NSIsEmptyRect(imageRect)) return;
    CGFloat scaleX = _width / NSWidth(imageRect);
    CGFloat scaleY = _height / NSHeight(imageRect);
    if (tool == SnipText) {
        NSPoint point = points.firstObject.pointValue;
        NSPoint origin = NSMakePoint((point.x - NSMinX(imageRect)) * scaleX,
                                     (point.y - NSMinY(imageRect)) * scaleY);
        [self promptForTextAt:origin fontSize:MIN(128, MAX(10, 20 * scaleX))];
        return;
    }
    if (tool == SnipCrop) {
        NSRect rect = DragRect(points.firstObject.pointValue, points.lastObject.pointValue);
        if (rect.size.width < 2 || rect.size.height < 2) return;
        NSRect pixels = ImagePixels(rect, imageRect, _width, _height);
        if (!snip_crop(_document, (uint32_t)pixels.origin.x, (uint32_t)pixels.origin.y,
                       (uint32_t)pixels.size.width, (uint32_t)pixels.size.height)) return;
        _status.stringValue = @"Cropped";
    } else {
        NSArray<NSValue *> *stroke = StrokePath(tool, points, imageRect);
        if (stroke.count == 0) return;
        NSMutableData *data = [NSMutableData dataWithLength:stroke.count * sizeof(SnipPoint)];
        SnipPoint *path = data.mutableBytes;
        for (NSUInteger index = 0; index < stroke.count; index++) {
            NSPoint point = stroke[index].pointValue;
            path[index] = (SnipPoint){(point.x - NSMinX(imageRect)) * scaleX,
                                      (point.y - NSMinY(imageRect)) * scaleY};
        }
        BOOL highlight = tool == SnipHighlight;
        snip_stroke(_document, path, stroke.count, scaleX * (highlight ? 7 : 2),
                    _canvas.inkColor, highlight);
        _status.stringValue = @"Edited";
    }
    [self refreshPreview];
}

- (void)promptForTextAt:(NSPoint)origin fontSize:(CGFloat)fontSize {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Add Text";
    [alert addButtonWithTitle:@"Add"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    field.placeholderString = @"Enter annotation";
    field.usesSingleLineMode = YES;
    field.accessibilityLabel = @"Annotation text";
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    uint32_t color = _canvas.inkColor;
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn) return;
        NSString *text = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (text.length) [self addText:text at:origin fontSize:fontSize color:color];
    }];
}

- (void)addText:(NSString *)text at:(NSPoint)origin fontSize:(CGFloat)fontSize color:(uint32_t)color {
    if (!_document) return;
    NSDictionary *attributes = @{
        NSFontAttributeName: [NSFont systemFontOfSize:fontSize weight:NSFontWeightSemibold],
        (__bridge NSString *)kCTForegroundColorAttributeName: (__bridge id)Ink(color, 1).CGColor,
    };
    NSAttributedString *label = [[NSAttributedString alloc] initWithString:text attributes:attributes];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)label);
    CGRect bounds = CTLineGetImageBounds(line, NULL);
    if (CGRectIsEmpty(bounds) || CGRectIsInfinite(bounds)) {
        CFRelease(line);
        return;
    }

    uint32_t width = (uint32_t)MIN(_width, ceil(bounds.size.width) + 2);
    uint32_t height = (uint32_t)MIN(_height, ceil(bounds.size.height) + 2);
    uint32_t x = MIN((uint32_t)origin.x, _width - width);
    uint32_t y = MIN((uint32_t)origin.y, _height - height);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, (size_t)width * 4, space,
                                                  kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (context) {
        CGContextClearRect(context, CGRectMake(0, 0, width, height));
        CGContextSetTextPosition(context, 1 - CGRectGetMinX(bounds), height - 1 - CGRectGetMaxY(bounds));
        CTLineDraw(line, context);
        if (snip_overlay(_document, x, y, width, height, CGBitmapContextGetData(context))) {
            _status.stringValue = @"Text added";
            [self refreshPreview];
        }
        CGContextRelease(context);
    }
    CFRelease(line);
}

- (void)undo:(__unused id)sender {
    if (_window.attachedSheet) {
        [_window.attachedSheet.firstResponder.undoManager undo];
        return;
    }
    if (_undo.enabled && snip_undo(_document)) {
        _status.stringValue = @"Edit undone";
        [self refreshPreview];
    }
}

- (void)redo:(__unused id)sender {
    if (_window.attachedSheet) {
        [_window.attachedSheet.firstResponder.undoManager redo];
        return;
    }
    if (_redo.enabled && snip_redo(_document)) {
        _status.stringValue = @"Edit restored";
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

- (void)copyImage:(id)sender {
    if (_window.attachedSheet) {
        [_window.attachedSheet.firstResponder tryToPerform:@selector(copy:) with:sender];
        return;
    }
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
    [self showError:title detail:detail openSettings:NO];
}

- (void)showError:(NSString *)title detail:(NSString *)detail openSettings:(BOOL)openSettings {
    [self showEditor:nil];
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = detail ?: @"Try again.";
    if (openSettings) [alert addButtonWithTitle:@"Open Screen Recording Settings"];
    [alert addButtonWithTitle:@"OK"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (openSettings && response == NSAlertFirstButtonReturn) {
            NSURL *settings = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"];
            [NSWorkspace.sharedWorkspace openURL:settings];
        }
    }];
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
