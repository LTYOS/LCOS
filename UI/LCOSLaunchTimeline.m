//
//  LCOSLaunchTimeline.m
//  LCOS
//

#import "LCOSLaunchTimeline.h"
#import <math.h>

CGFloat const LCOSLaunchTimelineStartAlpha = 0.0;
CGFloat const LCOSLaunchTimelineMinCardScale = 0.25;
CFTimeInterval const LCOSLaunchTimelineTotalDuration = 0.34;
CFTimeInterval const LCOSLaunchTimelineFirstFrameDelay = 0.05;

CGFloat LCOSLaunchTimelineEased(CGFloat t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    // easeInOutCubic：起步速度为 0，冷启动第一个可见帧就算晚到 70ms，
    // 卡也只从图标大小走了不到 1%，屏幕上仍然是"从图标长出来"。
    if (t < 0.5) return 4.0 * t * t * t;
    CGFloat f = -2.0 * t + 2.0;
    return 1.0 - (f * f * f) / 2.0;
}

// 起点只做下限保护：图标宽/屏宽 算出来通常是 0.15 左右，容不下 0 或负数。
static CGFloat LCOSLaunchTimelineClampStart(CGFloat fromScale) {
    return MAX(0.02, MIN(0.9, fromScale));
}

// 行程里"走到最小卡片"的那一档进度。起点已经比最小卡片大时没有淡入段（返回 0）。
static CGFloat LCOSLaunchTimelineMinCardProgress(CGFloat fromScale) {
    CGFloat start = LCOSLaunchTimelineClampStart(fromScale);
    if (start >= LCOSLaunchTimelineMinCardScale) return 0.0;
    return (LCOSLaunchTimelineMinCardScale - start) / (1.0 - start);
}

// 行程进度 → 缩放：只给本文件的 ScaleForElapsed 用（外面一律按时间取）。
static CGFloat LCOSLaunchTimelineScaleForProgress(CGFloat progress, CGFloat fromScale) {
    CGFloat start = LCOSLaunchTimelineClampStart(fromScale);
    CGFloat p = MAX(0.0, MIN(1.0, progress));
    return start + (1.0 - start) * p;
}

CGFloat LCOSLaunchTimelineScaleForElapsed(CFTimeInterval elapsed, CGFloat fromScale) {
    if (elapsed <= 0.0) return LCOSLaunchTimelineClampStart(fromScale);
    if (elapsed >= LCOSLaunchTimelineTotalDuration) return 1.0;
    return LCOSLaunchTimelineScaleForProgress(LCOSLaunchTimelineEased((CGFloat)(elapsed / LCOSLaunchTimelineTotalDuration)),
                                              fromScale);
}

CFTimeInterval LCOSLaunchTimelineElapsedForProgress(CGFloat progress) {
    CGFloat e = MAX(0.0, MIN(1.0, progress));
    CGFloat t;
    if (e <= 0.0) {
        t = 0.0;
    } else if (e >= 1.0) {
        t = 1.0;
    } else if (e < 0.5) {
        // e = 4t³
        t = cbrt(e / 4.0);
    } else {
        // e = 1 - (2 - 2t)³ / 2 = 1 - 4(1 - t)³
        t = 1.0 - cbrt(2.0 * (1.0 - e)) / 2.0;
    }
    return t * LCOSLaunchTimelineTotalDuration;
}

CGFloat LCOSLaunchTimelineProgressForElapsed(CFTimeInterval elapsed, CGFloat fromScale) {
    if (elapsed <= 0.0) return 0.0;
    if (elapsed >= LCOSLaunchTimelineTotalDuration) return 1.0;
    return LCOSLaunchTimelineEased((CGFloat)(elapsed / LCOSLaunchTimelineTotalDuration));
}

// 行程进度 → alpha：只给本文件的 CardAlphaForElapsed 用（"到最小卡片正好 1"的算法只这一份）。
static CGFloat LCOSLaunchTimelineCardAlphaForProgress(CGFloat progress, CGFloat fromScale) {
    CGFloat pmin = LCOSLaunchTimelineMinCardProgress(fromScale);
    if (pmin <= 0.0001) return 1.0;
    return MAX(0.0, MIN(1.0, progress / pmin));
}

CGFloat LCOSLaunchTimelineCardAlphaForElapsed(CFTimeInterval elapsed, CGFloat fromScale) {
    if (LCOSLaunchTimelineMinCardProgress(fromScale) <= 0.0001) return 1.0;
    if (elapsed <= 0.0) return 0.0;
    if (elapsed >= LCOSLaunchTimelineTotalDuration) return 1.0;
    return LCOSLaunchTimelineCardAlphaForProgress(LCOSLaunchTimelineProgressForElapsed(elapsed, fromScale), fromScale);
}
