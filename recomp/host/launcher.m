// The launch window: the Controls, then a group for each kind of setting (Display, Multiplayer, Key Guide, Updates);
// choices are remembered in <data>/launcher.plist, then Play. Dressed as the game is: its intro (Delta Force 2), its own
// screens and Steam's key art and screenshots drifting and crossfading behind it, smoke rolling, dust drifting, far guns
// flashing and tracers crossing the sky, the game's logo, an operator in a gun-sight's frame (night-vision lines, a scan
// sweeping), dark olive plates with the menus' green (amber in Delta Force 2) corner brackets.
// The art is made at install time (tools/df_art.py) into <data>/art, with a copy in the app's Resources/art:
//   logo.png, backdrop.jpg, shot.jpg   Steam's logo, library background and a screenshot (or the game's own menu)
//   scene-<n>.png/jpg                   the game's own screens; Delta Force 2's intro (with ffmpeg)
//   portrait.png/jpg, store-portrait.jpg, store-shot-<n>.jpg   the portrait (the game's; Steam's capsule) and screenshots
// Nothing from the game is stored in this project; without the art the window writes the title in plain colours.
// The renderer (Colors: 256 / 16 Million / Hardware) and the in-game resolution stay in the game's own settings screen.
// Development: DS_LAUNCHER_SHOT=<png> renders the window (twice its size) and returns (DS_LAUNCHER_OPEN=<group> that
// group's panel open, DS_LAUNCHER_PICK=<controls> a Controls choice, DS_LAUNCHER_APPLY=1 the Controls written as Play
// would, DS_LAUNCHER_FOCUS=<n>, DS_LAUNCHER_TIME=<s> the animation's clock, DS_LAUNCHER_ART=<folder> the art from
// there only, DS_LAUNCHER_TIMING=1 what a frame costs, or frames a second in the window); DS_LAUNCHER_HOME=<folder>
// the launcher's settings and art from there instead of the data folder; DS_LAUNCHER_PLAY=1 presses Play.
#import <AppKit/AppKit.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#include "../runtime/edition.h"
#include "crash_log.h"

// ---------------------------------------------------------------- settings
typedef struct { NSString *value, *label, *note; } Choice;
@interface DSRow : NSObject
@property NSString *title; @property NSArray<NSDictionary *> *choices; @property NSInteger index;
@property (copy) void (^didStep)(NSInteger previous);
@property (copy) void (^activate)(void);     /* a row that runs something instead of cycling (Updates) */
@property (copy) BOOL (^shown)(void);        /* a row shown only for some choices (Online Server's); nil: always */
@end
@implementation DSRow @end

static NSColor *rgb(double r, double g, double b, double a) { return [NSColor colorWithSRGBRed:r green:g blue:b alpha:a]; }
#ifdef DF2_EDITION                                   /* Delta Force 2's amber menus, Delta Force's green ones */
static NSColor *gold(void) { return rgb(0.98, 0.72, 0.22, 1); }
static NSColor *ember(double a) { return rgb(1.00, 0.55, 0.12, a); }  /* a muzzle's flash */
#else
static NSColor *gold(void) { return rgb(0.52, 0.92, 0.40, 1); }
static NSColor *ember(double a) { return rgb(1.00, 0.62, 0.20, a); }
#endif
static NSColor *parchment(void) { return rgb(0.93, 0.93, 0.88, 1); }
static NSColor *dim(void) { return rgb(0.64, 0.66, 0.60, 1); }
static NSColor *blood(double a) { return rgb(0.20, 0.22, 0.14, a); } /* olive drab */
static NSFont *cp(CGFloat size, BOOL bold)                            /* the menus' condensed stencil capitals */
{
    NSFont *f = [NSFont fontWithName:bold ? @"DINCondensed-Bold" : @"DINAlternate-Bold" size:bold ? size * 1.18 : size];
    return f ?: [NSFont systemFontOfSize:size weight:bold ? NSFontWeightBold : NSFontWeightRegular];
}
static NSFont *book(CGFloat size, BOOL italic)   /* the blurb and the notes: a briefing's condensed type */
{
    return [NSFont fontWithName:italic ? @"AvenirNextCondensed-MediumItalic" : @"AvenirNextCondensed-Regular" size:size * 1.05] ?: [NSFont systemFontOfSize:size];
}
static double hash01(double x) { double s = sin(x * 12.9898) * 43758.5453; return s - floor(s); }   /* a fixed random number in 0..1 */

// ---------------------------------------------------------------- pictures
/* an image drawn to fill r (cropped to its shape), zoomed by z about a point (fx, fy in 0..1 of the picture, from the top) */
static NSImageInterpolation fill_interp = NSImageInterpolationHigh;   /* (the moving backdrop: Medium, cheaper per frame) */
static void draw_fill_z(NSImage *img, NSRect r, CGFloat alpha, CGFloat z, CGFloat fx, CGFloat fy)
{
    if (!img) return; NSSize s = img.size; if (s.width <= 0 || s.height <= 0) return;
    CGFloat k = MAX(r.size.width / s.width, r.size.height / s.height) * z, w = r.size.width / k, h = r.size.height / k;
    CGFloat x = (s.width - w) * fx, y = (s.height - h) * (1 - fy);                      /* (image space is bottom-up) */
    [img drawInRect:r fromRect:NSMakeRect(x, y, w, h) operation:NSCompositingOperationSourceOver fraction:alpha respectFlipped:YES hints:@{NSImageHintInterpolation: @(fill_interp)}];
}
/* a picture of size points at scale pixels per point, drawn by draw() the way the window draws (top-down) */
static NSImage *offscreen(NSSize size, CGFloat scale, void (^draw)(void))
{
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)ceil(size.width * scale) pixelsHigh:(NSInteger)ceil(size.height * scale)
                                                                 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep = [rep bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.sRGBColorSpace] ?: rep;   /* (as the window's: no conversion per frame) */
    rep.size = size;
    CGContextRef cg = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep].CGContext;
    [NSGraphicsContext saveGraphicsState];
    CGContextTranslateCTM(cg, 0, size.height); CGContextScaleCTM(cg, 1, -1);
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithCGContext:cg flipped:YES]];
    draw();
    [NSGraphicsContext restoreGraphicsState];
    NSImage *img = [[NSImage alloc] initWithSize:size]; [img addRepresentation:rep];
    return img;
}
/* a picture made ready to draw every frame: decoded once, at most maxw pixels wide */
static NSImage *ready(NSImage *img, CGFloat maxw)
{
    if (!img || img.size.width < 16) return nil;
    NSSize s = img.size; NSInteger pw = 0, ph = 0;                     /* (its pixels: a JPEG at 300 dpi is small in points) */
    for (NSImageRep *r in img.representations) if (r.pixelsWide > pw) { pw = r.pixelsWide; ph = r.pixelsHigh; }
    if (pw > 0 && ph > 0) s = NSMakeSize(pw, ph);
    CGFloat k = MIN(1.0, maxw / s.width);
    return offscreen(NSMakeSize(round(s.width * k), round(s.height * k)), 1, ^{
        [img drawInRect:NSMakeRect(0, 0, round(s.width * k), round(s.height * k)) fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES
                  hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}]; });
}

// ---------------------------------------------------------------- the view
/* The window, dressed as the game is: its intro, its own screens and the store's key art and screenshots drifting and
 * crossfading behind it, smoke rolling and dust drifting, far guns flashing on the horizon, its logo, an operator in a
 * gun-sight's frame (night-vision lines, range ticks), dark plates with the menus' green (amber in Delta Force 2) corner
 * brackets. The Controls row is a card per scheme; each group of settings is a tile (Display, Multiplayer, Key Guide,
 * Updates) that opens as a panel over the window, with Back where Quit was. */
@interface DSSection : NSObject
@property NSString *title; @property NSArray<DSRow *> *rows; @property NSString *caption;   /* (caption: a paragraph under the rows) */
@property (copy) void (^activate)(void); @property (copy) NSString *(^summary)(void);
@end
@implementation DSSection @end

@interface DSLaunchView : NSView
@property NSArray<DSRow *> *top; @property NSArray<DSSection *> *sections; @property NSInteger open;   /* the open group, -1 none */
@property NSInteger focus; @property NSInteger hover; @property NSInteger pressed; @property BOOL keyed;   /* keyed: the focus ring shows */
@property NSImage *banner, *stone, *logo, *wood, *woodHover, *woodDown; @property NSString *note;
@property NSArray<NSImage *> *scenes, *cards; @property NSImage *portrait; @property CGFloat portraitFx, portraitFy, portraitZ;
@property double t; @property NSMutableDictionary *cache; @property NSInteger artGen;   /* pictures drawn once (cleared when the art changes) */
@property (copy) void (^onPlay)(void); @property (copy) void (^onQuit)(void); @property (copy) void (^onChange)(void);
@property (copy) void (^onSaves)(void); @property (copy) void (^onFiles)(void); @property NSString *place, *maker, *blurb;
@end

/* hit codes: rows in an open group 10*row + 0 (left arrow) / 1 (value) / 2 (right arrow); the cards, the tiles */
enum { HIT_NONE = -1, HIT_PLAY = 100, HIT_QUIT = 101, HIT_BACK = 102, HIT_SAVES = 103, HIT_FILES = 104, HIT_SECTION = 200, HIT_CARD = 300 };
/* the keyboard's places at the top level: the cards (0), the tiles (1..), then Saves, Game Files, Quit, Play */
enum { NBOTTOM = 4 };

@implementation DSLaunchView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (NSArray<DSRow *> *)rows
{
    if (self.open < 0) return self.top;
    NSMutableArray *a = [NSMutableArray array];                       /* the open group's rows shown now */
    for (DSRow *r in self.sections[self.open].rows) if (!r.shown || r.shown()) [a addObject:r];
    return a;
}
- (void)clampFocus { NSInteger n = (NSInteger)self.rows.count; if (self.focus >= n) self.focus = MAX(0, n - 1); }
- (NSInteger)firstTile { return (NSInteger)self.top.count; }
- (NSInteger)firstBottom { return (NSInteger)self.top.count + (NSInteger)self.sections.count; }
- (NSInteger)items { return self.open >= 0 ? (NSInteger)self.rows.count : self.firstBottom + NBOTTOM; }   /* what the keyboard moves between */
/* ---- layout (points; the view is 980 x 660) ---- */
- (CGFloat)scale { return self.window ? self.window.backingScaleFactor : 2; }
- (NSRect)titleBox { return NSMakeRect(48, 8, 504, 176); }
- (NSRect)portraitRect { return NSMakeRect(self.bounds.size.width - 48 - 300, 50, 300, 372); }
- (NSRect)cardRect:(NSInteger)k { NSInteger n = MAX(1, (NSInteger)self.top.firstObject.choices.count); CGFloat gap = 14, w = (504 - (n - 1) * gap) / n; return NSMakeRect(48 + k * (w + gap), 300, w, 122); }
- (NSRect)sectionRect:(NSInteger)i { NSInteger n = MAX(1, (NSInteger)self.sections.count); CGFloat gap = 12, w = (self.bounds.size.width - 96 - (n - 1) * gap) / n; return NSMakeRect(48 + i * (w + gap), 462, w, 84); }
- (NSRect)savesRect { return NSMakeRect(48, 576, 112, 40); }
- (NSRect)filesRect { return NSMakeRect(48 + 122, 576, 136, 40); }
- (NSRect)playRect { CGFloat W = self.bounds.size.width; return NSMakeRect(W - 48 - 236, 566, 236, 58); }
- (NSRect)quitRect { CGFloat W = self.bounds.size.width; return NSMakeRect(W - 48 - 236 - 14 - 176, 568, 176, 54); }
- (NSRect)flyRect { NSRect b = self.bounds; return NSMakeRect(48, 34, b.size.width - 96, 516); }   /* an open group's panel, above Back and Play */
- (NSRect)rowRect:(NSInteger)k { NSRect f = self.flyRect; return NSMakeRect(f.origin.x + 44, f.origin.y + 80 + 68 * k, f.size.width - 88, 60); }
- (NSRect)arrow:(NSInteger)k right:(BOOL)right { NSRect r = [self rowRect:k]; return NSMakeRect(right ? NSMaxX(r) - 34 : NSMaxX(r) - 340, r.origin.y + 4, 30, 30); }
- (NSRect)valueRect:(NSInteger)k { NSRect r = [self rowRect:k]; return NSMakeRect(NSMaxX(r) - 304, r.origin.y + 7, 266, 30); }
/* the rect of a keyboard place at the top level */
- (NSRect)placeRect:(NSInteger)f
{
    if (f < self.firstTile) return NSUnionRect([self cardRect:0], [self cardRect:(NSInteger)self.top.firstObject.choices.count - 1]);
    if (f < self.firstBottom) return [self sectionRect:f - self.firstTile];
    switch (f - self.firstBottom) { case 0: return self.savesRect; case 1: return self.filesRect; case 2: return self.quitRect; default: return self.playRect; }
}
- (NSInteger)hit:(NSPoint)p
{
    if (NSPointInRect(p, self.playRect)) return HIT_PLAY;
    if (NSPointInRect(p, self.quitRect)) return self.open >= 0 ? HIT_BACK : HIT_QUIT;
    if (self.open < 0) {
        if (NSPointInRect(p, self.savesRect)) return HIT_SAVES;
        if (NSPointInRect(p, self.filesRect)) return HIT_FILES;
        for (NSInteger i = 0; i < (NSInteger)self.sections.count; i++) if (NSPointInRect(p, [self sectionRect:i])) return HIT_SECTION + i;
        for (NSInteger k = 0; k < (NSInteger)self.top.firstObject.choices.count; k++) if (NSPointInRect(p, [self cardRect:k])) return HIT_CARD + k;
        return HIT_NONE;
    }
    for (NSInteger k = 0; k < (NSInteger)self.rows.count; k++) {
        if (NSPointInRect(p, [self arrow:k right:NO])) return 10 * k;
        if (NSPointInRect(p, [self arrow:k right:YES])) return 10 * k + 2;
        if (NSPointInRect(p, [self valueRect:k])) return 10 * k + 1;
    }
    if (!NSPointInRect(p, self.flyRect)) return HIT_BACK;            /* a click outside the panel closes it */
    return HIT_NONE;
}
- (void)openSection:(NSInteger)i
{
    DSSection *s = self.sections[i]; self.focus = self.firstTile + i;
    if (s.activate) { s.activate(); self.needsDisplay = YES; return; }
    self.open = i; self.focus = 0; self.hover = HIT_NONE; self.needsDisplay = YES;
}
- (void)closeSection { if (self.open < 0) return; self.focus = self.firstTile + self.open; self.open = -1; self.hover = HIT_NONE; self.needsDisplay = YES; }
- (void)chooseCard:(NSInteger)k
{
    DSRow *r = self.top.firstObject; if (!r || k == r.index) return;
    NSInteger previous = r.index; r.index = k; self.needsDisplay = YES;
    if (r.didStep) r.didStep(previous);
    if (self.onChange) self.onChange();
}
- (void)updateTrackingAreas
{
    for (NSTrackingArea *t in self.trackingAreas) [self removeTrackingArea:t];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseMoved:(NSEvent *)e { NSInteger h = [self hit:[self convertPoint:e.locationInWindow fromView:nil]]; if (h != self.hover) { self.hover = h; self.needsDisplay = YES; } }
- (void)mouseDown:(NSEvent *)e { self.pressed = [self hit:[self convertPoint:e.locationInWindow fromView:nil]]; self.keyed = NO; self.needsDisplay = YES; }
- (void)mouseUp:(NSEvent *)e
{
    NSInteger h = [self hit:[self convertPoint:e.locationInWindow fromView:nil]], p = self.pressed; self.pressed = HIT_NONE; self.needsDisplay = YES;
    if (h != p || h == HIT_NONE) return;
    [self press:h];
}
- (void)press:(NSInteger)h
{
    if (h == HIT_PLAY) { if (self.onPlay) self.onPlay(); return; }
    if (h == HIT_QUIT) { if (self.onQuit) self.onQuit(); return; }
    if (h == HIT_BACK) { [self closeSection]; return; }
    if (h == HIT_SAVES) { if (self.onSaves) self.onSaves(); return; }
    if (h == HIT_FILES) { if (self.onFiles) self.onFiles(); return; }
    if (h >= HIT_CARD) { self.focus = 0; [self chooseCard:h - HIT_CARD]; return; }
    if (h >= HIT_SECTION) { [self openSection:h - HIT_SECTION]; return; }
    NSInteger k = h / 10; self.focus = k;
    if (self.rows[k].activate) { self.rows[k].activate(); [self clampFocus]; self.needsDisplay = YES; return; }
    [self step:k by:(h % 10 == 0) ? -1 : 1];
}
- (void)step:(NSInteger)k by:(NSInteger)dir
{
    DSRow *r = self.rows[k]; NSInteger n = (NSInteger)r.choices.count;
    if (r.activate) { r.activate(); [self clampFocus]; self.needsDisplay = YES; return; }
    NSInteger previous = r.index; r.index = (r.index + dir + n) % n; self.needsDisplay = YES;
    if (r.didStep) r.didStep(previous);
    if (self.onChange) self.onChange();
    [self clampFocus];
}
/* one step from the keyboard or a controller. An open group: up and down move between its rows, left and right change
 * the row. The top level: the cards (left and right choose), the tiles and the buttons along their rows (round), up and
 * down to the nearest of the next row. Return: the cards play, a tile opens, a button presses. */
enum { NAV_LEFT = 1, NAV_RIGHT, NAV_UP, NAV_DOWN, NAV_OK, NAV_BACK, NAV_PLAY };
- (void)nav:(int)n
{
    self.keyed = YES; self.needsDisplay = YES;
    if (n == NAV_PLAY) { if (self.onPlay) self.onPlay(); return; }
    if (self.open >= 0) {
        NSInteger rc = (NSInteger)self.rows.count;
        switch (n) {
        case NAV_BACK: [self closeSection]; return;
        case NAV_UP: self.focus = (self.focus + rc - 1) % rc; return;
        case NAV_DOWN: self.focus = (self.focus + 1) % rc; return;
        case NAV_LEFT: case NAV_RIGHT: [self step:self.focus by:n == NAV_LEFT ? -1 : 1]; return;
        case NAV_OK: if (self.rows[self.focus].activate) { self.rows[self.focus].activate(); return; } [self closeSection]; return;
        }
        return;
    }
    NSInteger f = self.focus, t0 = self.firstTile, b0 = self.firstBottom, end = b0 + NBOTTOM;
    int row = f < t0 ? 0 : f < b0 ? 1 : 2;
    switch (n) {
    case NAV_BACK: if (self.onQuit) self.onQuit(); return;
    case NAV_OK:
        if (row == 0) { if (self.onPlay) self.onPlay(); return; }
        if (row == 1) { [self openSection:f - t0]; return; }
        { static const NSInteger codes[NBOTTOM] = {HIT_SAVES, HIT_FILES, HIT_QUIT, HIT_PLAY}; [self press:codes[f - b0]]; } return;
    case NAV_LEFT: case NAV_RIGHT: {
        NSInteger d = n == NAV_LEFT ? -1 : 1;
        if (row == 0) { DSRow *r = self.top.firstObject; NSInteger c = (NSInteger)r.choices.count; [self chooseCard:(r.index + d + c) % c]; return; }
        NSInteger lo = row == 1 ? t0 : b0, hi = row == 1 ? b0 : end;
        self.focus = lo + (f - lo + d + (hi - lo)) % (hi - lo); return; }
    case NAV_UP: case NAV_DOWN: {
        int to = row + (n == NAV_DOWN ? 1 : -1); if (to < 0 || to > 2) return;
        NSInteger lo = to == 0 ? 0 : to == 1 ? t0 : b0, hi = to == 0 ? t0 : to == 1 ? b0 : end, best = lo; CGFloat x = NSMidX([self placeRect:f]), bd = 1e9;
        for (NSInteger i = lo; i < hi; i++) { CGFloat dd = fabs(NSMidX([self placeRect:i]) - x); if (dd < bd) { bd = dd; best = i; } }
        self.focus = best; return; }
    }
}
- (void)keyDown:(NSEvent *)e
{
    switch (e.keyCode) {
    case 0x24: case 0x4c: case 0x31: [self nav:NAV_OK]; return;       /* Return, Enter, Space */
    case 0x35: [self nav:NAV_BACK]; return;                            /* Escape */
    case 0x7e: [self nav:NAV_UP]; return;
    case 0x7d: [self nav:NAV_DOWN]; return;
    case 0x7b: [self nav:NAV_LEFT]; return;
    case 0x7c: [self nav:NAV_RIGHT]; return;
    case 0x23: [self nav:NAV_PLAY]; return;                            /* P */
    }
    [super keyDown:e];
}
static void draw_text(NSString *s, NSFont *f, NSColor *c, NSRect r, NSTextAlignment al, NSShadow *sh)
{
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = al; ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [@{NSFontAttributeName: f, NSForegroundColorAttributeName: c, NSParagraphStyleAttributeName: ps} mutableCopy];
    if (sh) a[NSShadowAttributeName] = sh;
    [s drawInRect:r withAttributes:a];
}
static CGFloat ktext(NSString *s, NSFont *f, NSColor *c, CGFloat kern, NSPoint at, NSTextAlignment al)   /* kerned, one line; its width */
{
    NSAttributedString *a = [[NSAttributedString alloc] initWithString:s attributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: c, NSKernAttributeName: @(kern)}];
    CGFloat w = a.size.width - kern;
    [a drawAtPoint:NSMakePoint(al == NSTextAlignmentCenter ? at.x - w / 2 : al == NSTextAlignmentRight ? at.x - w : at.x, at.y)];
    return w;
}
static void corner(NSPoint c, CGFloat sx, CGFloat sy, CGFloat len, NSColor *col);
static NSShadow *drop(CGFloat blur, CGFloat a) { NSShadow *sh = [NSShadow new]; sh.shadowColor = [NSColor colorWithWhite:0 alpha:a]; sh.shadowOffset = NSMakeSize(0, -1.5); sh.shadowBlurRadius = blur; return sh; }
- (void)drawTitle:(NSRect)r
{
    /* the name when the game's logo isn't there: brushed steel letters, a dark rim, a drop shadow */
    NSString *t = @DS2_TITLE; NSFont *f = cp(54, YES);
    NSDictionary *at = @{NSFontAttributeName: f, NSKernAttributeName: @3};
    NSSize sz = [t sizeWithAttributes:at]; NSPoint o = NSMakePoint(NSMidX(r) - sz.width / 2, NSMidY(r) - sz.height / 2 - 2);
    NSShadow *sh = [NSShadow new]; sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.85]; sh.shadowOffset = NSMakeSize(0, -3); sh.shadowBlurRadius = 5;
    NSMutableDictionary *rim = [at mutableCopy]; rim[NSStrokeColorAttributeName] = rgb(0.10, 0.11, 0.08, 1); rim[NSStrokeWidthAttributeName] = @(9); rim[NSShadowAttributeName] = sh;
    rim[NSForegroundColorAttributeName] = rgb(0.10, 0.11, 0.08, 1);
    [t drawAtPoint:o withAttributes:rim];
    /* silver fill: the glyphs as a clip, a vertical gradient through it */
    NSImage *mask = [NSImage imageWithSize:sz flipped:NO drawingHandler:^BOOL(NSRect dst) {
        NSMutableDictionary *m = [at mutableCopy]; m[NSForegroundColorAttributeName] = NSColor.whiteColor; [t drawAtPoint:NSZeroPoint withAttributes:m];
        NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:[NSColor colorWithWhite:0.98 alpha:1], 0.0, [NSColor colorWithWhite:0.72 alpha:1], 0.45,
                         [NSColor colorWithWhite:0.42 alpha:1], 0.5, [NSColor colorWithWhite:0.86 alpha:1], 0.8, [NSColor colorWithWhite:0.6 alpha:1], 1.0, nil];
        [[NSGraphicsContext currentContext] setCompositingOperation:NSCompositingOperationSourceIn];
        [g drawInRect:dst angle:90];
        return YES;
    }];
    [mask drawInRect:NSMakeRect(o.x, o.y, sz.width, sz.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
/* a button: a dark plate with the menus' corner brackets (Play: lit in the accent colour), lighter when pointed at */
- (void)drawButton:(NSRect)r title:(NSString *)title code:(NSInteger)code primary:(BOOL)primary
{
    BOOL foc = self.keyed && self.open < 0 && [self placeRect:self.focus].origin.x == r.origin.x && [self placeRect:self.focus].origin.y == r.origin.y;
    NSImage *img = self.pressed == code ? (self.woodDown ?: self.wood) : self.hover == code || foc ? (self.woodHover ?: self.wood) : self.wood;
    if (img) [img drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
    else {
        CGFloat lift = self.pressed == code ? -0.02 : self.hover == code || foc ? 0.05 : 0;
        NSGradient *g = primary ? [[NSGradient alloc] initWithColorsAndLocations:[gold() blendedColorWithFraction:0.35 - lift ofColor:NSColor.blackColor], 0.0, [gold() blendedColorWithFraction:0.62 ofColor:NSColor.blackColor], 1.0, nil]
                                : [[NSGradient alloc] initWithStartingColor:rgb(0.15 + lift, 0.16 + lift, 0.13 + lift, 0.95) endingColor:rgb(0.06 + lift, 0.07 + lift, 0.05 + lift, 0.95)];
        [g drawInRect:NSInsetRect(r, 1, 1) angle:self.pressed == code ? 90 : -90];
        [(foc ? parchment() : [gold() colorWithAlphaComponent:primary ? 1 : 0.6]) setStroke]; NSBezierPath *p = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 1, 1)]; p.lineWidth = foc ? 2 : 1; [p stroke];
        for (int k = 0; k < 4; k++) corner(NSMakePoint(k % 2 ? NSMaxX(r) - 3 : r.origin.x + 3, k / 2 ? NSMaxY(r) - 3 : r.origin.y + 3), k % 2 ? -1 : 1, k / 2 ? -1 : 1, 10, primary ? parchment() : gold());
    }
    NSShadow *sh = [NSShadow new]; sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.9]; sh.shadowOffset = NSMakeSize(0, -1.5); sh.shadowBlurRadius = 2;
    NSColor *c = primary ? rgb(0.04, 0.05, 0.03, 1) : self.hover == code || foc ? parchment() : rgb(0.84, 0.86, 0.80, 1);
    /* the capitals centred on the button (the line's own box sits them high: it leaves room below for descenders) */
    NSFont *f = cp(primary ? 28 : 20, YES); NSDictionary *at = primary ? @{NSFontAttributeName: f, NSForegroundColorAttributeName: c, NSKernAttributeName: @6}
                                                                    : @{NSFontAttributeName: f, NSForegroundColorAttributeName: c, NSShadowAttributeName: sh, NSKernAttributeName: @3};
    NSSize sz = [title sizeWithAttributes:at];
    [title drawAtPoint:NSMakePoint(NSMidX(r) - sz.width / 2, round(NSMidY(r) + f.capHeight / 2 - f.ascender)) withAttributes:at];
}
- (void)drawArrow:(NSRect)r right:(BOOL)right lit:(BOOL)lit
{
    NSBezierPath *p = [NSBezierPath bezierPath]; CGFloat x0 = r.origin.x + 7, x1 = NSMaxX(r) - 7, y0 = r.origin.y + 6, y1 = NSMaxY(r) - 6, ym = NSMidY(r);
    if (right) { [p moveToPoint:NSMakePoint(x0, y0)]; [p lineToPoint:NSMakePoint(x1, ym)]; [p lineToPoint:NSMakePoint(x0, y1)]; }
    else { [p moveToPoint:NSMakePoint(x1, y0)]; [p lineToPoint:NSMakePoint(x0, ym)]; [p lineToPoint:NSMakePoint(x1, y1)]; }
    [p closePath];
    NSGradient *g = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:lit ? 1.0 : 0.88 alpha:1] endingColor:[NSColor colorWithWhite:lit ? 0.7 : 0.45 alpha:1]];
    [g drawInBezierPath:p angle:90];
    [rgb(0.55, 0.3, 0.14, 1) setStroke]; p.lineWidth = 1.5; [p stroke];
}
static void rivet(CGFloat x, CGFloat y, CGFloat s)
{
    NSRect d = NSMakeRect(x - s, y - s, 2 * s, 2 * s);
    NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:rgb(0.98, 0.86, 0.55, 1), 0.0, rgb(0.62, 0.42, 0.16, 1), 0.6, rgb(0.25, 0.15, 0.05, 1), 1.0, nil];
    [g drawInBezierPath:[NSBezierPath bezierPathWithOvalInRect:d] relativeCenterPosition:NSMakePoint(-0.35, 0.35)];
}
/* a riveted iron band around a plaque, like the frames of the game's menus */
- (void)drawIronFrame:(NSRect)r
{
    NSBezierPath *outer = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 3, 3)];
    outer.lineWidth = 7; [[NSColor colorWithWhite:0.08 alpha:1] setStroke]; [outer stroke];
    outer.lineWidth = 5; [rgb(0.45, 0.46, 0.47, 1) setStroke]; [outer stroke];
    NSBezierPath *hi = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 1.5, 1.5)]; hi.lineWidth = 1; [[NSColor colorWithWhite:0.78 alpha:0.8] setStroke]; [hi stroke];
    NSBezierPath *lo = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 6, 6)]; lo.lineWidth = 1.2; [[NSColor colorWithWhite:0.05 alpha:0.9] setStroke]; [lo stroke];
    for (CGFloat x = r.origin.x + 14; x <= NSMaxX(r) - 13; x += (r.size.width - 28) / 8) { rivet(x, r.origin.y + 3.5, 4); rivet(x, NSMaxY(r) - 3.5, 4); }
    for (CGFloat y = r.origin.y + 14 + (r.size.height - 28) / 6; y < NSMaxY(r) - 20; y += (r.size.height - 28) / 6) { rivet(r.origin.x + 3.5, y, 4); rivet(NSMaxX(r) - 3.5, y, 4); }
}
/* a gilded corner: an L of brass with a stud, as the game's inventory and dialogue frames have */
static void corner(NSPoint c, CGFloat sx, CGFloat sy, CGFloat len, NSColor *col)
{
    NSBezierPath *p = [NSBezierPath bezierPath]; p.lineWidth = 2; p.lineCapStyle = NSLineCapStyleSquare;
    [p moveToPoint:NSMakePoint(c.x, c.y + sy * len)]; [p lineToPoint:c]; [p lineToPoint:NSMakePoint(c.x + sx * len, c.y)];
    [col setStroke]; [p stroke];
    [col setFill]; NSRectFill(NSMakeRect(c.x + sx * 4 - 1.5, c.y + sy * 4 - 1.5, 3, 3));   /* a rivet's square */
}
/* a panel: dark olive steel, translucent over the backdrop, a hairline and the menus' corner brackets */
- (void)plate:(NSRect)r lit:(CGFloat)lit edge:(NSColor *)edge
{
    NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:rgb(0.09, 0.10, 0.08, 0.84), 0.0, rgb(0.035, 0.04, 0.03, 0.90), 1.0, nil];
    [g drawInRect:r angle:-90];
    if (lit > 0) {
        NSGradient *w = [[NSGradient alloc] initWithColorsAndLocations:[gold() colorWithAlphaComponent:0.20 * lit], 0.0, [gold() colorWithAlphaComponent:0.03 * lit], 1.0, nil];
        [w drawInRect:r angle:-90];
    }
    [(edge ?: [gold() colorWithAlphaComponent:0.38]) setStroke];
    NSBezierPath *p = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 0.5, 0.5)]; p.lineWidth = edge ? 1.5 : 1; [p stroke];
    [[gold() colorWithAlphaComponent:0.12] setStroke];
    NSBezierPath *q = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 4.5, 4.5)]; q.lineWidth = 1; [q stroke];
    NSColor *cc = edge ?: [gold() colorWithAlphaComponent:0.75];
    for (int k = 0; k < 4; k++) corner(NSMakePoint(k % 2 ? NSMaxX(r) - 2 : r.origin.x + 2, k / 2 ? NSMaxY(r) - 2 : r.origin.y + 2), k % 2 ? -1 : 1, k / 2 ? -1 : 1, 12, cc);
}
/* a thin brass rule with a diamond in the middle */
static void rule(CGFloat x0, CGFloat x1, CGFloat y, CGFloat alpha)
{
    CGFloat m = (x0 + x1) / 2;
    [[[NSGradient alloc] initWithColors:@[rgb(0.86, 0.77, 0.55, 0), rgb(0.86, 0.77, 0.55, alpha)]] drawInRect:NSMakeRect(x0, y - 0.5, m - 9 - x0, 1) angle:0];
    [[[NSGradient alloc] initWithColors:@[rgb(0.86, 0.77, 0.55, alpha), rgb(0.86, 0.77, 0.55, 0)]] drawInRect:NSMakeRect(m + 9, y - 0.5, x1 - m - 9, 1) angle:0];
    NSBezierPath *d = [NSBezierPath bezierPath];
    [d moveToPoint:NSMakePoint(m, y - 4.5)]; [d lineToPoint:NSMakePoint(m + 4.5, y)]; [d lineToPoint:NSMakePoint(m, y + 4.5)]; [d lineToPoint:NSMakePoint(m - 4.5, y)]; [d closePath];
    [rgb(0.86, 0.77, 0.55, alpha) setFill]; [d fill];
}
/* ---- the moving part ---- */
/* the backdrop: the slides, each drifting from when it starts fading in until it has faded out (no jump at a handover);
 * a wide one (the key art) pans across */
- (void)backdrop
{
    NSArray<NSImage *> *sc = self.scenes; NSUInteger n = sc.count; NSRect b = self.bounds; double tt = MAX(0.0, self.t);
    if (!n) return;
    double per = 8.5, fadeT = 1.8;
    void (^slide)(NSUInteger, double, CGFloat) = ^(NSUInteger j, double local, CGFloat a) {
        NSImage *im = sc[j % n]; double p = local / (per + fadeT), aspect = im.size.width / MAX(1.0, im.size.height);
        CGFloat dir = (j % 2) ? 1 : -1, amp = aspect > 2.2 ? 0.40 : 0.10;
        draw_fill_z(im, b, a, (CGFloat)(1.04 + 0.07 * p), (CGFloat)(0.5 + dir * amp * (p - 0.5)), (CGFloat)(0.45 + 0.05 * (p - 0.5)));
    };
    if (n == 1) { draw_fill_z(sc[0], b, 1, (CGFloat)(1.08 + 0.035 * sin(tt * 0.11)), (CGFloat)(0.5 + 0.06 * sin(tt * 0.07)), 0.45); return; }
    NSUInteger k = (NSUInteger)(tt / per); double local = tt - (double)k * per;
    if (local < fadeT && k > 0) { slide(k - 1, local + per, 1); slide(k, local, (CGFloat)(local / fadeT)); }
    else slide(k, local, 1);
}
/* a soft round glow (mist, the fire, a spark's halo), drawn once small: it is drawn scaled up, and blurry is right */
- (NSImage *)sprite:(NSString *)key colors:(NSArray<NSColor *> *)cols
{
    NSImage *c = self.cache[key]; if (c) return c;
    c = offscreen(NSMakeSize(128, 128), 1, ^{
        [[[NSGradient alloc] initWithColors:cols] drawFromCenter:NSMakePoint(64, 64) radius:0 toCenter:NSMakePoint(64, 64) radius:64 options:0]; });
    self.cache[key] = c; return c;
}
static void draw_sprite(NSImage *img, NSPoint c, CGFloat rx, CGFloat ry, CGFloat alpha)
{
    if (alpha <= 0.002) return;
    [img drawInRect:NSMakeRect(c.x - rx, c.y - ry, 2 * rx, 2 * ry) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:MIN(1, alpha) respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationLow)}];
}
/* the window's grade, drawn once: a red wash, dark on the left for the title, dark under the tiles, round the edges */
- (NSImage *)grade
{
    NSImage *c = self.cache[@"grade"]; if (c) return c;
    NSRect b = self.bounds;
    c = offscreen(b.size, 1, ^{
        [rgb(0.10, 0.12, 0.06, 0.12) setFill]; NSRectFillUsingOperation(b, NSCompositingOperationSourceOver);
        NSGradient *side = [[NSGradient alloc] initWithColorsAndLocations:rgb(0.015, 0.02, 0.01, 0.74), 0.0, rgb(0.015, 0.02, 0.01, 0.40), 0.45, rgb(0.015, 0.02, 0.01, 0.06), 0.78, rgb(0.015, 0.02, 0.01, 0.02), 1.0, nil];
        [side drawInRect:b angle:0];
        NSGradient *low = [[NSGradient alloc] initWithColorsAndLocations:rgb(0, 0, 0, 0.18), 0.0, rgb(0, 0, 0, 0.0), 0.36, rgb(0.02, 0.025, 0.015, 0.45), 0.64, rgb(0.02, 0.025, 0.015, 0.90), 0.84, rgb(0.015, 0.02, 0.01, 0.96), 1.0, nil];
        [low drawInRect:b angle:-90];
        NSGradient *vig = [[NSGradient alloc] initWithStartingColor:rgb(0, 0, 0, 0) endingColor:rgb(0, 0, 0, 0.5)];
        [vig drawInRect:b relativeCenterPosition:NSMakePoint(0.15, 0.1)];
    });
    self.cache[@"grade"] = c; return c;
}
/* the title, its fire behind it, drawn once: the game's own logo, else its name in silver and copper */
- (NSImage *)title
{
    NSImage *c = self.cache[@"title"]; if (c) return c;
    NSRect box = self.titleBox, out = NSInsetRect(box, -40, -40);
    c = offscreen(out.size, self.scale, ^{
        NSRect bx = NSOffsetRect(box, -out.origin.x, -out.origin.y);
        if (self.logo) {
            NSSize s = self.logo.size; CGFloat w = bx.size.width, h = w * s.height / s.width; if (h > bx.size.height) { h = bx.size.height; w = h * s.width / s.height; }
            NSShadow *sh = [NSShadow new]; sh.shadowColor = rgb(0, 0, 0, 0.9); sh.shadowBlurRadius = 8; sh.shadowOffset = NSMakeSize(0, -3); [sh set];
            [self.logo drawInRect:NSMakeRect(NSMidX(bx) - w / 2, NSMidY(bx) - h / 2, w, h) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
        } else [self drawTitle:bx];
    });
    self.cache[@"title"] = c; return c;
}
/* the portrait in its frame (the frame drawn once, in the still part) */
- (void)drawPortrait:(NSRect)in
{
    [NSGraphicsContext saveGraphicsState]; NSRectClip(in);
    [rgb(0.03, 0.01, 0.01, 1) setFill]; NSRectFill(in);
    if (self.portrait) draw_fill_z(self.portrait, in, 1, (CGFloat)(self.portraitZ + 0.02 * sin(self.t * 0.21)), (CGFloat)(self.portraitFx + 0.01 * sin(self.t * 0.13)), self.portraitFy);
    else if (self.logo) {                                              /* no picture: the logo, in the fire */
        draw_sprite([self sprite:@"fire" colors:@[ember(1), blood(0.5), rgb(0, 0, 0, 0)]], NSMakePoint(NSMidX(in), NSMidY(in)), 200, 200, 0.5);
        NSSize s = self.logo.size; CGFloat w = in.size.width - 30, h = w * s.height / s.width;
        [self.logo drawInRect:NSMakeRect(NSMidX(in) - w / 2, NSMidY(in) - h / 2 - 20, w, h) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    }
    NSGradient *foot = [[NSGradient alloc] initWithColorsAndLocations:rgb(0, 0, 0, 0), 0.62, rgb(0.05, 0.01, 0.01, 0.94), 1.0, nil];
    [foot drawInRect:in angle:90];
    [NSGraphicsContext restoreGraphicsState];
}
- (void)setNeedsArt { [self.cache removeAllObjects]; self.artGen++; self.needsDisplay = YES; }
/* what the still part of the window depends on: when it changes, the still part is drawn again */
- (NSString *)signature
{
    NSMutableString *s = [NSMutableString stringWithFormat:@"%ld|%ld|%ld|%ld|%d|%@|%ld|%.0f", (long)self.open, (long)self.focus, (long)self.hover, (long)self.pressed,
                          self.keyed, self.note ?: @"", (long)self.artGen, self.scale];
    for (DSRow *r in self.top) [s appendFormat:@"|%ld", (long)r.index];
    for (DSSection *sec in self.sections) { [s appendFormat:@"|%@", sec.summary ? sec.summary() : @""]; for (DSRow *r in sec.rows) [s appendFormat:@",%ld%@", (long)r.index, r.choices[r.index][@"label"]]; }
    return s;
}
static int frames_drawn;   /* (DS_LAUNCHER_TIMING: frames a second, in the window) */
- (void)drawRect:(NSRect)dirty
{
    NSRect b = self.bounds; CGFloat W = b.size.width, H = b.size.height; double T = self.t; frames_drawn++;
    if (!self.cache) self.cache = [NSMutableDictionary dictionary];
    if (![self.cache[@"scale"] isEqual:@(self.scale)]) { [self.cache removeAllObjects]; self.cache[@"scale"] = @(self.scale); }   /* (another display) */
    [rgb(0.03, 0.035, 0.025, 1) setFill]; NSRectFill(b);
    /* the backdrop under the grade */
    fill_interp = NSImageInterpolationMedium; [self backdrop]; fill_interp = NSImageInterpolationHigh;
    [self.grade drawInRect:b fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationLow)}];
    /* smoke rolling across, low and slow; a glow behind the portrait and the title */
    NSImage *mist = [self sprite:@"mist" colors:@[rgb(0.26, 0.27, 0.22, 1), rgb(0.20, 0.21, 0.17, 0.45), rgb(0.16, 0.17, 0.14, 0)]];
    for (int i = 0; i < 7; i++) {
        double sp = 0.5 + hash01(i * 3.1), y = H * (0.35 + 0.55 * hash01(i * 7.7)), r = 150 + 170 * hash01(i * 1.3);
        double x = fmod(hash01(i * 5.9) * (W + 2 * r) + T * 8 * sp, W + 2 * r) - r;
        draw_sprite(mist, NSMakePoint(x, y + 12 * sin(T * 0.2 + i)), r, r * 0.6, 0.13 + 0.05 * sin(T * 0.3 + i));
    }
    NSImage *fire = [self sprite:@"fire" colors:@[[gold() colorWithAlphaComponent:0.55], blood(0.5), rgb(0, 0, 0, 0)]];
    NSRect pr = self.portraitRect; double flick = 0.5 + 0.3 * sin(T * 2.1) + 0.2 * sin(T * 5.3 + 1.3);
    draw_sprite(fire, NSMakePoint(NSMidX(pr), NSMaxY(pr) - 20), 380, 380, 0.22 + 0.10 * flick);
    draw_sprite(fire, NSMakePoint(NSMidX(self.titleBox), NSMidY(self.titleBox) + 6), 330, 110, 0.20 + 0.08 * sin(T * 1.3));
    /* far guns flashing on the horizon, a tracer now and then, and dust drifting across */
    NSImage *halo = [self sprite:@"halo" colors:@[rgb(1.0, 0.72, 0.36, 1), rgb(0.95, 0.35, 0.08, 0.4), rgb(0, 0, 0, 0)]];
    NSImage *glint = [self sprite:@"glint" colors:@[rgb(1.0, 0.92, 0.65, 1), rgb(0.95, 0.75, 0.35, 0.28), rgb(0, 0, 0, 0)]];
    for (int i = 0; i < 3; i++) {
        double period = 4.5 + 1.7 * i, ph = fmod(T + i * 1.9, period), k = floor((T + i * 1.9) / period);
        if (ph > 0.8) continue;
        double a = ph < 0.06 ? ph / 0.06 : pow(1 - (ph - 0.06) / 0.74, 2);
        draw_sprite(halo, NSMakePoint(W * (0.08 + 0.84 * hash01(k * 3.7 + i)), H * (0.52 + 0.12 * hash01(k * 1.9 + i))), 110 + 50 * hash01(k + i), 70, 0.32 * a);
    }
    for (int i = 0; i < 2; i++) {                                      /* tracers: a streak crossing the sky */
        double period = 3.1 + 1.3 * i, ph = fmod(T + i * 1.4, period) / 0.55, k = floor((T + i * 1.4) / period); if (ph > 1) continue;
        double y0 = H * (0.18 + 0.35 * hash01(k * 5.1 + i)), dir = hash01(k * 2.3 + i) > 0.5 ? 1 : -1, x0 = dir > 0 ? -40 : W + 40;
        double x = x0 + dir * ph * (W + 80), y = y0 - ph * 60 * hash01(k + 7);
        NSBezierPath *p = [NSBezierPath bezierPath]; [p moveToPoint:NSMakePoint(x, y)]; [p lineToPoint:NSMakePoint(x - dir * 46, y + 8 * hash01(k + 7))];
        p.lineWidth = 1.6; p.lineCapStyle = NSLineCapStyleRound; [rgb(1.0, 0.85, 0.55, 0.65 * (1 - ph * 0.5)) setStroke]; [p stroke];
    }
    for (int i = 0; i < 90; i++) {
        double sx = hash01(i * 1.618), sy = hash01(i * 2.414 + 7), sp = 0.35 + hash01(i * 0.577 + 3);
        double x = fmod(sx * (W + 60) - T * 22 * sp, W + 60); if (x < 0) x += W + 60; x -= 30;
        double y = fmod(sy * (H + 20) + T * 5 * sp + 6 * sin(T * 0.8 * sp + i), H + 20) - 10;
        double a = 0.10 + 0.20 * fabs(sin(T * 0.6 * sp + i)); CGFloat r = (CGFloat)(0.5 + 0.9 * sp);
        [rgb(0.84, 0.86, 0.76, a) setFill]; NSRectFillUsingOperation(NSMakeRect(x - r, y - r * 0.7, r * 2.2, r * 1.4), NSCompositingOperationSourceOver);
    }
    (void)glint;
    /* the portrait (its frame is in the still part); the title, its glow breathing */
    [self drawPortrait:NSInsetRect(pr, 13, 13)];
    {   /* the sight's scan: a bright bar sweeping down, the lines of a night-vision screen */
        NSRect in = NSInsetRect(pr, 13, 13); double ph = fmod(T * 0.22, 1.0); CGFloat y = in.origin.y + ph * in.size.height;
        [NSGraphicsContext saveGraphicsState]; NSRectClip(in);
        NSGradient *bar = [[NSGradient alloc] initWithColors:@[[gold() colorWithAlphaComponent:0], [gold() colorWithAlphaComponent:0.16], [gold() colorWithAlphaComponent:0]]];
        [bar drawInRect:NSMakeRect(in.origin.x, y - 30, in.size.width, 60) angle:90];
        [NSGraphicsContext restoreGraphicsState];
    }
    NSRect tout = NSInsetRect(self.titleBox, -40, -40);
    [self.title drawInRect:tout fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    /* the still part: plates, cards, tiles, buttons, words, an open group's panel (drawn again only when what it shows changes) */
    NSString *sig = self.signature;
    if (!self.cache[@"ui"] || ![self.cache[@"uiSig"] isEqual:sig]) { self.cache[@"ui"] = offscreen(b.size, self.scale, ^{ [self drawStill]; }); self.cache[@"uiSig"] = sig; }
    [(NSImage *)self.cache[@"ui"] drawInRect:b fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    /* Play: its fire breathing behind the wooden bar */
    {
        NSRect p = self.playRect; BOOL lit = self.hover == HIT_PLAY || (self.keyed && self.open < 0 && self.focus == self.firstBottom + 3);
        draw_sprite(fire, NSMakePoint(NSMidX(p), NSMidY(p)), p.size.width * 0.75, p.size.height * 1.1, lit ? 0.55 : 0.28 + 0.10 * sin(T * 2.0));
        [self drawButton:p title:@"PLAY" code:HIT_PLAY primary:YES];
    }
}
/* the still part of the window (into a picture: see drawRect) */
- (void)drawStill
{
    NSRect b = self.bounds; CGFloat W = b.size.width, H = b.size.height;
    NSShadow *sh = drop(2, 0.9);
    BOOL top = self.open < 0; NSInteger foc = self.keyed && top ? self.focus : HIT_NONE, hov = top ? self.hover : HIT_NONE;
    /* the portrait's frame: iron, riveted, a brass rule and the place on a plaque at its foot; its window left clear */
    {
        NSRect pr = self.portraitRect, in = NSInsetRect(pr, 13, 13);
        [NSGraphicsContext saveGraphicsState];
        NSShadow *s2 = [NSShadow new]; s2.shadowColor = rgb(0, 0, 0, 0.85); s2.shadowBlurRadius = 18; s2.shadowOffset = NSMakeSize(0, -6); [s2 set];
        [rgb(0.07, 0.04, 0.03, 1) setFill]; NSRectFill(pr);
        [NSGraphicsContext restoreGraphicsState];
        NSGradient *bez = [[NSGradient alloc] initWithColorsAndLocations:rgb(0.20, 0.21, 0.17, 1), 0.0, rgb(0.11, 0.12, 0.09, 1), 0.5, rgb(0.06, 0.07, 0.05, 1), 1.0, nil];
        [bez drawInRect:pr angle:-70];                                 /* gunmetal; range ticks down its sides */
        [[gold() colorWithAlphaComponent:0.55] setStroke]; NSBezierPath *e = [NSBezierPath bezierPathWithRect:NSInsetRect(pr, 0.5, 0.5)]; e.lineWidth = 1; [e stroke];
        [[gold() colorWithAlphaComponent:0.5] setFill];
        for (CGFloat ty = pr.origin.y + 24; ty < NSMaxY(pr) - 20; ty += 12) { CGFloat len = fmod(ty - pr.origin.y, 48) < 12 ? 7 : 4;
            NSRectFill(NSMakeRect(pr.origin.x + 3, ty, len, 1)); NSRectFill(NSMakeRect(NSMaxX(pr) - 3 - len, ty, len, 1)); }
        NSRectFillUsingOperation(in, NSCompositingOperationClear);
        [rgb(0, 0, 0, 0.10) setFill]; for (CGFloat ly = in.origin.y; ly < NSMaxY(in); ly += 3) NSRectFillUsingOperation(NSMakeRect(in.origin.x, ly, in.size.width, 1), NSCompositingOperationSourceOver);
        [[gold() colorWithAlphaComponent:0.45] setStroke];             /* the sight's cross, faint, at the middle */
        NSBezierPath *x = [NSBezierPath bezierPath]; x.lineWidth = 1;
        [x moveToPoint:NSMakePoint(NSMidX(in) - 26, NSMidY(in) - 30)]; [x lineToPoint:NSMakePoint(NSMidX(in) - 8, NSMidY(in) - 30)];
        [x moveToPoint:NSMakePoint(NSMidX(in) + 8, NSMidY(in) - 30)]; [x lineToPoint:NSMakePoint(NSMidX(in) + 26, NSMidY(in) - 30)];
        [x moveToPoint:NSMakePoint(NSMidX(in), NSMidY(in) - 56)]; [x lineToPoint:NSMakePoint(NSMidX(in), NSMidY(in) - 38)]; [x stroke];
        [rgb(0, 0, 0, 0.9) setStroke]; NSBezierPath *f1 = [NSBezierPath bezierPathWithRect:NSInsetRect(in, -1, -1)]; f1.lineWidth = 2; [f1 stroke];
        [[gold() colorWithAlphaComponent:0.85] setStroke];
        for (int k = 0; k < 4; k++) corner(NSMakePoint(k % 2 ? NSMaxX(in) - 6 : in.origin.x + 6, k / 2 ? NSMaxY(in) - 6 : in.origin.y + 6), k % 2 ? -1 : 1, k / 2 ? -1 : 1, 22, [gold() colorWithAlphaComponent:0.9]);
        rule(in.origin.x + 24, NSMaxX(in) - 24, NSMaxY(in) - 42, 0.85);
        ktext(self.place ?: @"", cp(14, YES), parchment(), 3, NSMakePoint(NSMidX(in), NSMaxY(in) - 34), NSTextAlignmentCenter);
    }
    /* under the title: the makers, the year, the tale */
    rule(60, 540, 190, 0.75);
    [NSGraphicsContext saveGraphicsState]; [sh set];
    ktext(self.maker ?: @"", cp(13, YES), gold(), 3, NSMakePoint(300, 200), NSTextAlignmentCenter);
    { NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentCenter; ps.lineSpacing = 3;
      [(self.blurb ?: @"")
          drawWithRect:NSMakeRect(66, 224, 468, 48) options:NSStringDrawingUsesLineFragmentOrigin
          attributes:@{NSFontAttributeName: book(15.5, YES), NSForegroundColorAttributeName: rgb(0.90, 0.85, 0.77, 0.96), NSParagraphStyleAttributeName: ps}]; }
    [NSGraphicsContext restoreGraphicsState];
    /* the Game row: a card per choice (the game, the Test Lab) */
    DSRow *mode = self.top.firstObject;
    ktext(mode.title.uppercaseString, cp(12, YES), [gold() colorWithAlphaComponent:0.85], 4, NSMakePoint(48, 280), NSTextAlignmentLeft);
    for (NSInteger k = 0; k < (NSInteger)mode.choices.count; k++) {
        NSRect r = [self cardRect:k]; BOOL sel = k == mode.index, hv = hov == HIT_CARD + k, fc = foc == 0 && sel; NSDictionary *ch = mode.choices[k];
        if (sel) {
            [NSGraphicsContext saveGraphicsState]; NSShadow *gl = [NSShadow new]; gl.shadowColor = ember(0.6); gl.shadowBlurRadius = 16; [gl set];
            [rgb(0.06, 0.02, 0.02, 1) setFill]; NSRectFill(r); [NSGraphicsContext restoreGraphicsState];
        }
        [self plate:r lit:sel ? 0.5 : hv ? 0.4 : 0 edge:fc ? parchment() : sel ? gold() : hv ? [gold() colorWithAlphaComponent:0.75] : nil];
        NSRect ir = NSMakeRect(r.origin.x + 7, r.origin.y + 7, r.size.width - 14, 70);
        [NSGraphicsContext saveGraphicsState]; NSRectClip(ir);
        [rgb(0.02, 0.01, 0.01, 1) setFill]; NSRectFill(ir);
        NSImage *art = k < (NSInteger)self.cards.count ? self.cards[k] : nil;
        if ([art isKindOfClass:NSImage.class]) draw_fill_z(art, ir, 1, 1.0, 0.5, 0.45);
        [[[NSGradient alloc] initWithColors:@[rgb(0, 0, 0, 0), rgb(0, 0, 0, 0.45)]] drawInRect:ir angle:90];
        if (!sel) { [rgb(0, 0, 0, hv ? 0.18 : 0.40) setFill]; NSRectFillUsingOperation(ir, NSCompositingOperationSourceOver); }
        [NSGraphicsContext restoreGraphicsState];
        [[gold() colorWithAlphaComponent:sel ? 0.7 : 0.3] setStroke]; NSBezierPath *fr = [NSBezierPath bezierPathWithRect:NSInsetRect(ir, -0.5, -0.5)]; fr.lineWidth = 1; [fr stroke];
        draw_text([ch[@"label"] uppercaseString], cp(14, YES), sel ? parchment() : rgb(0.82, 0.76, 0.66, 1), NSMakeRect(r.origin.x + 6, r.origin.y + 82, r.size.width - 12, 18), NSTextAlignmentCenter, sh);
        draw_text(ch[@"note"] ?: @"", book(10.5, YES), sel ? rgb(0.86, 0.80, 0.70, 1) : dim(), NSMakeRect(r.origin.x + 14, r.origin.y + 101, r.size.width - 28, 16), NSTextAlignmentCenter, nil);
    }
    /* the settings: a tile per group, its first choice large, the rest under it */
    ktext(@"SETTINGS", cp(12, YES), [gold() colorWithAlphaComponent:0.85], 4, NSMakePoint(48, 442), NSTextAlignmentLeft);
    for (NSInteger i = 0; i < (NSInteger)self.sections.count; i++) {
        DSSection *s = self.sections[i]; NSRect r = [self sectionRect:i]; BOOL hv = hov == HIT_SECTION + i, fc = foc == self.firstTile + i;
        NSString *big, *small;
        if (s.summary) { NSString *sum = s.summary(); NSRange d = [sum rangeOfString:@" · "];
                         big = d.location == NSNotFound ? sum : [sum substringToIndex:d.location]; small = d.location == NSNotFound ? @"" : [sum substringFromIndex:NSMaxRange(d)]; }
        else { NSMutableArray *l = [NSMutableArray array]; for (DSRow *row in s.rows) [l addObject:row.choices[row.index][@"label"]];
               big = l.firstObject ?: @""; small = l.count > 1 ? [[l subarrayWithRange:NSMakeRange(1, l.count - 1)] componentsJoinedByString:@" · "] : (s.rows.firstObject.choices[s.rows.firstObject.index][@"note"] ?: @""); }
        [self plate:r lit:hv || fc ? 1 : 0 edge:fc ? parchment() : hv ? gold() : nil];
        ktext(s.title.uppercaseString, cp(12, YES), gold(), 2.5, NSMakePoint(r.origin.x + 15, r.origin.y + 12), NSTextAlignmentLeft);
        draw_text(big, cp(17, YES), parchment(), NSMakeRect(r.origin.x + 15, r.origin.y + 31, r.size.width - 26, 22), NSTextAlignmentLeft, sh);
        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.lineBreakMode = NSLineBreakByTruncatingTail;
        [small drawWithRect:NSMakeRect(r.origin.x + 15, r.origin.y + 55, r.size.width - 24, 26) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
                 attributes:@{NSFontAttributeName: book(10.5, NO), NSForegroundColorAttributeName: dim(), NSParagraphStyleAttributeName: ps}];
    }
    /* Saves and Game Files; Quit (Play is drawn live) */
    rule(48, W - 48, 558, 0.35);
    NSArray *small = @[@"SAVES", @"GAME FILES"]; NSArray *codes = @[@(HIT_SAVES), @(HIT_FILES)];
    for (NSInteger k = 0; k < 2; k++) {
        NSRect r = k ? self.filesRect : self.savesRect; NSInteger code = [codes[k] integerValue]; BOOL hv = hov == code, fc = foc == self.firstBottom + k;
        [self plate:r lit:hv || fc ? 0.6 : 0 edge:fc ? parchment() : hv ? gold() : nil];
        ktext(small[k], cp(13, YES), hv || fc ? parchment() : rgb(0.84, 0.78, 0.66, 1), 2, NSMakePoint(NSMidX(r), r.origin.y + 12), NSTextAlignmentCenter);
    }
    /* an open group: a panel over the window, framed in iron */
    if (!top) {
        [rgb(0.02, 0.0, 0.0, 0.62) setFill]; NSRectFillUsingOperation(NSMakeRect(0, 0, W, 556), NSCompositingOperationSourceOver);
        NSRect f = self.flyRect;
        [NSGraphicsContext saveGraphicsState]; NSShadow *s2 = [NSShadow new]; s2.shadowColor = rgb(0, 0, 0, 0.9); s2.shadowBlurRadius = 24; [s2 set];
        [rgb(0.10, 0.025, 0.015, 0.97) setFill]; NSRectFill(NSInsetRect(f, 6, 6)); [NSGraphicsContext restoreGraphicsState];
        if (self.stone) { [NSGraphicsContext saveGraphicsState]; NSRectClip(NSInsetRect(f, 6, 6)); draw_fill_z(self.stone, NSInsetRect(f, 6, 6), 0.35, 1, 0.5, 0.5); [NSGraphicsContext restoreGraphicsState]; }
        [[NSColor colorWithWhite:0 alpha:0.35] setFill]; NSRectFillUsingOperation(NSInsetRect(f, 6, 6), NSCompositingOperationSourceOver);
        [self drawIronFrame:f];
        for (int k = 0; k < 4; k++) corner(NSMakePoint(k % 2 ? NSMaxX(f) - 14 : f.origin.x + 14, k / 2 ? NSMaxY(f) - 14 : f.origin.y + 14), k % 2 ? -1 : 1, k / 2 ? -1 : 1, 26, [gold() colorWithAlphaComponent:0.85]);
        ktext(self.sections[self.open].title.uppercaseString, cp(26, YES), gold(), 5, NSMakePoint(NSMidX(f), f.origin.y + 26), NSTextAlignmentCenter);
        rule(f.origin.x + 60, NSMaxX(f) - 60, f.origin.y + 66, 0.7);
        for (NSInteger k = 0; k < (NSInteger)self.rows.count; k++) {
            DSRow *row = self.rows[k]; NSRect r = [self rowRect:k]; NSDictionary *ch = row.choices[row.index];
            if (k == self.focus) { [ember(0.14) setFill]; NSRectFillUsingOperation(NSInsetRect(r, -12, -3), NSCompositingOperationSourceOver);
                                   [[gold() colorWithAlphaComponent:self.keyed ? 0.7 : 0.25] setStroke]; NSBezierPath *fb = [NSBezierPath bezierPathWithRect:NSInsetRect(r, -11.5, -2.5)]; fb.lineWidth = 1; [fb stroke]; }
            draw_text(row.title.uppercaseString, cp(18, YES), gold(), NSMakeRect(r.origin.x, r.origin.y + 8, 300, 26), NSTextAlignmentLeft, sh);
            [self drawArrow:[self arrow:k right:NO] right:NO lit:self.hover == 10 * k];
            [self drawArrow:[self arrow:k right:YES] right:YES lit:self.hover == 10 * k + 2];
            draw_text(ch[@"label"], cp(18, NO), self.hover == 10 * k + 1 ? NSColor.whiteColor : parchment(), [self valueRect:k], NSTextAlignmentCenter, sh);
            draw_text(ch[@"note"] ?: @"", book(12, YES), dim(), NSMakeRect(NSMaxX(r) - 360, r.origin.y + 38, 360, 18), NSTextAlignmentCenter, nil);
            if (k + 1 < (NSInteger)self.rows.count) { [rgb(0.55, 0.38, 0.2, 0.35) setFill]; NSRectFillUsingOperation(NSMakeRect(r.origin.x, NSMaxY(r) + 3, r.size.width, 1), NSCompositingOperationSourceOver); }
        }
        NSString *cap = self.sections[self.open].caption;
        if (cap.length && self.rows.count) { NSRect last = [self rowRect:(NSInteger)self.rows.count - 1];
            [cap drawWithRect:NSMakeRect(last.origin.x, NSMaxY(last) + 22, last.size.width, 120) options:NSStringDrawingUsesLineFragmentOrigin
                   attributes:@{NSFontAttributeName: book(14, NO), NSForegroundColorAttributeName: parchment()}]; }
    }
    [self drawButton:self.quitRect title:top ? @"QUIT" : @"BACK" code:top ? HIT_QUIT : HIT_BACK primary:NO];
    NSString *hint = !top ? @"Left and right change a row  ·  up and down move  ·  Esc goes back"
                   : @"Click a card or a tile  ·  arrows move  ·  Return chooses  ·  P plays  ·  Esc quits";
    draw_text(hint, book(12.5, NO), dim(), NSMakeRect(48, H - 30, W - 96 - 250, 18), NSTextAlignmentLeft, nil);
    if (self.note.length && top) {                                     /* the game's own: F12, the renderer, joining by address */
        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.lineBreakMode = NSLineBreakByWordWrapping;
        [self.note drawWithRect:NSMakeRect(48 + 306, 572, W - 96 - 306 - 450, 46) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
                     attributes:@{NSFontAttributeName: book(10.5, NO), NSForegroundColorAttributeName: dim(), NSParagraphStyleAttributeName: ps}];
    }
    ktext(@"NATIVE FOR APPLE SILICON  ·  METAL", cp(10, NO), [dim() colorWithAlphaComponent:0.85], 3, NSMakePoint(W - 48, H - 27), NSTextAlignmentRight);
}
@end
// ---------------------------------------------------------------- choices, settings file, the window
static NSArray<NSDictionary *> *shape_choices(void)
{
    NSSize s = NSScreen.mainScreen.frame.size; int W = (int)(768 * s.width / MAX(s.height, 1) / 16 + 0.5) * 16; if (W > 2048) W = 2048;
    NSString *wide = W > 1024 ? [NSString stringWithFormat:@"1024 × 768 in the game plays at %d × 768; wider view", W] : @"This display is 4:3 already";
    return @[@{@"value": @"screen", @"label": @"This Display", @"note": wide},
             @{@"value": @"off", @"label": @"Original 4:3", @"note": @"Black bars at the sides, as the game shipped"}];
}
static BOOL valid_fps(NSString *value)
{
    if (!value.length || [value rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) return NO;
    NSInteger n = value.integerValue; return n >= 1 && n <= 10000;
}
static NSArray<NSDictionary *> *framerate_choices(NSString *saved)
{
    NSInteger hz = NSScreen.mainScreen.maximumFramesPerSecond; if (hz <= 0) hz = 60;
    NSMutableArray *a = [NSMutableArray arrayWithObject:@{@"value": @"display", @"label": [NSString stringWithFormat:@"Display (%ld FPS)", (long)hz],
        @"note": @"Smooth motion between the game's 62.5 ticks a second"}];
    for (NSString *value in @[@"30", @"60", @"90", @"120", @"144", @"165", @"240", @"360"])
        [a addObject:@{@"value": value, @"label": [value stringByAppendingString:@" FPS"], @"note": @"Smooth motion with an explicit frame limit"}];
    if (valid_fps(saved) && ![a filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"value == %@", saved]].count)
        [a addObject:@{@"value": saved, @"label": [saved stringByAppendingString:@" FPS"], @"note": @"Your custom frame limit"}];
    [a addObject:@{@"value": @"custom", @"label": @"Custom…", @"note": @"Choose a limit from 1 to 10,000 FPS"}];
    [a addObject:@{@"value": @"unlimited", @"label": @"Unlimited", @"note": @"No frame limit; uses more power"}];
    [a addObject:@{@"value": @"original", @"label": @"Original", @"note": @"The game's own pacing, as it shipped"}];
    return a;
}
static NSArray<NSDictionary *> *novaworld_choices(void)
{
    return @[@{@"value": @"on", @"label": @"Public Game List", @"note": @"NovaWorld finds games through the BitTorrent DHT"},
             @{@"value": @"off", @"label": @"LAN and Addresses", @"note": @"No public list; join by address or on your network"}];
}
static NSArray<NSDictionary *> *router_choices(void)
{
    return @[@{@"value": @"on", @"label": @"Open Port When Hosting", @"note": @"Asks your router (UPnP / NAT-PMP); closed on exit"},
             @{@"value": @"off", @"label": @"Leave Router Alone", @"note": @"Forward UDP 3568 yourself to host online"}];
}
static NSArray<NSDictionary *> *online_choices(void)
{
    return @[@{@"value": @"off", @"label": @"The Game's Own", @"note": @"LAN, Internet by address, or NovaWorld, as the game has them"},
             @{@"value": @"relay", @"label": @"Online Server", @"note": @"Through a relay on Fly.io or Edgegap: no ports to open"}];
}
static NSWindow *launch_window; static NSTimer *launch_anim;    /* (none here: the window goes when Play is pressed) */
/* Cut, Copy, Paste and Select All in the launcher's text boxes (a relay's address, a token): Cocoa gives a text field
 * those keys only through an Edit menu, and the app has none until the game sets its own */
static void launcher_edit_menu(NSString *app)
{
    NSMenu *bar = [NSMenu new];
    NSMenuItem *ai = [NSMenuItem new]; NSMenu *am = [NSMenu new]; ai.submenu = am; [bar addItem:ai];
    [am addItemWithTitle:[@"Quit " stringByAppendingString:app] action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenuItem *ei = [NSMenuItem new]; NSMenu *em = [[NSMenu alloc] initWithTitle:@"Edit"]; ei.submenu = em; [bar addItem:ei];
    [em addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [em addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [em addItem:NSMenuItem.separatorItem];
    [em addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [em addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [em addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [em addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSApp.mainMenu = bar;
}
/* Online Server (the Multiplayer panel): the relay rows and Play's part, shared with the other ports' launchers */
#define RELAY_ENV(x) "DF_" x
#ifdef DF2_EDITION
#define RELAY_GAME @"delta-force-2"
#define RELAY_HOME @"Delta Force 2 Launcher"
#else
#define RELAY_GAME @"delta-force"
#define RELAY_HOME @"Delta Force Launcher"
#endif
#define RELAY_APP @"delta-force-relay"
#define RELAY_TITLE @DS2_TITLE
#define RELAY_EXE @GAME_EXE
#define RELAY_HOST_NOTE @"Host in the game (LAN or Internet); friends join with your code"
#define RELAY_JOIN_NOTE @"In the game, a LAN or NovaWorld search finds the host"
#include "launcher_relay.m"
static NSInteger index_of(NSArray<NSDictionary *> *c, NSString *v, NSInteger dflt)
{
    for (NSUInteger k = 0; k < c.count; k++) if ([c[k][@"value"] isEqualToString:v ?: @""]) return (NSInteger)k;
    return dflt;
}
/* the chosen settings as environment for the runtime (each read later, after start-up: df_res.c, ddraw.c, df_frame.c,
 * df_net.c, portmap.c; DF_WHEEL_CYCLE by the host, main.m). An environment already set by the player (a terminal) wins. */
static void apply(NSString *shape, NSString *fps, NSString *nova, NSString *router, NSString *controls)
{
    if (!getenv("DF_RES") && [shape isEqualToString:@"off"]) setenv("DF_RES", "off", 1);
    if (!getenv("DSR_FPSCAP") && !getenv("DF_HIGH_FPS")) {
        if ([fps isEqualToString:@"original"]) setenv("DF_HIGH_FPS", "0", 1);
        else if ([fps isEqualToString:@"unlimited"] || valid_fps(fps)) {
            setenv("DSR_FPSCAP", [fps isEqualToString:@"unlimited"] ? "0" : fps.UTF8String, 1);
            if (!getenv("DSR_VSYNC")) setenv("DSR_VSYNC", "0", 1);
        }
    }
    if (!getenv("DF_NO_P2P") && [nova isEqualToString:@"off"]) setenv("DF_NO_P2P", "1", 1);
    if (!getenv("DS_NO_PORTMAP") && [router isEqualToString:@"off"]) setenv("DS_NO_PORTMAP", "1", 1);
    if (!getenv("DF_WHEEL_CYCLE") && [controls isEqualToString:@"modern"]) setenv("DF_WHEEL_CYCLE", "1", 1);   /* the wheel cycles weapons */
}
/* the art: <data>/art, else the copy in the app (Resources/art) */
static NSImage *art(NSString *data, NSString *name)
{
    NSMutableArray *dirs = [NSMutableArray arrayWithObject:getenv("DS_LAUNCHER_ART") ? @(getenv("DS_LAUNCHER_ART")) : [data stringByAppendingPathComponent:@"art"]];
    if (getenv("DS_LAUNCHER_ART")) goto look;
    if (NSBundle.mainBundle.resourcePath) [dirs addObject:[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"art"]];
look:
    for (NSString *d in dirs) for (NSString *ext in @[@"png", @"jpg"]) {
        NSImage *i = [[NSImage alloc] initWithContentsOfFile:[[d stringByAppendingPathComponent:name] stringByAppendingPathExtension:ext]];
        if (i.size.width > 16) return i;
    }
    return nil;
}
/* the part of an image with any opacity (Steam's logos come with empty margins), its bottom `cut` share left off */
static NSImage *trimmed(NSImage *img, CGFloat cut)
{
    CGImageRef c = [img CGImageForProposedRect:NULL context:nil hints:nil]; if (!c) return img;
    size_t w = CGImageGetWidth(c), h = CGImageGetHeight(c); uint8_t *px = calloc(w * h, 4);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB(); CGContextRef g = CGBitmapContextCreate(px, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextDrawImage(g, CGRectMake(0, 0, w, h), c);
    size_t x0 = w, y0 = h, x1 = 0, y1 = 0;
    for (size_t y = 0; y < h; y++) for (size_t x = 0; x < w; x++) if (px[(y * w + x) * 4 + 3] > 8) { if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y; }
    CGContextRelease(g); CGColorSpaceRelease(cs); free(px);
    if (x1 < x0) return img;
    CGImageRef t = CGImageCreateWithImageInRect(c, CGRectMake(x0, y0, x1 - x0 + 1, (y1 - y0 + 1) * (1 - cut)));   /* bitmap rows run top-down here */
    NSImage *r = [[NSImage alloc] initWithCGImage:t size:NSZeroSize]; CGImageRelease(t);
    return cut > 0 ? trimmed(r, 0) : r;
}

// ---------------------------------------------------------------- controls: the games' own key maps
/* Each soldier carries a key map: 12-byte entries {Windows virtual key, mouse button (1-3, 0 none), 0} in the order of
 * the game's Remap Keyboard screen. Delta Force: 46 entries at 0x6a0 of each of player01..09.ply. Delta Force 2: 59
 * entries at 0x2e0 of each of the five 0x6e8-byte soldier records after df2plyrs.sav's 8-byte header ("FPBC"), and the
 * same 59 at the start of Df2.dfk, the map a new soldier gets. Classic is the map the games shipped with; Modern moves
 * to WASD and a modern shooter's keys, and every action the move displaced gets a key of its own (Key Guide lists them).
 * Only the key of an entry is written: the mouse buttons (fire 1, scope 2, prone 3) stay. The files are written into the
 * data folder's copy of the game folder (the runtime reads it first), the originals backed up once to <data>/backup.
 * The game's own Remap screen still works: a map that is neither preset shows as Custom and is left alone. */
#ifdef DF2_EDITION
enum { KEYS_N = 59 };
static const uint8_t classic_keys[KEYS_N] = {
    0x25,0x27,0x26,0x28,0x22,0x23,0x2E,0x20,0x11,0x53,0x10,0x08,0x42,0x31,0x32,0x33,0x34,0x35,0x36,0x37,0x38,0x39,0x30,0xDD,0xDB,0x54,0x59,0x57,0x41,0x56,
    0x44,0x4D,0x50,0x4C,0xBA,0xBE,0x09,0x4F,0x52,0x46,0x47,0x43,0x48,0x51,0x24,0x58,0x5A,0x4E,0x49,0x6F,0x6A,0x6D,0x6B,0x61,0x63,0x60,0x6E,0xDC,0x45};
static const uint8_t modern_keys[KEYS_N] = {
    0x41,0x44,0x57,0x53,0x5A,0x43,0x58,0x20,0x11,0x51,0x10,0x08,0x42,0x31,0x32,0x33,0x34,0x35,0x36,0x37,0x38,0x47,0x30,0xDD,0xDB,0x54,0x59,0xBC,0x56,0x2E,
    0x48,0x52,0x50,0x4C,0xBA,0xBE,0x4A,0x4F,0x23,0x46,0x09,0x4D,0xC0,0x39,0x24,0x21,0x22,0x4E,0x49,0x6F,0x6A,0x6D,0x6B,0x61,0x63,0x60,0x6E,0xDC,0x45};
#else
enum { KEYS_N = 46 };
static const uint8_t classic_keys[KEYS_N] = {
    0x25,0x27,0x26,0x28,0x22,0x23,0x2E,0x20,0x11,0x53,0x10,0x08,0x42,0x31,0x32,0x33,0x34,0x35,0x36,0x37,0x38,0x39,0x30,0xBB,0xBD,0x54,0x59,0x57,0x41,0x56,
    0x44,0x4D,0x68,0x62,0x66,0x64,0x09,0x4F,0x52,0x46,0x47,0x43,0x48,0x51,0x45,0x24};
static const uint8_t modern_keys[KEYS_N] = {
    0x41,0x44,0x57,0x53,0x5A,0x43,0x58,0x20,0x11,0x51,0x10,0x08,0x42,0x31,0x32,0x33,0x34,0x35,0x36,0x37,0x38,0x47,0x30,0xBB,0xBD,0x54,0x59,0xBC,0x56,0x2E,
    0x48,0x52,0x68,0x62,0x66,0x64,0x4A,0x4F,0x23,0x46,0x09,0x4D,0xC0,0x39,0x45,0x24};
#endif
/* the files holding key maps, each with its maps: (name, map offsets, the matching soldier-name offsets, -1 for none) */
static NSArray<NSArray *> *keymap_files(void)
{
#ifdef DF2_EDITION
    NSMutableArray *maps = [NSMutableArray array], *names = [NSMutableArray array];
    for (int r = 0; r < 5; r++) { [maps addObject:@(8 + r * 0x6e8 + 0x2e0)]; [names addObject:@(8 + r * 0x6e8 + 4)]; }
    return @[@[@"df2plyrs.sav", maps, names], @[@"Df2.dfk", @[@0], @[@-1]]];
#else
    NSMutableArray *a = [NSMutableArray array];
    for (int k = 1; k <= 9; k++) [a addObject:@[[NSString stringWithFormat:@"player%02d.ply", k], @[@0x6a0], @[@4]]];
    return a;
#endif
}
/* the file the game reads: the data folder's copy if there is one, else the game folder's */
static NSString *keymap_source(NSString *game, NSString *data, NSString *name)
{
    NSString *ov = [[data stringByAppendingPathComponent:@"game"] stringByAppendingPathComponent:name];
    if ([NSFileManager.defaultManager fileExistsAtPath:ov]) return ov;
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:game error:nil])   /* the game folder's spelling */
        if ([f caseInsensitiveCompare:name] == NSOrderedSame) return [game stringByAppendingPathComponent:f];
    return nil;
}
static int keymap_kind(const uint8_t *p)    /* 1 Classic, 2 Modern, 0 something else */
{
    int c = 1, m = 1;
    for (int k = 0; k < KEYS_N; k++) { uint32_t v; memcpy(&v, p + 12 * k, 4); if (v != classic_keys[k]) c = 0; if (v != modern_keys[k]) m = 0; }
    return c ? 1 : m ? 2 : 0;
}
/* a soldier someone made: a name, and not the empty slot's "New Operative" (Delta Force 2 leaves an empty slot blank) */
static BOOL soldier_named(NSData *d, NSInteger at)
{
    if (at < 0 || at + 16 > (NSInteger)d.length) return NO;
    const char *n = (const char *)d.bytes + at; char name[17] = {0}; memcpy(name, n, 16);
    return name[0] && strcasecmp(name, "New Operative");
}
/* the named soldiers' maps now: "classic", "modern", "custom" (any of them changed in the game), or nil when they are
 * a mix of the two presets (or there are none) */
static NSString *controls_state(NSString *game, NSString *data)
{
    int c = 0, m = 0, other = 0;
    for (NSArray *f in keymap_files()) {
        NSString *src = keymap_source(game, data, f[0]); NSData *d = src ? [NSData dataWithContentsOfFile:src] : nil; if (!d) continue;
        NSArray *maps = f[1], *names = f[2];
        for (NSUInteger i = 0; i < maps.count; i++) {
            NSUInteger o = [maps[i] unsignedIntegerValue];
            if (o + 12 * KEYS_N > d.length || !soldier_named(d, [names[i] integerValue])) continue;
            int k = keymap_kind((const uint8_t *)d.bytes + o); if (k == 1) c++; else if (k == 2) m++; else other++;
        }
    }
    return other ? @"custom" : c && !m ? @"classic" : m && !c ? @"modern" : nil;
}
/* writes a preset into the maps (in the data folder's copy): every map when `all` (the player picked the layout just
 * now), else the empty slots' and the ones still on a preset (a soldier made since gets the layout; one changed in the
 * game's Remap screen keeps its keys). Only changed files are written; returns NO if one couldn't be. */
static BOOL controls_apply(NSString *game, NSString *data, BOOL modern, BOOL all)
{
    NSFileManager *fm = NSFileManager.defaultManager; NSString *ovd = [data stringByAppendingPathComponent:@"game"], *bk = [data stringByAppendingPathComponent:@"backup/controls"];
    BOOL first = ![fm fileExistsAtPath:bk], ok = YES;
    [fm createDirectoryAtPath:ovd withIntermediateDirectories:YES attributes:nil error:nil];
    if (first) [fm createDirectoryAtPath:bk withIntermediateDirectories:YES attributes:nil error:nil];
    const uint8_t *keys = modern ? modern_keys : classic_keys;
    for (NSArray *f in keymap_files()) {
        NSString *src = keymap_source(game, data, f[0]); NSMutableData *d = src ? [NSMutableData dataWithContentsOfFile:src] : nil; if (!d) continue;
        NSData *was = [d copy]; NSArray *maps = f[1], *names = f[2];
        for (NSUInteger i = 0; i < maps.count; i++) {
            NSUInteger o = [maps[i] unsignedIntegerValue]; if (o + 12 * KEYS_N > d.length) continue;
            uint8_t *p = (uint8_t *)d.mutableBytes + o;
            if (!all && soldier_named(d, [names[i] integerValue]) && !keymap_kind(p)) continue;   /* the player's own keys */
            for (int k = 0; k < KEYS_N; k++) { uint32_t v = keys[k]; memcpy(p + 12 * k, &v, 4); }
        }
        if ([d isEqualToData:was]) continue;
        if (first) [was writeToFile:[bk stringByAppendingPathComponent:f[0]] atomically:YES];   /* the maps as they were, once */
        if (![d writeToFile:[ovd stringByAppendingPathComponent:f[0]] atomically:YES]) ok = NO;
    }
    return ok;
}
/* the game controller (host/df_pad.h) presses the keys of the soldiers' map: DF_PAD_KEYS, one hex byte per entry, from
 * the preset, or with Custom from the first named soldier with keys of his own */
static void pad_env(NSString *game, NSString *data, NSString *controls)
{
    if (getenv("DF_PAD_KEYS")) return;
    uint8_t k[KEYS_N]; memcpy(k, [controls isEqualToString:@"modern"] ? modern_keys : classic_keys, KEYS_N);
    if ([controls isEqualToString:@"custom"]) {
        BOOL found = NO;
        for (NSArray *f in keymap_files()) {
            NSString *src = keymap_source(game, data, f[0]); NSData *d = src ? [NSData dataWithContentsOfFile:src] : nil; if (!d) continue;
            NSArray *maps = f[1], *names = f[2];
            for (NSUInteger i = 0; i < maps.count && !found; i++) {
                NSUInteger o = [maps[i] unsignedIntegerValue];
                if (o + 12 * KEYS_N > d.length || !soldier_named(d, [names[i] integerValue]) || keymap_kind((const uint8_t *)d.bytes + o)) continue;
                for (int j = 0; j < KEYS_N; j++) k[j] = ((const uint8_t *)d.bytes)[o + 12 * j];
                found = YES;
            }
            if (found) break;
        }
    }
    char hex[2 * KEYS_N + 1]; for (int j = 0; j < KEYS_N; j++) snprintf(hex + 2 * j, 3, "%02X", k[j]);
    setenv("DF_PAD_KEYS", hex, 1);
}
static NSArray<NSDictionary *> *controls_choices(BOOL custom)
{
    NSMutableArray *a = [NSMutableArray arrayWithObjects:
        @{@"value": @"classic", @"label": @"Classic", @"note": @"The game's own keys: arrows to move, mouse to look"},
        @{@"value": @"modern", @"label": @"Modern", @"note": @"WASD, Space, C, Z, R, G, mouse wheel: see Key Guide"}, nil];
    if (custom) [a addObject:@{@"value": @"custom", @"label": @"Custom", @"note": @"Your own, from the game's Remap screen: kept as it is"}];
    return a;
}
/* the controller's buttons (host/df_pad.h), the same with every layout */
#ifdef DF2_EDITION
#define PAD_R3 "   Night vision: R3"
#else
#define PAD_R3 ""
#endif
#define PAD_GUIDE \
    "Controller (Xbox, PlayStation, ...): Move: left stick (a small push walks)   Look: right stick\n" \
    "Fire: RT   Scope: LT   Jump: A   Crouch / stand: tap B, prone: hold B\n" \
    "Reload: X   Next weapon: Y   Grenade: RB   Binoculars: LB\n" \
    "Zoom: d-pad up / down   Next waypoint: d-pad left   Audio command: d-pad right\n" \
    "Map: View   Objectives: L3" PAD_R3 "   End mission: Menu, then A (B carries on)\n" \
    "In the menus: either stick moves the pointer, A clicks, B goes back."
/* the Key Guide: the chosen layout's keys */
static NSString *key_guide(BOOL modern)
{
    if (!modern) return
        @"Move: arrow keys (Shift walks)   Look: mouse\n"
         "Fire: left button or Ctrl   Scope: right button or S\n"
         "Jump: Space   Stand / Crouch / Prone: fn-Delete / fn-Right / fn-Down (Delete / End / Page Down)\n"
         "Weapons: 1–0, Backspace or middle button cycles\n"
         "Change magazine: M   Binoculars: B   Drop: D\n"
         "Map: C   Goals: G   Orders: O   Waypoint: W   Audio command: A\n"
         "Talk: T   Team talk: Y\n\n"
         "As in the game's manual. Change any key in the game's Settings › Keyboard Remap.\n\n" PAD_GUIDE;
    return
        @"Move: W A S D (Shift walks)   Look: mouse\n"
         "Fire: left button (or Ctrl)   Scope: right button (or Q)\n"
         "Jump: Space   Crouch: C   Prone: Z   Stand: X\n"
         "Reload (change magazine): R   Grenade: G\n"
         "Weapons: 1–8, mouse wheel or Backspace cycles   Laser designator: 0\n"
         "Binoculars: B   Drop item: H\n"
         "Objectives: Tab   Map: M   Orders: O   Recent messages: fn-Right (End)\n"
         "Next waypoint: ,   Audio command: V   Next flag: 9   Team tags: F\n"
#ifdef DF2_EDITION
         "Night vision: N   Scope zoom: E   Scope zero: fn-Up / fn-Down\n"
         "Forward observer: J   Turbo: `   Video resolution: fn-Delete\n"
#else
         "Previous waypoint: E   Forward observer: J   Turbo: `   Video resolution: fn-Delete\n"
#endif
         "Talk: T   Team talk: Y\n\n"
         "Written into your soldiers' own key maps: the game's Settings › Keyboard Remap shows them, and can change any.\n\n" PAD_GUIDE;
}
@interface DSBlockTarget : NSObject      /* a button action as a block */
@property (copy) void (^fire)(NSInteger tag);
- (void)clicked:(NSButton *)b;
@end
@implementation DSBlockTarget
- (void)clicked:(NSButton *)b { if (self.fire) self.fire(b.tag); }
@end

// ---------------------------------------------------------------- updates
/* install.sh gives each app an updater (Contents/MacOS/update, passed in DS_UPDATER): it fetches the branch the app
 * follows (main, or nightly for Nightly) from GitHub into a worktree of the checkout the app was installed from and
 * rebuilds the app from it, keeping the game folder, saves and settings. The launcher asks GitHub (in the
 * background, each time it opens) whether that branch moved past the commit the app was built from. */
enum { UPD_NONE, UPD_CHECKING, UPD_CURRENT, UPD_AVAILABLE, UPD_ERROR };
static void on_main(dispatch_block_t b) { CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, b); CFRunLoopWakeUp(CFRunLoopGetMain()); }
static NSString *short_commit(NSString *c) { return c.length > 7 ? [c substringToIndex:7] : (c ?: @""); }
static NSString *update_check(NSString *updater)   /* the newest commit of the branch on GitHub; nil if it can't be reached */
{
    NSTask *t = [NSTask new]; t.executableURL = [NSURL fileURLWithPath:@"/bin/bash"]; t.arguments = @[updater, @"--check"];
    NSPipe *p = [NSPipe pipe]; t.standardOutput = p; t.standardError = [NSFileHandle fileHandleWithNullDevice];
    if (![t launchAndReturnError:nil]) return nil;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ if (t.running) [t terminate]; });
    NSData *d = [p.fileHandleForReading readDataToEndOfFile]; [t waitUntilExit];
    NSString *out = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (t.terminationStatus != 0 || !out.length) return nil;
    if (out.length >= 40) return [out substringToIndex:40];   /* a commit (an app built from source) */
    return [out rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location == NSNotFound ? out : nil;   /* a release's tag (the downloaded app) */
}
static NSArray<NSDictionary *> *update_choice(int state, NSString *branch, NSString *built, NSString *latest)
{
    NSString *label = @"Not available", *note = @"This copy wasn't installed from the GitHub repository";
    switch (state) {
    case UPD_CHECKING: label = @"Checking..."; note = [NSString stringWithFormat:@"Asking GitHub for the newest %@", branch]; break;
    case UPD_CURRENT: label = @"Up to date"; note = [NSString stringWithFormat:@"%@ %@", branch, short_commit(built)]; break;
    case UPD_AVAILABLE: label = @"Update available"; note = [NSString stringWithFormat:@"%@ -> %@: press to install", short_commit(built), short_commit(latest)]; break;
    case UPD_ERROR: label = @"Couldn't check"; note = @"GitHub unreachable or not signed in: press to retry"; break;
    }
    return @[@{@"value": @"", @"label": label, @"note": note}];
}
/* the phase of install.sh's output, in words */
static NSString *update_phase(NSString *line, NSString *branch)
{
    if ([branch isEqualToString:@"release"]) {   /* the downloaded app's updater (setup/update.sh) */
        if ([line hasPrefix:@"== downloading "]) return [NSString stringWithFormat:@"Downloading %@ from GitHub", [line substringFromIndex:15]];
        if ([line hasPrefix:@"== unpacking"]) return @"Unpacking it";
        if ([line hasPrefix:@"== installing"]) return @"Installing the new app";
        return nil;
    }
    if ([line hasPrefix:@"== fetching"]) return @"Downloading the update from GitHub";
    if ([line hasPrefix:[NSString stringWithFormat:@"== %@:", branch]]) return [@"Got " stringByAppendingString:[line substringFromIndex:branch.length + 4]];
    if ([line hasPrefix:@"== analysis"]) return @"Rebuilding from your game: analysing its code (1 of 4)";
    if ([line hasPrefix:@"== lifting"]) return @"Rebuilding from your game: translating to native code (2 of 4)";
    if ([line hasPrefix:@"== compiling"]) return @"Rebuilding from your game: compiling (3 of 4)";
    if ([line hasPrefix:@"== installing"]) return @"Installing the new app (4 of 4)";
    return nil;
}
/* runs the updater with a progress window (modal); returns YES when the app was rebuilt */
static BOOL update_run(NSWindow *parent, NSString *updater, NSString *branch, NSString *logPath)
{
    NSPanel *pn = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 520, 170) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    pn.title = @"Updating";
    NSTextField *title = [NSTextField labelWithString:@"Updating to the newest version"]; title.font = [NSFont boldSystemFontOfSize:14]; title.frame = NSMakeRect(20, 128, 480, 22);
    NSTextField *status = [NSTextField wrappingLabelWithString:@"Starting..."]; status.frame = NSMakeRect(20, 64, 480, 56);
    NSProgressIndicator *spin = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(20, 44, 480, 12)]; spin.indeterminate = YES; [spin startAnimation:nil];
    NSTextField *time = [NSTextField labelWithString:@"This takes a few minutes. Your saves and settings are kept."]; time.font = [NSFont systemFontOfSize:11]; time.textColor = NSColor.secondaryLabelColor; time.frame = NSMakeRect(20, 14, 360, 18);
    NSButton *btn = [NSButton buttonWithTitle:@"Close" target:nil action:nil]; btn.frame = NSMakeRect(400, 8, 100, 30); btn.hidden = YES;
    for (NSView *x in @[title, status, spin, time, btn]) [pn.contentView addSubview:x];
    if (parent) [pn setFrameOrigin:NSMakePoint(NSMidX(parent.frame) - 260, NSMidY(parent.frame) - 85)]; else [pn center];
    [[NSFileManager defaultManager] createFileAtPath:logPath contents:nil attributes:nil];
    NSFileHandle *log = [NSFileHandle fileHandleForWritingAtPath:logPath];
    NSTask *t = [NSTask new]; t.executableURL = [NSURL fileURLWithPath:@"/bin/bash"]; t.arguments = @[updater];
    NSPipe *pipe = [NSPipe pipe]; t.standardOutput = pipe; t.standardError = pipe;
    NSMutableString *pending = [NSMutableString new], *tail = [NSMutableString new];
    pipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        NSData *d = h.availableData; if (!d.length) return;
        [log writeData:d];
        NSString *chunk = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
        @synchronized (pending) {
            [pending appendString:chunk];
            NSRange nl;
            while ((nl = [pending rangeOfString:@"\n"]).location != NSNotFound) {
                NSString *line = [pending substringToIndex:nl.location]; [pending deleteCharactersInRange:NSMakeRange(0, nl.location + 1)];
                [tail appendFormat:@"%@\n", line]; if (tail.length > 600) [tail deleteCharactersInRange:NSMakeRange(0, tail.length - 600)];
                NSString *ph = update_phase(line, branch);
                if (ph) on_main(^{ status.stringValue = ph; });
            }
        }
    };
    __block BOOL ok = NO;
    __attribute__((objc_precise_lifetime)) DSBlockTarget *bt = [DSBlockTarget new];   /* a button's target is weak: kept here */
    bt.fire = ^(NSInteger tag) { (void)tag; [NSApp stopModal]; };
    btn.target = bt; btn.action = @selector(clicked:);
    t.terminationHandler = ^(NSTask *task) {
        int code = task.terminationStatus;
        on_main(^{
            pipe.fileHandleForReading.readabilityHandler = nil; [log closeFile];
            [spin stopAnimation:nil]; spin.hidden = YES; btn.hidden = NO;
            if (code == 0) { ok = YES; title.stringValue = @"Updated"; status.stringValue = @"The new version is installed. The app restarts when you press Restart."; btn.title = @"Restart"; }
            else {
                NSString *last; @synchronized (pending) { last = [[tail componentsSeparatedByString:@"\n"] componentsJoinedByString:@" "]; }
                title.stringValue = @"The update didn't finish";
                status.stringValue = [NSString stringWithFormat:@"Nothing was changed if it stopped before installing. Details: %@  (%@)", logPath,
                                      last.length > 160 ? [last substringFromIndex:last.length - 160] : last];
                time.stringValue = @"";
            }
        });
    };
    if (![t launchAndReturnError:nil]) { [log closeFile]; return NO; }
    [pn makeKeyAndOrderFront:nil];
    [NSApp runModalForWindow:pn];
    [pn orderOut:nil];
    return ok;
}


/* Shows the launch window (modal) unless DS_NO_LAUNCHER is set; returns 0 to quit. DS_LAUNCHER_SHOT=<png> renders it
 * to an image instead (development; DS_LAUNCHER_OPEN=<group> renders that group's panel open). */
int ds_launcher_run(const char *game_dir, const char *data_dir)
{
    NSString *game = @(game_dir), *data = getenv("DS_LAUNCHER_HOME") ? @(getenv("DS_LAUNCHER_HOME")) : @(data_dir), *plistPath = [data stringByAppendingPathComponent:@"launcher.plist"];
    NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:plistPath] ?: @{};
    DSRow *shape = [DSRow new], *fps = [DSRow new], *nova = [DSRow new], *router = [DSRow new], *controls = [DSRow new];
    shape.title = @"Screen Shape"; shape.choices = shape_choices(); shape.index = index_of(shape.choices, saved[@"screenShape"], 0);
    fps.title = @"Frame Rate"; fps.choices = framerate_choices(saved[@"frameRate"]); fps.index = index_of(fps.choices, saved[@"frameRate"], 0);
    __weak DSRow *weakFPS = fps;
    fps.didStep = ^(NSInteger previous) {
        DSRow *row = weakFPS;
        if (![row.choices[row.index][@"value"] isEqualToString:@"custom"]) return;
        row.index = previous; /* Cancel keeps the previous choice. */
        NSAlert *alert = [NSAlert new]; alert.messageText = @"Custom Frame Rate";
        alert.informativeText = @"Enter a whole number from 1 to 10,000 FPS.";
        NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 26)];
        field.stringValue = valid_fps(row.choices[previous][@"value"]) ? row.choices[previous][@"value"] : @"120";
        alert.accessoryView = field; [alert addButtonWithTitle:@"Set Limit"]; [alert addButtonWithTitle:@"Cancel"];
        [alert.window setInitialFirstResponder:field];
        while ([alert runModal] == NSAlertFirstButtonReturn) {
            NSString *value = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (!valid_fps(value)) { NSBeep(); continue; }
            value = [NSString stringWithFormat:@"%ld", (long)value.integerValue];
            row.choices = framerate_choices(value); row.index = index_of(row.choices, value, 0); break;
        }
    };
    nova.title = @"NovaWorld"; nova.choices = novaworld_choices(); nova.index = index_of(nova.choices, saved[@"novaWorld"], 0);
    router.title = @"Router"; router.choices = router_choices(); router.index = index_of(router.choices, saved[@"router"], 0);
    NSString *keys = controls_state(game, data) ?: saved[@"controls"] ?: @"classic";   /* what the soldiers' key maps are now */
    controls.title = @"Controls"; controls.choices = controls_choices([keys isEqualToString:@"custom"]); controls.index = index_of(controls.choices, keys, 0);
    NSString *(^val)(DSRow *) = ^NSString *(DSRow *r) { return r.choices[r.index][@"value"]; };
    const char *shot = getenv("DS_LAUNCHER_SHOT");
    if (getenv("DS_NO_LAUNCHER") && !shot) {
        if (saved.count) apply(val(shape), val(fps), val(nova), val(router), keys);
        pad_env(game, data, keys);
        return 1;
    }

    NSString *updater = getenv("DS_UPDATER") ? @(getenv("DS_UPDATER")) : nil, *branch = getenv("DS_UPDATE_BRANCH") ? @(getenv("DS_UPDATE_BRANCH")) : @"main";
    NSString *built = getenv("DS_BUILT_COMMIT") ? @(getenv("DS_BUILT_COMMIT")) : @"";
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:updater ?: @""]) updater = nil;
    DSRow *upd = [DSRow new]; upd.title = @"Updates";
    __block int ustate = updater ? UPD_CHECKING : UPD_NONE; __block NSString *latest = nil;
    upd.choices = update_choice(ustate, branch, built, nil);
    BOOL shotMode = shot != NULL;
    DSSection *display = [DSSection new], *multi = [DSSection new], *guide = [DSSection new], *updSec = [DSSection new];
    display.title = @"Display"; display.rows = @[shape, fps];
    DSRow *online = [DSRow new]; online.title = @"Online"; online.choices = online_choices(); online.index = index_of(online.choices, saved[@"online"], 0);
    NSMutableDictionary<NSString *, DSRow *> *relayRows = [NSMutableDictionary dictionary];
    NSArray<DSRow *> *relay = rl_rows(saved, relayRows, online, strdup(game.fileSystemRepresentation));   /* Online Server's rows (launcher_relay.m) */
    nova.shown = router.shown = ^BOOL { return !rl_on(); };
    multi.title = @"Multiplayer"; multi.rows = [[@[online] arrayByAddingObjectsFromArray:relay] arrayByAddingObjectsFromArray:@[nova, router]];
    __weak DSRow *wnova = nova, *wrouter = router;
    multi.summary = ^NSString * {                                      /* (as the tile read before: the list, then the router) */
        if (rl_on()) return rl_summary();
        return [NSString stringWithFormat:@"%@ · %@", wnova.choices[wnova.index][@"label"], wrouter.choices[wrouter.index][@"label"]];
    };
    guide.title = @"Key Guide"; guide.summary = ^NSString * { return [val(controls) isEqualToString:@"modern"] ? @"Modern: WASD · Space · C · Z · R · G · Tab · M"
                                                                    : [val(controls) isEqualToString:@"custom"] ? @"Your own keys, set in the game" : @"Classic: arrows · Ctrl · S · Delete · End · Page Down"; };
    updSec.title = @"Updates"; updSec.summary = ^NSString * { NSDictionary *c = upd.choices[upd.index]; return [c[@"note"] length] ? [NSString stringWithFormat:@"%@ · %@", c[@"label"], c[@"note"]] : c[@"label"]; };
    DSRow *crashRow = [DSRow new]; crashRow.title = @"Crash Log"; crashRow.choices = crashlog_choices(); crashRow.index = crashlog_pref_on(saved) ? 0 : 1;
    DSSection *crashSec = [DSSection new]; crashSec.title = @"Crash Log"; crashSec.rows = @[crashRow]; crashSec.caption = CRASHLOG_CAPTION;
    crashSec.summary = ^NSString * { return crashRow.index ? @"Off · No log is kept" : @"On · Nothing personal; sent only if you choose"; };
    DSLaunchView *v = [[DSLaunchView alloc] initWithFrame:NSMakeRect(0, 0, 980, 660)];
    rlView = v; v.onChange = ^{ rl_refresh(); };                     /* a Server or Room change: the rows' words again */
    if (rl_on() && rl_last_error(data)) v.note = [@"Last game, the online server: " stringByAppendingString:rl_last_error(data)];
    v.top = @[controls]; v.sections = @[display, multi, guide, updSec, crashSec]; v.open = -1; v.hover = v.pressed = HIT_NONE;
#ifdef DF2_EDITION
    v.maker = @"NOVALOGIC  ·  1999"; v.place = @"OPERATION: THE ART OF WAR";
    v.blurb = @"Delta Force goes back in: forty missions on four continents, in snow, rain and fog, with the whole squad on the radio.";
#else
    v.maker = @"NOVALOGIC  ·  1998"; v.place = @"1ST SFOD-D  ·  DELTA";
    v.blurb = @"America's elite counter-terrorist unit goes in by night: over forty missions across five continents of rolling Voxel Space terrain.";
#endif
    v.onSaves = ^{ [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:[data stringByAppendingPathComponent:@"game"]]]; };   /* the soldiers' files */
    v.onFiles = ^{ [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:game]]; };
    v.note = @"F12 releases or captures the mouse. Renderer (Colors: Hardware, 16 Million, 256) and resolution: in the game's own Settings. Join by address under Internet.";
    __weak DSLaunchView *wv = v; __weak DSRow *wu = upd, *wc = controls;
    guide.activate = ^{
        BOOL modern = [val(wc) isEqualToString:@"modern"];
        NSAlert *a = [NSAlert new]; a.messageText = modern ? @"Modern Controls" : [val(wc) isEqualToString:@"custom"] ? @"Your Controls" : @"Classic Controls";
        a.informativeText = [val(wc) isEqualToString:@"custom"] ? @"Your soldiers' keys were changed in the game's own Settings › Keyboard Remap, which lists them. "
                                                                   "Choose Classic or Modern under Controls to start again from one of those.\n\n" PAD_GUIDE : key_guide(modern);
        [a addButtonWithTitle:@"OK"]; [a runModal];
    };
    updSec.activate = ^{ if (wu.activate) wu.activate(); };
    void (^check)(void) = ^{
        if (!updater) return;
        ustate = UPD_CHECKING; wu.choices = update_choice(ustate, branch, built, nil); wv.needsDisplay = YES;
        void (^done)(NSString *) = ^(NSString *l) {
            latest = l; ustate = !l ? UPD_ERROR : [l isEqualToString:built] ? UPD_CURRENT : UPD_AVAILABLE;
            wu.choices = update_choice(ustate, branch, built, l); wv.needsDisplay = YES;
        };
        if (shotMode) { done(update_check(updater)); return; }               /* development: the result in the image */
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ NSString *l = update_check(updater); on_main(^{ done(l); }); });
    };
    check();
    upd.activate = ^{
        if (ustate == UPD_CHECKING) return;
        if (ustate != UPD_AVAILABLE) { check(); return; }
        NSAlert *a = [NSAlert new];
        a.messageText = [NSString stringWithFormat:@"Update to the newest %@?", [branch isEqualToString:@"nightly"] ? @"Nightly" : @"version"];
        a.informativeText = [branch isEqualToString:@"release"] ? [NSString stringWithFormat:@"%@ is downloaded from GitHub and replaces this app. Your game, soldiers and settings are kept; if the game's code changed, it is rebuilt from your copy when the app starts again.", latest]
                          : [NSString stringWithFormat:@"The %@ branch (%@) is downloaded from GitHub and the app is rebuilt from your own copy of the game, "
                             "which takes a few minutes. Your game folder, soldiers and settings are kept. The app restarts when it is done.", branch, short_commit(latest)];
        [a addButtonWithTitle:@"Update"]; [a addButtonWithTitle:@"Cancel"];
        if ([a runModal] != NSAlertFirstButtonReturn) return;
        NSString *logPath = [data stringByAppendingPathComponent:@"update.log"];
        if (update_run(wv.window, updater, branch, logPath)) {   /* restart: the new app, then this one ends */
            NSString *app = [[[updater stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
            NSTask *o = [NSTask new]; o.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"]; o.arguments = @[@"-n", app];
            [o launchAndReturnError:nil]; [o waitUntilExit];
            exit(0);
        }
        check();
    };
#ifdef DF2_EDITION
    CGFloat tagline = 0.2;                                  /* Delta Force 2's logo without its "THE ART OF WAR" line */
#else
    CGFloat tagline = 0;
#endif
    NSImage *logo = art(data, @"logo"); v.logo = logo ? trimmed(logo, tagline) : nil;
    {   /* the slides: Steam's key art and screenshots among the game's own screens and intro; the portrait; the cards */
        NSImage *hero = art(data, @"backdrop"), *menu = art(data, @"menu");
        NSMutableArray<NSImage *> *sc = [NSMutableArray array], *shots = [NSMutableArray array];
        for (int k = 1; k <= 16; k++) { NSImage *i = ready(art(data, [NSString stringWithFormat:@"scene-%d", k]), 1600); if (i) [sc addObject:i]; }
        for (int k = 1; k <= 6; k++) { NSImage *i = ready(art(data, [NSString stringWithFormat:@"store-shot-%d", k]), 1600); if (i) [shots addObject:i]; }
        if (!shots.count && art(data, @"shot")) [shots addObject:ready(art(data, @"shot"), 1600)];
        for (NSUInteger k = 0; k < shots.count; k++) [sc insertObject:shots[k] atIndex:MIN(sc.count, 1 + 2 * k)];
        if (!sc.count && (menu || hero)) [sc addObject:ready(menu ?: hero, 2400)];   /* (Steam's background is a plain texture: only without the rest) */
        v.scenes = sc; v.stone = menu;
        NSImage *cap = art(data, @"store-portrait"), *fr = art(data, @"portrait");
#ifdef DF2_EDITION
        CGFloat px = 0.42;                                              /* the squad, a little left of centre */
#else
        CGFloat px = 0.12;                                              /* the sniper, left of the screen's lettering */
#endif
        /* the portrait: the sharpest picture of the game there is. Delta Force 2: its intro's squad in silhouette in the
         * misty woods (1280x960); Delta Force: Steam's capsule (600x900: the dagger on the red), sharper than its 640x480
         * menu screens; the game's own screen only without them */
        NSImage *intro = nil;
#ifdef DF2_EDITION
        intro = art(data, @"scene-3") ?: art(data, @"scene-4");
        if (intro && intro.size.width < 1000) intro = nil;
#endif
        (void)px;
        NSImage *field = nil;                                           /* the largest in-game screenshot (Steam's store) */
        for (int k = 1; k <= 6; k++) { NSImage *i = art(data, [NSString stringWithFormat:@"store-shot-%d", k]);
            if (i && i.representations.firstObject.pixelsWide >= 1200 && (!field || i.representations.firstObject.pixelsWide > field.representations.firstObject.pixelsWide)) field = i; }
        if (intro) { v.portrait = ready(intro, 1600); v.portraitFx = 0.40; v.portraitFy = 0.5; v.portraitZ = 1.0; }
        else if (field) { v.portrait = ready(field, 1920); v.portraitFx = 0.78; v.portraitFy = 0.52; v.portraitZ = 1.32; }   /* the rifle's scope over the valley, the HUD's bars cropped off */
        else if (cap) { v.portrait = ready(cap, 900); v.portraitFx = 0.5; v.portraitFy = 0.30; v.portraitZ = 1.0; }
        else if (fr) { v.portrait = ready(fr, 1280); v.portraitFx = px; v.portraitFy = 0.6; v.portraitZ = 1.0; }
        /* the cards: in-game pictures (the store's screenshots, sharpest first), then the game's own screens */
        NSArray<NSImage *> *sharp = [shots sortedArrayUsingComparator:^NSComparisonResult(NSImage *a, NSImage *b) {
            CGFloat wa = a.representations.firstObject.pixelsWide, wb = b.representations.firstObject.pixelsWide;
            return wa > wb ? NSOrderedAscending : wa < wb ? NSOrderedDescending : NSOrderedSame; }];
        if (!sharp.count) sharp = sc;
        NSMutableArray *cards = [NSMutableArray array];
        for (NSUInteger k = 0; k < controls.choices.count; k++) [cards addObject:sharp.count ? sharp[(k * 2) % sharp.count] : (id)NSNull.null];
        v.cards = cards;
    }
    if (shot) {   /* development: the window as an image, at twice its size (a Retina display's pixels) */
        const char *open = getenv("DS_LAUNCHER_OPEN");
        if (open) for (NSInteger i = 0; i < (NSInteger)v.sections.count; i++) if ([v.sections[i].title caseInsensitiveCompare:@(open)] == NSOrderedSame) { v.open = i; v.focus = 0; }
        if (getenv("DS_LAUNCHER_PICK")) controls.index = index_of(controls.choices, @(getenv("DS_LAUNCHER_PICK")), controls.index);
        if (getenv("DS_LAUNCHER_PAGE")) { v.open = atoi(getenv("DS_LAUNCHER_PAGE")); v.focus = 0; }   /* a group opened */
        if (getenv("DS_LAUNCHER_FOCUS")) { v.focus = atoi(getenv("DS_LAUNCHER_FOCUS")); v.keyed = YES; }
        v.t = getenv("DS_LAUNCHER_TIME") ? atof(getenv("DS_LAUNCHER_TIME")) : 4.0;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)v.bounds.size.width * 2 pixelsHigh:(NSInteger)v.bounds.size.height * 2
                                                                    bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        rep.size = v.bounds.size;
        [v displayRectIgnoringOpacity:v.bounds inContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
        if (getenv("DS_LAUNCHER_TIMING")) {
            double t0 = CACurrentMediaTime();
            for (int k = 0; k < 60; k++) { v.t += 1.0 / 60; [v displayRectIgnoringOpacity:v.bounds inContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]]; }
            fprintf(stderr, "frame: %.1f ms\n", (CACurrentMediaTime() - t0) * 1000 / 60);
        }
        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(shot) atomically:YES];
        if (getenv("DS_LAUNCHER_APPLY")) {          /* development: the Controls choice written as Play would */
            NSString *c = val(controls); if (![c isEqualToString:@"custom"]) controls_apply(game, data, [c isEqualToString:@"modern"], ![c isEqualToString:keys]);
            printf("controls: %s -> %s\n", keys.UTF8String, (controls_state(game, data) ?: @"mixed").UTF8String);
        }
        return 0;
    }

    NSWindow *w = [[NSWindow alloc] initWithContentRect:v.frame styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;   /* ARC owns it: AppKit's default would release it again when the close button closes it (a crash on exit) */
    w.titlebarAppearsTransparent = YES; w.titleVisibility = NSWindowTitleHidden; w.movableByWindowBackground = YES; w.title = @DS2_TITLE;
    w.backgroundColor = NSColor.blackColor; w.contentView = v; [w center]; [w makeFirstResponder:v];
    __block int result = 0;
    __weak NSWindow *ww = w;
    v.onPlay = ^{ rl_play(ww, ^{ result = 1; [NSApp stopModal]; }); };   /* Online Server: its checks, and a relay got ready first */
    v.onQuit = ^{ rl_offer_stop(); result = 0; [NSApp stopModal]; };
    [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowWillCloseNotification object:w queue:nil usingBlock:^(NSNotification *n) { (void)n; [NSApp stopModal]; }];
    if (getenv("DS_LAUNCHER_PLAY")) [w orderFront:nil];               /* a test's window: never takes the keyboard from whoever is at the Mac */
    else { [NSApp activateIgnoringOtherApps:YES]; [w makeKeyAndOrderFront:nil]; }
    /* the animation, 60 times a second (in the modal loop's mode too); a controller: the d-pad or the left stick moves
     * (held: repeats), A chooses, B goes back, Start plays */
    double t0 = CACurrentMediaTime(); __block int held = 0; __block double next = 0; __block uint32_t was = 0;
    [GCController startWirelessControllerDiscoveryWithCompletionHandler:nil];
    NSTimer *anim = [NSTimer timerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *tm) {
        DSLaunchView *sv = wv; if (!sv) return;
        double t = sv.t = CACurrentMediaTime() - t0;
        GCExtendedGamepad *g = (GCController.current ?: GCController.controllers.firstObject).extendedGamepad;
        if (g && NSApp.active && sv.window.isKeyWindow) {
            float x = g.leftThumbstick.xAxis.value, y = g.leftThumbstick.yAxis.value;
            int dir = g.dpad.left.pressed || x < -0.6f ? NAV_LEFT : g.dpad.right.pressed || x > 0.6f ? NAV_RIGHT
                    : g.dpad.up.pressed || y > 0.6f ? NAV_UP : g.dpad.down.pressed || y < -0.6f ? NAV_DOWN : 0;
            if (dir != held) { held = dir; next = t + 0.38; if (dir) [sv nav:dir]; }
            else if (dir && t >= next) { next = t + 0.14; [sv nav:dir]; }
            uint32_t now = (g.buttonA.pressed ? 1u : 0) | (g.buttonB.pressed ? 2u : 0) | (g.buttonMenu.pressed ? 4u : 0), down = now & ~was; was = now;
            if (down & 1) [sv nav:NAV_OK]; else if (down & 2) [sv nav:NAV_BACK]; else if (down & 4) [sv nav:NAV_PLAY];
        } else { held = 0; was = 0; }
        sv.needsDisplay = YES;
        static double lastT; if (getenv("DS_LAUNCHER_TIMING") && t - lastT >= 1) {   /* development: frames a second, then quits after 6 */
            fprintf(stderr, "fps: %.0f\n", frames_drawn / (t - lastT)); frames_drawn = 0; lastT = t; if (t > 6) [NSApp stopModal]; }
    }];
    [[NSRunLoop currentRunLoop] addTimer:anim forMode:NSRunLoopCommonModes];
    if (getenv("DS_LAUNCHER_PLAY"))   /* development: Play pressed once the window is up */
        [[NSRunLoop currentRunLoop] addTimer:[NSTimer timerWithTimeInterval:1.5 repeats:NO block:^(NSTimer *tm) { if (wv.onPlay) wv.onPlay(); }] forMode:NSRunLoopCommonModes];
    [NSApp runModalForWindow:w];
    [anim invalidate];
    [w orderOut:nil];
    if (!result) return 0;
    NSString *cv = val(controls);
    if (![cv isEqualToString:@"custom"] && !controls_apply(game, data, [cv isEqualToString:@"modern"], ![cv isEqualToString:keys])) {
        NSAlert *a = [NSAlert new]; a.messageText = @"The controls couldn't be changed";
        a.informativeText = [NSString stringWithFormat:@"The soldiers' key maps in %@ couldn't be written. The game starts with the keys it had.", [data stringByAppendingPathComponent:@"game"]];
        [a runModal]; cv = controls_state(game, data) ?: keys;
    }
    NSMutableDictionary *kept = [@{@"screenShape": val(shape), @"frameRate": val(fps), @"novaWorld": val(nova), @"router": val(router), @"controls": cv,
                                   @"online": val(online), CRASHLOG_KEY: crashRow.choices[crashRow.index][@"value"]} mutableCopy];
    for (NSString *k in relayRows) kept[k] = val(relayRows[k]);       /* Online Server's choices (never the passphrase or token) */
    [kept writeToFile:plistPath atomically:YES];
    apply(val(shape), val(fps), val(nova), val(router), cv);
    pad_env(game, data, cv);
    rl_env(data);                                                      /* the relay's settings, for the game's process */
    if (getenv("DS_LAUNCHER_DRYRUN")) {                                /* testing: what the game would be given, and no game */
        for (NSString *n in @[@"DF_RELAY", @"DF_ROOM", @"DF_RELAY_CODE", @"DF_RELAY_BUILD", @"DF_RELAY_STATUS"])
            printf("launcher: %s=%s\n", n.UTF8String, getenv(n.UTF8String) ?: "(unset)");
        fflush(stdout);
        if (getenv("DS_LAUNCHER_WATCH_PID")) ds_launcher_watch((pid_t)atoi(getenv("DS_LAUNCHER_WATCH_PID")));   /* as main.m does for the game */
        return 0;
    }
    return 1;
}
