//
//  LCOSLaunchTimeline.m
//  LCOS
//

#import "LCOSLaunchTimeline.h"
#import <math.h>

CGFloat const LCOSLaunchTimelineStartAlpha = 0.25;
CGFloat const LCOSLaunchTimelineMinCardScale = 0.25;
CFTimeInterval const LCOSLaunchTimelineFadeDuration = 0.10;
CFTimeInterval const LCOSLaunchTimelineDuration = 0.24;
CFTimeInterval const LCOSLaunchTimelineTotalDuration = 0.34;

CGFloat LCOSLaunchTimelineEased(CGFloat t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    return 1.0 - pow(1.0 - t, 3.0);
}

// 起点只做下限保护：图标宽/屏宽 算出来通常是 0.15 左右，容不下 0 或负数。
static CGFloat LCOSLaunchTimelineClampStart(CGFloat fromScale) {
    return MAX(0.02, MIN(0.9, fromScale));
}

CGFloat LCOSLaunchTimelineScaleForElapsed(CFTimeInterval elapsed, CGFloat fromScale) {
    CGFloat start = LCOSLaunchTimelineClampStart(fromScale);
    if (elapsed <= 0.0) return start;
    if (elapsed < LCOSLaunchTimelineFadeDuration) {
        // 第一段：图标大小 → 最小卡片。图形是"边长大边淡入"，不是停在原地淡入。
        CGFloat t = LCOSLaunchTimelineEased((CGFloat)(elapsed / LCOSLaunchTimelineFadeDuration));
        return start + (LCOSLaunchTimelineMinCardScale - start) * t;
    }
    CGFloat t = (CGFloat)((elapsed - LCOSLaunchTimelineFadeDuration) / LCOSLaunchTimelineDuration);
    if (t >= 1.0) return 1.0;
    return LCOSLaunchTimelineMinCardScale + (1.0 - LCOSLaunchTimelineMinCardScale) * LCOSLaunchTimelineEased(t);
}

CGFloat LCOSLaunchTimelineProgressForElapsed(CFTimeInterval elapsed, CGFloat fromScale) {
    CGFloat start = LCOSLaunchTimelineClampStart(fromScale);
    CGFloat scale = LCOSLaunchTimelineScaleForElapsed(elapsed, start);
    if (scale <= start) return 0.0;
    CGFloat span = 1.0 - start;
    if (span < 0.001) return 1.0;
    return MIN(1.0, (scale - start) / span);
}

CGFloat LCOSLaunchTimelineCardAlpha(CFTimeInterval elapsed) {
    if (elapsed <= 0.0) return LCOSLaunchTimelineStartAlpha;
    if (elapsed >= LCOSLaunchTimelineFadeDuration) return 1.0;
    CGFloat t = (CGFloat)(elapsed / LCOSLaunchTimelineFadeDuration);
    return LCOSLaunchTimelineStartAlpha + (1.0 - LCOSLaunchTimelineStartAlpha) * t;
}
