// Render transparent monochrome input menu glyphs using the system fonts.
// No app, window or display connection is required.
#import <AppKit/AppKit.h>

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2) return 1;
        NSString *dir = [NSString stringWithUTF8String:argv[1]];
        NSDictionary *glyphs = @{@"Japanese": @"あ", @"Kana": @"か", @"Roman": @"A"};
        for (NSString *mode in glyphs) {
            for (int scale = 1; scale <= 2; ++scale) {
                int side = 18 * scale;
                NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
                    initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side
                    bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                    colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
                NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
                if (!ctx) return 1;
                [NSGraphicsContext saveGraphicsState];
                [NSGraphicsContext setCurrentContext:ctx];
                CGContextClearRect(ctx.CGContext, CGRectMake(0, 0, side, side));
                NSFont *font = [NSFont systemFontOfSize:16 * scale weight:NSFontWeightSemibold];
                NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:NSColor.blackColor};
                NSString *glyph = glyphs[mode];
                NSSize size = [glyph sizeWithAttributes:attrs];
                [glyph drawAtPoint:NSMakePoint(round((side-size.width)/2), round((side-size.height)/2))
                    withAttributes:attrs];
                [NSGraphicsContext restoreGraphicsState];
                NSString *file = [NSString stringWithFormat:@"%@Template%@.png", mode, scale == 2 ? @"@2x" : @""];
                NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                if (![png writeToFile:[dir stringByAppendingPathComponent:file] atomically:YES]) return 1;
            }
        }
    }
    return 0;
}
