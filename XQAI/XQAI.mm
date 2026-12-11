// 注入到 QQChess-mobile 的侦察 dylib
// 目标：dump IosPikafish 的方法列表、JS 全局对象，为后续 AI 功能定位接口
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <JavaScriptCore/JavaScriptCore.h>

static UIWindow *gPanel;
static UITextView *gLogView;
static NSMutableArray<NSString *> *gLines;

static void XQLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[XQAI] %@", text);

    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gLines) gLines = [NSMutableArray array];
        [gLines addObject:text];
        if (gLogView) {
            gLogView.text = [gLines componentsJoinedByString:@"\n"];
            if (gLogView.text.length > 0) {
                NSRange end = NSMakeRange(gLogView.text.length - 1, 1);
                [gLogView scrollRangeToVisible:end];
            }
        }
    });
}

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

static void XQShowPanel(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gPanel) return;
        UIWindowScene *scene = XQActiveScene();
        if (!scene) { XQLog(@"没有可用 windowScene"); return; }

        UIWindow *win = [[UIWindow alloc] initWithWindowScene:scene];
        win.frame = scene.coordinateSpace.bounds;
        win.windowLevel = UIWindowLevelAlert + 500;
        win.backgroundColor = UIColor.clearColor;

        UIViewController *vc = [UIViewController new];
        vc.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.82];
        vc.view.frame = win.bounds;

        UITextView *tv = [[UITextView alloc] initWithFrame:CGRectInset(vc.view.bounds, 8, 40)];
        tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        tv.backgroundColor = UIColor.clearColor;
        tv.textColor = UIColor.greenColor;
        tv.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightRegular];
        tv.editable = NO;
        tv.text = gLines ? [gLines componentsJoinedByString:@"\n"] : @"";
        [vc.view addSubview:tv];

        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        close.frame = CGRectMake(vc.view.bounds.size.width - 70, 8, 60, 30);
        close.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
        [close setTitle:@"隐藏" forState:UIControlStateNormal];
        [close addTarget:vc action:@selector(dismissViewControllerAnimated:completion:) forControlEvents:UIControlEventTouchUpInside];
        [vc.view addSubview:close];

        win.rootViewController = vc;
        win.hidden = NO;
        gPanel = win;
        gLogView = tv;
    });
}

static void XQDumpClassMethods(NSString *className) {
    Class cls = NSClassFromString(className);
    if (!cls) {
        XQLog(@"类不存在: %@", className);
        return;
    }

    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    XQLog(@"=== %@ 方法数 %u ===", className, count);
    for (unsigned int i = 0; i < count; i++) {
        XQLog(@"  - %@", NSStringFromSelector(method_getName(methods[i])));
    }
    free(methods);

    Class meta = object_getClass(cls);
    unsigned int cm = 0;
    Method *classMethods = class_copyMethodList(meta, &cm);
    XQLog(@"=== %@ 类方法数 %u ===", className, cm);
    for (unsigned int i = 0; i < cm; i++) {
        XQLog(@"  + %@", NSStringFromSelector(method_getName(classMethods[i])));
    }
    free(classMethods);
}

static void XQDumpGlobalKeys(JSContext *ctx, NSString *label) {
    @try {
        JSValue *value = [ctx evaluateScript:
            @"(function(){try{"
             "var out=[];"
             "var g=(typeof window!=='undefined')?window:globalThis;"
             "for(var k in g){out.push(k)}"
             "return out.slice(0,250).join('|');"
             "}catch(e){return 'ERR:'+e}})()"];
        NSString *text = value.isString ? value.toString : [value description];
        XQLog(@"[%@] 全局键: %@", label, text ?: @"nil");
    } @catch (NSException *e) {
        XQLog(@"[%@] 全局键异常: %@", label, e.reason);
    }
}

static void XQDumpJSB(JSContext *ctx) {
    NSArray<NSString *> *probes = @[
        @"typeof jsb",
        @"typeof jsb!=='undefined'?Object.keys(jsb).slice(0,200).join('|'):'no jsb'",
        @"typeof cc!=='undefined'?Object.keys(cc).slice(0,200).join('|'):'no cc'",
        @"typeof jsb!=='undefined'&&jsb.pikafish?Object.keys(jsb.pikafish).join('|'):'no jsb.pikafish'",
        @"typeof window.XQPika!=='undefined'?'XQPika':'no window.XQPika'"
    ];
    for (NSString *script in probes) {
        @try {
            JSValue *v = [ctx evaluateScript:script];
            XQLog(@"JS> %@ => %@", script, v.isString ? v.toString : [v description]);
        } @catch (NSException *e) {
            XQLog(@"JS> %@ 异常 %@", script, e.reason);
        }
    }
}

static IMP gOrigInitWithVM;
static IMP gOrigContextWithRef;

static id XQInitWithVM(id self, SEL _cmd, id vm) {
    id ctx = ((id (*)(id, SEL, id))gOrigInitWithVM)(self, _cmd, vm);
    if ([ctx isKindOfClass:JSContext.class]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            XQDumpGlobalKeys(ctx, @"JSContext");
            XQDumpJSB(ctx);
        });
    }
    return ctx;
}

static JSContext *XQContextWithRef(id self, SEL _cmd, JSGlobalContextRef ref) {
    JSContext *ctx = ((JSContext *(*)(id, SEL, JSGlobalContextRef))gOrigContextWithRef)(self, _cmd, ref);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        XQDumpGlobalKeys(ctx, @"JSContext(ref)");
        XQDumpJSB(ctx);
    });
    return ctx;
}

static void XQHookJS(void) {
    Class cls = NSClassFromString(@"JSContext");
    if (!cls) { XQLog(@"没有 JSContext"); return; }

    Method m1 = class_getInstanceMethod(cls, @selector(initWithVirtualMachine:));
    if (m1) gOrigInitWithVM = method_setImplementation(m1, (IMP)XQInitWithVM);

    Method m2 = class_getClassMethod(cls, @selector(contextWithJSGlobalContextRef:));
    if (m2) gOrigContextWithRef = method_setImplementation(m2, (IMP)XQContextWithRef);

    XQLog(@"JSContext hook 安装完成");
}

__attribute__((constructor))
static void XQEntry(void) {
    NSLog(@"[XQAI] dylib loaded pid=%d", getpid());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        XQShowPanel();
        XQLog(@"XQAI 侦察版启动");
        XQLog(@"bundle=%@", NSBundle.mainBundle.bundleIdentifier);
        XQDumpClassMethods(@"IosPikafish");
        XQHookJS();
    });
}
