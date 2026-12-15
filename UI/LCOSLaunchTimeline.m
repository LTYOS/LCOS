//
//  LCOSLaunchTimeline.m
//  LCOS
//

#import "LCOSLaunchTimeline.h"
#import <math.h>

CFTimeInterval const LCOSLaunchTimelineDuration = 0.24;
CGFloat const LCOSLaunchTimelineCardMilestone = 0.62;

// 卡底开始变黑的位置。再早就会在图标还满亮的时候把卡的两条上下边露出来
//（卡片是 440×956 只缩放，图标只占卡宽那一条正方形），真机上就是"卡片边缘闪一下"。
static const CGFloat kLCOSLaunchTimelineBaseStart = 0.15;

CGFloat LCOSLaunchTimelineEased(CGFloat t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    return 1.0 - pow(1.0 - t, 3.0);
}

CGFloat LCOSLaunchTimelineBaseAlpha(CGFloat eased) {
    CGFloat span = LCOSLaunchTimelineCardMilestone - kLCOSLaunchTimelineBaseStart;
    if (span <= 0.01) return eased >= LCOSLaunchTimelineCardMilestone ? 1.0 : 0.0;
    CGFloat alpha = (eased - kLCOSLaunchTimelineBaseStart) / span;
    return MAX(0.0, MIN(1.0, alpha));
}

CGFloat LCOSLaunchTimelineLiveAlpha(CGFloat eased, CGFloat seed) {
    CGFloat from = MAX(0.0, MIN(LCOSLaunchTimelineCardMilestone, seed));
    if (eased >= LCOSLaunchTimelineCardMilestone) return 1.0;
    CGFloat span = LCOSLaunchTimelineCardMilestone - from;
    if (span <= 0.02) return 1.0;
    CGFloat alpha = (eased - from) / span;
    return MAX(0.0, MIN(1.0, alpha));
}
