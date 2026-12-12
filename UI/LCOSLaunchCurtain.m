//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  为什么需要它：冷启动一个客进程要 0.4–0.5 秒，这段时间任务窗口里只有系统白底。
//  以前宿主必须等客进程报到首帧才敢起播（否则就是把一张白纸从图标位置放大），
//  屏上于是出现"桌面先收缩 → 空等 → 应用放大"两段。占位卡把中间那段填上：
//  点击当下就用图标自己的启动图起播，首帧到了再交叉淡入真画面。
//
//  底色不是随便挑的：把图标缩到 1x1 取平均色，并夹到不会过亮/过暗的区间，
//  这样白色图标也不会变成一张刺眼的白卡。
//

#import "LCOSLaunchCurtain.h"

static const CGFloat LCOSCurtainIconRatio = 0.26;

/// 图标平均色：1x1 位图上下文 + 中等插值，一次几十微秒，只在冷启动建一次。
static UIColor *LCOSCurtainAverageColor(UIImage *icon) {
    CGImageRef image = icon.CGImage;
    if (!image) return [UIColor colorWithWhite:0.11 alpha:1.0];
    unsigned char pixel[4] = {30, 30, 32, 255};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    if (space) {
        CGContextRef context = CGBitmapContextCreate(pixel, 1, 1, 8, 4, space, kCGImageAlphaPremultipliedLast);
        if (context) {
            CGContextSetInterpolationQuality(context, kCGInterpolationMedium);
            CGContextDrawImage(context, CGRectMake(0, 0, 1, 1), image);
            CGContextRelease(context);
        }
        CGColorSpaceRelease(space);
    }
    return [UIColor colorWithRed:pixel[0] / 255.0
                           green:pixel[1] / 255.0
                            blue:pixel[2] / 255.0
                           alpha:1.0];
}

/// 亮度夹到 0.10–0.78：纯白图标不再是白卡，纯黑图标也还能看见边缘。
static UIColor *LCOSCurtainBalancedColor(UIColor *color) {
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 1.0;
    if (![color getRed:&red green:&green blue:&blue alpha:&alpha]) {
        return [UIColor colorWithWhite:0.11 alpha:1.0];
    }
    CGFloat luminance = 0.299 * red + 0.587 * green + 0.114 * blue;
    if (luminance < 0.10) {
        CGFloat lift = 0.10 - luminance;
        red += lift; green += lift; blue += lift;
    } else if (luminance > 0.78) {
        CGFloat drop = luminance - 0.78;
        red -= drop; green -= drop; blue -= drop;
    }
    return [UIColor colorWithRed:MIN(1.0, MAX(0.0, red))
                           green:MIN(1.0, MAX(0.0, green))
                            blue:MIN(1.0, MAX(0.0, blue))
                           alpha:1.0];
}

@interface LCOSLaunchCurtain ()
@property (nonatomic, strong) UIImageView *iconView;
@end

@implementation LCOSLaunchCurtain

+ (instancetype)curtainWithIcon:(UIImage *)icon {
    LCOSLaunchCurtain *curtain = [[LCOSLaunchCurtain alloc] initWithFrame:CGRectZero];
    // 占位卡永远不碰触摸：它盖在应用上，任何一次漏过去的手指都会打断开场手势。
    curtain.userInteractionEnabled = NO;
    curtain.backgroundColor = LCOSCurtainBalancedColor(LCOSCurtainAverageColor(icon));
    curtain.layer.cornerCurve = kCACornerCurveContinuous;
    if (icon) {
        UIImageView *iconView = [[UIImageView alloc] initWithImage:icon];
        iconView.contentMode = UIViewContentModeScaleAspectFit;
        iconView.userInteractionEnabled = NO;
        iconView.layer.cornerCurve = kCACornerCurveContinuous;
        iconView.layer.masksToBounds = YES;
        [curtain addSubview:iconView];
        curtain.iconView = iconView;
    }
    return curtain;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIImageView *iconView = self.iconView;
    if (!iconView) return;
    CGSize size = self.bounds.size;
    CGFloat side = MIN(size.width, size.height) * LCOSCurtainIconRatio;
    iconView.bounds = CGRectMake(0, 0, side, side);
    iconView.center = CGPointMake(size.width / 2.0, size.height / 2.0);
    // iOS 图标的圆角比例（约 22.37%），和桌面上的图标同一个观感。
    iconView.layer.cornerRadius = side * 0.2237;
}

@end
