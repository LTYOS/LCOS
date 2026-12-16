//
//  LCOSLaunchTimeline.m
//  LCOS
//

#import "LCOSLaunchTimeline.h"
#import <math.h>

CGFloat const LCOSLaunchTimelineMinCardScale = 0.25;
CFTimeInterval const LCOSLaunchTimelineFadeDuration = 0.10;
CFTimeInterval const LCOSLaunchTimelineDuration = 0.24;
CFTimeInterval const LCOSLaunchTimelineTotalDuration = 0.34;

CGFloat LCOSLaunchTimelineEased(CGFloat t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    return 1.0 - pow(1.0 - t, 3.0);
}

CGFloat LCOSLaunchTimelineScaleProgress(CFTimeInterval elapsed) {
    if (elapsed <= LCOSLaunchTimelineFadeDuration) return 0.0;
    CGFloat t = (CGFloat)((elapsed - LCOSLaunchTimelineFadeDuration) / LCOSLaunchTimelineDuration);
    return LCOSLaunchTimelineEased(t);
}

CGFloat LCOSLaunchTimelineCardAlpha(CFTimeInterval elapsed) {
    if (elapsed <= 0.0) return 0.0;
    if (elapsed >= LCOSLaunchTimelineFadeDuration) return 1.0;
    return (CGFloat)(elapsed / LCOSLaunchTimelineFadeDuration);
}

CFTimeInterval LCOSLaunchTimelineElapsedForScaleProgress(CGFloat progress) {
    if (progress <= 0.0) return 0.0;
    if (progress >= 1.0) return LCOSLaunchTimelineTotalDuration;
    // 反解 1-(1-t)^3 = progress → t = 1-(1-progress)^(1/3)，再补上淡入段。
    CGFloat t = 1.0 - pow(1.0 - progress, 1.0 / 3.0);
    return LCOSLaunchTimelineFadeDuration + t * LCOSLaunchTimelineDuration;
}
