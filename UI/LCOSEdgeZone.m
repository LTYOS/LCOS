#import "LCOSEdgeZone.h"

@implementation LCOSEdgeZone
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        pan.maximumNumberOfTouches = 1;
        pan.cancelsTouchesInView = NO;
        pan.delegate = self;
        [self addGestureRecognizer:pan];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        tap.cancelsTouchesInView = NO;
        tap.delegate = self;
        [tap requireGestureRecognizerToFail:pan];
        [self addGestureRecognizer:tap];
    }
    return self;
}
- (void)handlePan:(UIPanGestureRecognizer *)gesture { if (self.onPan) self.onPan(gesture); }
- (void)handleTap:(UITapGestureRecognizer *)gesture { if (gesture.state == UIGestureRecognizerStateEnded && self.onTap) self.onTap(); }
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (self.onTouchDown) self.onTouchDown();
}
// The band drawn next to the navigation bar is only a hint. Once the bar fades
// there is nothing left to aim at, and a swipe anywhere else on the right edge
// was delivered to the app or to the desktop and silently lost. Extending the
// touch area keeps one owner for the right edge without enlarging the visual
// strip; handleEdge still ignores anything that is not a leftward drag.
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (!self.extendsToFullEdge) return [super pointInside:point withEvent:event];
    UIWindow *window = self.window;
    if (!window) return [super pointInside:point withEvent:event];
    CGPoint inWindow = [self convertPoint:point toView:window];
    CGFloat width = window.bounds.size.width;
    // 只认最边上 20pt（iOS 边缘手势的量级）。原来 32pt 会把应用自己的右侧
    // 控件、横滑手势整条吞掉，表现就是"导航条跟应用内手势抢触摸"。
    CGFloat strip = 20.0;
    return inWindow.x >= width - strip - 1.0 && inWindow.x <= width + 1.0 &&
        inWindow.y >= -1.0 && inWindow.y <= window.bounds.size.height + 1.0;
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    // No velocity gate: a slow or slightly diagonal edge drag used to fail here
    // and the gesture never began, which made the navigation bar look dead once
    // it had faded. The pan always begins; handleEdge only advances on a real
    // leftward drag, so the app's own gestures are not stolen.
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
@end
