//
//  LCOSLaunchTimeline.m
//  LCOS
//

#import "LCOSLaunchTimeline.h"
#import <math.h>

CFTimeInterval const LCOSLaunchTimelineDuration = 0.24;
CGFloat const LCOSLaunchTimelineCardMilestone = 0.62;

CGFloat LCOSLaunchTimelineEased(CGFloat t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    return 1.0 - pow(1.0 - t, 3.0);
}

CGFloat LCOSLaunchTimelineCardAlpha(CGFloat eased) {
    return MAX(0.0, MIN(1.0, eased / LCOSLaunchTimelineCardMilestone));
}
