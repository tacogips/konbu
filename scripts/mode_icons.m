// Render transparent monochrome input menu glyphs using the system fonts.
// No app, window or display connection is required.
#import <AppKit/AppKit.h>

static BOOL render(NSString *glyph, int side, NSString *path) {
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    if (!ctx) return NO;
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:ctx];
    CGContextClearRect(ctx.CGContext, CGRectMake(0, 0, side, side));
    // A tapered kelp blade to the left of the mode letter. Draw at
    // output resolution so the narrow waist survives the 1x menu mask.
    CGContextRef c = ctx.CGContext;
    CGContextScaleCTM(c, side / 18.0, side / 18.0);
    CGContextSetGrayFillColor(c, 0, 1);
    CGContextMoveToPoint(c, 2, 0.5);
    CGContextAddCurveToPoint(c, 5, 7, -2.5, 11, 3.8, 17.5);
    CGContextAddCurveToPoint(c, 1.6, 11, 7.5, 7, 2, 0.5);
    CGContextFillPath(c);
    NSFont *font = [NSFont systemFontOfSize:13 weight:NSFontWeightBold];
    NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:NSColor.blackColor};
    NSSize size = [glyph sizeWithAttributes:attrs];
    [glyph drawAtPoint:NSMakePoint(round(11.5-size.width/2), round(9-size.height/2))
        withAttributes:attrs];
    [NSGraphicsContext restoreGraphicsState];
    NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return [png writeToFile:path atomically:YES];
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 3) return 1;
        NSString *dir = [NSString stringWithUTF8String:argv[1]];
        NSDictionary *glyphs = @{@"Japanese": @"あ", @"Kana": @"か", @"Roman": @"A"};
        for (NSString *mode in glyphs) {
            for (int scale = 1; scale <= 2; ++scale) {
                int side = 18 * scale;
                NSString *file = [NSString stringWithFormat:@"%@Template%@.png", mode, scale == 2 ? @"@2x" : @""];
                if (!render(glyphs[mode], side, [dir stringByAppendingPathComponent:file])) return 1;
            }
        }
        NSString *stage = [NSString stringWithUTF8String:argv[2]];
        for (int side = 16; side <= 256; side *= 2) {
            NSString *file = [NSString stringWithFormat:@"Japanese-%d.png", side];
            if (!render(glyphs[@"Japanese"], side, [stage stringByAppendingPathComponent:file])) return 1;
        }
    }
    return 0;
}
