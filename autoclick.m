#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach/mach_time.h>

static const NSInteger kMaxClickNodes = 20;

// ============================================================================
// MARK: - Model cho từng nút click (thứ tự, vị trí, số giây riêng)
// ============================================================================
@interface ACClickNode : NSObject
@property (nonatomic, assign) NSInteger index;      // 1..20
@property (nonatomic, assign) CGPoint position;     // vị trí tâm nút trong overlay
@property (nonatomic, assign) float delaySeconds;   // số giây riêng của nút này
@property (nonatomic, strong) UIView *badgeView;    // view nút tròn hiển thị số thứ tự
@property (nonatomic, strong) UILabel *numLabel;    // số thứ tự trên nút
@end

@implementation ACClickNode
@end

// ============================================================================
// MARK: - Global State
// ============================================================================
static BOOL gIsRunning = NO;
static BOOL gIsPaused = NO;
static NSInteger gCurrentStepIndex = 0;
static NSInteger gSelectedNodeIndex = 0;

static NSMutableArray<ACClickNode *> *gNodes = nil;
static dispatch_block_t gPendingStepBlock = nil;

static UIWindow *gOverlayWindow = nil;
static UIView *gFloatingBtn = nil;
static UIView *gMenuView = nil;

static UILabel *gSelectedLabel = nil;
static UILabel *gDelayValueLabel = nil;
static UISlider *gDelaySlider = nil;
static UILabel *gCountLabel = nil;
static UIButton *gPlayPauseBtn = nil;
static UIButton *gStopBtn = nil;
static UITextField *gDummyKeyboardField = nil;

@interface AutoClickMultiUI : NSObject
+ (void)handleFloatingPan:(UIPanGestureRecognizer *)g;
+ (void)handleFloatingTap:(UITapGestureRecognizer *)g;
+ (void)handleMenuPan:(UIPanGestureRecognizer *)g;
+ (void)handleNodePan:(UIPanGestureRecognizer *)g;
+ (void)handleNodeTap:(UITapGestureRecognizer *)g;
+ (void)addNodeAction;
+ (void)removeNodeAction;
+ (void)stepDelayAction:(UIButton *)sender;
+ (void)delaySliderChanged:(UISlider *)s;
+ (void)togglePlayPauseAction;
+ (void)stopAction;
+ (void)resetAllAction;
+ (void)toggleKeyboardAction;
+ (void)refreshMenuUI;
+ (void)raiseOverlayAboveKeyboard;
@end

// ============================================================================
// MARK: - Overlay Window (Đè trên bàn phím + cho touch xuyên qua khi chạy)
// ============================================================================
@interface AutoClickMultiOverlayWindow : UIWindow
@end

@implementation AutoClickMultiOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (gIsRunning && !gIsPaused) {
        for (ACClickNode *node in gNodes) {
            if (node.badgeView) {
                CGPoint p = [self convertPoint:point toView:node.badgeView];
                if ([node.badgeView pointInside:p withEvent:event]) {
                    return nil;
                }
            }
        }
    }
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self.rootViewController.view) ? nil : hit;
}
@end

// ============================================================================
// MARK: - Key Window & Keyboard Window Helpers
// ============================================================================
static UIWindow *GetTargetKeyWindow(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w != gOverlayWindow && !w.isHidden && w.isKeyWindow) return w;
                }
                for (UIWindow *w in ws.windows) {
                    if (w != gOverlayWindow && !w.isHidden) return w;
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

static CGFloat GetMaxOtherWindowLevel(void) {
    CGFloat maxLevel = UIWindowLevelAlert + 200.0;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w != gOverlayWindow && !w.isHidden && w.windowLevel > maxLevel) {
                        maxLevel = w.windowLevel;
                    }
                }
            }
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w != gOverlayWindow && !w.isHidden && w.windowLevel > maxLevel) {
            maxLevel = w.windowLevel;
        }
    }
#pragma clang diagnostic pop
    return maxLevel + 50.0;
}

static void EnsureOverlayOnTopOfKeyboard(void) {
    if (!gOverlayWindow) return;
    UIWindow *keyWindow = GetTargetKeyWindow();
    if (@available(iOS 13.0, *)) {
        if (keyWindow && keyWindow.windowScene && gOverlayWindow.windowScene != keyWindow.windowScene) {
            gOverlayWindow.windowScene = keyWindow.windowScene;
        }
    }
    CGFloat topLevel = GetMaxOtherWindowLevel();
    if (gOverlayWindow.windowLevel < topLevel) {
        gOverlayWindow.windowLevel = topLevel;
    }
    gOverlayWindow.hidden = NO;
    if (gOverlayWindow.rootViewController && gOverlayWindow.rootViewController.view) {
        [gOverlayWindow.rootViewController.view.superview bringSubviewToFront:gOverlayWindow.rootViewController.view];
    }
}

static UIResponder *FindFirstResponderInView(UIView *view) {
    if (view.isFirstResponder) return view;
    for (UIView *sub in view.subviews) {
        UIResponder *r = FindFirstResponderInView(sub);
        if (r) return r;
    }
    return nil;
}

static UIResponder *FindActiveFirstResponder(void) {
    UIWindow *kw = GetTargetKeyWindow();
    if (kw) {
        UIResponder *r = FindFirstResponderInView(kw);
        if (r) return r;
    }
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w != gOverlayWindow) {
                        UIResponder *r = FindFirstResponderInView(w);
                        if (r) return r;
                    }
                }
            }
        }
    }
    return nil;
}

// ============================================================================
// MARK: - Touch Simulation + Keyboard Typing Support
// ============================================================================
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

static void TrySimulateIOHIDTap(CGPoint point) {
    InitIOHIDIfNeeded();
    if (!gCreateDigitizer || !gCreateFinger || !gSetInt || !gAppendEvent || !gHIDClient || !gDispatchEvent) {
        return;
    }

    uint64_t ts = mach_absolute_time();
    void *digitizer = gCreateDigitizer(kCFAllocatorDefault, ts, 3, 0, 0,
                                       point.x, point.y, 0, 0, 0, 0, 0, 0);
    if (!digitizer) return;

    void *finger = gCreateFinger(kCFAllocatorDefault, ts, 1, 1, 0,
                                 point.x, point.y, 0, 0, 0);
    if (!finger) {
        CFRelease(digitizer);
        return;
    }

    gAppendEvent(digitizer, finger);
    gSetInt(finger, 3, 1);
    gSetInt(finger, 4, 1);
    gDispatchEvent(gHIDClient, digitizer);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.025 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        gSetInt(finger, 3, 0);
        gDispatchEvent(gHIDClient, digitizer);
        CFRelease(finger);
        CFRelease(digitizer);
    });
}

static BOOL TryTriggerKeyViewOnKeyboardWindows(CGPoint point) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w == gOverlayWindow || w.isHidden) continue;
                    NSString *clsName = NSStringFromClass([w class]);
                    if ([clsName containsString:@"Keyboard"] || [clsName containsString:@"RemoteKeyboard"] || w.windowLevel > UIWindowLevelNormal) {
                        CGPoint pt = [w convertPoint:point fromView:nil];
                        UIView *hit = [w hitTest:pt withEvent:nil];
                        if (hit) {
                            UIView *cur = hit;
                            while (cur) {
                                if ([cur isKindOfClass:[UIControl class]]) {
                                    UIControl *ctrl = (UIControl *)cur;
                                    [ctrl sendActionsForControlEvents:UIControlEventTouchDown];
                                    [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside];
                                    return YES;
                                }
                                cur = cur.superview;
                            }
                            // Nếu là view phím ảo không kế thừa UIControl, thử gửi ký tự nếu có text
                            if ([hit isKindOfClass:[UILabel class]]) {
                                NSString *txt = ((UILabel *)hit).text;
                                if (txt.length == 1) {
                                    UIResponder *responder = FindActiveFirstResponder();
                                    if (responder && responder != gDummyKeyboardField && [responder conformsToProtocol:@protocol(UIKeyInput)]) {
                                        [(id<UIKeyInput>)responder insertText:txt];
                                        return YES;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    return NO;
}

static void TriggerViewTapAndKeyboard(UIView *view) {
    UIView *cur = view;
    while (cur) {
        if ([cur isKindOfClass:[UITextField class]] || [cur isKindOfClass:[UITextView class]] || [cur conformsToProtocol:@protocol(UITextInput)]) {
            if (!cur.isFirstResponder) {
                [cur becomeFirstResponder];
            }
            return;
        }
        if ([cur isKindOfClass:[UIControl class]]) {
            UIControl *ctrl = (UIControl *)cur;
            [ctrl sendActionsForControlEvents:UIControlEventTouchDown];
            [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside];
            return;
        }
        for (UIGestureRecognizer *gr in cur.gestureRecognizers) {
            if ([gr isKindOfClass:[UITapGestureRecognizer class]] && gr.enabled) {
                gr.state = UIGestureRecognizerStateRecognized;
                return;
            }
        }
        cur = cur.superview;
    }
}

static void TapAtPoint(CGPoint point) {
    EnsureOverlayOnTopOfKeyboard();
    TrySimulateIOHIDTap(point);

    if (TryTriggerKeyViewOnKeyboardWindows(point)) {
        return;
    }

    UIWindow *window = GetTargetKeyWindow();
    if (!window) return;
    CGPoint ptInWindow = [window convertPoint:point fromView:nil];
    UIView *hit = [window hitTest:ptInWindow withEvent:nil];
    if (hit) {
        TriggerViewTapAndKeyboard(hit);
    }
}

static void ToggleSystemKeyboard(void) {
    if (!gOverlayWindow || !gOverlayWindow.rootViewController) return;
    UIView *root = gOverlayWindow.rootViewController.view;

    if (!gDummyKeyboardField) {
        gDummyKeyboardField = [[UITextField alloc] initWithFrame:CGRectMake(-100, -100, 20, 20)];
        gDummyKeyboardField.autocorrectionType = UITextAutocorrectionTypeNo;
        gDummyKeyboardField.spellCheckingType = UITextSpellCheckingTypeNo;
        [root addSubview:gDummyKeyboardField];
    }

    if (gDummyKeyboardField.isFirstResponder) {
        [gDummyKeyboardField resignFirstResponder];
    } else {
        [gDummyKeyboardField becomeFirstResponder];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            EnsureOverlayOnTopOfKeyboard();
        });
    }
}

// ============================================================================
// MARK: - Node Management & Sequential Runner
// ============================================================================
static void CancelPendingStep(void) {
    if (gPendingStepBlock) {
        dispatch_block_cancel(gPendingStepBlock);
        gPendingStepBlock = nil;
    }
}

static void UpdateNodeVisuals(void) {
    for (NSInteger i = 0; i < (NSInteger)gNodes.count; i++) {
        ACClickNode *node = gNodes[i];
        node.index = i + 1;
        node.numLabel.text = [NSString stringWithFormat:@"%ld", (long)node.index];
        node.badgeView.center = node.position;

        BOOL isSelected = (i == gSelectedNodeIndex);
        BOOL isActiveStep = (gIsRunning && !gIsPaused && i == gCurrentStepIndex);

        if (isActiveStep) {
            node.badgeView.backgroundColor = [[UIColor systemGreenColor] colorWithAlphaComponent:0.88];
            node.badgeView.layer.borderColor = [UIColor whiteColor].CGColor;
            node.badgeView.layer.borderWidth = 2.5;
        } else if (isSelected) {
            node.badgeView.backgroundColor = [[UIColor systemOrangeColor] colorWithAlphaComponent:0.88];
            node.badgeView.layer.borderColor = [UIColor yellowColor].CGColor;
            node.badgeView.layer.borderWidth = 2.5;
        } else {
            node.badgeView.backgroundColor = [[UIColor cyanColor] colorWithAlphaComponent:0.55];
            node.badgeView.layer.borderColor = [UIColor cyanColor].CGColor;
            node.badgeView.layer.borderWidth = 1.5;
        }
    }
}

static void ScheduleNextNodeStep(void) {
    CancelPendingStep();
    if (!gIsRunning || gIsPaused || gNodes.count == 0) return;

    if (gCurrentStepIndex >= (NSInteger)gNodes.count) {
        gCurrentStepIndex = 0;
    }

    ACClickNode *node = gNodes[gCurrentStepIndex];
    float waitSec = MAX(0.05f, node.delaySeconds);

    __block dispatch_block_t block = dispatch_block_create(0, ^{
        if (!gIsRunning || gIsPaused || gNodes.count == 0) return;

        NSInteger idx = gCurrentStepIndex % (NSInteger)gNodes.count;
        ACClickNode *current = gNodes[idx];
        UpdateNodeVisuals();
        TapAtPoint(current.position);

        gCurrentStepIndex = (idx + 1) % (NSInteger)gNodes.count;
        ScheduleNextNodeStep();
    });

    gPendingStepBlock = block;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waitSec * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), block);
}

static void CreateNodeAtIndex(NSInteger idx, CGPoint pos, float delaySec) {
    if (!gOverlayWindow || !gOverlayWindow.rootViewController) return;
    if ((NSInteger)gNodes.count >= kMaxClickNodes) return;

    UIView *root = gOverlayWindow.rootViewController.view;
    CGFloat size = 38.0;

    ACClickNode *node = [[ACClickNode alloc] init];
    node.index = idx + 1;
    node.position = pos;
    node.delaySeconds = delaySec;

    UIView *badge = [[UIView alloc] initWithFrame:CGRectMake(pos.x - size * 0.5,
                                                             pos.y - size * 0.5,
                                                             size, size)];
    badge.layer.cornerRadius = size * 0.5;
    badge.userInteractionEnabled = YES;

    UILabel *lbl = [[UILabel alloc] initWithFrame:badge.bounds];
    lbl.text = [NSString stringWithFormat:@"%ld", (long)node.index];
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont boldSystemFontOfSize:14.0];
    lbl.textAlignment = NSTextAlignmentCenter;
    [badge addSubview:lbl];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:[AutoClickMultiUI class]
                                                                          action:@selector(handleNodePan:)];
    [badge addGestureRecognizer:pan];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:[AutoClickMultiUI class]
                                                                          action:@selector(handleNodeTap:)];
    [badge addGestureRecognizer:tap];

    [root addSubview:badge];
    node.badgeView = badge;
    node.numLabel = lbl;

    [gNodes addObject:node];
}

static void SetupDefaultNodes(void) {
    for (ACClickNode *n in gNodes) {
        [n.badgeView removeFromSuperview];
    }
    [gNodes removeAllObjects];

    CGRect b = [UIScreen mainScreen].bounds;
    CGPoint center = CGPointMake(b.size.width * 0.5, b.size.height * 0.45);
    CreateNodeAtIndex(0, center, 1.0f);

    gSelectedNodeIndex = 0;
    gCurrentStepIndex = 0;
    UpdateNodeVisuals();
}

// ============================================================================
// MARK: - Overlay & Menu UI
// ============================================================================
static void BuildMenuViewIfNeeded(void) {
    if (gMenuView || !gOverlayWindow || !gOverlayWindow.rootViewController) return;
    UIView *root = gOverlayWindow.rootViewController.view;

    CGRect b = root.bounds;
    CGFloat w = MIN(310.0, b.size.width - 20.0);
    CGFloat h = 285.0;
    CGFloat x = (b.size.width - w) * 0.5;
    CGFloat y = 80.0;

    gMenuView = [[UIView alloc] initWithFrame:CGRectMake(x, y, w, h)];
    gMenuView.backgroundColor = [[UIColor colorWithWhite:0.12 alpha:0.96] colorWithAlphaComponent:0.96];
    gMenuView.layer.cornerRadius = 14.0;
    gMenuView.layer.borderWidth = 1.5;
    gMenuView.layer.borderColor = [UIColor cyanColor].CGColor;
    gMenuView.hidden = YES;
    [root addSubview:gMenuView];

    UIView *dragBar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 34.0)];
    dragBar.backgroundColor = [[UIColor darkGrayColor] colorWithAlphaComponent:0.8];
    dragBar.layer.cornerRadius = 14.0;
    dragBar.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    dragBar.userInteractionEnabled = YES;
    [gMenuView addSubview:dragBar];

    UIPanGestureRecognizer *menuPan = [[UIPanGestureRecognizer alloc] initWithTarget:[AutoClickMultiUI class]
                                                                            action:@selector(handleMenuPan:)];
    [dragBar addGestureRecognizer:menuPan];

    UILabel *titleLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 6, w - 60, 22)];
    titleLbl.text = @"AutoClick Menu (Kéo để dời)";
    titleLbl.textColor = [UIColor cyanColor];
    titleLbl.font = [UIFont boldSystemFontOfSize:13.0];
    [dragBar addSubview:titleLbl];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(w - 38, 4, 30, 26);
    [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    [closeBtn addTarget:[AutoClickMultiUI class] action:@selector(handleFloatingTap:) forControlEvents:UIControlEventTouchUpInside];
    [dragBar addSubview:closeBtn];

    UIButton *minusBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    minusBtn.frame = CGRectMake(14, 44, 54, 34);
    [minusBtn setTitle:@"-" forState:UIControlStateNormal];
    [minusBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    minusBtn.titleLabel.font = [UIFont boldSystemFontOfSize:20.0];
    minusBtn.backgroundColor = [UIColor systemRedColor];
    minusBtn.layer.cornerRadius = 8.0;
    [minusBtn addTarget:[AutoClickMultiUI class] action:@selector(removeNodeAction) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:minusBtn];

    gCountLabel = [[UILabel alloc] initWithFrame:CGRectMake(74, 46, w - 148, 30)];
    gCountLabel.textColor = [UIColor whiteColor];
    gCountLabel.font = [UIFont boldSystemFontOfSize:13.0];
    gCountLabel.textAlignment = NSTextAlignmentCenter;
    [gMenuView addSubview:gCountLabel];

    UIButton *plusBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    plusBtn.frame = CGRectMake(w - 68, 44, 54, 34);
    [plusBtn setTitle:@"+" forState:UIControlStateNormal];
    [plusBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    plusBtn.titleLabel.font = [UIFont boldSystemFontOfSize:20.0];
    plusBtn.backgroundColor = [UIColor systemBlueColor];
    plusBtn.layer.cornerRadius = 8.0;
    [plusBtn addTarget:[AutoClickMultiUI class] action:@selector(addNodeAction) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:plusBtn];

    gSelectedLabel = [[UILabel alloc] initWithFrame:CGRectMake(14, 86, 125, 22)];
    gSelectedLabel.textColor = [UIColor orangeColor];
    gSelectedLabel.font = [UIFont boldSystemFontOfSize:13.0];
    [gMenuView addSubview:gSelectedLabel];

    gDelayValueLabel = [[UILabel alloc] initWithFrame:CGRectMake(140, 86, w - 154, 22)];
    gDelayValueLabel.textColor = [UIColor whiteColor];
    gDelayValueLabel.font = [UIFont boldSystemFontOfSize:13.0];
    gDelayValueLabel.textAlignment = NSTextAlignmentRight;
    [gMenuView addSubview:gDelayValueLabel];

    UIButton *subSecBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    subSecBtn.frame = CGRectMake(14, 114, 42, 30);
    subSecBtn.tag = -1;
    [subSecBtn setTitle:@"-0.1" forState:UIControlStateNormal];
    [subSecBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    subSecBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    subSecBtn.backgroundColor = [UIColor darkGrayColor];
    subSecBtn.layer.cornerRadius = 6.0;
    [subSecBtn addTarget:[AutoClickMultiUI class] action:@selector(stepDelayAction:) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:subSecBtn];

    gDelaySlider = [[UISlider alloc] initWithFrame:CGRectMake(62, 114, w - 124, 30)];
    gDelaySlider.minimumValue = 0.1f;
    gDelaySlider.maximumValue = 10.0f;
    [gDelaySlider addTarget:[AutoClickMultiUI class] action:@selector(delaySliderChanged:) forControlEvents:UIControlEventValueChanged];
    [gMenuView addSubview:gDelaySlider];

    UIButton *addSecBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    addSecBtn.frame = CGRectMake(w - 56, 114, 42, 30);
    addSecBtn.tag = 1;
    [addSecBtn setTitle:@"+0.1" forState:UIControlStateNormal];
    [addSecBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    addSecBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    addSecBtn.backgroundColor = [UIColor darkGrayColor];
    addSecBtn.layer.cornerRadius = 6.0;
    [addSecBtn addTarget:[AutoClickMultiUI class] action:@selector(stepDelayAction:) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:addSecBtn];

    CGFloat gap = 8.0;
    CGFloat btnW = (w - 28.0 - gap * 2.0) / 3.0;
    CGFloat rowY = 156.0;
    CGFloat rowH = 40.0;

    gPlayPauseBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    gPlayPauseBtn.frame = CGRectMake(14, rowY, btnW, rowH);
    [gPlayPauseBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    gPlayPauseBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12.0];
    gPlayPauseBtn.layer.cornerRadius = 8.0;
    [gPlayPauseBtn addTarget:[AutoClickMultiUI class] action:@selector(togglePlayPauseAction) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:gPlayPauseBtn];

    gStopBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    gStopBtn.frame = CGRectMake(14 + btnW + gap, rowY, btnW, rowH);
    [gStopBtn setTitle:@"DỪNG" forState:UIControlStateNormal];
    [gStopBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    gStopBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12.0];
    gStopBtn.backgroundColor = [UIColor systemRedColor];
    gStopBtn.layer.cornerRadius = 8.0;
    [gStopBtn addTarget:[AutoClickMultiUI class] action:@selector(stopAction) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:gStopBtn];

    UIButton *resetBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    resetBtn.frame = CGRectMake(14 + (btnW + gap) * 2.0, rowY, btnW, rowH);
    [resetBtn setTitle:@"RESET" forState:UIControlStateNormal];
    [resetBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    resetBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12.0];
    resetBtn.backgroundColor = [UIColor systemIndigoColor];
    resetBtn.layer.cornerRadius = 8.0;
    [resetBtn addTarget:[AutoClickMultiUI class] action:@selector(resetAllAction) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:resetBtn];

    UIButton *kbBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    kbBtn.frame = CGRectMake(14, 204, w - 28, 36);
    [kbBtn setTitle:@"BÀN PHÍM (HIỆN / ẨN)" forState:UIControlStateNormal];
    [kbBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    kbBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12.0];
    kbBtn.backgroundColor = [UIColor systemTealColor];
    kbBtn.layer.cornerRadius = 8.0;
    [kbBtn addTarget:[AutoClickMultiUI class] action:@selector(toggleKeyboardAction) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:kbBtn];

    UILabel *hintLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 246, w - 24, 30)];
    hintLbl.text = @"Chạm số nút để chọn giây • Kéo số nút để dời";
    hintLbl.textColor = [UIColor lightGrayColor];
    hintLbl.font = [UIFont systemFontOfSize:11.0];
    hintLbl.textAlignment = NSTextAlignmentCenter;
    [gMenuView addSubview:hintLbl];

    [AutoClickMultiUI refreshMenuUI];
}

static void RegisterKeyboardObservers(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:[AutoClickMultiUI class]
               selector:@selector(raiseOverlayAboveKeyboard)
                   name:UIKeyboardWillShowNotification
                 object:nil];
        [nc addObserver:[AutoClickMultiUI class]
               selector:@selector(raiseOverlayAboveKeyboard)
                   name:UIKeyboardDidShowNotification
                 object:nil];
    });
}

static void CreateOverlayWindow(void) {
    if (gOverlayWindow) {
        EnsureOverlayOnTopOfKeyboard();
        return;
    }
    UIWindow *keyWindow = GetTargetKeyWindow();
    if (!keyWindow) return;

    if (!gNodes) {
        gNodes = [NSMutableArray array];
    }

    CGRect bounds = [UIScreen mainScreen].bounds;
    gOverlayWindow = [[AutoClickMultiOverlayWindow alloc] initWithFrame:bounds];
    if (@available(iOS 13.0, *)) {
        if (keyWindow.windowScene) {
            gOverlayWindow.windowScene = keyWindow.windowScene;
        }
    }
    gOverlayWindow.windowLevel = GetMaxOtherWindowLevel();
    gOverlayWindow.backgroundColor = [UIColor clearColor];

    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.frame = bounds;
    vc.view.backgroundColor = [UIColor clearColor];
    gOverlayWindow.rootViewController = vc;
    gOverlayWindow.hidden = NO;

    UIView *root = vc.view;

    CGFloat fSize = 50.0;
    gFloatingBtn = [[UIView alloc] initWithFrame:CGRectMake(bounds.size.width - fSize - 12.0,
                                                            120.0, fSize, fSize)];
    gFloatingBtn.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.9];
    gFloatingBtn.layer.cornerRadius = fSize * 0.5;
    gFloatingBtn.userInteractionEnabled = YES;
    [root addSubview:gFloatingBtn];

    UILabel *fLbl = [[UILabel alloc] initWithFrame:gFloatingBtn.bounds];
    fLbl.text = @"AC";
    fLbl.textColor = [UIColor whiteColor];
    fLbl.font = [UIFont boldSystemFontOfSize:16.0];
    fLbl.textAlignment = NSTextAlignmentCenter;
    [gFloatingBtn addSubview:fLbl];

    UIPanGestureRecognizer *fPan = [[UIPanGestureRecognizer alloc] initWithTarget:[AutoClickMultiUI class]
                                                                          action:@selector(handleFloatingPan:)];
    [gFloatingBtn addGestureRecognizer:fPan];

    UITapGestureRecognizer *fTap = [[UITapGestureRecognizer alloc] initWithTarget:[AutoClickMultiUI class]
                                                                          action:@selector(handleFloatingTap:)];
    [gFloatingBtn addGestureRecognizer:fTap];

    SetupDefaultNodes();
    BuildMenuViewIfNeeded();
    RegisterKeyboardObservers();
    EnsureOverlayOnTopOfKeyboard();
}

// ============================================================================
// MARK: - AutoClickMultiUI Implementation
// ============================================================================
@implementation AutoClickMultiUI

+ (void)raiseOverlayAboveKeyboard {
    EnsureOverlayOnTopOfKeyboard();
}

+ (void)handleFloatingPan:(UIPanGestureRecognizer *)g {
    EnsureOverlayOnTopOfKeyboard();
    if (!gFloatingBtn || !gFloatingBtn.superview) return;
    CGPoint p = [g translationInView:gFloatingBtn.superview];
    gFloatingBtn.center = CGPointMake(gFloatingBtn.center.x + p.x, gFloatingBtn.center.y + p.y);
    [g setTranslation:(CGPoint){0, 0} inView:gFloatingBtn.superview];
}

+ (void)handleFloatingTap:(UITapGestureRecognizer *)g {
    EnsureOverlayOnTopOfKeyboard();
    BuildMenuViewIfNeeded();
    if (!gMenuView) return;
    gMenuView.hidden = !gMenuView.hidden;
    if (!gMenuView.hidden) {
        [gMenuView.superview bringSubviewToFront:gMenuView];
        [self refreshMenuUI];
    }
}

+ (void)handleMenuPan:(UIPanGestureRecognizer *)g {
    EnsureOverlayOnTopOfKeyboard();
    if (!gMenuView || !gMenuView.superview) return;
    CGPoint p = [g translationInView:gMenuView.superview];
    gMenuView.center = CGPointMake(gMenuView.center.x + p.x, gMenuView.center.y + p.y);
    [g setTranslation:(CGPoint){0, 0} inView:gMenuView.superview];
}

+ (void)handleNodePan:(UIPanGestureRecognizer *)g {
    EnsureOverlayOnTopOfKeyboard();
    if (!g.view || !g.view.superview) return;
    NSInteger foundIdx = NSNotFound;
    for (NSInteger i = 0; i < (NSInteger)gNodes.count; i++) {
        if (gNodes[i].badgeView == g.view) {
            foundIdx = i;
            break;
        }
    }
    if (foundIdx == NSNotFound) return;

    gSelectedNodeIndex = foundIdx;
    CGPoint p = [g translationInView:g.view.superview];
    CGPoint newCenter = CGPointMake(g.view.center.x + p.x, g.view.center.y + p.y);
    g.view.center = newCenter;
    gNodes[foundIdx].position = newCenter;
    [g setTranslation:(CGPoint){0, 0} inView:g.view.superview];

    UpdateNodeVisuals();
    [self refreshMenuUI];
}

+ (void)handleNodeTap:(UITapGestureRecognizer *)g {
    EnsureOverlayOnTopOfKeyboard();
    if (!g.view) return;
    for (NSInteger i = 0; i < (NSInteger)gNodes.count; i++) {
        if (gNodes[i].badgeView == g.view) {
            gSelectedNodeIndex = i;
            UpdateNodeVisuals();
            [self refreshMenuUI];
            break;
        }
    }
}

+ (void)addNodeAction {
    if ((NSInteger)gNodes.count >= kMaxClickNodes) return;
    CGRect b = [UIScreen mainScreen].bounds;
    NSInteger newIdx = (NSInteger)gNodes.count;
    CGFloat offset = (newIdx % 6) * 24.0;
    CGPoint pos = CGPointMake(MIN(b.size.width - 40.0, b.size.width * 0.5 + offset),
                              MIN(b.size.height - 80.0, b.size.height * 0.45 + offset));

    float defaultDelay = 1.0f;
    if (gSelectedNodeIndex >= 0 && gSelectedNodeIndex < (NSInteger)gNodes.count) {
        defaultDelay = gNodes[gSelectedNodeIndex].delaySeconds;
    }

    CreateNodeAtIndex(newIdx, pos, defaultDelay);
    gSelectedNodeIndex = newIdx;
    UpdateNodeVisuals();
    [self refreshMenuUI];
}

+ (void)removeNodeAction {
    if (gNodes.count <= 1) return;
    ACClickNode *last = [gNodes lastObject];
    [last.badgeView removeFromSuperview];
    [gNodes removeLastObject];

    if (gSelectedNodeIndex >= (NSInteger)gNodes.count) {
        gSelectedNodeIndex = (NSInteger)gNodes.count - 1;
    }
    if (gCurrentStepIndex >= (NSInteger)gNodes.count) {
        gCurrentStepIndex = 0;
    }
    UpdateNodeVisuals();
    [self refreshMenuUI];
}

+ (void)stepDelayAction:(UIButton *)sender {
    if (gNodes.count == 0 || gSelectedNodeIndex < 0 || gSelectedNodeIndex >= (NSInteger)gNodes.count) return;
    float delta = (sender.tag > 0) ? 0.1f : -0.1f;
    float val = gNodes[gSelectedNodeIndex].delaySeconds + delta;
    val = roundf(val * 10.0f) / 10.0f;
    val = MIN(10.0f, MAX(0.1f, val));
    gNodes[gSelectedNodeIndex].delaySeconds = val;
    [self refreshMenuUI];
}

+ (void)delaySliderChanged:(UISlider *)s {
    if (gNodes.count == 0 || gSelectedNodeIndex < 0 || gSelectedNodeIndex >= (NSInteger)gNodes.count) return;
    float val = roundf(s.value * 10.0f) / 10.0f;
    val = MIN(10.0f, MAX(0.1f, val));
    gNodes[gSelectedNodeIndex].delaySeconds = val;
    [self refreshMenuUI];
}

+ (void)togglePlayPauseAction {
    if (gNodes.count == 0) return;

    if (!gIsRunning) {
        gIsRunning = YES;
        gIsPaused = NO;
        gCurrentStepIndex = 0;
        UpdateNodeVisuals();
        [self refreshMenuUI];
        ScheduleNextNodeStep();
        return;
    }

    gIsPaused = !gIsPaused;
    if (gIsPaused) {
        CancelPendingStep();
    } else {
        ScheduleNextNodeStep();
    }
    UpdateNodeVisuals();
    [self refreshMenuUI];
}

+ (void)stopAction {
    gIsRunning = NO;
    gIsPaused = NO;
    gCurrentStepIndex = 0;
    CancelPendingStep();
    UpdateNodeVisuals();
    [self refreshMenuUI];
}

+ (void)resetAllAction {
    gIsRunning = NO;
    gIsPaused = NO;
    gCurrentStepIndex = 0;
    CancelPendingStep();
    SetupDefaultNodes();
    [self refreshMenuUI];
}

+ (void)toggleKeyboardAction {
    ToggleSystemKeyboard();
}

+ (void)refreshMenuUI {
    if (!gMenuView) return;
    gCountLabel.text = [NSString stringWithFormat:@"Nút: %lu / %ld",
                        (unsigned long)gNodes.count, (long)kMaxClickNodes];

    if (gNodes.count > 0 && gSelectedNodeIndex >= 0 && gSelectedNodeIndex < (NSInteger)gNodes.count) {
        ACClickNode *sel = gNodes[gSelectedNodeIndex];
        gSelectedLabel.text = [NSString stringWithFormat:@"Đang chọn: #%ld", (long)sel.index];
        gDelayValueLabel.text = [NSString stringWithFormat:@"Giây: %.1fs", sel.delaySeconds];
        gDelaySlider.value = sel.delaySeconds;
        gDelaySlider.enabled = YES;
    } else {
        gSelectedLabel.text = @"Chưa có nút";
        gDelayValueLabel.text = @"Giây: --";
        gDelaySlider.enabled = NO;
    }

    if (!gIsRunning) {
        [gPlayPauseBtn setTitle:@"CHẠY" forState:UIControlStateNormal];
        gPlayPauseBtn.backgroundColor = [UIColor systemGreenColor];
    } else if (gIsPaused) {
        [gPlayPauseBtn setTitle:@"TIẾP TỤC" forState:UIControlStateNormal];
        gPlayPauseBtn.backgroundColor = [UIColor systemGreenColor];
    } else {
        [gPlayPauseBtn setTitle:@"NGƯNG" forState:UIControlStateNormal];
        gPlayPauseBtn.backgroundColor = [UIColor systemOrangeColor];
    }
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
            } else {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    EnsureOverlayOnTopOfKeyboard();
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
static void AutoClickMultiDylibInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        SwizzleWindowMakeKeyAndVisible();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            CreateOverlayWindow();
        });
    });
}
