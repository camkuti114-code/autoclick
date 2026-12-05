#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach/mach_time.h>

// ============================================================================
// MARK: - Global State
// ============================================================================
static BOOL gIsRunning = NO;
static float gInterval = 1.0f;
static NSTimer *gTimer = nil;
static CGPoint gClickPoint = {0, 0};
static BOOL gHasPoint = NO;

static UIWindow *gOverlayWindow = nil;
static UIView *gDotView = nil;       // dấu tròn (điểm click)
static UIView *gFloatingBtn = nil;   // nút mở menu
static UIView *gMenuView = nil;      // menu
static UILabel *gTimeLabel = nil;
static UISlider *gSlider = nil;
static UIButton *gToggleBtn = nil;

// ============================================================
// MARK: - Forward Declarations
// ============================================================
@interface AutoClickUI : NSObject
+ (void)handleDotPan:(UIPanGestureRecognizer *)g;
+ (void)handleDotTap:(UITapGestureRecognizer *)g;
+ (void)handleBtnPan:(UIPanGestureRecognizer *)g;
+ (void)handleBtnTap:(UITapGestureRecognizer *)g;
+ (void)toggleMenu;
+ (void)sliderChanged:(UISlider *)s;
+ (void)toggleClicking;
+ (void)updateToggleBtnTitle;
@end

// ============================================================
// MARK: - Overlay Window (Bỏ qua dot khi đang chạy auto-click)
// ============================================================
@interface AutoClickOverlayWindow : UIWindow
@end

@implementation AutoClickOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (gIsRunning && gDotView) {
        CGPoint dotPt = [self convertPoint:point toView:gDotView];
        if ([gDotView pointInside:dotPt withEvent:event]) {
            // Cho touch đi xuyên qua dot tới app bên dưới khi đang auto-click
            return nil;
        }
    }
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self.rootViewController.view) ? nil : hit;
}
@end

// ============================================================
// MARK: - Helper: Tìm key window (bỏ qua overlay window)
// ============================================================
static UIWindow *GetTargetKeyWindow(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w != gOverlayWindow && !w.isHidden && w.isKeyWindow) {
                        return w;
                    }
                }
                for (UIWindow *w in ws.windows) {
                    if (w != gOverlayWindow && !w.isHidden) {
                        return w;
                    }
                }
            }
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    UIWindow *kw = [UIApplication sharedApplication].keyWindow;
    if (kw && kw != gOverlayWindow) return kw;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w != gOverlayWindow && !w.isHidden) return w;
    }
#pragma clang diagnostic pop
    return nil;
}

// ============================================================
// MARK: - Simulate Touch via IOHIDEvent (Best-effort)
// ============================================================
typedef void *(*IOHIDCreateDigitizerFunc)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
                                           double, double, double, double, double,
                                           uint32_t, uint32_t, uint32_t);
typedef void *(*IOHIDCreateFingerFunc)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
                                       double, double, double, double, double);
typedef void (*IOHIDSetIntFunc)(void *, uint32_t, int64_t);
typedef void (*IOHIDAppendFunc)(void *, void *);
typedef void *(*IOHIDCreateClientFunc)(CFAllocatorRef);
typedef void (*IOHIDDispatchFunc)(void *, void *);

static IOHIDCreateDigitizerFunc gCreateDigitizer = NULL;
static IOHIDCreateFingerFunc gCreateFinger = NULL;
static IOHIDSetIntFunc gSetInt = NULL;
static IOHIDAppendFunc gAppendEvent = NULL;
static void *gHIDClient = NULL;
static IOHIDDispatchFunc gDispatchEvent = NULL;

static void InitIOHIDIfNeeded(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (!handle) return;

        gCreateDigitizer = (IOHIDCreateDigitizerFunc)dlsym(handle, "IOHIDEventCreateDigitizer");
        gCreateFinger    = (IOHIDCreateFingerFunc)dlsym(handle, "IOHIDEventCreateDigitizerFinger");
        gSetInt          = (IOHIDSetIntFunc)dlsym(handle, "IOHIDEventSetIntegerValue");
        gAppendEvent     = (IOHIDAppendFunc)dlsym(handle, "IOHIDEventAppendEvent");

        IOHIDCreateClientFunc createClient = (IOHIDCreateClientFunc)dlsym(handle, "IOHIDEventSystemClientCreate");
        gDispatchEvent = (IOHIDDispatchFunc)dlsym(handle, "IOHIDEventSystemClientDispatchEvent");

        if (createClient) {
            gHIDClient = createClient(kCFAllocatorDefault);
        }
    });
}

static BOOL TrySimulateIOHIDTap(CGPoint point) {
    InitIOHIDIfNeeded();
    if (!gCreateDigitizer || !gCreateFinger || !gSetInt || !gAppendEvent || !gHIDClient || !gDispatchEvent) {
        return NO;
    }

    uint64_t ts = mach_absolute_time();
    void *digitizer = gCreateDigitizer(kCFAllocatorDefault, ts, 3, 0, 0,
                                       point.x, point.y, 0, 0, 0, 0, 0, 0);
    if (!digitizer) return NO;

    void *finger = gCreateFinger(kCFAllocatorDefault, ts, 1, 1, 0,
                                 point.x, point.y, 0, 0, 0);
    if (!finger) {
        CFRelease(digitizer);
        return NO;
    }

    gAppendEvent(digitizer, finger);

    // Touch down
    gSetInt(finger, 3 /* kIOHIDDigitizerEventTouch */, 1);
    gSetInt(finger, 4 /* kIOHIDDigitizerEventIdentity */, 1);
    gDispatchEvent(gHIDClient, digitizer);

    // Touch up sau 25ms trên background queue để không block main thread
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.025 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        gSetInt(finger, 3, 0);
        gDispatchEvent(gHIDClient, digitizer);
        CFRelease(finger);
        CFRelease(digitizer);
    });

    return YES;
}

static void TapAtPoint(CGPoint point) {
    UIWindow *window = GetTargetKeyWindow();
    if (!window) return;

    BOOL sentIOHID = TrySimulateIOHIDTap(point);

    // Fallback cho các control UIKit chuẩn (UIButton, UISwitch, v.v.) nếu IOHID bị chặn
    if (!sentIOHID) {
        CGPoint ptInWindow = [window convertPoint:point fromView:nil];
        UIView *hit = [window hitTest:ptInWindow withEvent:nil];
        while (hit && ![hit isKindOfClass:[UIControl class]]) {
            hit = hit.superview;
        }
        if ([hit isKindOfClass:[UIControl class]]) {
            UIControl *ctrl = (UIControl *)hit;
            [ctrl sendActionsForControlEvents:UIControlEventTouchDown];
            [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside];
        }
    }
}

// ============================================================
// MARK: - Timer Control
// ============================================================
static void StopClicking(void) {
    gIsRunning = NO;
    if (gTimer) {
        [gTimer invalidate];
        gTimer = nil;
    }
    [AutoClickUI updateToggleBtnTitle];
}

static void StartClicking(void) {
    if (gIsRunning) return;
    if (!gHasPoint) {
        if (gDotView) {
            gClickPoint = gDotView.center;
            gHasPoint = YES;
        } else {
            return;
        }
    }

    gIsRunning = YES;
    [AutoClickUI updateToggleBtnTitle];

    dispatch_async(dispatch_get_main_queue(), ^{
        if (gTimer) {
            [gTimer invalidate];
            gTimer = nil;
        }
        gTimer = [NSTimer scheduledTimerWithTimeInterval:gInterval
                                                  repeats:YES
                                                    block:^(NSTimer * _Nonnull timer) {
            if (!gIsRunning) return;
            TapAtPoint(gClickPoint);
        }];
    });
}

// ============================================================
// MARK: - UI Setup
// ============================================================
static void CreateOverlayWindow(void) {
    if (gOverlayWindow) return;

    UIWindow *keyWindow = GetTargetKeyWindow();
    if (!keyWindow) return;

    CGRect bounds = [UIScreen mainScreen].bounds;
    gOverlayWindow = [[AutoClickOverlayWindow alloc] initWithFrame:bounds];
    if (@available(iOS 13.0, *)) {
        if (keyWindow.windowScene) {
            gOverlayWindow.windowScene = keyWindow.windowScene;
        }
    }
    gOverlayWindow.windowLevel = UIWindowLevelAlert + 100;
    gOverlayWindow.backgroundColor = [UIColor clearColor];

    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.frame = bounds;
    vc.view.backgroundColor = [UIColor clearColor];
    gOverlayWindow.rootViewController = vc;
    gOverlayWindow.hidden = NO;

    UIView *root = vc.view;

    // --- Dot (điểm click) ---
    CGFloat dotSize = 40.0;
    CGFloat initX = bounds.size.width * 0.5;
    CGFloat initY = bounds.size.height * 0.5;

    gDotView = [[UIView alloc] initWithFrame:CGRectMake(initX - dotSize * 0.5,
                                                      initY - dotSize * 0.5,
                                                      dotSize, dotSize)];
    gDotView.backgroundColor = [[UIColor cyanColor] colorWithAlphaComponent:0.35];
    gDotView.layer.cornerRadius = dotSize * 0.5;
    gDotView.layer.borderWidth = 2.0;
    gDotView.layer.borderColor = [UIColor cyanColor].CGColor;
    gDotView.userInteractionEnabled = YES;
    [root addSubview:gDotView];

    gClickPoint = gDotView.center;
    gHasPoint = YES;

    UIPanGestureRecognizer *panDot = [[UIPanGestureRecognizer alloc] initWithTarget:[AutoClickUI class]
                                                                             action:@selector(handleDotPan:)];
    [gDotView addGestureRecognizer:panDot];

    UITapGestureRecognizer *tapDot = [[UITapGestureRecognizer alloc] initWithTarget:[AutoClickUI class]
                                                                            action:@selector(handleDotTap:)];
    [gDotView addGestureRecognizer:tapDot];

    // --- Floating Button ---
    CGFloat btnSize = 50.0;
    gFloatingBtn = [[UIView alloc] initWithFrame:CGRectMake(bounds.size.width - btnSize - 12.0,
                                                          120.0,
                                                          btnSize, btnSize)];
    gFloatingBtn.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.88];
    gFloatingBtn.layer.cornerRadius = btnSize * 0.5;
    gFloatingBtn.userInteractionEnabled = YES;
    [root addSubview:gFloatingBtn];

    UILabel *btnLabel = [[UILabel alloc] initWithFrame:gFloatingBtn.bounds];
    btnLabel.text = @"AC";
    btnLabel.textColor = [UIColor whiteColor];
    btnLabel.font = [UIFont boldSystemFontOfSize:16.0];
    btnLabel.textAlignment = NSTextAlignmentCenter;
    [gFloatingBtn addSubview:btnLabel];

    UIPanGestureRecognizer *panBtn = [[UIPanGestureRecognizer alloc] initWithTarget:[AutoClickUI class]
                                                                             action:@selector(handleBtnPan:)];
    [gFloatingBtn addGestureRecognizer:panBtn];

    UITapGestureRecognizer *tapBtn = [[UITapGestureRecognizer alloc] initWithTarget:[AutoClickUI class]
                                                                            action:@selector(handleBtnTap:)];
    [gFloatingBtn addGestureRecognizer:tapBtn];
}

// ============================================================
// MARK: - AutoClickUI Implementation
// ============================================================
@implementation AutoClickUI

+ (void)handleDotPan:(UIPanGestureRecognizer *)g {
    if (!gDotView || !gDotView.superview) return;
    CGPoint p = [g translationInView:gDotView.superview];
    gDotView.center = CGPointMake(gDotView.center.x + p.x, gDotView.center.y + p.y);
    [g setTranslation:(CGPoint){0, 0} inView:gDotView.superview];
    gClickPoint = gDotView.center;
    gHasPoint = YES;
}

+ (void)handleDotTap:(UITapGestureRecognizer *)g {
    if (!gDotView) return;
    if (gIsRunning) {
        StopClicking();
    } else {
        gClickPoint = gDotView.center;
        gHasPoint = YES;
        StartClicking();
    }
}

+ (void)handleBtnPan:(UIPanGestureRecognizer *)g {
    if (!gFloatingBtn || !gFloatingBtn.superview) return;
    CGPoint p = [g translationInView:gFloatingBtn.superview];
    gFloatingBtn.center = CGPointMake(gFloatingBtn.center.x + p.x, gFloatingBtn.center.y + p.y);
    [g setTranslation:(CGPoint){0, 0} inView:gFloatingBtn.superview];
}

+ (void)handleBtnTap:(UITapGestureRecognizer *)g {
    [self toggleMenu];
}

+ (void)toggleMenu {
    if (gMenuView) {
        [gMenuView removeFromSuperview];
        gMenuView = nil;
        gTimeLabel = nil;
        gSlider = nil;
        gToggleBtn = nil;
        return;
    }

    if (!gOverlayWindow || !gOverlayWindow.rootViewController) return;
    UIView *root = gOverlayWindow.rootViewController.view;

    CGFloat w = 260.0, h = 180.0;
    CGRect btnFrame = gFloatingBtn.frame;
    CGFloat x = btnFrame.origin.x - w + btnFrame.size.width;
    if (x < 10.0) x = 10.0;
    if (x + w > root.bounds.size.width - 10.0) x = root.bounds.size.width - w - 10.0;

    CGFloat y = btnFrame.origin.y + btnFrame.size.height + 10.0;
    if (y + h > root.bounds.size.height - 10.0) y = btnFrame.origin.y - h - 10.0;
    if (y < 20.0) y = 20.0;

    gMenuView = [[UIView alloc] initWithFrame:CGRectMake(x, y, w, h)];
    gMenuView.backgroundColor = [[UIColor darkGrayColor] colorWithAlphaComponent:0.95];
    gMenuView.layer.cornerRadius = 12.0;
    gMenuView.layer.borderWidth = 1.0;
    gMenuView.layer.borderColor = [UIColor cyanColor].CGColor;
    [root addSubview:gMenuView];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(10.0, 8.0, w - 20.0, 22.0)];
    title.text = @"Auto Click Menu";
    title.textColor = [UIColor cyanColor];
    title.font = [UIFont boldSystemFontOfSize:15.0];
    title.textAlignment = NSTextAlignmentCenter;
    [gMenuView addSubview:title];

    gTimeLabel = [[UILabel alloc] initWithFrame:CGRectMake(10.0, 36.0, w - 20.0, 22.0)];
    gTimeLabel.text = [NSString stringWithFormat:@"Khoảng cách: %.1fs", gInterval];
    gTimeLabel.textColor = [UIColor whiteColor];
    gTimeLabel.font = [UIFont systemFontOfSize:14.0];
    gTimeLabel.textAlignment = NSTextAlignmentCenter;
    [gMenuView addSubview:gTimeLabel];

    gSlider = [[UISlider alloc] initWithFrame:CGRectMake(15.0, 64.0, w - 30.0, 30.0)];
    gSlider.minimumValue = 0.1f;
    gSlider.maximumValue = 10.0f;
    gSlider.value = gInterval;
    [gSlider addTarget:[AutoClickUI class] action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [gMenuView addSubview:gSlider];

    gToggleBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    gToggleBtn.frame = CGRectMake(20.0, 108.0, w - 40.0, 44.0);
    gToggleBtn.titleLabel.font = [UIFont boldSystemFontOfSize:16.0];
    gToggleBtn.layer.cornerRadius = 8.0;
    [gToggleBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [gToggleBtn addTarget:[AutoClickUI class] action:@selector(toggleClicking) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:gToggleBtn];

    [self updateToggleBtnTitle];
}

+ (void)sliderChanged:(UISlider *)s {
    gInterval = s.value;
    gTimeLabel.text = [NSString stringWithFormat:@"Khoảng cách: %.1fs", gInterval];
    if (gIsRunning) {
        StopClicking();
        StartClicking();
    }
}

+ (void)toggleClicking {
    if (gIsRunning) {
        StopClicking();
    } else {
        if (gDotView) {
            gClickPoint = gDotView.center;
            gHasPoint = YES;
        }
        StartClicking();
    }
}

+ (void)updateToggleBtnTitle {
    if (!gToggleBtn) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gToggleBtn) return;
        if (gIsRunning) {
            [gToggleBtn setTitle:@"STOP" forState:UIControlStateNormal];
            gToggleBtn.backgroundColor = [UIColor systemRedColor];
        } else {
            [gToggleBtn setTitle:@"START" forState:UIControlStateNormal];
            gToggleBtn.backgroundColor = [UIColor systemGreenColor];
        }
    });
}

@end

// ============================================================
// MARK: - Safe Method Swizzling for -[UIWindow makeKeyAndVisible]
// ============================================================
static void SwizzleWindowMakeKeyAndVisible(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = [UIWindow class];
        SEL sel = @selector(makeKeyAndVisible);
        Method method = class_getInstanceMethod(cls, sel);
        if (!method) return;

        IMP originalIMP = method_getImplementation(method);
        typedef void (*MakeKeyVisibleIMP)(id, SEL);
        MakeKeyVisibleIMP origFunc = (MakeKeyVisibleIMP)originalIMP;

        IMP newIMP = imp_implementationWithBlock(^(UIWindow *selfObj) {
            origFunc(selfObj, sel);
            if (!gOverlayWindow && selfObj != gOverlayWindow) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    CreateOverlayWindow();
                });
            }
        });

        method_setImplementation(method, newIMP);
    });
}

// ============================================================
// MARK: - Constructor Entry Point
// ============================================================
__attribute__((constructor))
static void AutoClickDylibInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        SwizzleWindowMakeKeyAndVisible();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            CreateOverlayWindow();
        });
    });
}
