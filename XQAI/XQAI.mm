// XQAI v2 — 天天象棋 引擎侦察 dylib
// 1) 精美悬浮球 + 毛玻璃日志面板（弹簧过渡动画、可拖动、可穿透）
// 2) dump IosPikafish 4 个类方法的 type encoding
// 3) hook startEngine: / engineRun:: / restartEngine: / getReply，记录真实入参
// 4) __interpose 接管 JSGlobalContextCreate(InGroup)，进 JSC 全局找 jsb / IosPikafish 的 JS 入口
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <JavaScriptCore/JavaScriptCore.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <string.h>
#import <math.h>
#import <stdlib.h>
#import <mach/mach_time.h>

static UIColor *XRGB(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

// ---------------------------------------------------------------- 日志

static NSMutableArray<NSString *> *gLines;
static UITextView *gLogView;
static NSLock *gLogLock;
static void XQScheduleRender(void);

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
        if (gLines.count > 260) [gLines removeObjectsInRange:NSMakeRange(0, 120)];
        NSUInteger count = gLines.count;
        [gLogLock unlock];

        if (gLogView) XQScheduleRender();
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
static UIView *gBoardOverlay;
static BOOL gExpanded = NO;
static CFTimeInterval gLastDragEnd = 0;

// ---- AI 分析状态
static NSString *gLastFEN = nil;
static int gDepth = 8;
static BOOL gAnalyzing = NO;
static BOOL gEngineSeen = NO;
static CGRect gBoardRect;
static NSString *gLastBest = nil;
static NSString *gLastBestFEN = nil;
static NSString *gLastPosCmd = nil;
static NSString *gLastBestPos = nil;
static BOOL gEngineBusy = NO;
static BOOL gEngineSolo = NO;        // 分析期间独占引擎：扣住游戏的 go / getReply
static BOOL gEngineSetup = NO;       // Threads / Hash / Ponder 是否已下发（restart 后复位）
static NSDate *gLastGoTime = nil;
static int gAnalyzeRetry = 0;
static BOOL gAutoMovePending = NO;
static BOOL gAutoPlay = NO;          // 连续自动下棋
static int  gMySide = 0;             // 0=红 1=黑
static NSString *gMoveSentPos = nil; // 落子时的局面（用于判断是否已走过）
static NSTimeInterval gMoveSentAt = 0;
static int gMoveStall = 0;           // 同一局面重复落子次数
static int gSideFlips = 0;           // 执方自动纠正次数
static int gAutoCalTries = 0;        // 自动校准尝试次数
static int gAnalyzeGen = 0;          // 分析代次，防陈旧线程复位
static NSString *gAnalyzePos = nil;  // 本轮回合分析时的局面命令
static BOOL gCalibrating = NO;
static int gCalStage = 0;
static CGPoint gCalP1;
static UIView *gCalOverlay = nil;
static UILabel *gCalTip = nil;
static UILabel *gWinValue;
static UILabel *gBestValue;
static UILabel *gDepthValue;
static UILabel *gDepthSlider;
static UILabel *gTurnLabel;
static UIView *gWinTrack;
static UIView *gWinFill;
static UIButton *gAutoBtn;
static UIButton *gSideBtn;
static UILabel *gCommentLabel;

static NSMutableDictionary *gCloudCache;
static NSMutableDictionary *gLLMCache;
static NSString *gLastCloudPos;
static NSString *gLastLLMPos;
static int gLastAnalyzeDepth = 0;

static BOOL XQIsAICall(void) {
    return [[[NSThread currentThread] threadDictionary][@"xqai"] boolValue];
}

static void XQAnalyze(NSString *fen, int depth);
static void XQPerformMove(NSString *uci);
static void XQSaveBoardRect(void);
static BOOL XQDetectBoardRect(CGRect *out);
static NSString *XQStartFEN(void);
static NSString *XQExtractFEN(NSString *cmd);
static void XQUpdateFEN(NSString *fen);
static void XQAutoTick(void);
static void XQFlashBoard(void);
static BOOL XQIsMyTurn(void);
static NSString *XQPosToFEN(NSString *pos);
static void XQCloudQuery(NSString *pos, NSString *best, int cp);
static void XQLLMComment(NSString *pos, NSString *best, int cp, int mate);
static NSString *XQLLMKey(void);
static void XQAutoCalibrate(void);
static BOOL XQBoardFromPos(NSString *pos, char b[10][9], BOOL *redTurn, int *moved);
static BOOL XQLegalPseudo(char b[10][9], NSString *uci, NSString **why);
static void XQShowHintArrow(NSString *uci);
static void XQClearHintArrow(void);

@interface XQHub : NSObject <UIGestureRecognizerDelegate>
- (void)startManualCal;
- (void)paintAutoBtn;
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

// 日志渲染节流：600 行 attributedText 每来一条就重建会拖死主线程，
// 合并成 220ms 一帧，触摸注入和自动落子才不会被日志卡住。
static void XQScheduleRender(void) {
    static int pending = 0;
    if (pending) return;
    pending = 1;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.22 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        pending = 0;
        if (!gLogView) return;
        NSAttributedString *render = XQRenderLog();
        if (!render.length) return;
        gLogView.attributedText = render;
        CGFloat len = gLogView.text.length;
        if (len > 1) [gLogView scrollRangeToVisible:NSMakeRange((NSUInteger)len - 1, 1)];
    });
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
        // 从悬浮球位置「拉」出来，再回弹到面板位置
        CGFloat dx = 0, dy = 0;
        if (gBall) {
            dx = gBall.center.x - gBox.center.x;
            dy = gBall.center.y - gBox.center.y;
        }
        gBox.transform = CGAffineTransformConcat(CGAffineTransformMakeTranslation(dx, dy),
                                                 CGAffineTransformMakeScale(0.18, 0.18));
        [UIView animateWithDuration:0.30 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            gBackdrop.alpha = 1;
        } completion:nil];
        [UIView animateWithDuration:0.52 delay:0.01
             usingSpringWithDamping:0.78 initialSpringVelocity:0.35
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
        [[NSUserDefaults standardUserDefaults] setObject:@[ @(x), @(y) ]
                                                  forKey:@"xq_ball_center"];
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

- (void)btnCloud {
    if (!gLastPosCmd.length) {
        XQLog(@"[云库] 还没截获局面，进一局再点");
        return;
    }
    gLastCloudPos = nil;
    XQLog(@"[云库] 查询当前局面…");
    XQCloudQuery(gLastPosCmd, gLastBest, 0);
}

- (void)btnLLM {
    if (!XQLLMKey().length) {
        XQLog(@"[讲棋] 还没有 API Key，先填写");
        [self btnLLMSettings];
        return;
    }
    if (!gLastPosCmd.length) {
        XQLog(@"[讲棋] 还没截获局面，进一局再点");
        return;
    }
    gLastLLMPos = nil;
    XQLog(@"[讲棋] 请求中…");
    XQLLMComment(gLastPosCmd, gLastBest, 0, 0);
}

- (void)longPressLLM:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    [self btnLLMSettings];
}

- (void)btnLLMSettings {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *vc = gWin.rootViewController;
        if (!vc) return;
        UIAlertController *ac = [UIAlertController
            alertControllerWithTitle:@"AI 讲棋设置"
                             message:@"任意 OpenAI 兼容接口（DeepSeek / OpenAI / 自建）"
                      preferredStyle:UIAlertControllerStyleAlert];
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"Endpoint";
            tf.text = [ud stringForKey:@"xq_llm_url"] ?: @"https://api.deepseek.com/chat/completions";
            tf.font = [UIFont systemFontOfSize:11];
        }];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"Model";
            tf.text = [ud stringForKey:@"xq_llm_model"] ?: @"deepseek-chat";
            tf.font = [UIFont systemFontOfSize:11];
        }];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"API Key";
            tf.text = [ud stringForKey:@"xq_llm_key"] ?: @"";
            tf.secureTextEntry = YES;
            tf.font = [UIFont systemFontOfSize:11];
        }];
        [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
            [ud setObject:ac.textFields[0].text ?: @"" forKey:@"xq_llm_url"];
            [ud setObject:ac.textFields[1].text ?: @"" forKey:@"xq_llm_model"];
            [ud setObject:ac.textFields[2].text ?: @"" forKey:@"xq_llm_key"];
            [ud synchronize];
            gLLMCache = [NSMutableDictionary dictionary];
            XQLog(@"[讲棋] 设置已保存 · endpoint=%@ · model=%@ · key=%lu 位",
                  ac.textFields[0].text ?: @"", ac.textFields[1].text ?: @"",
                  (unsigned long)(ac.textFields[2].text ?: @"").length);
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [vc presentViewController:ac animated:YES completion:nil];
    });
}

- (void)depthChanged:(UISlider *)s {
    gDepth = (int)lroundf(s.value);
    NSString *v = [NSString stringWithFormat:@"%d", gDepth];
    if (gDepthValue) gDepthValue.text = v;
    if (gDepthSlider) gDepthSlider.text = v;
}

- (void)btnAnalyze {
    NSString *fen = gLastFEN;
    if (!fen.length) {
        XQLog(@"[AI] 还没截获棋盘命令，先用开局 FEN");
        fen = XQStartFEN();
    } else {
        XQLog(@"[AI] 分析局面 %@", fen);
    }
    XQAnalyze(fen, gDepth);
}

- (void)btnTestEngine {
    XQLog(@"[AI] 测试引擎 · 开局 FEN · depth 12");
    XQAnalyze(XQStartFEN(), 12);
}

- (void)btnAutoMove {
    if (CGRectIsEmpty(gBoardRect)) {
        XQLog(@"[AUTO] 还没校准棋盘，先点「校准」");
        return;
    }
    if (gAutoPlay) {
        gAutoPlay = NO;
        gAutoMovePending = NO;
        gMoveSentPos = nil;
        gMoveStall = 0;
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"xq_autoplay"];
        [[NSUserDefaults standardUserDefaults] synchronize];
        XQLog(@"[AUTO] 自动连下已停止");
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gAutoBtn) [self paintAutoBtn];
        });
        return;
    }
    gAutoPlay = YES;
    gMoveSentPos = nil;
    gMoveStall = 0;
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"xq_autoplay"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    XQLog(@"[AUTO] 自动连下已开启 · 我方执%@ · 深度 %d",
          gMySide == 0 ? @"红" : @"黑", gDepth);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gAutoBtn) [self paintAutoBtn];
    });
    XQAutoTick();
}

- (void)paintAutoBtn {
    if (!gAutoBtn) return;
    if (gAutoPlay) {
        gAutoBtn.backgroundColor = XRGB(255, 176, 46, 0.92);
        gAutoBtn.layer.borderColor = XRGB(255, 214, 120, 0.95).CGColor;
        [gAutoBtn setTitle:@"连下中 · 停" forState:UIControlStateNormal];
        [gAutoBtn setTitleColor:XRGB(30, 22, 8, 1) forState:UIControlStateNormal];
    } else {
        gAutoBtn.backgroundColor = XRGB(255, 150, 40, 0.24);
        gAutoBtn.layer.borderColor = XRGB(255, 170, 70, 0.50).CGColor;
        [gAutoBtn setTitle:@"自动连下" forState:UIControlStateNormal];
        [gAutoBtn setTitleColor:XRGB(255, 210, 150, 1) forState:UIControlStateNormal];
    }
}

- (void)btnSide {
    gMySide = gMySide == 0 ? 1 : 0;
    XQLog(@"[AUTO] 我方改为执%@", gMySide == 0 ? @"红" : @"黑");
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gSideBtn) [gSideBtn setTitle:(gMySide == 0 ? @"我方执红" : @"我方执黑")
                                forState:UIControlStateNormal];
        if (gTurnLabel) {
            gTurnLabel.text = XQIsMyTurn() ? @"该我走" : @"等对方";
            gTurnLabel.textColor = XQIsMyTurn() ? XRGB(255, 200, 90, 1)
                                               : [UIColor colorWithWhite:1 alpha:0.42];
        }
    });
    XQAutoTick();
}

- (void)btnCalibrate {
    if (gCalibrating) return;
    XQLog(@"[AUTO] 自动识别棋盘（面板短暂收起）");
    XQSetExpanded(NO);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        CGRect r;
        BOOL ok = XQDetectBoardRect(&r);
        if (ok) {
            CGFloat ratio = r.size.width / MAX(r.size.height, 1.0);
            if (ratio < 0.60 || ratio > 1.80 || r.size.width < 150) ok = NO;
        }
        if (ok) {
            gBoardRect = r;
            XQSaveBoardRect();
            XQLog(@"[AUTO] 自动识别成功 x=%.0f y=%.0f w=%.0f h=%.0f",
                  r.origin.x, r.origin.y, r.size.width, r.size.height);
            XQSetExpanded(YES);
            XQFlashBoard();
        } else {
            XQLog(@"[AUTO] 自动识别失败，转手动两点校准");
            XQSetExpanded(YES);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self startManualCal];
            });
        }
    });
}

- (void)startManualCal {
    gCalibrating = YES;
    gCalStage = 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gCalOverlay) return;
        UIView *ov = [[UIView alloc] initWithFrame:gRoot.bounds];
        ov.backgroundColor = [UIColor colorWithWhite:0 alpha:0.25];
        ov.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

        UILabel *tip = [[UILabel alloc] initWithFrame:
                        CGRectMake(0, gRoot.bounds.size.height / 2 - 70,
                                   gRoot.bounds.size.width, 40)];
        tip.text = @"点棋盘最左上交叉点（黑方最左车的中心）";
        tip.numberOfLines = 2;
        tip.textAlignment = NSTextAlignmentCenter;
        tip.textColor = XRGB(0, 232, 255, 1);
        tip.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
        tip.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [ov addSubview:tip];

        UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
        cancel.frame = CGRectMake(gRoot.bounds.size.width / 2 - 40,
                                  gRoot.bounds.size.height / 2 - 20, 80, 34);
        [cancel setTitle:@"取消" forState:UIControlStateNormal];
        [cancel setTitleColor:[UIColor colorWithWhite:1 alpha:0.75] forState:UIControlStateNormal];
        cancel.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        cancel.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
                                 UIViewAutoresizingFlexibleRightMargin;
        [cancel addTarget:gHub action:@selector(calCancel) forControlEvents:UIControlEventTouchUpInside];
        [ov addSubview:cancel];

        UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:gHub
                                                                          action:@selector(calTap:)];
        t.delegate = gHub;
        [ov addGestureRecognizer:t];
        [gRoot addSubview:ov];
        gCalOverlay = ov;
        gCalTip = tip;
    });
}

- (void)calTap:(UITapGestureRecognizer *)g {
    CGPoint p = [g locationInView:gRoot];

    UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(p.x - 7, p.y - 7, 14, 14)];
    dot.backgroundColor = XRGB(0, 255, 140, 1);
    dot.layer.cornerRadius = 7;
    dot.layer.borderWidth = 2;
    dot.layer.borderColor = UIColor.whiteColor.CGColor;
    dot.userInteractionEnabled = NO;
    if (gCalOverlay) [gCalOverlay addSubview:dot];

    if (gCalStage == 0) {
        gCalP1 = p;
        gCalStage = 1;
        if (gCalTip) gCalTip.text = @"再点棋盘最右下交叉点（红方最右车的中心）";
        XQLog(@"[AUTO] 左上角 (%.0f,%.0f)", p.x, p.y);
        return;
    }
    CGFloat x = MIN(gCalP1.x, p.x);
    CGFloat y = MIN(gCalP1.y, p.y);
    CGFloat w = fabs(p.x - gCalP1.x);
    CGFloat h = fabs(p.y - gCalP1.y);
    CGFloat ratio = w / MAX(h, 1.0);
    if (w < 150 || h < 150 || ratio < 0.60 || ratio > 1.80) {
        XQLog(@"[AUTO] 校准不合理 w=%.0f h=%.0f 比例=%.2f，重来", w, h, ratio);
        gCalStage = 0;
        if (gCalTip) gCalTip.text = @"两点位置不对，重来：点棋盘最左上交叉点";
        return;
    }
    gBoardRect = CGRectMake(x, y, w, h);
    XQSaveBoardRect();
    [gCalOverlay removeFromSuperview];
    gCalOverlay = nil;
    gCalTip = nil;
    gCalibrating = NO;
    XQLog(@"[AUTO] 校准完成 x=%.0f y=%.0f w=%.0f h=%.0f", x, y, w, h);
    XQFlashBoard();
    XQAutoTick();
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    if ([touch.view isKindOfClass:UIButton.class]) return NO;
    return YES;
}

- (void)calCancel {
    [gCalOverlay removeFromSuperview];
    gCalOverlay = nil;
    gCalTip = nil;
    gCalibrating = NO;
    gCalStage = 0;
    XQLog(@"[AUTO] 已取消校准");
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
        CGFloat ph = MIN(H * 0.64, 660);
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
        title.text = @"XQAI · 智能棋辅 v14";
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

        CGFloat cw = pw - 24;

        // ---- 结果卡片
        UIView *card = [[UIView alloc] initWithFrame:CGRectMake(12, 50, cw, 112)];
        card.backgroundColor = [UIColor colorWithWhite:1 alpha:0.055];
        card.layer.cornerRadius = 14;
        card.layer.borderWidth = 0.5;
        card.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.12].CGColor;
        [panel.contentView addSubview:card];

        UILabel *cap1 = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, 90, 13)];
        cap1.text = @"我方胜率";
        cap1.font = [UIFont systemFontOfSize:8.5 weight:UIFontWeightSemibold];
        cap1.textColor = [UIColor colorWithWhite:1 alpha:0.45];
        [card addSubview:cap1];

        UILabel *winLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 21, 112, 34)];
        winLbl.text = @"--";
        winLbl.font = [UIFont monospacedSystemFontOfSize:25 weight:UIFontWeightHeavy];
        winLbl.textColor = XRGB(0, 232, 255, 1);
        [card addSubview:winLbl];
        gWinValue = winLbl;

        UILabel *cap2 = [[UILabel alloc] initWithFrame:CGRectMake(128, 8, 90, 13)];
        cap2.text = @"最佳着法";
        cap2.font = [UIFont systemFontOfSize:8.5 weight:UIFontWeightSemibold];
        cap2.textColor = [UIColor colorWithWhite:1 alpha:0.45];
        [card addSubview:cap2];

        UILabel *best = [[UILabel alloc] initWithFrame:CGRectMake(128, 23, 96, 20)];
        best.text = @"--";
        best.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightSemibold];
        best.textColor = [UIColor colorWithWhite:1 alpha:0.95];
        [card addSubview:best];
        gBestValue = best;

        UILabel *cap3 = [[UILabel alloc] initWithFrame:CGRectMake(cw - 54, 8, 42, 13)];
        cap3.text = @"深度";
        cap3.font = [UIFont systemFontOfSize:8.5 weight:UIFontWeightSemibold];
        cap3.textColor = [UIColor colorWithWhite:1 alpha:0.45];
        cap3.textAlignment = NSTextAlignmentRight;
        [card addSubview:cap3];

        UILabel *dep = [[UILabel alloc] initWithFrame:CGRectMake(cw - 54, 21, 42, 20)];
        dep.text = [NSString stringWithFormat:@"%d", gDepth];
        dep.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightMedium];
        dep.textColor = XRGB(160, 255, 210, 1);
        dep.textAlignment = NSTextAlignmentRight;
        [card addSubview:dep];
        gDepthValue = dep;

        UILabel *turn = [[UILabel alloc] initWithFrame:CGRectMake(cw - 64, 45, 52, 12)];
        turn.text = @"待截获";
        turn.font = [UIFont systemFontOfSize:8.5 weight:UIFontWeightMedium];
        turn.textColor = [UIColor colorWithWhite:1 alpha:0.4];
        turn.textAlignment = NSTextAlignmentRight;
        [card addSubview:turn];
        gTurnLabel = turn;

        UIView *track = [[UIView alloc] initWithFrame:CGRectMake(12, 66, cw - 24, 6)];
        track.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
        track.layer.cornerRadius = 3;
        track.clipsToBounds = YES;
        [card addSubview:track];

        UIView *fill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 2, 6)];
        fill.backgroundColor = XRGB(255, 88, 96, 1);
        [track addSubview:fill];
        gWinTrack = track;
        gWinFill = fill;

        // ---- 讲棋点评
        UILabel *cm = [[UILabel alloc] initWithFrame:CGRectMake(12, 78, cw - 24, 28)];
        cm.text = @"--";
        cm.numberOfLines = 2;
        cm.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightMedium];
        cm.textColor = XRGB(170, 226, 200, 1);
        [card addSubview:cm];
        gCommentLabel = cm;

        // ---- 日志
        CGFloat tvTop = 168;
        CGFloat tvH = ph - tvTop - 118;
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

        // ---- 深度滑条
        UILabel *dCap = [[UILabel alloc] initWithFrame:CGRectMake(14, ph - 133, 30, 14)];
        dCap.text = @"深度";
        dCap.font = [UIFont systemFontOfSize:8.5 weight:UIFontWeightSemibold];
        dCap.textColor = [UIColor colorWithWhite:1 alpha:0.44];
        [panel.contentView addSubview:dCap];

        UIButton *side = XQCapsuleButton(gMySide == 0 ? @"我方执红" : @"我方执黑",
                                         pw - 74, ph - 137, 62, 21);
        side.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
        side.backgroundColor = XRGB(255, 96, 110, 0.20);
        side.layer.borderColor = XRGB(255, 130, 140, 0.45).CGColor;
        [side addTarget:gHub action:@selector(btnSide) forControlEvents:UIControlEventTouchUpInside];
        [panel.contentView addSubview:side];
        gSideBtn = side;

        UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(40, ph - 114, pw - 128, 22)];
        sl.minimumValue = 6;
        sl.maximumValue = 24;
        sl.value = (float)gDepth;
        sl.minimumTrackTintColor = XRGB(0, 220, 255, 1);
        sl.maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.14];
        sl.thumbTintColor = XRGB(235, 255, 250, 1);
        [sl addTarget:gHub action:@selector(depthChanged:) forControlEvents:UIControlEventValueChanged];
        [panel.contentView addSubview:sl];

        UILabel *dV = [[UILabel alloc] initWithFrame:CGRectMake(pw - 92, ph - 111, 30, 16)];
        dV.text = [NSString stringWithFormat:@"%d", gDepth];
        dV.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightBold];
        dV.textColor = XRGB(0, 232, 255, 1);
        dV.textAlignment = NSTextAlignmentRight;
        [panel.contentView addSubview:dV];
        gDepthSlider = dV;

        // ---- 功能按钮
        CGFloat by2 = ph - 78;
        CGFloat bw3 = (pw - 24 - 20) / 3.0;
        UIButton *an = XQCapsuleButton(@"AI 分析", 12, by2, bw3, 30);
        an.backgroundColor = XRGB(0, 190, 255, 0.22);
        an.layer.borderColor = XRGB(0, 210, 255, 0.45).CGColor;
        [an setTitleColor:XRGB(190, 245, 255, 1) forState:UIControlStateNormal];
        [an addTarget:gHub action:@selector(btnAnalyze) forControlEvents:UIControlEventTouchUpInside];

        UIButton *au = XQCapsuleButton(@"自动连下", 12 + bw3 + 10, by2, bw3, 30);
        au.backgroundColor = XRGB(255, 150, 40, 0.24);
        au.layer.borderColor = XRGB(255, 170, 70, 0.50).CGColor;
        [au setTitleColor:XRGB(255, 210, 150, 1) forState:UIControlStateNormal];
        [au addTarget:gHub action:@selector(btnAutoMove) forControlEvents:UIControlEventTouchUpInside];
        gAutoBtn = au;
        [gHub paintAutoBtn];

        UIButton *ca = XQCapsuleButton(@"校准", 12 + (bw3 + 10) * 2, by2, bw3, 30);
        [ca addTarget:gHub action:@selector(btnCalibrate) forControlEvents:UIControlEventTouchUpInside];

        [panel.contentView addSubview:an];
        [panel.contentView addSubview:au];
        [panel.contentView addSubview:ca];

        // ---- 底部操作
        CGFloat by = ph - 40;
        CGFloat bw = (pw - 24 - 18) / 4.0;
        UIButton *b1 = XQCapsuleButton(@"云库", 12, by, bw, 28);
        UIButton *b2 = XQCapsuleButton(@"讲棋", 12 + bw + 6, by, bw, 28);
        UIButton *b3 = XQCapsuleButton(@"复制", 12 + (bw + 6) * 2, by, bw, 28);
        UIButton *b4 = XQCapsuleButton(@"收起", 12 + (bw + 6) * 3, by, bw, 28);
        b1.backgroundColor = XRGB(0, 190, 255, 0.16);
        b1.layer.borderColor = XRGB(0, 210, 255, 0.35).CGColor;
        b2.backgroundColor = XRGB(150, 92, 255, 0.20);
        b2.layer.borderColor = XRGB(170, 130, 255, 0.42).CGColor;
        [b2 setTitleColor:XRGB(220, 205, 255, 1) forState:UIControlStateNormal];
        [b1 addTarget:gHub action:@selector(btnCloud) forControlEvents:UIControlEventTouchUpInside];
        [b2 addTarget:gHub action:@selector(btnLLM) forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *llp = [[UILongPressGestureRecognizer alloc]
                                            initWithTarget:gHub action:@selector(longPressLLM:)];
        llp.minimumPressDuration = 0.6;
        [b2 addGestureRecognizer:llp];
        [b3 addTarget:gHub action:@selector(btnCopy) forControlEvents:UIControlEventTouchUpInside];
        [b4 addTarget:gHub action:@selector(btnClose) forControlEvents:UIControlEventTouchUpInside];
        [panel.contentView addSubview:b1];
        [panel.contentView addSubview:b2];
        [panel.contentView addSubview:b3];
        [panel.contentView addSubview:b4];

        [gRoot addSubview:shadow];
        gBox = shadow;

        // ---- 悬浮球
        CGFloat s = 52;
        CGFloat bx0 = W - s - 14, by0 = H * 0.62;
        NSArray *bcSaved = [[NSUserDefaults standardUserDefaults] arrayForKey:@"xq_ball_center"];
        if (bcSaved.count == 2) {
            CGFloat tx = [bcSaved[0] doubleValue], ty = [bcSaved[1] doubleValue];
            if (tx > s / 2 && tx < W - s / 2 && ty > 90 && ty < H - 90) {
                bx0 = tx - s / 2;
                by0 = ty - s / 2;
            }
        }
        UIView *ball = [[UIView alloc] initWithFrame:CGRectMake(bx0, by0, s, s)];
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
        if (!CGRectIsEmpty(gBoardRect)) {
            XQLog(@"[AUTO] 已载入校准 x=%.0f y=%.0f w=%.0f h=%.0f",
                  gBoardRect.origin.x, gBoardRect.origin.y,
                  gBoardRect.size.width, gBoardRect.size.height);
        } else {
            XQLog(@"[AUTO] 首次使用请点「校准」，按提示点棋盘左上角和右下角");
        }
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

// ---------------------------------------------------------------- FEN / 引擎分析

static NSString *XQStartFEN(void) {
    return @"rnbakabnr/9/1c5c1/p1p1p1p1p/9/9/P1P1P1P1P/1C5C1/9/RNBAKABNR w - - 0 1";
}

static NSString *XQExtractFEN(NSString *cmd) {
    if (![cmd isKindOfClass:NSString.class]) return nil;
    NSRange r = [cmd rangeOfString:@"position fen "];
    if (r.location == NSNotFound) return nil;
    NSString *rest = [cmd substringFromIndex:NSMaxRange(r)];
    NSRange mv = [rest rangeOfString:@" moves "];
    if (mv.location != NSNotFound) rest = [rest substringToIndex:mv.location];
    NSArray<NSString *> *parts = [rest componentsSeparatedByString:@" "];
    if (parts.count < 2) return nil;
    NSUInteger n = MIN(parts.count, (NSUInteger)6);
    return [[parts subarrayWithRange:NSMakeRange(0, n)] componentsJoinedByString:@" "];
}

// getReply 返回的是 "0 info ...\n0 bestmove ...\n" 这种带槽位前缀的多行块
static NSString *XQStripPrefix(NSString *raw) {
    NSString *s = [raw stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length > 2) {
        unichar c0 = [s characterAtIndex:0];
        unichar c1 = [s characterAtIndex:1];
        if (c0 >= '0' && c0 <= '9' && c1 == ' ') return [s substringFromIndex:2];
    }
    return s;
}

static NSString *XQFindBest(NSString *block) {
    if (![block isKindOfClass:NSString.class]) return nil;
    for (NSString *raw in [block componentsSeparatedByString:@"\n"]) {
        NSString *line = XQStripPrefix(raw);
        if ([line hasPrefix:@"bestmove"]) {
            NSArray<NSString *> *t = [line componentsSeparatedByString:@" "];
            if (t.count > 1) return t[1];
        }
    }
    return nil;
}

// 游戏拿到 bestmove 后，把它追加到缓存的 position 命令里，
// 这样下一步分析用的是「AI 走完」的最新局面。
static void XQBindBestMove(NSString *block) {
    NSString *best = XQFindBest(block);
    if (best.length) {
        gEngineBusy = NO;
        gLastGoTime = nil;
    }
    if (!best.length || !gLastPosCmd.length) return;
    if ([gLastPosCmd hasSuffix:best]) return;
    if ([gLastPosCmd rangeOfString:@" moves "].location != NSNotFound) {
        gLastPosCmd = [gLastPosCmd stringByAppendingString:[NSString stringWithFormat:@" %@", best]];
    } else {
        gLastPosCmd = [gLastPosCmd stringByAppendingString:
                       [NSString stringWithFormat:@" moves %@", best]];
    }
    XQLog(@"[POS] 追加 AI 着法 %@ → %lu 字符", best, (unsigned long)gLastPosCmd.length);
}

static void XQUpdateFEN(NSString *fen) {
    if (!fen.length) return;
    XQLog(@"[FEN] %@", fen);
    dispatch_async(dispatch_get_main_queue(), ^{
        gLastFEN = [fen copy];
        if (gTurnLabel) {
            gTurnLabel.text = @"已同步";
            gTurnLabel.textColor = XRGB(120, 235, 180, 1);
        }
    });
}

static void XQPresentResult(NSString *fen, int depth, int cp, int mate, NSString *best) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSArray<NSString *> *p = [fen componentsSeparatedByString:@" "];
        BOOL redTurn = !(p.count > 1 && [p[1] isEqualToString:@"b"]);
        int redCp = redTurn ? cp : -cp;
        int redMate = redTurn ? mate : -mate;

        double win;
        if (redMate != 0) {
            win = redMate > 0 ? 1.0 : 0.0;
        } else {
            win = 1.0 / (1.0 + pow(10.0, -(double)redCp / 400.0));
            if (win < 0.0) win = 0.0;
            if (win > 1.0) win = 1.0;
        }

        double mineWin = (gMySide == 0) ? win : (1.0 - win);
        if (gWinValue) gWinValue.text = [NSString stringWithFormat:@"%.1f%%", mineWin * 100.0];
        if (gBestValue) gBestValue.text = best.length ? best : @"--";
        if (gDepthValue) gDepthValue.text = [NSString stringWithFormat:@"%d", depth];
        if (gTurnLabel) {
            gTurnLabel.text = XQIsMyTurn() ? @"该我走" : @"等对方";
            gTurnLabel.textColor = XQIsMyTurn() ? XRGB(255, 200, 90, 1)
                                                : [UIColor colorWithWhite:1 alpha:0.42];
        }
        if (gWinTrack && gWinFill) {
            CGFloat total = gWinTrack.bounds.size.width;
            CGRect f = gWinFill.frame;
            f.size.width = MAX(2.0, total * mineWin);
            gWinFill.backgroundColor = mineWin >= 0.5 ? XRGB(60, 230, 150, 1) : XRGB(255, 88, 96, 1);
            [UIView animateWithDuration:0.45 delay:0
                 usingSpringWithDamping:0.8 initialSpringVelocity:0.3
                                options:UIViewAnimationOptionCurveEaseOut animations:^{
                gWinFill.frame = f;
            } completion:nil];
        }

        gLastBest = [best copy];
        gLastBestFEN = [fen copy];
        gLastBestPos = [(gAnalyzePos.length ? gAnalyzePos
                         : (gLastPosCmd.length ? gLastPosCmd : fen)) copy];
        gLastAnalyzeDepth = depth;
        int myMate = (gMySide == 0) ? redMate : -redMate;
        NSString *tag = myMate > 0 ? @"必胜" : (myMate < 0 ? @"被将死" : @"");
        XQLog(@"[AI] 深度 %d · cp %d · mate %d %@ · 最佳 %@ · 我方胜率 %.1f%%",
              depth, gMySide == 0 ? redCp : -redCp, myMate, tag, best ?: @"--", mineWin * 100.0);

        NSString *posForNet = gAnalyzePos.length ? gAnalyzePos : gLastPosCmd;
        if (posForNet.length) {
            XQCloudQuery(posForNet, best, cp);
            XQLLMComment(posForNet, best, cp, mate);
        }

        // 本地伪合法校验：起点有子、不吃自己人、走法符合棋子规则
        BOOL legal = YES;
        NSString *whyNot = nil;
        NSString *posForLegal = gAnalyzePos.length ? gAnalyzePos : gLastPosCmd;
        char bb[10][9];
        BOOL r2 = YES;
        int mv2 = 0;
        if (best.length && posForLegal.length &&
            XQBoardFromPos(posForLegal, bb, &r2, &mv2) &&
            !XQLegalPseudo(bb, best, &whyNot)) {
            legal = NO;
            XQLog(@"[AI] 着法 %@ 不合法（%@），本轮不落子", best, whyNot ?: @"?");
        }
        if (best.length && legal) XQShowHintArrow(best);

        BOOL posStillCurrent = (gAnalyzePos.length && gLastPosCmd.length)
            ? [gAnalyzePos isEqualToString:gLastPosCmd]
            : YES;
        BOOL needMove = (gAutoMovePending || gAutoPlay) && best.length && legal;
        gAutoMovePending = NO;
        if (needMove) {
            if (!posStillCurrent) {
                XQLog(@"[AUTO] 分析期间局面已变，丢弃本轮结果");
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ XQAutoTick(); });
                return;
            }
            if (!XQIsMyTurn()) {
                XQLog(@"[AUTO] 当前不是我方回合，等对方走完");
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ XQAutoTick(); });
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                NSString *m = [gLastBest copy];
                if (m.length) XQPerformMove(m);
            });
        }
    });
}

static void XQMark(NSString *step) {
    [[NSUserDefaults standardUserDefaults] setObject:step forKey:@"xq_last_step"];
    XQLog(@"[AI] %@", step);
}

// ---------------------------------------------------------------- 自动落子

static UIWindow *XQGameWindow(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (w == gWin) continue;
            if (!w.hidden && w.windowLevel <= UIWindowLevelNormal + 1) return w;
        }
    }
    return UIApplication.sharedApplication.keyWindow;
}

static void XQLoadBoardRect(void) {
    NSArray *a = [[NSUserDefaults standardUserDefaults] arrayForKey:@"xq_board_rect"];
    if (a.count == 4) {
        gBoardRect = CGRectMake([a[0] doubleValue], [a[1] doubleValue],
                                [a[2] doubleValue], [a[3] doubleValue]);
    }
}

static void XQSaveBoardRect(void) {
    NSArray *a = @[ @(gBoardRect.origin.x), @(gBoardRect.origin.y),
                    @(gBoardRect.size.width), @(gBoardRect.size.height) ];
    [[NSUserDefaults standardUserDefaults] setObject:a forKey:@"xq_board_rect"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

// 截游戏窗口，按木色像素找棋盘外接矩形（自动校准用）
static BOOL XQDetectBoardRect(CGRect *out) {
    UIWindow *win = XQGameWindow();
    if (!win) return NO;

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = 1.0;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithBounds:win.bounds format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [win drawViewHierarchyInRect:win.bounds afterScreenUpdates:YES];
    }];
    CGImageRef cg = img.CGImage;
    if (!cg) return NO;

    size_t W = CGImageGetWidth(cg), H = CGImageGetHeight(cg);
    if (W < 60 || H < 60) return NO;

    size_t bpr = W * 4;
    uint8_t *buf = (uint8_t *)calloc(bpr * H, 1);
    if (!buf) return NO;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, W, H, 8, bpr, cs,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(buf); return NO; }
    CGContextTranslateCTM(ctx, 0, H);
    CGContextScaleCTM(ctx, 1, -1);
    CGContextDrawImage(ctx, CGRectMake(0, 0, W, H), cg);
    CGContextRelease(ctx);

    int *rowHit = (int *)calloc(H, sizeof(int));
    int *colHit = (int *)calloc(W, sizeof(int));
    if (!rowHit || !colHit) { free(buf); free(rowHit); free(colHit); return NO; }

    for (size_t y = 0; y < H; y++) {
        uint8_t *p = buf + y * bpr;
        for (size_t x = 0; x < W; x++) {
            uint8_t R = p[x * 4], G = p[x * 4 + 1], B = p[x * 4 + 2];
            if (R > 160 && G > 120 && B > 75 && (int)R - (int)B > 30) {
                rowHit[y]++;
                colHit[x]++;
            }
        }
    }
    free(buf);

    size_t top = 0, bottom = 0, left = 0, right = 0;
    BOOL hasTop = NO, hasBottom = NO, hasLeft = NO, hasRight = NO;
    for (size_t y = 0; y < H; y++) if (rowHit[y] > W * 0.45) { top = y; hasTop = YES; break; }
    for (size_t y = H; y-- > 0;) if (rowHit[y] > W * 0.45) { bottom = y; hasBottom = YES; break; }
    for (size_t x = 0; x < W; x++) if (colHit[x] > H * 0.32) { left = x; hasLeft = YES; break; }
    for (size_t x = W; x-- > 0;) if (colHit[x] > H * 0.32) { right = x; hasRight = YES; break; }
    free(rowHit);
    free(colHit);

    if (!hasTop || !hasBottom || !hasLeft || !hasRight) return NO;
    if (bottom <= top + 120 || right <= left + 120) return NO;

    *out = CGRectMake(left, top, right - left, bottom - top);
    return YES;
}

// position 命令里已经走了多少半步（用于判断轮到谁）
static int XQPosPlyCount(NSString *pos) {
    if (!pos.length) return -1;
    NSRange r = [pos rangeOfString:@" moves "];
    if (r.location == NSNotFound) return 0;
    NSString *tail = [pos substringFromIndex:NSMaxRange(r)];
    int n = 0;
    for (NSString *s in [tail componentsSeparatedByString:@" "]) {
        if (s.length >= 4) n++;
    }
    return n;
}

static BOOL XQIsMyTurn(void) {
    int n = XQPosPlyCount(gLastPosCmd);
    if (n < 0) {
        // 还没拿到局面，按开局算
        return gMySide == 0;
    }
    BOOL redTurn = (n % 2 == 0);
    return gMySide == 0 ? redTurn : !redTurn;
}

// 棋盘外框闪现，用来肉眼校对识别结果
static void XQFlashBoard(void) {
    if (CGRectIsEmpty(gBoardRect) || !gRoot) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gBoardOverlay) [gBoardOverlay removeFromSuperview];
        UIView *ov = [[UIView alloc] initWithFrame:gBoardRect];
        ov.userInteractionEnabled = NO;
        ov.backgroundColor = UIColor.clearColor;
        ov.layer.borderWidth = 2.0;
        ov.layer.borderColor = XRGB(0, 255, 170, 0.95).CGColor;
        ov.layer.cornerRadius = 8;
        ov.layer.shadowColor = XRGB(0, 255, 170, 1).CGColor;
        ov.layer.shadowOpacity = 0.8;
        ov.layer.shadowRadius = 10;
        ov.alpha = 0;
        [gRoot insertSubview:ov atIndex:0];
        gBoardOverlay = ov;
        [UIView animateWithDuration:0.22 animations:^{ ov.alpha = 1; }
                         completion:^(BOOL f) {
            [UIView animateWithDuration:0.55 delay:1.5 options:0 animations:^{
                ov.alpha = 0;
            } completion:^(BOOL g) { [ov removeFromSuperview]; }];
        }];
    });
}

// 进局后自动找棋盘：面板必须是收起状态，否则会把自己的面板截进去
static void XQAutoCalibrate(void) {
    if (!CGRectIsEmpty(gBoardRect)) return;
    if (gAutoCalTries >= 3) return;
    if (gExpanded) return;
    gAutoCalTries++;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!CGRectIsEmpty(gBoardRect) || gExpanded) { gAutoCalTries--; return; }
        CGRect r = CGRectZero;
        if (!XQDetectBoardRect(&r)) {
            XQLog(@"[AUTO] 自动识别失败，点「校准」手动两点");
            return;
        }
        CGFloat ratio = r.size.width / MAX(r.size.height, 1.0);
        if (ratio < 0.60 || ratio > 1.80 || r.size.width < 150) {
            XQLog(@"[AUTO] 自动识别异常 %.0fx%.0f 比例 %.2f，点「校准」手动两点",
                  r.size.width, r.size.height, ratio);
            return;
        }
        gBoardRect = r;
        XQSaveBoardRect();
        XQLog(@"[AUTO] 自动识别成功 x=%.0f y=%.0f w=%.0f h=%.0f",
              r.origin.x, r.origin.y, r.size.width, r.size.height);
        XQFlashBoard();
        XQAutoTick();
    });
}

static BOOL XQUCIToPoints(NSString *uci, CGPoint *from, CGPoint *to) {
    if (uci.length < 4) return NO;
    if (CGRectIsEmpty(gBoardRect)) return NO;
    int c1 = [uci characterAtIndex:0] - 'a';
    int r1 = [uci characterAtIndex:1] - '0';
    int c2 = [uci characterAtIndex:2] - 'a';
    int r2 = [uci characterAtIndex:3] - '0';
    if (c1 < 0 || c1 > 8 || c2 < 0 || c2 > 8) return NO;
    if (r1 < 0 || r1 > 9 || r2 < 0 || r2 > 9) return NO;
    // 识别出来的是木色外框，真实交叉线比外框内缩约 1.2%，
    // 不内缩的话边线（a 列 / 第 0 行）容易点到框外导致落子失效。
    CGFloat ix = gBoardRect.size.width * 0.012;
    CGFloat iy = gBoardRect.size.height * 0.012;
    CGFloat bx = gBoardRect.origin.x + ix;
    CGFloat by = gBoardRect.origin.y + iy;
    CGFloat bw = gBoardRect.size.width - ix * 2.0;
    CGFloat bh = gBoardRect.size.height - iy * 2.0;
    CGFloat dx = bw / 8.0;
    CGFloat dy = bh / 9.0;
    from->x = bx + c1 * dx;
    from->y = by + (9 - r1) * dy;
    to->x = bx + c2 * dx;
    to->y = by + (9 - r2) * dy;
    return YES;
}

static UIView *gArrowView = nil;

static void XQClearHintArrow(void) {
    if (!gArrowView) return;
    UIView *v = gArrowView;
    gArrowView = nil;
    [UIView animateWithDuration:0.18 animations:^{ v.alpha = 0; }
                     completion:^(BOOL f) { [v removeFromSuperview]; }];
}

// 在真实棋盘上叠一条最佳着法箭头：青环起点、绿环终点、发光连线 + 箭头
static void XQShowHintArrow(NSString *uci) {
    CGPoint a, b;
    if (!XQUCIToPoints(uci, &a, &b)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gRoot) return;
        XQClearHintArrow();

        UIView *ov = [[UIView alloc] initWithFrame:gRoot.bounds];
        ov.userInteractionEnabled = NO;
        ov.backgroundColor = UIColor.clearColor;

        UIColor *cyan = XRGB(0, 232, 255, 0.95);
        UIColor *mint = XRGB(60, 255, 170, 0.95);

        CAShapeLayer *s1 = [CAShapeLayer layer];
        s1.path = [UIBezierPath bezierPathWithOvalInRect:
                   CGRectMake(a.x - 13, a.y - 13, 26, 26)].CGPath;
        s1.fillColor = XRGB(0, 232, 255, 0.16).CGColor;
        s1.strokeColor = cyan.CGColor;
        s1.lineWidth = 3.0;
        s1.shadowColor = cyan.CGColor;
        s1.shadowOpacity = 0.9; s1.shadowRadius = 8; s1.shadowOffset = CGSizeZero;
        [ov.layer addSublayer:s1];

        CAShapeLayer *s2 = [CAShapeLayer layer];
        s2.path = [UIBezierPath bezierPathWithOvalInRect:
                   CGRectMake(b.x - 15, b.y - 15, 30, 30)].CGPath;
        s2.fillColor = XRGB(60, 255, 170, 0.18).CGColor;
        s2.strokeColor = mint.CGColor;
        s2.lineWidth = 3.5;
        s2.shadowColor = mint.CGColor;
        s2.shadowOpacity = 0.95; s2.shadowRadius = 10; s2.shadowOffset = CGSizeZero;
        [ov.layer addSublayer:s2];

        CGFloat dx = b.x - a.x, dy = b.y - a.y;
        CGFloat len = sqrt(dx * dx + dy * dy);
        if (len > 1.0) {
            CGFloat ux = dx / len, uy = dy / len;
            CGPoint p1 = CGPointMake(a.x + ux * 15, a.y + uy * 15);
            CGPoint p2 = CGPointMake(b.x - ux * 22, b.y - uy * 22);

            UIBezierPath *line = [UIBezierPath bezierPath];
            [line moveToPoint:p1];
            [line addLineToPoint:p2];
            CAShapeLayer *ls = [CAShapeLayer layer];
            ls.path = line.CGPath;
            ls.strokeColor = mint.CGColor;
            ls.fillColor = UIColor.clearColor.CGColor;
            ls.lineWidth = 6.0;
            ls.lineCap = kCALineCapRound;
            ls.shadowColor = mint.CGColor;
            ls.shadowOpacity = 0.9; ls.shadowRadius = 7; ls.shadowOffset = CGSizeZero;
            ls.strokeEnd = 1.0;
            CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
            draw.fromValue = @0.0;
            draw.toValue = @1.0;
            draw.duration = 0.28;
            draw.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [ls addAnimation:draw forKey:@"draw"];
            [ov.layer addSublayer:ls];

            CGPoint hb = CGPointMake(p2.x - ux * 16, p2.y - uy * 16);
            CGPoint nrm = CGPointMake(-uy, ux);
            UIBezierPath *head = [UIBezierPath bezierPath];
            [head moveToPoint:p2];
            [head addLineToPoint:CGPointMake(hb.x + nrm.x * 10, hb.y + nrm.y * 10)];
            [head addLineToPoint:CGPointMake(hb.x - nrm.x * 10, hb.y - nrm.y * 10)];
            [head closePath];
            CAShapeLayer *hs = [CAShapeLayer layer];
            hs.path = head.CGPath;
            hs.fillColor = mint.CGColor;
            hs.shadowColor = mint.CGColor;
            hs.shadowOpacity = 0.9; hs.shadowRadius = 8; hs.shadowOffset = CGSizeZero;
            [ov.layer addSublayer:hs];
        }

        ov.alpha = 0;
        if (gBackdrop) [gRoot insertSubview:ov aboveSubview:gBackdrop];
        else [gRoot addSubview:ov];
        gArrowView = ov;
        [UIView animateWithDuration:0.18 animations:^{ ov.alpha = 1; }];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (gArrowView == ov) XQClearHintArrow();
        });
    });
}


// ---------------------------------------------------------------- HID 注入（首选通道）
// 运行时 dlopen IOKit + dlsym 私有 IOHID 符号，直接向事件系统投递 digitizer 事件。
// 符号缺失 / 被沙箱拒绝时静默回落到 XQSendPhase 的 UITouch 通道。

typedef struct __IOHIDEvent *XQHIDEventRef;
typedef struct __IOHIDEventSystemClient *XQHIDClientRef;

static int gHIDMode = 0;              // 0=未探测 1=可用 2=已停用
static void *gHIDKit = NULL;
static XQHIDClientRef gHIDClient = NULL;
static XQHIDEventRef (*gHIDNewFinger)(CFAllocatorRef, uint64_t, uint32_t, uint32_t,
                                     uint32_t, double, double, double, double,
                                     double, uint8_t, uint8_t) = NULL;
static void (*gHIDSetInt)(XQHIDEventRef, uint32_t, int64_t) = NULL;
static void (*gHIDSend)(XQHIDClientRef, XQHIDEventRef) = NULL;

static BOOL XQHIDLoad(void) {
    if (gHIDMode) return gHIDMode == 1;
    gHIDMode = 2;
    gHIDKit = dlopen("/System/Library/PrivateFrameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!gHIDKit) gHIDKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!gHIDKit) { XQLog(@"[HID] IOKit 不可用 · 走 UITouch"); return NO; }

    void *pFinger = dlsym(gHIDKit, "IOHIDEventCreateDigitizerFingerEvent");
    void *pSetInt = dlsym(gHIDKit, "IOHIDEventSetIntegerValue");
    void *pSend   = dlsym(gHIDKit, "IOHIDEventSystemClientDispatchEvent");
    void *pClient = dlsym(gHIDKit, "IOHIDEventSystemClientCreate");
    if (!pClient) pClient = dlsym(gHIDKit, "IOHIDEventSystemClientCreateSimpleClient");
    if (!pFinger || !pSend || !pClient) {
        XQLog(@"[HID] 符号缺失 finger=%p send=%p client=%p", pFinger, pSend, pClient);
        return NO;
    }
    gHIDNewFinger = (decltype(gHIDNewFinger))pFinger;
    gHIDSetInt    = (decltype(gHIDSetInt))pSetInt;
    gHIDSend      = (decltype(gHIDSend))pSend;
    XQHIDClientRef (*clientCreate)(CFAllocatorRef) = (decltype(clientCreate))pClient;
    gHIDClient = clientCreate(kCFAllocatorDefault);
    if (!gHIDClient) { XQLog(@"[HID] client 创建失败 · 走 UITouch"); return NO; }
    gHIDMode = 1;
    XQLog(@"[HID] digitizer 通道就绪");
    return YES;
}

static void XQHIDPost(CGPoint pt, BOOL down) {
    if (!gHIDClient) return;
    CGSize scr = UIScreen.mainScreen.bounds.size;
    if (scr.width < 1 || scr.height < 1) return;
    double nx = pt.x / scr.width;
    double ny = pt.y / scr.height;
    if (nx < 0) nx = 0; if (nx > 1) nx = 1;
    if (ny < 0) ny = 0; if (ny > 1) ny = 1;
    XQHIDEventRef ev = gHIDNewFinger(kCFAllocatorDefault, mach_absolute_time(), 0, 2,
                                     down ? 0x1 : 0x2, nx, ny, 0, 0, 0,
                                     down ? 1 : 0, down ? 1 : 0);
    if (!ev) return;
    if (gHIDSetInt) {
        gHIDSetInt(ev, 0x00030008, down ? 0x1 : 0x2);   // kIOHIDEventFieldDigitizerEventMask
        gHIDSetInt(ev, 0x00030010, 1);                  // IsDisplayIntegrated
    }
    gHIDSend(gHIDClient, ev);
    CFRelease((CFTypeRef)ev);
}

static BOOL XQHIDTap(CGPoint pt) {
    if (!XQHIDLoad()) return NO;
    XQHIDPost(pt, YES);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ XQHIDPost(pt, NO); });
    static int shown = 0;
    if (shown++ < 2) {
        CGSize scr = UIScreen.mainScreen.bounds.size;
        XQLog(@"[HID] 注入 %.0f,%.0f · 屏 %.0fx%.0f · 归一化 %.3f,%.3f",
              pt.x, pt.y, scr.width, scr.height,
              pt.x / MAX(scr.width, 1.0), pt.y / MAX(scr.height, 1.0));
    }
    return YES;
}

static BOOL XQSendPhase(UIWindow *win, UIView *view, CGPoint pt, UITouchPhase phase, UITouch *t) {
    [t setValue:@(phase) forKey:@"phase"];
    [t setValue:win forKey:@"window"];
    [t setValue:view forKey:@"view"];
    [t setValue:@(1) forKey:@"tapCount"];
    [t setValue:[NSValue valueWithCGPoint:pt] forKey:@"locationInWindow"];
    [t setValue:[NSValue valueWithCGPoint:pt] forKey:@"_locationInWindow"];

    UIEvent *ev = [[UIEvent alloc] init];

    // 1) iOS 14~17 的老私有入口
    NSString *used = nil;
    SEL sel = NSSelectorFromString(@"_addTouch:forDelayedDelivery:");
    if ([ev respondsToSelector:sel]) {
        typedef void (*Fn)(id, SEL, UITouch *, BOOL);
        ((Fn)objc_msgSend)(ev, sel, t, NO);
        [UIApplication.sharedApplication sendEvent:ev];
        used = @"_addTouch";
    }

    // 2) 直接调用视图触摸回调（Cocos 的 CCGLView 重写了 touchesBegan/Ended）
    if (!used) {
        @try {
            NSSet *set = [NSSet setWithObject:t];
            if (phase == UITouchPhaseBegan) {
                [view touchesBegan:set withEvent:ev];
            } else {
                [view touchesEnded:set withEvent:ev];
            }
            used = @"touchesBegan";
        } @catch (NSException *e) {
            XQLog(@"[AUTO] touchesBegan 异常 %@", e.reason);
        }
    }

    if (used) {
        static int shown = 0;
        if (shown < 4) {
            XQLog(@"[AUTO] 注入方式: %@ (phase %d)", used, (int)phase);
            shown++;
        }
        return YES;
    }
    return NO;
}

static void XQTapAt(CGPoint pt) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gHIDMode != 2 && XQHIDTap(pt)) return;
        UIWindow *win = XQGameWindow();
        if (!win) { XQLog(@"[AUTO] 找不到游戏 window"); return; }
        UIView *view = [win hitTest:pt withEvent:nil];
        if (!view) view = win;
        @try {
            UITouch *t = [[UITouch alloc] init];
            if (!XQSendPhase(win, view, pt, UITouchPhaseBegan, t)) {
                XQLog(@"[AUTO] 三级触摸注入全部失败");
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.07 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                @try {
                    XQSendPhase(win, view, pt, UITouchPhaseEnded, t);
                } @catch (NSException *e) {
                    XQLog(@"[AUTO] 抬起异常 %@", e.reason);
                }
            });
        } @catch (NSException *e) {
            XQLog(@"[AUTO] 触摸异常 %@", e.reason);
        }
    });
}

static void XQPerformMove(NSString *uci) {
    uci = [uci lowercaseString];
    if (uci.length != 4) {
        XQLog(@"[AUTO] 着法异常「%@」，跳过", uci ?: @"");
        return;
    }
    unichar c0 = [uci characterAtIndex:0], c1 = [uci characterAtIndex:1];
    unichar c2 = [uci characterAtIndex:2], c3 = [uci characterAtIndex:3];
    if (c0 < 'a' || c0 > 'i' || c1 < '0' || c1 > '9' ||
        c2 < 'a' || c2 > 'i' || c3 < '0' || c3 > '9') {
        XQLog(@"[AUTO] 着法格式非法「%@」，跳过", uci);
        return;
    }
    NSString *why = nil;
    char bb[10][9];
    BOOL rr = YES;
    int mvn = 0;
    if (gLastPosCmd.length && XQBoardFromPos(gLastPosCmd, bb, &rr, &mvn) &&
        !XQLegalPseudo(bb, uci, &why)) {
        XQLog(@"[AUTO] 拒绝非法着法 %@（%@）", uci, why ?: @"?");
        return;
    }
    CGPoint a, b;
    if (!XQUCIToPoints(uci, &a, &b)) {
        XQLog(@"[AUTO] 无法解析 %@（棋盘未校准）", uci);
        return;
    }
    gMoveSentPos = [gLastPosCmd copy];
    gMoveSentAt = [[NSDate date] timeIntervalSince1970];
    XQLog(@"[AUTO] 落子 %@ · (%.0f,%.0f) → (%.0f,%.0f)", uci, a.x, a.y, b.x, b.y);
    XQTapAt(a);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.42 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ XQTapAt(b); });
    // 2.2s 内局面没变说明这两下没被吃，立刻重试，别等 10s 看门狗
    NSString *sent = [uci copy];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!gAutoPlay) return;
        if (!gMoveSentPos.length || ![gMoveSentPos isEqualToString:gLastPosCmd]) return;
        if (gMoveStall >= 2) {
            if (gSideFlips < 2) {
                gSideFlips++;
                gMySide = 1 - gMySide;
                gMoveStall = 0;
                gMoveSentPos = nil;
                gMoveSentAt = 0;
                XQLog(@"[AUTO] %@ 三次没落上，改判我方执%@再试",
                      sent, gMySide == 0 ? @"红" : @"黑");
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (gSideBtn) {
                        [gSideBtn setTitle:(gMySide == 0 ? @"我方执红" : @"我方执黑")
                                  forState:UIControlStateNormal];
                    }
                });
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ XQAutoTick(); });
                return;
            }
            gAutoPlay = NO;
            XQLog(@"[AUTO] %@ 连试 3 次都没落上去，自动已暂停", sent);
            [gHub paintAutoBtn];
            return;
        }
        if (gHIDMode == 1 && gMoveStall >= 1) {
            gHIDMode = 2;
            XQLog(@"[HID] 两次没落上 · 停用 HID 通道，回落 UITouch");
        }
        gMoveStall++;
        XQLog(@"[AUTO] 落子未生效，第 %d 次重试 %@", gMoveStall, sent);
        XQPerformMove(sent);
    });
}

static void XQAutoEval(void) {
    if (!gAutoPlay) return;
    if (gAnalyzing) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ XQAutoTick(); });
        return;
    }
    if (!gEngineSeen) {
        XQLog(@"[AUTO] 引擎未就绪，进一局后自动继续");
        return;
    }
    if (CGRectIsEmpty(gBoardRect)) {
        XQLog(@"[AUTO] 棋盘未识别，先点「校准」");
        return;
    }
    if (!gLastPosCmd.length) {
        XQLog(@"[AUTO] 还没截获局面，进一局走出第一步后自动开始");
        return;
    }
    if (!XQIsMyTurn()) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gTurnLabel) {
                gTurnLabel.text = @"等对方";
                gTurnLabel.textColor = [UIColor colorWithWhite:1 alpha:0.42];
            }
        });
        return;
    }
    int ply = XQPosPlyCount(gLastPosCmd);
    if (gMoveSentPos.length && ![gMoveSentPos isEqualToString:gLastPosCmd]) gSideFlips = 0;
    if (gMoveSentPos.length && [gMoveSentPos isEqualToString:gLastPosCmd]) {
        NSTimeInterval dt = [[NSDate date] timeIntervalSince1970] - gMoveSentAt;
        if (dt < 10.0) return;
        gAutoPlay = NO;
        gAutoMovePending = NO;
        XQLog(@"[AUTO] 同一局面 %.0fs 没变化，自动已暂停（点「连下中 · 停」可重开）", dt);
        dispatch_async(dispatch_get_main_queue(), ^{ [gHub paintAutoBtn]; });
        return;
    }
    gMoveStall = 0;
    if (gLastBest.length && gLastBestPos.length && [gLastBestPos isEqualToString:gLastPosCmd]) {
        XQLog(@"[AUTO] 命中缓存着法 %@，直接落子", gLastBest);
        XQPerformMove(gLastBest);
        return;
    }
    XQLog(@"[AUTO] 轮到我方（第 %d 半步）· 开始分析", ply + 1);
    gAutoMovePending = YES;
    XQAnalyze(gLastFEN, gDepth);
}

static void XQAutoTick(void) {
    static int pending = 0;
    if (!gAutoPlay) return;
    if (pending) return;
    pending = 1;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        pending = 0;
        XQAutoEval();
    });
}

// 看门狗：自动模式下每 3s 检查一次，卡住就自己拉回来
static void XQWatchdogTick(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @autoreleasepool {
            if (gAutoPlay && !gAnalyzing && gEngineSeen &&
                !CGRectIsEmpty(gBoardRect) && gLastPosCmd.length && XQIsMyTurn()) {
                NSTimeInterval idle = [[NSDate date] timeIntervalSince1970] - gMoveSentAt;
                BOOL settled = gMoveSentPos.length && [gMoveSentPos isEqualToString:gLastPosCmd];
                BOOL stuck = (!settled && idle > 5.0) || (settled && idle > 9.0 && gMoveStall == 0);
                if (stuck) {
                    XQLog(@"[AUTO] 看门狗 %.0fs 无着法，重新拉一轮", idle);
                    gMoveSentPos = nil;
                    gMoveStall = 0;
                    XQAutoTick();
                }
            }
        }
        XQWatchdogTick();
    });
}

static void XQAnalyze(NSString *fen, int depth) {
    if (gAnalyzing) {
        XQLog(@"[AI] 上一轮还没结束");
        if (gAutoPlay) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ XQAutoTick(); });
        }
        return;
    }
    if (!gEngineSeen) {
        XQLog(@"[AI] 游戏引擎还没启动：先进入一局，等出现 [FEN] 再点分析");
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gWinValue) gWinValue.text = @"未就绪";
            if (gBestValue) gBestValue.text = @"先进对局";
        });
        return;
    }

    if (gEngineBusy && gLastGoTime) {
        NSTimeInterval idle = [[NSDate date] timeIntervalSinceDate:gLastGoTime];
        if (idle < 1.0 && gAnalyzeRetry < 2) {
            gAnalyzeRetry++;
            XQLog(@"[AI] 引擎占用 %.2fs，稍等再发", idle);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ XQAnalyze(fen, depth); });
            return;
        }
        gEngineBusy = NO;
    }
    gAnalyzeRetry = 0;

    if (!fen.length) fen = XQStartFEN();
    int gen = ++gAnalyzeGen;
    gAnalyzePos = [gLastPosCmd copy];
    gAnalyzing = YES;
    gEngineSolo = YES;
    XQMark(@"1/5 准备分析");
    double budget = MIN(25.0, MAX(4.5, (double)depth * 0.9 + 1.8));
    double cap = MIN(budget - 0.4, 0.7 + (double)depth * 0.26);
    int movetimeMs = (int)(MAX(0.5, cap) * 1000.0);
    NSString *goCmd = [NSString stringWithFormat:@"go depth %d movetime %d", depth, movetimeMs];

    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            if (gWinValue) gWinValue.text = @"…";
            if (gBestValue) gBestValue.text = @"thinking";
            Class cls = NSClassFromString(@"IosPikafish");
            if (!cls) {
                XQLog(@"[AI] IosPikafish 不存在");
                gAnalyzing = NO;
                return;
            }
            typedef void (*XQS2)(id, SEL, int, NSString *);
            [NSThread currentThread].threadDictionary[@"xqai"] = @YES;
            // 先把队列里游戏的残留块清空，保证下面读到的是我们自己的输出
            typedef NSString *(*XQS0d)(id, SEL);
            int drained = 0;
            for (int i = 0; i < 300; i++) {
                NSString *stale = ((XQS0d)objc_msgSend)(cls, NSSelectorFromString(@"getReply"));
                if (!stale.length) break;
                drained++;
            }
            if (drained) XQLog(@"[AI] 清掉残留输出 %d 块", drained);
            if (!gEngineSetup) {
                gEngineSetup = YES;
                ((XQS2)objc_msgSend)(cls, NSSelectorFromString(@"engineRun::"), 0, @"stop");
                ((XQS2)objc_msgSend)(cls, NSSelectorFromString(@"engineRun::"), 0, @"setoption name Threads value 2");
                ((XQS2)objc_msgSend)(cls, NSSelectorFromString(@"engineRun::"), 0, @"setoption name Hash value 256");
                ((XQS2)objc_msgSend)(cls, NSSelectorFromString(@"engineRun::"), 0, @"setoption name Ponder value false");
                ((XQS2)objc_msgSend)(cls, NSSelectorFromString(@"engineRun::"), 0, @"isready");
                XQLog(@"[ENG] 参数下发 Threads=2 · Hash=256 · Ponder=false");
                for (int w = 0; w < 60; w++) {
                    NSString *rd = ((XQS0d)objc_msgSend)(cls, NSSelectorFromString(@"getReply"));
                    if (!rd.length) { [NSThread sleepForTimeInterval:0.01]; continue; }
                    if ([rd containsString:@"readyok"]) break;
                }
            }
            XQMark(@"2/5 engineRun position");
            NSString *posCmd = gLastPosCmd.length
                ? gLastPosCmd
                : [NSString stringWithFormat:@"position fen %@", fen];
            XQLog(@"[AI] 发送 position（%lu 字符）", (unsigned long)posCmd.length);
            ((XQS2)objc_msgSend)(cls, NSSelectorFromString(@"engineRun::"), 0, posCmd);
            XQMark(@"3/5 engineRun go depth");
            ((XQS2)objc_msgSend)(cls, NSSelectorFromString(@"engineRun::"), 0,
                                 goCmd);
            [NSThread currentThread].threadDictionary[@"xqai"] = @NO;
            XQMark(@"4/5 等待引擎输出");

            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                @autoreleasepool {
                    [NSThread currentThread].threadDictionary[@"xqai"] = @YES;
                    Class c2 = NSClassFromString(@"IosPikafish");
                    typedef NSString *(*XQS0)(id, SEL);
                    NSDate *t0 = [NSDate date];
                    int cp = 0, mate = 0, lastDepth = 0;
                    NSString *best = nil;
                    int drain = 0;
                    int dbgBlocks = 0;
                    int shownDepth = 0;
                    for (int i = 0; i < 9000; i++) {
                        if ([t0 timeIntervalSinceNow] < -budget) break;
                        NSString *block = ((XQS0)objc_msgSend)(c2, NSSelectorFromString(@"getReply"));
                        if (!block.length) {
                            [NSThread sleepForTimeInterval:0.004];
                            continue;
                        }
                        if (dbgBlocks < 3) {
                            NSString *p = block.length > 90 ? [block substringToIndex:90] : block;
                            XQLog(@"[AI] 收到块 %lu 字符: %@", (unsigned long)block.length, p);
                            dbgBlocks++;
                        }
                        for (NSString *raw in [block componentsSeparatedByString:@"\n"]) {
                            NSString *line = XQStripPrefix(raw);
                            if (!line.length) continue;
                            if ([line hasPrefix:@"info"]) {
                                NSArray<NSString *> *t = [line componentsSeparatedByString:@" "];
                                for (NSUInteger k = 0; k + 1 < t.count; k++) {
                                    if ([t[k] isEqualToString:@"depth"]) {
                                        lastDepth = [t[k + 1] intValue];
                                    } else if ([t[k] isEqualToString:@"score"] && k + 2 < t.count) {
                                        if ([t[k + 1] isEqualToString:@"cp"]) {
                                            cp = [t[k + 2] intValue];
                                            mate = 0;
                                        } else if ([t[k + 1] isEqualToString:@"mate"]) {
                                            mate = [t[k + 2] intValue];
                                        }
                                    }
                                }
                            } else if ([line hasPrefix:@"bestmove"]) {
                                NSArray<NSString *> *t = [line componentsSeparatedByString:@" "];
                                if (t.count > 1) best = t[1];
                            }
                        }
                        if (lastDepth > shownDepth) {
                            shownDepth = lastDepth;
                            int d = lastDepth;
                            dispatch_async(dispatch_get_main_queue(), ^{
                                if (gDepthValue) gDepthValue.text = [NSString stringWithFormat:@"%d", d];
                            });
                        }
                        if (best.length) {
                            if (++drain > 8) break;
                        }
                    }
                    [NSThread currentThread].threadDictionary[@"xqai"] = @NO;
                    if (gen == gAnalyzeGen) {
                        gAnalyzing = NO;
                        gEngineSolo = NO;
                    }
                    XQMark(@"5/5 输出结束");
                    XQLog(@"[AI] 本轮耗时 %.2fs", -[t0 timeIntervalSinceNow]);
                    if (best.length) {
                        XQPresentResult(fen, lastDepth > 0 ? lastDepth : depth, cp, mate, best);
                    } else {
                        XQLog(@"[AI] %.0fs 内没有 bestmove（引擎无输出）", budget);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if (gBestValue) gBestValue.text = @"无输出";
                        });
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{ XQAutoTick(); });
                    }
                }
            });
        }
    });
}

// ---------------------------------------------------------------- 局面推演 / 云库 / 讲棋

// 把 "position fen <开局> moves m1 m2 ..." 拆成棋盘数组
static BOOL XQBoardFromPos(NSString *pos, char b[10][9], BOOL *redTurn, int *moved) {
    if (![pos isKindOfClass:NSString.class] || !pos.length) return NO;
    NSRange r = [pos rangeOfString:@"position fen "];
    if (r.location == NSNotFound) {
        r = [pos rangeOfString:@"fen "];
        if (r.location == NSNotFound) return NO;
    }
    NSString *rest = [pos substringFromIndex:NSMaxRange(r)];
    NSRange mv = [rest rangeOfString:@" moves "];
    NSString *fen = (mv.location == NSNotFound) ? rest : [rest substringToIndex:mv.location];
    NSString *moves = (mv.location == NSNotFound) ? @"" : [rest substringFromIndex:NSMaxRange(mv)];

    NSArray<NSString *> *parts = [fen componentsSeparatedByString:@" "];
    if (parts.count < 2) return NO;
    NSArray<NSString *> *rows = [parts[0] componentsSeparatedByString:@"/"];
    if (rows.count != 10) return NO;

    memset(b, 0, 90);
    for (int i = 0; i < 10; i++) {
        int c = 0;
        for (NSUInteger k = 0; k < rows[i].length && c < 9; k++) {
            unichar ch = [rows[i] characterAtIndex:k];
            if (ch >= '1' && ch <= '9') {
                c += (int)(ch - '0');
            } else {
                b[i][c++] = (char)ch;
            }
        }
    }

    BOOL red = [parts[1] isEqualToString:@"w"];
    int n = 0;
    for (NSString *m in [moves componentsSeparatedByString:@" "]) {
        if (m.length < 4) continue;
        int c1 = [m characterAtIndex:0] - 'a';
        int r1 = [m characterAtIndex:1] - '0';
        int c2 = [m characterAtIndex:2] - 'a';
        int r2 = [m characterAtIndex:3] - '0';
        if (c1 < 0 || c1 > 8 || c2 < 0 || c2 > 8) continue;
        if (r1 < 0 || r1 > 9 || r2 < 0 || r2 > 9) continue;
        int y1 = 9 - r1, y2 = 9 - r2;
        if (!b[y1][c1]) continue;
        b[y2][c2] = b[y1][c1];
        b[y1][c1] = 0;
        red = !red;
        n++;
    }
    if (redTurn) *redTurn = red;
    if (moved) *moved = n;
    return YES;
}

static NSString *XQFENFromBoard(char b[10][9], BOOL redTurn, int moved) {
    NSMutableString *out = [NSMutableString string];
    for (int i = 0; i < 10; i++) {
        int empty = 0;
        for (int c = 0; c < 9; c++) {
            if (b[i][c]) {
                if (empty) { [out appendFormat:@"%d", empty]; empty = 0; }
                [out appendFormat:@"%c", b[i][c]];
            } else {
                empty++;
            }
        }
        if (empty) [out appendFormat:@"%d", empty];
        if (i != 9) [out appendString:@"/"];
    }
    return [NSString stringWithFormat:@"%@ %@ - - 0 %d", out, redTurn ? @"w" : @"b", moved + 1];
}

// 把 "position fen <开局> moves m1 m2 ..." 推演成当前局面的真实 FEN。
static NSString *XQPosToFEN(NSString *pos) {
    char b[10][9];
    BOOL red = YES;
    int moved = 0;
    if (!XQBoardFromPos(pos, b, &red, &moved)) return nil;
    return XQFENFromBoard(b, red, moved);
}

// ---------------------------------------------------------------- 着法合法性（伪合法，够挡错误着法）

static BOOL XQIsRedPiece(char c) { return c >= 'A' && c <= 'Z'; }
static BOOL XQSameSide(char a, char c) {
    return (XQIsRedPiece(a) && XQIsRedPiece(c)) || (!XQIsRedPiece(a) && !XQIsRedPiece(c));
}

// 同线两格之间夹着的棋子数；不同线返回 -1
static int XQBetween(char b[10][9], int x1, int y1, int x2, int y2) {
    int n = 0;
    if (x1 == x2) {
        int lo = MIN(y1, y2) + 1, hi = MAX(y1, y2);
        for (int y = lo; y < hi; y++) if (b[y][x1]) n++;
        return n;
    }
    if (y1 == y2) {
        int lo = MIN(x1, x2) + 1, hi = MAX(x1, x2);
        for (int x = lo; x < hi; x++) if (b[y1][x]) n++;
        return n;
    }
    return -1;
}

static BOOL XQLegalPseudo(char b[10][9], NSString *uci, NSString **why) {
    if (uci.length < 4) return NO;
    int x1 = [uci characterAtIndex:0] - 'a', r1 = [uci characterAtIndex:1] - '0';
    int x2 = [uci characterAtIndex:2] - 'a', r2 = [uci characterAtIndex:3] - '0';
    if (x1 < 0 || x1 > 8 || x2 < 0 || x2 > 8 || r1 < 0 || r1 > 9 || r2 < 0 || r2 > 9) {
        if (why) *why = @"坐标越界";
        return NO;
    }
    int y1 = 9 - r1, y2 = 9 - r2;
    char p = b[y1][x1], q = b[y2][x2];
    if (!p) { if (why) *why = @"起点没棋子"; return NO; }
    if (q && XQSameSide(p, q)) { if (why) *why = @"目标是自己人"; return NO; }
    if (x1 == x2 && y1 == y2) { if (why) *why = @"原地不动"; return NO; }

    BOOL red = XQIsRedPiece(p);
    char t = (char)p;
    if (t >= 'A' && t <= 'Z') t = (char)(t + 32);
    int dx = abs(x2 - x1), dy = abs(y2 - y1);

    switch (t) {
        case 'r':
            if (x1 != x2 && y1 != y2) { if (why) *why = @"车不能走斜线"; return NO; }
            if (XQBetween(b, x1, y1, x2, y2) != 0) { if (why) *why = @"车被挡住"; return NO; }
            return YES;
        case 'c': {
            if (x1 != x2 && y1 != y2) { if (why) *why = @"炮不能走斜线"; return NO; }
            int n = XQBetween(b, x1, y1, x2, y2);
            if (q) { if (n != 1) { if (why) *why = @"炮吃子要一个炮架"; return NO; } }
            else { if (n != 0) { if (why) *why = @"炮平移不能隔子"; return NO; } }
            return YES;
        }
        case 'n':
            if (!((dx == 1 && dy == 2) || (dx == 2 && dy == 1))) {
                if (why) *why = @"马走法不对";
                return NO;
            }
            if (dy == 2) {
                if (b[y1 + (y2 > y1 ? 1 : -1)][x1]) { if (why) *why = @"马腿被别"; return NO; }
            } else {
                if (b[y1][x1 + (x2 > x1 ? 1 : -1)]) { if (why) *why = @"马腿被别"; return NO; }
            }
            return YES;
        case 'b': {
            if (dx != 2 || dy != 2) { if (why) *why = @"象走法不对"; return NO; }
            int ex = x1 + (x2 > x1 ? 1 : -1), ey = y1 + (y2 > y1 ? 1 : -1);
            if (b[ey][ex]) { if (why) *why = @"塞象眼"; return NO; }
            if (red && y2 < 5) { if (why) *why = @"相过河"; return NO; }
            if (!red && y2 > 4) { if (why) *why = @"象过河"; return NO; }
            return YES;
        }
        case 'a':
            if (dx != 1 || dy != 1) { if (why) *why = @"士走法不对"; return NO; }
            if (x2 < 3 || x2 > 5) { if (why) *why = @"士出九宫"; return NO; }
            if (red && (y2 < 7 || y2 > 9)) { if (why) *why = @"士出九宫"; return NO; }
            if (!red && (y2 < 0 || y2 > 2)) { if (why) *why = @"士出九宫"; return NO; }
            return YES;
        case 'k':
            if (dx + dy != 1) { if (why) *why = @"将走法不对"; return NO; }
            if (x2 < 3 || x2 > 5) { if (why) *why = @"将出九宫"; return NO; }
            if (red && (y2 < 7 || y2 > 9)) { if (why) *why = @"将出九宫"; return NO; }
            if (!red && (y2 < 0 || y2 > 2)) { if (why) *why = @"将出九宫"; return NO; }
            return YES;
        case 'p': {
            int fy = red ? -1 : 1;
            if (x1 == x2 && (y2 - y1) == fy) return YES;
            BOOL crossed = red ? (y1 <= 4) : (y1 >= 5);
            if (crossed && y1 == y2 && dx == 1) return YES;
            if (why) *why = @"兵走法不对";
            return NO;
        }
        default:
            if (why) *why = @"未知棋子";
            return NO;
    }
}

static NSString *XQURLEncodeFEN(NSString *fen) {
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = 0; i < fen.length; i++) {
        unichar c = [fen characterAtIndex:i];
        if (c == '/') [s appendString:@"%2F"];
        else if (c == ' ') [s appendString:@"%20"];
        else [s appendFormat:@"%C", c];
    }
    return s;
}

static void XQSetComment(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gCommentLabel) return;
        gCommentLabel.text = text.length ? text : @"--";
    });
}

static void XQCloudQuery(NSString *pos, NSString *best, int cp) {
    NSString *fen = XQPosToFEN(pos);
    if (!fen.length) return;
    if (gLastCloudPos && [gLastCloudPos isEqualToString:pos]) return;
    gLastCloudPos = [pos copy];

    if (!gCloudCache) gCloudCache = [NSMutableDictionary dictionary];
    NSString *hit = nil;
    @synchronized (gCloudCache) { hit = gCloudCache[fen]; }
    if (hit.length) {
        XQLog(@"[云库] 缓存 %@", hit);
        return;
    }

    NSString *urlStr = [NSString stringWithFormat:
        @"http://www.chessdb.cn/chessdb.php?action=queryall&board=%@", XQURLEncodeFEN(fen)];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 8.0;
    [req setValue:@"XQAI/9 iOS" forHTTPHeaderField:@"User-Agent"];

    [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (!data.length || err) {
                XQLog(@"[云库] 查询失败 %@", err.localizedDescription ?: @"空响应");
                return;
            }
            NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (!text.length) return;
            NSArray *rows = [text componentsSeparatedByString:@"|"];
            NSMutableArray *moves = [NSMutableArray array];
            for (NSString *row in rows) {
                NSMutableDictionary *d = [NSMutableDictionary dictionary];
                for (NSString *kv in [row componentsSeparatedByString:@","]) {
                    NSRange c = [kv rangeOfString:@":"];
                    if (c.location == NSNotFound) continue;
                    d[[kv substringToIndex:c.location]] = [kv substringFromIndex:c.location + 1];
                }
                if (d[@"move"]) [moves addObject:d];
            }
            if (!moves.count) {
                XQLog(@"[云库] 该局面无库着");
                return;
            }
            [moves sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                int ra = [a[@"rank"] intValue], rb = [b[@"rank"] intValue];
                int sa = [a[@"score"] intValue], sb = [b[@"score"] intValue];
                if (ra != rb) return ra > rb ? NSOrderedAscending : NSOrderedDescending;
                if (sa != sb) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
                return NSOrderedSame;
            }];
            NSMutableArray *top = [NSMutableArray array];
            for (int i = 0; i < 3 && i < (int)moves.count; i++) {
                NSDictionary *d = moves[i];
                [top addObject:[NSString stringWithFormat:@"%@(%@)", d[@"move"], d[@"score"]]];
            }
            NSDictionary *d0 = moves[0];
            NSString *line = [NSString stringWithFormat:@"%@ · 库胜率%@%% · 备选 %@",
                              d0[@"move"], d0[@"winrate"] ?: @"?", [top componentsJoinedByString:@" "]];
            @synchronized (gCloudCache) { gCloudCache[fen] = line; }
            XQLog(@"[云库] %@", line);
            if (best.length && ![best isEqualToString:d0[@"move"]]) {
                XQLog(@"[云库] 引擎 %@ 与云库首选不一致，云库 score=%@ 本地 cp=%d", best, d0[@"score"], cp);
            }
        }].resume;
}

static NSString *XQLLMKey(void) {
    return [[NSUserDefaults standardUserDefaults] stringForKey:@"xq_llm_key"];
}

static void XQLLMComment(NSString *pos, NSString *best, int cp, int mate) {
    NSString *key = XQLLMKey();
    if (!key.length) {
        static int warned = 0;
        if (warned++ == 0) XQLog(@"[讲棋] 未配置 API Key：长按「讲棋」按钮填写");
        return;
    }
    if (gLastLLMPos && [gLastLLMPos isEqualToString:pos]) return;
    gLastLLMPos = [pos copy];

    NSString *fen = XQPosToFEN(pos);
    if (!fen.length) return;
    if (!gLLMCache) gLLMCache = [NSMutableDictionary dictionary];
    NSString *hit = nil;
    @synchronized (gLLMCache) { hit = gLLMCache[fen]; }
    if (hit.length) {
        XQSetComment(hit);
        XQLog(@"[讲棋] 缓存：%@", hit);
        return;
    }

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *endpoint = [ud stringForKey:@"xq_llm_url"];
    if (!endpoint.length) endpoint = @"https://api.deepseek.com/chat/completions";
    NSString *model = [ud stringForKey:@"xq_llm_model"];
    if (!model.length) model = @"deepseek-chat";

    NSString *side = (gMySide == 0) ? @"红" : @"黑";
    NSString *user = [NSString stringWithFormat:
        @"中国象棋。当前局面 FEN：%@\n我方执%@。引擎最优着法 %@（%d 层，评分 %d%s）。\n"
         "请用三句话讲棋，每句 30 字内：1) 这步的意图；2) 对方最狠的反击点；3) 我方接下来两手的计划。"
         "只输出三句中文，不要坐标表、不要标题、不要 markdown。",
        fen, side, best ?: @"--", gLastAnalyzeDepth, cp,
        mate != 0 ? @"，有杀" : @""];

    NSDictionary *body = @{
        @"model": model,
        @"messages": @[
            @{ @"role": @"system", @"content": @"你是中国象棋职业教练，说话短、准、落地，不用客套话。" },
            @{ @"role": @"user", @"content": user },
        ],
        @"temperature": @0.35,
        @"max_tokens": @260,
    };
    NSError *je = nil;
    NSData *jb = [NSJSONSerialization dataWithJSONObject:body options:0 error:&je];
    if (!jb) { XQLog(@"[讲棋] 请求构造失败 %@", je.localizedDescription); return; }

    NSURL *url = [NSURL URLWithString:endpoint];
    if (!url) { XQLog(@"[讲棋] endpoint 非法"); return; }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 25.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:[NSString stringWithFormat:@"Bearer %@", key] forHTTPHeaderField:@"Authorization"];
    req.HTTPBody = jb;

    [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (err || !data.length) {
                XQLog(@"[讲棋] 请求失败 %@", err.localizedDescription ?: @"空响应");
                return;
            }
            NSError *pe = nil;
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&pe];
            if (![obj isKindOfClass:NSDictionary.class]) {
                XQLog(@"[讲棋] 返回非 JSON");
                return;
            }
            NSString *content = nil;
            id choices = obj[@"choices"];
            if ([choices isKindOfClass:NSArray.class] && [choices count]) {
                id msg = choices[0][@"message"];
                if ([msg isKindOfClass:NSDictionary.class]) content = msg[@"content"];
            }
            if (!content.length) {
                XQLog(@"[讲棋] 无内容 %@", obj[@"error"] ?: @"");
                return;
            }
            content = [content stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            content = [content stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
            if (content.length > 200) content = [content substringToIndex:200];
            @synchronized (gLLMCache) { gLLMCache[fen] = content; }
            XQSetComment(content);
            XQLog(@"[讲棋] %@", content);
        }].resume;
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
    if (!XQIsAICall()) {
        XQLog(@"HOOK +startEngine:(%c) %@", gTStartEngine, XQDescribe(gTStartEngine, a1));
        gEngineSeen = YES;
        gEngineSetup = NO;
    }
    return ((uint64_t (*)(id, SEL, uint64_t))gOrigStartEngine)(self, _cmd, a1);
}

static uint64_t XQHookEngineRun(id self, SEL _cmd, uint64_t a1, uint64_t a2) {
    if (!XQIsAICall() && gEngineSolo && a2) {
        NSString *c = (__bridge NSString *)(void *)a2;
        if ([c isKindOfClass:NSString.class] && [c hasPrefix:@"go "]) {
            static int held = 0;
            if (held++ < 3) XQLog(@"[SOLO] 暂扣游戏 go（%lu 字）", (unsigned long)c.length);
            return 0;
        }
    }
    if (!XQIsAICall()) {
        gEngineSeen = YES;
        XQLog(@"HOOK +engineRun:(%c) %@  |  (%c) %@",
              gTEngineRun1, XQDescribe(gTEngineRun1, a1),
              gTEngineRun2, XQDescribe(gTEngineRun2, a2));
        if (gTEngineRun2 == '@') {
            NSString *cmd = (__bridge NSString *)(void *)a2;
            if ([cmd isKindOfClass:NSString.class] && [cmd hasPrefix:@"position "]) {
                BOOL changed = ![cmd isEqualToString:gLastPosCmd];
                gLastPosCmd = [cmd copy];
                XQLog(@"[POS] 已缓存完整局面命令（%lu 字符）", (unsigned long)cmd.length);
                if (changed) {
                    dispatch_async(dispatch_get_main_queue(), ^{ XQAutoCalibrate(); });
                    if (gAutoPlay) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.60 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{ XQAutoTick(); });
                    }
                }
            }
            if ([cmd isKindOfClass:NSString.class] && [cmd hasPrefix:@"go "]) {
                gEngineBusy = YES;
                gLastGoTime = [NSDate date];
            }
            NSString *fen = XQExtractFEN(cmd);
            if (fen.length) XQUpdateFEN(fen);
        }
    }
    return ((uint64_t (*)(id, SEL, uint64_t, uint64_t))gOrigEngineRun)(self, _cmd, a1, a2);
}

static uint64_t XQHookRestart(id self, SEL _cmd, uint64_t a1) {
    if (!XQIsAICall()) {
        gEngineSetup = NO;
        XQLog(@"HOOK +restartEngine:(%c) %@", gTRestart, XQDescribe(gTRestart, a1));
    }
    return ((uint64_t (*)(id, SEL, uint64_t))gOrigRestart)(self, _cmd, a1);
}

static uint64_t XQHookGetReply(id self, SEL _cmd) {
    if (!XQIsAICall() && gEngineSolo) {
        return (uint64_t)(__bridge_retained void *)[NSString string];
    }
    uint64_t r = ((uint64_t (*)(id, SEL))gOrigGetReply)(self, _cmd);
    if (!XQIsAICall()) {
        if (gRGetReply == '@') {
            NSString *text = (__bridge NSString *)(void *)r;
            if (![text isKindOfClass:NSString.class] || text.length == 0) return r;
            NSString *p = text.length > 160 ? [text substringToIndex:160] : text;
            XQLog(@"HOOK +getReply => %lu 字符 · %@", (unsigned long)text.length,
                  [p stringByReplacingOccurrencesOfString:@"\n" withString:@" ⏎ "]);
            // 不管是不是我们的分析回合，只要见到 bestmove 就解除忙标记
            if (XQFindBest(text).length) {
                gEngineBusy = NO;
                gLastGoTime = nil;
            }
            if (!gAnalyzing) XQBindBestMove(text);
        }
    }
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
    if (++gJSCtxSeen <= 1) {
        XQLog(@"JSC context 创建 #%d group=%p", gJSCtxSeen, (void *)group);
        XQProbeJSCtx(ctx, "inGroup");
    }
    return ctx;
}

static JSGlobalContextRef XQInterposeCreate(JSClassRef cls) {
    XQResolveJSC();
    if (!gOrigCreate) return NULL;
    JSGlobalContextRef ctx = gOrigCreate(cls);
    if (++gJSCtxSeen <= 1) {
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
        XQLoadBoardRect();
        NSUserDefaults *ud0 = [NSUserDefaults standardUserDefaults];
        gAutoPlay = ([ud0 objectForKey:@"xq_autoplay"] == nil) ? YES
                                                               : [ud0 boolForKey:@"xq_autoplay"];
        XQBuildUI();
        XQWatchdogTick();
        XQLog(@"XQAI v14 启动 · HID 注入 + Threads2 / Hash256 / 连续落子");
        XQLog(@"bundle=%@", NSBundle.mainBundle.bundleIdentifier);
        NSString *last = [[NSUserDefaults standardUserDefaults] stringForKey:@"xq_last_step"];
        if (last.length) {
            XQLog(@"[上次运行停在] %@", last);
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"xq_last_step"];
            [[NSUserDefaults standardUserDefaults] synchronize];
        }
        XQLog(@"如引擎已初始化，下面会逐条打印 IosPikafish 的签名与真实调用");
        XQInstallPikafishHooks();
    });
}
