// XQAI v2 — 天天象棋 引擎侦察 dylib
// 1) 精美悬浮球 + 毛玻璃日志面板（弹簧过渡动画、可拖动、可穿透）
// 2) dump IosPikafish 4 个类方法的 type encoding
// 3) hook startEngine: / engineRun:: / restartEngine: / getReply，记录真实入参
// 4) __interpose 接管 JSGlobalContextCreate(InGroup)，进 JSC 全局找 jsb / IosPikafish 的 JS 入口
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <JavaScriptCore/JavaScriptCore.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <string.h>

static UIColor *XRGB(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

// ---------------------------------------------------------------- 日志

static NSMutableArray<NSString *> *gLines;
static UITextView *gLogView;
static NSLock *gLogLock;

static void XQLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[XQAI] %@", text);

    dispatch_async(dispatch_get_main_queue(), ^{
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            gLines = [NSMutableArray array];
            gLogLock = [NSLock new];
        });
        [gLogLock lock];
        [gLines addObject:text];
        if (gLines.count > 600) [gLines removeObjectsInRange:NSMakeRange(0, 200)];
        NSUInteger count = gLines.count;
        [gLogLock unlock];

        if (gLogView) {
            NSAttributedString *render = nil;
            @try {
                NSMutableAttributedString *out = [NSMutableAttributedString new];
                NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
                ps.lineSpacing = 2.4;
                UIFont *font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
                NSArray<NSString *> *snapshot = nil;
                [gLogLock lock];
                snapshot = [gLines copy];
                [gLogLock unlock];
                for (NSString *line in snapshot) {
                    UIColor *c = XRGB(210, 226, 214, 1);
                    if ([line containsString:@"HOOK"] || [line containsString:@"◈"]) {
                        c = XRGB(88, 214, 255, 1);
                    } else if ([line containsString:@"FEN"] || [line containsString:@"bestmove"] ||
                               [line containsString:@"score"] || [line containsString:@"BOARD"] ||
                               [line containsString:@"棋盘"]) {
                        c = XRGB(255, 208, 92, 1);
                    } else if ([line containsString:@"==="] || [line containsString:@"Pikafish"] ||
                               [line containsString:@"引擎"]) {
                        c = XRGB(124, 255, 178, 1);
                    } else if ([line containsString:@"异常"] || [line containsString:@"失败"] ||
                               [line containsString:@"ERR"]) {
                        c = XRGB(255, 108, 118, 1);
                    }
                    NSDictionary *attr = @{ NSFontAttributeName: font,
                                            NSForegroundColorAttributeName: c,
                                            NSParagraphStyleAttributeName: ps };
                    [out appendAttributedString:[[NSAttributedString alloc] initWithString:
                                                 [line stringByAppendingString:@"\n"] attributes:attr]];
                }
                render = out;
            } @catch (NSException *e) {
                render = [[NSAttributedString alloc] initWithString:@""];
            }
            if (render) {
                gLogView.attributedText = render;
                CGFloat len = gLogView.text.length;
                if (len > 1) [gLogView scrollRangeToVisible:NSMakeRange((NSUInteger)len - 1, 1)];
            }
        }
    });
}

// ---------------------------------------------------------------- 工具

static UIWindowScene *XQActiveScene(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class] &&
            scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) return (UIWindowScene *)scene;
    }
    return nil;
}

// 只在球/面板上响应触摸，空白处穿透给游戏
@interface XQWindow : UIWindow
@end
@implementation XQWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    if (v == self.rootViewController.view) return nil;
    return v;
}
@end

// ---------------------------------------------------------------- UI 状态

static UIWindow *gWin;
static UIView *gRoot;
static UIView *gBall;
static UIView *gBackdrop;
static UIView *gBox;
static BOOL gExpanded = NO;
static CFTimeInterval gLastDragEnd = 0;

@interface XQHub : NSObject
@end

static XQHub *gHub;

static NSAttributedString *XQRenderLog(void) {
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineSpacing = 2.4;
    UIFont *font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    NSArray<NSString *> *snapshot = nil;
    [gLogLock lock];
    snapshot = [gLines copy];
    [gLogLock unlock];
    for (NSString *line in snapshot) {
        UIColor *c = XRGB(210, 226, 214, 1);
        if ([line containsString:@"HOOK"] || [line containsString:@"◈"]) {
            c = XRGB(88, 214, 255, 1);
        } else if ([line containsString:@"FEN"] || [line containsString:@"bestmove"] ||
                   [line containsString:@"score"] || [line containsString:@"BOARD"] ||
                   [line containsString:@"棋盘"]) {
            c = XRGB(255, 208, 92, 1);
        } else if ([line containsString:@"==="] || [line containsString:@"Pikafish"] ||
                   [line containsString:@"引擎"]) {
            c = XRGB(124, 255, 178, 1);
        } else if ([line containsString:@"异常"] || [line containsString:@"失败"] ||
                   [line containsString:@"ERR"]) {
            c = XRGB(255, 108, 118, 1);
        }
        NSDictionary *attr = @{ NSFontAttributeName: font,
                                NSForegroundColorAttributeName: c,
                                NSParagraphStyleAttributeName: ps };
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:
                                     [line stringByAppendingString:@"\n"] attributes:attr]];
    }
    return out;
}

static void XQSetExpanded(BOOL on) {
    if (!gBox) return;
    if (on == gExpanded) return;
    gExpanded = on;

    if (on) {
        gBackdrop.hidden = NO;
        gBox.hidden = NO;
        gBackdrop.alpha = 0;
        gBox.alpha = 0;
        gBox.transform = CGAffineTransformMakeScale(0.84, 0.84);
        [UIView animateWithDuration:0.30 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            gBackdrop.alpha = 1;
        } completion:nil];
        [UIView animateWithDuration:0.48 delay:0.02
             usingSpringWithDamping:0.72 initialSpringVelocity:0.6
                            options:UIViewAnimationOptionCurveEaseOut animations:^{
            gBox.alpha = 1;
            gBox.transform = CGAffineTransformIdentity;
        } completion:nil];

        gBall.alpha = 1;
        [UIView animateWithDuration:0.18 animations:^{
            gBall.alpha = 0;
            gBall.transform = CGAffineTransformMakeScale(0.7, 0.7);
        } completion:^(BOOL f) {
            if (gExpanded) gBall.hidden = YES;
        }];
    } else {
        [UIView animateWithDuration:0.20 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
            gBackdrop.alpha = 0;
            gBox.alpha = 0;
            gBox.transform = CGAffineTransformMakeScale(0.92, 0.92);
        } completion:^(BOOL f) {
            if (!gExpanded) gBox.hidden = YES;
        }];

        gBall.hidden = NO;
        gBall.alpha = 0;
        gBall.transform = CGAffineTransformMakeScale(0.7, 0.7);
        [UIView animateWithDuration:0.36 delay:0.05
             usingSpringWithDamping:0.66 initialSpringVelocity:0.4
                            options:UIViewAnimationOptionCurveEaseOut animations:^{
            gBall.alpha = 1;
            gBall.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
}

@implementation XQHub

- (void)tapBall {
    CFTimeInterval now = CACurrentMediaTime();
    if (now - gLastDragEnd < 0.35) return;
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [h impactOccurred];
    XQSetExpanded(YES);
}

- (void)tapBackdrop {
    XQSetExpanded(NO);
}

- (void)panBall:(UIPanGestureRecognizer *)g {
    if (!gBall) return;
    CGPoint t = [g translationInView:gRoot];
    [g setTranslation:CGPointZero inView:gRoot];
    CGPoint c = gBall.center;
    c.x += t.x;
    c.y += t.y;
    gBall.center = c;

    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled) {
        gLastDragEnd = CACurrentMediaTime();
        CGFloat w = gRoot.bounds.size.width;
        CGFloat h = gRoot.bounds.size.height;
        CGFloat bw = gBall.bounds.size.width;
        CGFloat margin = 14;
        CGFloat x = c.x < w / 2 ? margin + bw / 2 : w - margin - bw / 2;
        CGFloat top = 70;
        CGFloat bottom = h - 100;
        CGFloat y = MIN(MAX(c.y, top), bottom);
        [UIView animateWithDuration:0.42 delay:0
             usingSpringWithDamping:0.62 initialSpringVelocity:0.5
                            options:UIViewAnimationOptionCurveEaseOut animations:^{
            gBall.center = CGPointMake(x, y);
        } completion:nil];
    }
}

- (void)longPressBall:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    [gLogLock lock];
    NSString *all = [gLines componentsJoinedByString:@"\n"];
    [gLogLock unlock];
    UIPasteboard.generalPasteboard.string = all;
    UINotificationFeedbackGenerator *h = [UINotificationFeedbackGenerator new];
    [h notificationOccurred:UINotificationFeedbackTypeSuccess];
    XQLog(@"[已复制全部日志到剪贴板，可直接粘贴发送]");
}

- (void)btnCopy {
    [gLogLock lock];
    NSString *all = [gLines componentsJoinedByString:@"\n"];
    [gLogLock unlock];
    UIPasteboard.generalPasteboard.string = all;
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [h impactOccurred];
    XQLog(@"[复制成功，共 %lu 行]", (unsigned long)gLines.count);
}

- (void)btnClear {
    [gLogLock lock];
    [gLines removeAllObjects];
    [gLogLock unlock];
    gLogView.attributedText = XQRenderLog();
}

- (void)btnClose {
    XQSetExpanded(NO);
}

@end

static UIButton *XQCapsuleButton(NSString *title, CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(x, y, w, h);
    b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10];
    b.layer.cornerRadius = h / 2.0;
    b.layer.borderWidth = 0.5;
    b.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.16].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:XRGB(190, 236, 214, 1) forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1 alpha:0.45] forState:UIControlStateHighlighted];
    return b;
}

static void XQBuildUIAttempt(void);

static void XQBuildUIAttempt(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gWin) return;
        UIWindowScene *scene = XQActiveScene();
        if (!scene) {
            static int tries = 0;
            tries++;
            if (tries <= 12) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ XQBuildUIAttempt(); });
            }
            return;
        }

        gHub = [XQHub new];

        XQWindow *win = [[XQWindow alloc] initWithWindowScene:scene];
        win.frame = scene.coordinateSpace.bounds;
        win.windowLevel = UIWindowLevelAlert + 300;
        win.backgroundColor = UIColor.clearColor;

        UIViewController *vc = [UIViewController new];
        vc.view.backgroundColor = UIColor.clearColor;
        win.rootViewController = vc;
        win.hidden = NO;
        gWin = win;
        gRoot = vc.view;

        CGFloat W = gRoot.bounds.size.width;
        CGFloat H = gRoot.bounds.size.height;

        // ---- 遮罩
        UIView *bd = [[UIView alloc] initWithFrame:gRoot.bounds];
        bd.backgroundColor = [UIColor colorWithWhite:0 alpha:0.30];
        bd.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        bd.hidden = YES;
        UITapGestureRecognizer *bt = [[UITapGestureRecognizer alloc] initWithTarget:gHub action:@selector(tapBackdrop)];
        [bd addGestureRecognizer:bt];
        [gRoot addSubview:bd];
        gBackdrop = bd;

        // ---- 面板
        CGFloat pw = MIN(W - 28, 430);
        CGFloat ph = MIN(H * 0.56, 580);
        CGFloat px = (W - pw) / 2.0;
        CGFloat py = (H - ph) / 2.0 - 24;

        UIView *shadow = [[UIView alloc] initWithFrame:CGRectMake(px, py, pw, ph)];
        shadow.layer.shadowColor = XRGB(0, 208, 255, 1).CGColor;
        shadow.layer.shadowOpacity = 0.35;
        shadow.layer.shadowRadius = 24;
        shadow.layer.shadowOffset = CGSizeMake(0, 8);
        shadow.hidden = YES;

        UIVisualEffectView *panel = [[UIVisualEffectView alloc]
            initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
        panel.frame = shadow.bounds;
        panel.layer.cornerRadius = 24;
        panel.clipsToBounds = YES;
        panel.layer.borderWidth = 0.8;
        panel.layer.borderColor = XRGB(120, 220, 255, 0.22).CGColor;
        [shadow addSubview:panel];

        // 顶部渐变亮线
        CAGradientLayer *line = [CAGradientLayer layer];
        line.frame = CGRectMake(0, 0, pw, 2.0);
        line.colors = @[ (id)XRGB(0, 229, 255, 0.95).CGColor,
                         (id)XRGB(150, 92, 255, 0.95).CGColor,
                         (id)XRGB(0, 229, 255, 0.10).CGColor ];
        line.locations = @[ @0.0, @0.55, @1.0 ];
        line.startPoint = CGPointMake(0, 0.5);
        line.endPoint = CGPointMake(1, 0.5);
        [panel.contentView.layer addSublayer:line];

        UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(18, 14, pw - 100, 20)];
        title.text = @"XQAI · 引擎侦察 v2";
        title.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightHeavy];
        title.textColor = XRGB(124, 255, 178, 1);
        [panel.contentView addSubview:title];

        UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(18, 33, pw - 100, 14)];
        sub.text = NSBundle.mainBundle.bundleIdentifier ?: @"unknown";
        sub.font = [UIFont monospacedSystemFontOfSize:8.5 weight:UIFontWeightRegular];
        sub.textColor = [UIColor colorWithWhite:1 alpha:0.42];
        [panel.contentView addSubview:sub];

        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(pw - 62, 20, 8, 8)];
        dot.backgroundColor = XRGB(80, 255, 140, 1);
        dot.layer.cornerRadius = 4;
        dot.layer.shadowColor = XRGB(80, 255, 140, 1).CGColor;
        dot.layer.shadowOpacity = 0.9;
        dot.layer.shadowRadius = 5;
        [panel.contentView addSubview:dot];
        CABasicAnimation *blink = [CABasicAnimation animationWithKeyPath:@"opacity"];
        blink.fromValue = @1.0;
        blink.toValue = @0.25;
        blink.duration = 1.1;
        blink.autoreverses = YES;
        blink.repeatCount = HUGE_VALF;
        [dot.layer addAnimation:blink forKey:@"blink"];

        UIButton *close = [UIButton buttonWithType:UIButtonTypeCustom];
        close.frame = CGRectMake(pw - 40, 12, 26, 26);
        close.layer.cornerRadius = 13;
        close.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10];
        [close setTitle:@"✕" forState:UIControlStateNormal];
        [close setTitleColor:[UIColor colorWithWhite:1 alpha:0.85] forState:UIControlStateNormal];
        close.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
        [close addTarget:gHub action:@selector(btnClose) forControlEvents:UIControlEventTouchUpInside];
        [panel.contentView addSubview:close];

        CGFloat tvTop = 52;
        CGFloat tvH = ph - tvTop - 48;
        UITextView *tv = [[UITextView alloc] initWithFrame:CGRectMake(12, tvTop, pw - 24, tvH)];
        tv.backgroundColor = [UIColor colorWithWhite:0 alpha:0.42];
        tv.layer.cornerRadius = 14;
        tv.clipsToBounds = YES;
        tv.textContainerInset = UIEdgeInsetsMake(9, 9, 9, 9);
        tv.editable = NO;
        tv.showsVerticalScrollIndicator = YES;
        tv.attributedText = XQRenderLog();
        [panel.contentView addSubview:tv];
        gLogView = tv;

        CGFloat by = ph - 38;
        CGFloat bw = (pw - 28 - 16) / 3.0;
        UIButton *b1 = XQCapsuleButton(@"复制日志", 12, by, bw, 28);
        UIButton *b2 = XQCapsuleButton(@"清空", 12 + bw + 8, by, bw, 28);
        UIButton *b3 = XQCapsuleButton(@"收起", 12 + (bw + 8) * 2, by, bw, 28);
        [b1 addTarget:gHub action:@selector(btnCopy) forControlEvents:UIControlEventTouchUpInside];
        [b2 addTarget:gHub action:@selector(btnClear) forControlEvents:UIControlEventTouchUpInside];
        [b3 addTarget:gHub action:@selector(btnClose) forControlEvents:UIControlEventTouchUpInside];
        [panel.contentView addSubview:b1];
        [panel.contentView addSubview:b2];
        [panel.contentView addSubview:b3];

        [gRoot addSubview:shadow];
        gBox = shadow;

        // ---- 悬浮球
        CGFloat s = 52;
        UIView *ball = [[UIView alloc] initWithFrame:CGRectMake(W - s - 14, H * 0.62, s, s)];
        ball.layer.shadowColor = XRGB(0, 216, 255, 1).CGColor;
        ball.layer.shadowOpacity = 0.55;
        ball.layer.shadowRadius = 12;
        ball.layer.shadowOffset = CGSizeMake(0, 3);

        UIVisualEffectView *blur = [[UIVisualEffectView alloc]
            initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
        blur.frame = ball.bounds;
        blur.layer.cornerRadius = s / 2.0;
        blur.clipsToBounds = YES;
        blur.layer.borderWidth = 1.0;
        blur.layer.borderColor = XRGB(0, 225, 255, 0.55).CGColor;
        [ball addSubview:blur];

        UILabel *glyph = [[UILabel alloc] initWithFrame:blur.bounds];
        glyph.text = @"♟";
        glyph.textAlignment = NSTextAlignmentCenter;
        glyph.font = [UIFont systemFontOfSize:25 weight:UIFontWeightBold];
        glyph.textColor = XRGB(232, 255, 245, 1);
        [blur.contentView addSubview:glyph];

        CAGradientLayer *ring = [CAGradientLayer layer];
        ring.frame = blur.bounds;
        ring.colors = @[ (id)XRGB(0, 229, 255, 0.9).CGColor,
                         (id)XRGB(150, 92, 255, 0.9).CGColor ];
        ring.startPoint = CGPointMake(0, 0);
        ring.endPoint = CGPointMake(1, 1);
        CAShapeLayer *ringMask = [CAShapeLayer layer];
        ringMask.path = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(blur.bounds, 1.5, 1.5)].CGPath;
        ringMask.fillColor = UIColor.clearColor.CGColor;
        ringMask.strokeColor = UIColor.blackColor.CGColor;
        ringMask.lineWidth = 3.0;
        ring.mask = ringMask;
        [blur.layer addSublayer:ring];

        CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        pulse.fromValue = @1.0;
        pulse.toValue = @1.06;
        pulse.duration = 1.7;
        pulse.autoreverses = YES;
        pulse.repeatCount = HUGE_VALF;
        pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [ball.layer addAnimation:pulse forKey:@"pulse"];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:gHub action:@selector(tapBall)];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:gHub action:@selector(panBall:)];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:gHub action:@selector(longPressBall:)];
        lp.minimumPressDuration = 0.9;
        [ball addGestureRecognizer:tap];
        [ball addGestureRecognizer:pan];
        [ball addGestureRecognizer:lp];
        ball.userInteractionEnabled = YES;

        [gRoot addSubview:ball];
        gBall = ball;

        XQLog(@"[UI] 悬浮球就绪 · 单击展开 · 拖动换位 · 长按复制日志");
    });
}

static void XQBuildUI(void) { XQBuildUIAttempt(); }

// ---------------------------------------------------------------- 参数描述

static NSString *XQDescribe(char type, uint64_t v) {
    switch (type) {
        case '@': {
            id o = (__bridge id)(void *)v;
            if (!o) return @"nil";
            @try {
                if ([o isKindOfClass:NSString.class]) {
                    NSString *s = (NSString *)o;
                    if (s.length > 300) s = [s substringToIndex:300];
                    return [NSString stringWithFormat:@"NSString(%lu)=\"%@\"",
                            (unsigned long)[(NSString *)o length], s];
                }
                if ([o isKindOfClass:NSNumber.class]) return [NSString stringWithFormat:@"NSNumber=%@", o];
                if ([o isKindOfClass:NSData.class]) return [NSString stringWithFormat:@"NSData(%luB)", (unsigned long)[(NSData *)o length]];
                if ([o isKindOfClass:NSArray.class]) return [NSString stringWithFormat:@"NSArray(%lu)", (unsigned long)[(NSArray *)o count]];
                if ([o isKindOfClass:NSDictionary.class]) return [NSString stringWithFormat:@"NSDict(%lu)", (unsigned long)[(NSDictionary *)o count]];
                return [NSString stringWithFormat:@"<%@ %p> %@", NSStringFromClass([o class]), (void *)v,
                        [[o description] substringToIndex:MIN((NSUInteger)180, [o description].length)]];
            } @catch (NSException *e) {
                return [NSString stringWithFormat:@"<%@?> %p", @"obj", (void *)v];
            }
        }
        case '*': {
            const char *s = (const char *)v;
            return s ? [NSString stringWithFormat:@"char*=\"%s\"", s] : @"char* NULL";
        }
        case 'i': case 'I': return [NSString stringWithFormat:@"int=%d", (int32_t)v];
        case 'q': case 'Q': return [NSString stringWithFormat:@"int64=%lld", (long long)v];
        case 's': case 'S': return [NSString stringWithFormat:@"short=%d", (int16_t)v];
        case 'B': case 'c': return [NSString stringWithFormat:@"bool=%d", (int)(int8_t)v];
        case 'd': { double d; memcpy(&d, &v, 8); return [NSString stringWithFormat:@"double=%.4f", d]; }
        case 'f': { float f; memcpy(&f, &v, 4); return [NSString stringWithFormat:@"float=%.4f", f]; }
        case ':': return [NSString stringWithFormat:@"SEL=%s", sel_getName((SEL)(void *)v)];
        case '^': return [NSString stringWithFormat:@"ptr=%p", (void *)v];
        default:  return [NSString stringWithFormat:@"(%c)=%p", type ? type : '?', (void *)v];
    }
}

// ---------------------------------------------------------------- IosPikafish hook

static IMP gOrigStartEngine;
static IMP gOrigEngineRun;
static IMP gOrigRestart;
static IMP gOrigGetReply;
static char gTStartEngine  = '?';
static char gTEngineRun1   = '?';
static char gTEngineRun2   = '?';
static char gTRestart      = '?';
static char gRGetReply     = 'v';
static char gRStartEngine  = 'v';
static char gREngineRun    = 'v';
static char gRRestart      = 'v';

static char XQArgChar(Method m, int idx) {
    char buf[32] = {0};
    method_getArgumentType(m, (unsigned)idx, buf, sizeof(buf));
    return buf[0] ? buf[0] : '?';
}

static char XQRetChar(Method m) {
    char buf[32] = {0};
    method_getReturnType(m, buf, sizeof(buf));
    return buf[0] ? buf[0] : 'v';
}

static uint64_t XQHookStartEngine(id self, SEL _cmd, uint64_t a1) {
    XQLog(@"HOOK +startEngine:(%c) %@", gTStartEngine, XQDescribe(gTStartEngine, a1));
    return ((uint64_t (*)(id, SEL, uint64_t))gOrigStartEngine)(self, _cmd, a1);
}

static uint64_t XQHookEngineRun(id self, SEL _cmd, uint64_t a1, uint64_t a2) {
    XQLog(@"HOOK +engineRun:(%c) %@  |  (%c) %@",
          gTEngineRun1, XQDescribe(gTEngineRun1, a1),
          gTEngineRun2, XQDescribe(gTEngineRun2, a2));
    return ((uint64_t (*)(id, SEL, uint64_t, uint64_t))gOrigEngineRun)(self, _cmd, a1, a2);
}

static uint64_t XQHookRestart(id self, SEL _cmd, uint64_t a1) {
    XQLog(@"HOOK +restartEngine:(%c) %@", gTRestart, XQDescribe(gTRestart, a1));
    return ((uint64_t (*)(id, SEL, uint64_t))gOrigRestart)(self, _cmd, a1);
}

static uint64_t XQHookGetReply(id self, SEL _cmd) {
    uint64_t r = ((uint64_t (*)(id, SEL))gOrigGetReply)(self, _cmd);
    XQLog(@"HOOK +getReply(%c) => %@", gRGetReply, XQDescribe(gRGetReply, r));
    return r;
}

static void XQInstallPikafishHooks(void) {
    Class cls = NSClassFromString(@"IosPikafish");
    if (!cls) { XQLog(@"未找到 IosPikafish"); return; }

    unsigned int cm = 0;
    Method *cms = class_copyMethodList(object_getClass(cls), &cm);
    XQLog(@"=== IosPikafish 类方法 %u 个 · 完整 type encoding ===", cm);
    for (unsigned int i = 0; i < cm; i++) {
        Method m = cms[i];
        XQLog(@"  + %-18s enc=%s  ret=%c imp=%p",
              sel_getName(method_getName(m)),
              method_getTypeEncoding(m),
              XQRetChar(m),
              (void *)method_getImplementation(m));
    }
    free(cms);

    Method m1 = class_getClassMethod(cls, @selector(startEngine:));
    if (m1) {
        gTStartEngine = XQArgChar(m1, 2);
        gRStartEngine = XQRetChar(m1);
        gOrigStartEngine = method_setImplementation(m1, (IMP)XQHookStartEngine);
        XQLog(@"◈ hooked +startEngine: arg=%c ret=%c", gTStartEngine, gRStartEngine);
    }

    Method m2 = class_getClassMethod(cls, @selector(engineRun::));
    if (m2) {
        gTEngineRun1 = XQArgChar(m2, 2);
        gTEngineRun2 = XQArgChar(m2, 3);
        gREngineRun = XQRetChar(m2);
        gOrigEngineRun = method_setImplementation(m2, (IMP)XQHookEngineRun);
        XQLog(@"◈ hooked +engineRun:: args=%c,%c ret=%c", gTEngineRun1, gTEngineRun2, gREngineRun);
    }

    Method m3 = class_getClassMethod(cls, @selector(restartEngine:));
    if (m3) {
        gTRestart = XQArgChar(m3, 2);
        gRRestart = XQRetChar(m3);
        gOrigRestart = method_setImplementation(m3, (IMP)XQHookRestart);
        XQLog(@"◈ hooked +restartEngine: arg=%c ret=%c", gTRestart, gRRestart);
    }

    Method m4 = class_getClassMethod(cls, @selector(getReply));
    if (m4) {
        gRGetReply = XQRetChar(m4);
        gOrigGetReply = method_setImplementation(m4, (IMP)XQHookGetReply);
        XQLog(@"◈ hooked +getReply ret=%c", gRGetReply);
    }
}

// ---------------------------------------------------------------- JSC interpose

typedef JSGlobalContextRef (*XQCreateInGroupFn)(JSContextGroupRef, JSClassRef);
typedef JSGlobalContextRef (*XQCreateFn)(JSClassRef);

static XQCreateInGroupFn gOrigCreateInGroup;
static XQCreateFn gOrigCreate;
static int gJSCtxSeen = 0;

// dyld 的 interposing 只改写其它 image 的 bind 指针，不改符号表；
// 因此 dlsym 拿到的仍是 JSC 的真实现，不会递归。
static void XQResolveJSC(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore",
                         RTLD_LAZY);
        if (h) {
            gOrigCreateInGroup =
                (XQCreateInGroupFn)dlsym(h, "JSGlobalContextCreateInGroup");
            gOrigCreate = (XQCreateFn)dlsym(h, "JSGlobalContextCreate");
        }
        if (!gOrigCreateInGroup) {
            gOrigCreateInGroup =
                (XQCreateInGroupFn)dlsym(RTLD_DEFAULT, "JSGlobalContextCreateInGroup");
        }
        if (!gOrigCreate) {
            gOrigCreate = (XQCreateFn)dlsym(RTLD_DEFAULT, "JSGlobalContextCreate");
        }
        NSLog(@"[XQAI] JSC 原函数解析: inGroup=%p create=%p",
              (void *)gOrigCreateInGroup, (void *)gOrigCreate);
    });
}

static void XQProbeJSCtx(JSGlobalContextRef ctx, const char *tag) {
    if (!ctx) return;
    static NSString *script = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        script = @"(function(){var o=[];"
        "try{o.push('typeof jsb='+typeof jsb)}catch(e){o.push('jsb:ERR')}"
        "try{if(typeof jsb!=='undefined')o.push('jsbKeys='+Object.keys(jsb).slice(0,90).join(','))}catch(e){}"
        "try{if(typeof jsb!=='undefined'&&jsb.IosPikafish)o.push('HAS jsb.IosPikafish='+typeof jsb.IosPikafish)}catch(e){}"
        "try{if(typeof IosPikafish!=='undefined')o.push('GLOBAL IosPikafish='+typeof IosPikafish)}catch(e){}"
        "try{var g=(typeof window!=='undefined')?window:globalThis;var ks=[];for(var k in g)ks.push(k);"
        "o.push('globals['+ks.length+']='+ks.slice(0,120).join(','))}catch(e){}"
        "return o.join(' | ')})()";
    });

    @try {
        JSContext *jc = [JSContext contextWithJSGlobalContextRef:ctx];
        JSValue *v = [jc evaluateScript:script];
        NSString *out = v.isString ? v.toString : [v description];
        if (out.length > 600) out = [out substringToIndex:600];
        XQLog(@"JS[%s] %@", tag, out);
    } @catch (NSException *e) {
        XQLog(@"JS[%s] 异常 %@", tag, e.reason);
    }
}

static JSGlobalContextRef XQInterposeCreateInGroup(JSContextGroupRef group, JSClassRef cls) {
    XQResolveJSC();
    if (!gOrigCreateInGroup) return NULL;
    JSGlobalContextRef ctx = gOrigCreateInGroup(group, cls);
    if (++gJSCtxSeen <= 8) {
        XQLog(@"JSC context 创建 #%d group=%p", gJSCtxSeen, (void *)group);
        XQProbeJSCtx(ctx, "inGroup");
    }
    return ctx;
}

static JSGlobalContextRef XQInterposeCreate(JSClassRef cls) {
    XQResolveJSC();
    if (!gOrigCreate) return NULL;
    JSGlobalContextRef ctx = gOrigCreate(cls);
    if (++gJSCtxSeen <= 8) {
        XQLog(@"JSC context 创建 #%d (plain)", gJSCtxSeen);
        XQProbeJSCtx(ctx, "plain");
    }
    return ctx;
}

typedef struct { const void *replacement; const void *replacee; } XQInterpose;

__attribute__((used))
static const XQInterpose xq_interposers[]
    __attribute__((section("__DATA,__interpose"))) = {
    { (const void *)XQInterposeCreateInGroup, (const void *)JSGlobalContextCreateInGroup },
    { (const void *)XQInterposeCreate,        (const void *)JSGlobalContextCreate },
};

// ---------------------------------------------------------------- 入口

__attribute__((constructor))
static void XQEntry(void) {
    NSLog(@"[XQAI] dylib loaded pid=%d", getpid());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        XQBuildUI();
        XQLog(@"XQAI v2 启动 · 引擎侦察");
        XQLog(@"bundle=%@", NSBundle.mainBundle.bundleIdentifier);
        XQLog(@"如引擎已初始化，下面会逐条打印 IosPikafish 的签名与真实调用");
        XQInstallPikafishHooks();
    });
}
