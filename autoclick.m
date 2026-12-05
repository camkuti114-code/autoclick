#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach/mach_time.h>

static const NSInteger kMaxClickNodes = 20;
static const void *kOrigInputViewKey = &kOrigInputViewKey;
static const void *kHasSavedInputViewKey = &kHasSavedInputViewKey;

// ============================================================================
// MARK: - Model cho từng nút click (thứ tự, vị trí, số giây riêng)
// ============================================================================
@interface ACClickNode : NSObject
@property (nonatomic, assign) NSInteger index;      // 1..20
@property (nonatomic, assign) CGPoint position;     // vị trí tâm nút trong overlay
@property (nonatomic, assign) float delaySeconds;   // số giây riêng của nút này (0.0001..10.0)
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
static NSInteger gSelectedNodeIndex = -1;
static BOOL gVirtualKbSymbolsMode = NO;
static BOOL gVirtualKbVietnameseMode = YES;
static BOOL gVirtualKbShiftMode = NO;
static BOOL gBlockSystemKeyboard = NO;
static NSTimeInterval gLastPulseTime = 0;

static NSMutableArray<ACClickNode *> *gNodes = nil;
static dispatch_block_t gPendingStepBlock = nil;

static UIWindow *gOverlayWindow = nil;
static UIView *gFloatingBtn = nil;
static UIView *gMenuView = nil;
static UIView *gVirtualKeyboardView = nil;

static UILabel *gSelectedLabel = nil;
static UILabel *gDelayValueLabel = nil;
static UISlider *gDelaySlider = nil;
static UILabel *gCountLabel = nil;
static UIButton *gPlayPauseBtn = nil;
static UIButton *gStopBtn = nil;
static UIButton *gBlockRealKbBtn = nil;
static UIButton *gVirtualKbBtn = nil;
static UITextField *gTargetInputField = nil;

@interface AutoClickMultiUI : NSObject
+ (void)handleFloatingPan:(UIPanGestureRecognizer *)g;
+ (void)handleFloatingTap:(UITapGestureRecognizer *)g;
+ (void)handleMenuPan:(UIPanGestureRecognizer *)g;
+ (void)handleVirtualKbPan:(UIPanGestureRecognizer *)g;
+ (void)handleNodePan:(UIPanGestureRecognizer *)g;
+ (void)handleNodeTap:(UITapGestureRecognizer *)g;
+ (void)addNodeAction;
+ (void)removeNodeAction;
+ (void)stepDelayAction:(UIButton *)sender;
+ (void)delaySliderChanged:(UISlider *)s;
+ (void)togglePlayPauseAction;
+ (void)stopAction;
+ (void)resetAllAction;
+ (void)toggleBlockSystemKeyboardAction;
+ (void)toggleVirtualKeyboardAction;
+ (void)virtualKeyPressed:(UIButton *)sender;
+ (void)viToneOrVowelKeyPressed:(UIButton *)sender;
+ (void)toggleVirtualKbLangAction;
+ (void)toggleVirtualKbShiftAction;
+ (void)toggleVirtualKbModeAction;
+ (void)backspaceVirtualKbAction;
+ (void)enterVirtualKbAction;
+ (void)sendMessengerMessageAction;
+ (void)refreshMenuUI;
+ (void)raiseOverlayTop;
@end

// ============================================================================
// MARK: - Overlay Window (Đè trên mọi window + cho touch xuyên qua khi chạy)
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
// MARK: - iOS System Keyboard Blocker & Responder InputView Patch
// ============================================================================
static BOOL IsSystemKeyboardObject(id obj) {
    if (!obj) return NO;
    NSString *clsName = NSStringFromClass([obj class]);
    if (!clsName) return NO;
    return ([clsName containsString:@"RemoteKeyboard"] ||
            [clsName containsString:@"KeyboardWindow"] ||
            [clsName containsString:@"InputSetHost"] ||
            [clsName containsString:@"InputViewController"] ||
            [clsName containsString:@"InputWindowController"] ||
            [clsName containsString:@"KeyboardImpl"] ||
            [clsName containsString:@"UIKB"] ||
            [clsName isEqualToString:@"UIKeyboard"]);
}

static BOOL IsVirtualKeyboardDescendant(id obj) {
    if (!obj || !gVirtualKeyboardView) return NO;
    if ([obj isKindOfClass:[UIView class]]) {
        UIView *v = (UIView *)obj;
        return (v == gVirtualKeyboardView || [v isDescendantOfView:gVirtualKeyboardView]);
    }
    return NO;
}

static UIView *CreateZeroInputView(void) {
    UIView *emptyView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1, 0.1)];
    emptyView.hidden = YES;
    emptyView.alpha = 0.0;
    emptyView.userInteractionEnabled = NO;
    return emptyView;
}

static void PatchResponderInputViewForBlocking(UIResponder *responder, BOOL block) {
    if (!responder) return;
    if (![responder respondsToSelector:@selector(inputView)] ||
        ![responder respondsToSelector:@selector(setInputView:)]) {
        return;
    }

    if (responder == gTargetInputField) {
        UIView *cur = [responder valueForKey:@"inputView"];
        if (!cur || cur.frame.size.height > 1.0) {
            [responder setValue:CreateZeroInputView() forKey:@"inputView"];
        }
        return;
    }

    if (IsVirtualKeyboardDescendant(responder)) return;

    UIView *currentInput = [responder valueForKey:@"inputView"];
    BOOL hasSaved = [objc_getAssociatedObject(responder, kHasSavedInputViewKey) boolValue];

    if (block) {
        if (!hasSaved) {
            objc_setAssociatedObject(responder, kOrigInputViewKey, currentInput, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(responder, kHasSavedInputViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!currentInput || currentInput.frame.size.height > 1.0) {
            [responder setValue:CreateZeroInputView() forKey:@"inputView"];
            if ([responder respondsToSelector:@selector(reloadInputViews)]) {
                [(id)responder reloadInputViews];
            }
        }
    } else if (hasSaved) {
        UIView *orig = objc_getAssociatedObject(responder, kOrigInputViewKey);
        [responder setValue:orig forKey:@"inputView"];
        objc_setAssociatedObject(responder, kOrigInputViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(responder, kHasSavedInputViewKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if ([responder respondsToSelector:@selector(reloadInputViews)]) {
            [(id)responder reloadInputViews];
        }
    }
}

static void ScanAndPatchRespondersInView(UIView *view, BOOL block) {
    if (!view || IsVirtualKeyboardDescendant(view)) return;
    if ([view isKindOfClass:[UITextField class]] || [view isKindOfClass:[UITextView class]]) {
        PatchResponderInputViewForBlocking(view, block);
    }
    for (UIView *sub in view.subviews) {
        ScanAndPatchRespondersInView(sub, block);
    }
}

static void SetSystemKeyboardViewState(UIView *view, BOOL blocked) {
    if (!view || IsVirtualKeyboardDescendant(view)) return;
    if (IsSystemKeyboardObject(view)) {
        view.hidden = blocked;
        view.alpha = blocked ? 0.0 : 1.0;
        view.userInteractionEnabled = !blocked;
    }
    for (UIView *sub in view.subviews) {
        SetSystemKeyboardViewState(sub, blocked);
    }
}

static void SyncSystemKeyboardBlockState(void) {
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];

    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w != gOverlayWindow && ![windows containsObject:w]) {
                        [windows addObject:w];
                    }
                }
            }
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w != gOverlayWindow && ![windows containsObject:w]) {
            [windows addObject:w];
        }
    }
#pragma clang diagnostic pop

    for (UIWindow *w in windows) {
        if (IsSystemKeyboardObject(w)) {
            w.hidden = gBlockSystemKeyboard;
            w.alpha = gBlockSystemKeyboard ? 0.0 : 1.0;
            w.userInteractionEnabled = !gBlockSystemKeyboard;
        }
        SetSystemKeyboardViewState(w, gBlockSystemKeyboard);
        ScanAndPatchRespondersInView(w, gBlockSystemKeyboard);
    }

    if (gTargetInputField) {
        PatchResponderInputViewForBlocking(gTargetInputField, YES);
    }
}

static UIWindow *GetTargetKeyWindow(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w != gOverlayWindow && !IsSystemKeyboardObject(w) && !w.isHidden && w.isKeyWindow) return w;
                }
                for (UIWindow *w in ws.windows) {
                    if (w != gOverlayWindow && !IsSystemKeyboardObject(w) && !w.isHidden) return w;
                }
            }
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    UIWindow *kw = [UIApplication sharedApplication].keyWindow;
    if (kw && kw != gOverlayWindow && !IsSystemKeyboardObject(kw)) return kw;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w != gOverlayWindow && !IsSystemKeyboardObject(w) && !w.isHidden) return w;
    }
#pragma clang diagnostic pop
    return nil;
}

static void EnsureOverlayTop(void) {
    if (!gOverlayWindow) return;
    UIWindow *keyWindow = GetTargetKeyWindow();
    if (@available(iOS 13.0, *)) {
        if (keyWindow && keyWindow.windowScene && gOverlayWindow.windowScene != keyWindow.windowScene) {
            gOverlayWindow.windowScene = keyWindow.windowScene;
        }
    }
    gOverlayWindow.windowLevel = 10000000.0;
    gOverlayWindow.hidden = NO;
    if (gBlockSystemKeyboard) {
        SyncSystemKeyboardBlockState();
    }
}

static void ShowTapPulseAtPoint(CGPoint point) {
    if (gNodes.count > 0) {
        NSInteger idx = gCurrentStepIndex % (NSInteger)gNodes.count;
        if (gNodes[idx].delaySeconds <= 0.001f) return;
    }

    NSTimeInterval now = CACurrentMediaTime();
    if (now - gLastPulseTime < 0.08) return;
    gLastPulseTime = now;

    if (!gOverlayWindow || !gOverlayWindow.rootViewController) return;
    UIView *root = gOverlayWindow.rootViewController.view;
    UIView *pulse = [[UIView alloc] initWithFrame:CGRectMake(point.x - 16.0, point.y - 16.0, 32.0, 32.0)];
    pulse.layer.cornerRadius = 16.0;
    pulse.backgroundColor = [[UIColor yellowColor] colorWithAlphaComponent:0.45];
    pulse.userInteractionEnabled = NO;
    [root addSubview:pulse];

    [UIView animateWithDuration:0.14 animations:^{
        pulse.layer.transform = CATransform3DMakeScale(1.45, 1.45, 1.0);
        pulse.alpha = 0.0;
    } completion:^(BOOL finished) {
        pulse.layer.transform = CATransform3DIdentity;
        [pulse removeFromSuperview];
    }];
}

// ============================================================================
// MARK: - Vietnamese Input & Messenger Send Helper
// ============================================================================
static NSString *ApplyVietnameseToneOrChar(NSString *currentText, NSString *inputChar) {
    if (!gVirtualKbVietnameseMode || !inputChar || inputChar.length == 0) {
        return [(currentText ?: @"") stringByAppendingString:(inputChar ?: @"")];
    }

    NSString *base = currentText ?: @"";
    if (base.length == 0) {
        return inputChar;
    }

    unichar lastCh = [base characterAtIndex:base.length - 1];
    NSString *lastStr = [NSString stringWithCharacters:&lastCh length:1];
    NSString *prefix = [base substringToIndex:base.length - 1];

    NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *telexMap = @{
        @"a": @{@"s": @"á", @"f": @"à", @"r": @"ả", @"x": @"ã", @"j": @"ạ", @"a": @"â", @"w": @"ă"},
        @"A": @{@"s": @"Á", @"f": @"À", @"r": @"Ả", @"x": @"Ã", @"j": @"Ạ", @"a": @"Â", @"w": @"Ă"},
        @"â": @{@"s": @"ấ", @"f": @"ầ", @"r": @"ẩ", @"x": @"ẫ", @"j": @"ậ", @"a": @"a"},
        @"Â": @{@"s": @"Ấ", @"f": @"Ầ", @"r": @"Ẩ", @"x": @"Ẫ", @"j": @"Ậ", @"a": @"A"},
        @"ă": @{@"s": @"ắ", @"f": @"ằ", @"r": @"ẳ", @"x": @"ẵ", @"j": @"ặ", @"w": @"a"},
        @"Ă": @{@"s": @"Ắ", @"f": @"Ằ", @"r": @"Ẳ", @"x": @"Ẵ", @"j": @"Ặ", @"w": @"A"},
        @"e": @{@"s": @"é", @"f": @"è", @"r": @"ẻ", @"x": @"ẽ", @"j": @"ẹ", @"e": @"ê"},
        @"E": @{@"s": @"É", @"f": @"È", @"r": @"Ẻ", @"x": @"Ẽ", @"j": @"Ẹ", @"e": @"Ê"},
        @"ê": @{@"s": @"ế", @"f": @"ề", @"r": @"ể", @"x": @"ễ", @"j": @"ệ", @"e": @"e"},
        @"Ê": @{@"s": @"Ế", @"f": @"Ề", @"r": @"Ể", @"x": @"Ễ", @"j": @"Ệ", @"e": @"E"},
        @"i": @{@"s": @"í", @"f": @"ì", @"r": @"ỉ", @"x": @"ĩ", @"j": @"ị"},
        @"I": @{@"s": @"Í", @"f": @"Ì", @"r": @"Ỉ", @"x": @"Ĩ", @"j": @"Ị"},
        @"o": @{@"s": @"ó", @"f": @"ò", @"r": @"ỏ", @"x": @"õ", @"j": @"ọ", @"o": @"ô", @"w": @"ơ"},
        @"O": @{@"s": @"Ó", @"f": @"Ò", @"r": @"Ỏ", @"x": @"Õ", @"j": @"Ọ", @"o": @"Ô", @"w": @"Ơ"},
        @"ô": @{@"s": @"ố", @"f": @"ồ", @"r": @"ổ", @"x": @"ỗ", @"j": @"ộ", @"o": @"o"},
        @"Ô": @{@"s": @"Ố", @"f": @"Ồ", @"r": @"Ổ", @"x": @"Ỗ", @"j": @"Ộ", @"o": @"O"},
        @"ơ": @{@"s": @"ớ", @"f": @"ờ", @"r": @"ở", @"x": @"ỡ", @"j": @"ợ", @"w": @"o"},
        @"Ơ": @{@"s": @"Ớ", @"f": @"Ờ", @"r": @"Ở", @"x": @"Ỡ", @"j": @"Ợ", @"w": @"O"},
        @"u": @{@"s": @"ú", @"f": @"ù", @"r": @"ủ", @"x": @"ũ", @"j": @"ụ", @"w": @"ư"},
        @"U": @{@"s": @"Ú", @"f": @"Ù", @"r": @"Ủ", @"x": @"Ũ", @"j": @"Ụ", @"w": @"Ư"},
        @"ư": @{@"s": @"ứ", @"f": @"ừ", @"r": @"ử", @"x": @"ữ", @"j": @"ự", @"w": @"u"},
        @"Ư": @{@"s": @"Ứ", @"f": @"Ừ", @"r": @"Ử", @"x": @"Ữ", @"j": @"Ự", @"w": @"U"},
        @"y": @{@"s": @"ý", @"f": @"ỳ", @"r": @"ỷ", @"x": @"ỹ", @"j": @"ỵ"},
        @"Y": @{@"s": @"Ý", @"f": @"Ỳ", @"r": @"Ỷ", @"x": @"Ỹ", @"j": @"Ỵ"},
        @"d": @{@"d": @"đ"},
        @"D": @{@"d": @"Đ"},
        @"đ": @{@"d": @"d"},
        @"Đ": @{@"d": @"D"}
    };

    NSDictionary<NSString *, NSString *> *subMap = telexMap[lastStr];
    if (subMap && subMap[inputChar]) {
        return [prefix stringByAppendingString:subMap[inputChar]];
    }

    return [base stringByAppendingString:inputChar];
}

static UIResponder *FindFirstResponderInView(UIView *view) {
    if (view == gTargetInputField) return nil;
    if (view.isFirstResponder) return view;
    for (UIView *sub in view.subviews) {
        UIResponder *r = FindFirstResponderInView(sub);
        if (r) return r;
    }
    return nil;
}

static UIResponder *FindActiveTextInputResponder(void) {
    UIWindow *kw = GetTargetKeyWindow();
    if (kw) {
        UIResponder *r = FindFirstResponderInView(kw);
        if (r && [r conformsToProtocol:@protocol(UIKeyInput)]) return r;
    }
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w != gOverlayWindow && !IsSystemKeyboardObject(w)) {
                        UIResponder *r = FindFirstResponderInView(w);
                        if (r && [r conformsToProtocol:@protocol(UIKeyInput)]) return r;
                    }
                }
            }
        }
    }
    if (gTargetInputField) {
        return gTargetInputField;
    }
    return nil;
}

static void SyncTextToHostInputIfAny(NSString *fullText) {
    UIResponder *target = FindActiveTextInputResponder();
    if (!target || target == gTargetInputField) return;
    if ([target isKindOfClass:[UITextField class]]) {
        UITextField *tf = (UITextField *)target;
        tf.text = fullText;
        [tf sendActionsForControlEvents:UIControlEventEditingChanged];
    } else if ([target isKindOfClass:[UITextView class]]) {
        UITextView *tv = (UITextView *)target;
        tv.text = fullText;
        if (tv.delegate && [tv.delegate respondsToSelector:@selector(textViewDidChange:)]) {
            [tv.delegate textViewDidChange:tv];
        }
    }
}

static void InsertTextToActiveInput(NSString *text) {
    if (!gTargetInputField && gVirtualKeyboardView) {
        CGFloat w = gVirtualKeyboardView.bounds.size.width;
        gTargetInputField = [[UITextField alloc] initWithFrame:CGRectMake(8, 38, w - 16, 30)];
        gTargetInputField.backgroundColor = [UIColor whiteColor];
        gTargetInputField.textColor = [UIColor blackColor];
        gTargetInputField.font = [UIFont systemFontOfSize:14.0];
        gTargetInputField.layer.cornerRadius = 6.0;
        gTargetInputField.placeholder = @"Gõ tiếng Việt (Telex: aa, aw, ee, oo, ow, uw, dd, s/f/r/x/j)...";
        [gTargetInputField setValue:CreateZeroInputView() forKey:@"inputView"];
        [gVirtualKeyboardView addSubview:gTargetInputField];
    }

    if (gTargetInputField) {
        NSString *current = gTargetInputField.text ?: @"";
        NSString *updated = ApplyVietnameseToneOrChar(current, text);
        gTargetInputField.text = updated;
        [gTargetInputField sendActionsForControlEvents:UIControlEventEditingChanged];
        SyncTextToHostInputIfAny(updated);
    }

    UIResponder *target = FindActiveTextInputResponder();
    if (target && target != gTargetInputField && [target conformsToProtocol:@protocol(UIKeyInput)]) {
        if (![target isKindOfClass:[UITextField class]] && ![target isKindOfClass:[UITextView class]]) {
            [(id<UIKeyInput>)target insertText:text];
        }
    }
}

static void DeleteBackwardActiveInput(void) {
    if (gTargetInputField && gTargetInputField.text.length > 0) {
        NSString *cur = gTargetInputField.text;
        NSString *trimmed = [cur substringToIndex:cur.length - 1];
        gTargetInputField.text = trimmed;
        [gTargetInputField sendActionsForControlEvents:UIControlEventEditingChanged];
        SyncTextToHostInputIfAny(trimmed);
    }

    UIResponder *target = FindActiveTextInputResponder();
    if (target && target != gTargetInputField && [target conformsToProtocol:@protocol(UIKeyInput)]) {
        if (![target isKindOfClass:[UITextField class]] && ![target isKindOfClass:[UITextView class]]) {
            [(id<UIKeyInput>)target deleteBackward];
        }
    }
}

static BOOL TryTriggerSendButtonInView(UIView *view) {
    if (!view || view == gVirtualKeyboardView || view == gMenuView || [view isDescendantOfView:gVirtualKeyboardView]) {
        return NO;
    }

    if ([view isKindOfClass:[UIButton class]] && !view.hidden && view.alpha > 0.05 && view.userInteractionEnabled) {
        UIButton *btn = (UIButton *)view;
        NSString *title = [[btn titleForState:UIControlStateNormal] lowercaseString];
        NSString *accLabel = [[btn accessibilityLabel] lowercaseString];
        NSString *accId = [[btn accessibilityIdentifier] lowercaseString];

        BOOL looksLikeSend = ([title containsString:@"send"] || [title containsString:@"gửi"] ||
                              [accLabel containsString:@"send"] || [accLabel containsString:@"gửi"] ||
                              [accId containsString:@"send"] || [accId containsString:@"composer_send"]);
        if (looksLikeSend) {
            [btn sendActionsForControlEvents:UIControlEventTouchDown];
            [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
            return YES;
        }
    }

    for (UIView *sub in view.subviews) {
        if (TryTriggerSendButtonInView(sub)) {
            return YES;
        }
    }
    return NO;
}

static void TriggerMessengerSend(void) {
    NSString *msgToSend = gTargetInputField.text ?: @"";
    UIResponder *hostTarget = FindActiveTextInputResponder();

    if (hostTarget && hostTarget != gTargetInputField) {
        if ([hostTarget isKindOfClass:[UITextField class]]) {
            UITextField *tf = (UITextField *)hostTarget;
            tf.text = msgToSend;
            [tf sendActionsForControlEvents:UIControlEventEditingChanged];
            if (tf.delegate && [tf.delegate respondsToSelector:@selector(textFieldShouldReturn:)]) {
                [tf.delegate textFieldShouldReturn:tf];
            }
            [tf sendActionsForControlEvents:UIControlEventEditingDidEndOnExit];
        } else if ([hostTarget isKindOfClass:[UITextView class]]) {
            UITextView *tv = (UITextView *)hostTarget;
            tv.text = msgToSend;
            if (tv.delegate && [tv.delegate respondsToSelector:@selector(textViewDidChange:)]) {
                [tv.delegate textViewDidChange:tv];
            }
            if ([tv conformsToProtocol:@protocol(UIKeyInput)]) {
                [(id<UIKeyInput>)tv insertText:@"\n"];
            }
        } else if ([hostTarget conformsToProtocol:@protocol(UIKeyInput)]) {
            [(id<UIKeyInput>)hostTarget insertText:@"\n"];
        }
    }

    UIWindow *kw = GetTargetKeyWindow();
    if (kw) {
        TryTriggerSendButtonInView(kw);
    }

    if (gTargetInputField) {
        gTargetInputField.text = @"";
        [gTargetInputField sendActionsForControlEvents:UIControlEventEditingChanged];
    }
}

// ============================================================================
// MARK: - Touch Simulation (IOHID + Virtual KB + All Controls/Gestures)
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
    gSetInt(finger, 3, 1);
    gSetInt(finger, 4, 1);
    gDispatchEvent(gHIDClient, digitizer);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.001 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        gSetInt(finger, 3, 0);
        gDispatchEvent(gHIDClient, digitizer);
        CFRelease(finger);
        CFRelease(digitizer);
    });

    return YES;
}

static void FireTapOnViewHierarchy(UIView *hitView) {
    UIView *cur = hitView;
    BOOL triggeredControlOrInput = NO;

    while (cur) {
        if ([cur isKindOfClass:[UITextField class]] || [cur isKindOfClass:[UITextView class]]) {
            if (!cur.isFirstResponder) {
                [cur becomeFirstResponder];
            }
            triggeredControlOrInput = YES;
        }
        if ([cur isKindOfClass:[UIControl class]]) {
            UIControl *ctrl = (UIControl *)cur;
            [ctrl sendActionsForControlEvents:UIControlEventTouchDown];
            [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside];
            triggeredControlOrInput = YES;
        }
        cur = cur.superview;
    }

    if (!triggeredControlOrInput) {
        UIView *gCur = hitView;
        while (gCur) {
            for (UIGestureRecognizer *gr in gCur.gestureRecognizers) {
                if (gr.enabled && [gr isKindOfClass:[UITapGestureRecognizer class]]) {
                    gr.state = UIGestureRecognizerStateEnded;
                    return;
                }
            }
            gCur = gCur.superview;
        }
    }
}

static void TapAtPoint(CGPoint point) {
    ShowTapPulseAtPoint(point);

    if (gVirtualKeyboardView && !gVirtualKeyboardView.hidden && gOverlayWindow) {
        CGPoint ptInKb = [gOverlayWindow convertPoint:point toView:gVirtualKeyboardView];
        UIView *kbHit = [gVirtualKeyboardView hitTest:ptInKb withEvent:nil];
        if (kbHit) {
            UIView *cur = kbHit;
            while (cur && cur != gVirtualKeyboardView) {
                if ([cur isKindOfClass:[UIButton class]]) {
                    UIButton *btn = (UIButton *)cur;
                    [btn sendActionsForControlEvents:UIControlEventTouchDown];
                    [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
                    return;
                }
                cur = cur.superview;
            }
            FireTapOnViewHierarchy(kbHit);
            return;
        }
    }

    UIWindow *window = GetTargetKeyWindow();
    if (!window) return;

    TrySimulateIOHIDTap(point);

    CGPoint ptInWindow = [window convertPoint:point fromView:nil];
    UIView *hit = [window hitTest:ptInWindow withEvent:nil];
    if (hit) {
        FireTapOnViewHierarchy(hit);
    }
}

// ============================================================================
// MARK: - Virtual Keyboard Builder (Kích thước chuẩn bàn phím thật + Tiếng Việt + Nút Gửi)
// ============================================================================
static void RebuildVirtualKeyboardKeys(void) {
    if (!gVirtualKeyboardView) return;

    for (UIView *sub in [gVirtualKeyboardView.subviews copy]) {
        if (sub.tag >= 1000) {
            [sub removeFromSuperview];
        }
    }

    CGFloat w = gVirtualKeyboardView.bounds.size.width;
    CGFloat currentY = 74.0;

    if (gVirtualKbVietnameseMode && !gVirtualKbSymbolsMode) {
        NSArray<NSString *> *viQuickKeys = gVirtualKbShiftMode
            ? @[@"Ă", @"Â", @"Đ", @"Ê", @"Ô", @"Ơ", @"Ư", @"Á", @"À", @"Ả", @"Ã", @"Ạ"]
            : @[@"ă", @"â", @"đ", @"ê", @"ô", @"ơ", @"ư", @"á", @"à", @"ả", @"ã", @"ạ"];

        CGFloat qGap = 3.0;
        CGFloat qKeyW = (w - 12.0 - qGap * (viQuickKeys.count - 1)) / viQuickKeys.count;
        CGFloat qKeyH = 28.0;

        for (NSInteger i = 0; i < (NSInteger)viQuickKeys.count; i++) {
            UIButton *qBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            qBtn.tag = 1500 + i;
            qBtn.frame = CGRectMake(6.0 + i * (qKeyW + qGap), currentY, qKeyW, qKeyH);
            [qBtn setTitle:viQuickKeys[i] forState:UIControlStateNormal];
            [qBtn setTitleColor:[UIColor systemYellowColor] forState:UIControlStateNormal];
            qBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
            qBtn.backgroundColor = [UIColor colorWithWhite:0.20 alpha:1.0];
            qBtn.layer.cornerRadius = 5.0;
            [qBtn addTarget:[AutoClickMultiUI class] action:@selector(viToneOrVowelKeyPressed:) forControlEvents:UIControlEventTouchUpInside];
            [gVirtualKeyboardView addSubview:qBtn];
        }
        currentY += qKeyH + 5.0;
    }

    NSArray<NSArray<NSString *> *> *rows = gVirtualKbSymbolsMode ? @[
        @[@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9", @"0"],
        @[@"-", @"/", @":", @";", @"(", @")", @"$", @"&", @"@", @"\""],
        @[@".", @",", @"?", @"!", @"'", @"+", @"=", @"#"]
    ] : @[
        gVirtualKbShiftMode
            ? @[@"Q", @"W", @"E", @"R", @"T", @"Y", @"U", @"I", @"O", @"P"]
            : @[@"q", @"w", @"e", @"r", @"t", @"y", @"u", @"i", @"o", @"p"],
        gVirtualKbShiftMode
            ? @[@"A", @"S", @"D", @"F", @"G", @"H", @"J", @"K", @"L"]
            : @[@"a", @"s", @"d", @"f", @"g", @"h", @"j", @"k", @"l"],
        gVirtualKbShiftMode
            ? @[@"Z", @"X", @"C", @"V", @"B", @"N", @"M"]
            : @[@"z", @"x", @"c", @"v", @"b", @"n", @"m"]
    ];

    CGFloat keyH = 42.0;
    CGFloat rowGap = 8.0;
    CGFloat keyGap = 4.0;

    for (NSInteger r = 0; r < (NSInteger)rows.count; r++) {
        NSArray<NSString *> *keys = rows[r];
        CGFloat totalGap = keyGap * (keys.count - 1);
        CGFloat availW = w - 12.0;
        CGFloat keyW = (availW - totalGap) / keys.count;
        CGFloat rowW = keys.count * keyW + totalGap;
        CGFloat startX = (w - rowW) * 0.5;
        CGFloat y = currentY + r * (keyH + rowGap);

        for (NSInteger c = 0; c < (NSInteger)keys.count; c++) {
            NSString *kStr = keys[c];
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
            btn.tag = 1000 + r * 20 + c;
            btn.frame = CGRectMake(startX + c * (keyW + keyGap), y, keyW, keyH);
            [btn setTitle:kStr forState:UIControlStateNormal];
            [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            btn.titleLabel.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightMedium];
            btn.backgroundColor = [UIColor colorWithWhite:0.32 alpha:1.0];
            btn.layer.cornerRadius = 6.0;
            [btn addTarget:[AutoClickMultiUI class] action:@selector(virtualKeyPressed:) forControlEvents:UIControlEventTouchUpInside];
            [gVirtualKeyboardView addSubview:btn];
        }
    }

    CGFloat bottomY = currentY + rows.count * (keyH + rowGap);
    CGFloat shiftW = 38.0;
    CGFloat modeW = 42.0;
    CGFloat langW = 38.0;
    CGFloat delW = 38.0;
    CGFloat retW = 38.0;
    CGFloat sendW = 54.0;
    CGFloat spaceW = MAX(52.0, w - 12.0 - shiftW - modeW - langW - delW - retW - sendW - 30.0);
    CGFloat curX = 6.0;

    UIButton *shiftBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    shiftBtn.tag = 2000;
    shiftBtn.frame = CGRectMake(curX, bottomY, shiftW, keyH);
    [shiftBtn setTitle:@"⇧" forState:UIControlStateNormal];
    [shiftBtn setTitleColor:(gVirtualKbShiftMode ? [UIColor blackColor] : [UIColor whiteColor]) forState:UIControlStateNormal];
    shiftBtn.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    shiftBtn.backgroundColor = (gVirtualKbShiftMode ? [UIColor whiteColor] : [UIColor colorWithWhite:0.24 alpha:1.0]);
    shiftBtn.layer.cornerRadius = 6.0;
    [shiftBtn addTarget:[AutoClickMultiUI class] action:@selector(toggleVirtualKbShiftAction) forControlEvents:UIControlEventTouchUpInside];
    [gVirtualKeyboardView addSubview:shiftBtn];
    curX += shiftW + 5.0;

    UIButton *modeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    modeBtn.tag = 2001;
    modeBtn.frame = CGRectMake(curX, bottomY, modeW, keyH);
    [modeBtn setTitle:(gVirtualKbSymbolsMode ? @"ABC" : @"123") forState:UIControlStateNormal];
    [modeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    modeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12.0];
    modeBtn.backgroundColor = [UIColor colorWithWhite:0.24 alpha:1.0];
    modeBtn.layer.cornerRadius = 6.0;
    [modeBtn addTarget:[AutoClickMultiUI class] action:@selector(toggleVirtualKbModeAction) forControlEvents:UIControlEventTouchUpInside];
    [gVirtualKeyboardView addSubview:modeBtn];
    curX += modeW + 5.0;

    UIButton *langBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    langBtn.tag = 2005;
    langBtn.frame = CGRectMake(curX, bottomY, langW, keyH);
    [langBtn setTitle:(gVirtualKbVietnameseMode ? @"VI" : @"EN") forState:UIControlStateNormal];
    [langBtn setTitleColor:[UIColor cyanColor] forState:UIControlStateNormal];
    langBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12.0];
    langBtn.backgroundColor = [UIColor colorWithWhite:0.20 alpha:1.0];
    langBtn.layer.cornerRadius = 6.0;
    [langBtn addTarget:[AutoClickMultiUI class] action:@selector(toggleVirtualKbLangAction) forControlEvents:UIControlEventTouchUpInside];
    [gVirtualKeyboardView addSubview:langBtn];
    curX += langW + 5.0;

    UIButton *spaceBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    spaceBtn.tag = 2002;
    spaceBtn.frame = CGRectMake(curX, bottomY, spaceW, keyH);
    [spaceBtn setTitle:(gVirtualKbVietnameseMode ? @"Tiếng Việt" : @"Space") forState:UIControlStateNormal];
    [spaceBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    spaceBtn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    spaceBtn.backgroundColor = [UIColor colorWithWhite:0.36 alpha:1.0];
    spaceBtn.layer.cornerRadius = 6.0;
    [spaceBtn addTarget:[AutoClickMultiUI class] action:@selector(virtualKeyPressed:) forControlEvents:UIControlEventTouchUpInside];
    [gVirtualKeyboardView addSubview:spaceBtn];
    curX += spaceW + 5.0;

    UIButton *delBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    delBtn.tag = 2003;
    delBtn.frame = CGRectMake(curX, bottomY, delW, keyH);
    [delBtn setTitle:@"⌫" forState:UIControlStateNormal];
    [delBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    delBtn.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    delBtn.backgroundColor = [UIColor colorWithWhite:0.24 alpha:1.0];
    delBtn.layer.cornerRadius = 6.0;
    [delBtn addTarget:[AutoClickMultiUI class] action:@selector(backspaceVirtualKbAction) forControlEvents:UIControlEventTouchUpInside];
    [gVirtualKeyboardView addSubview:delBtn];
    curX += delW + 5.0;

    UIButton *retBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    retBtn.tag = 2004;
    retBtn.frame = CGRectMake(curX, bottomY, retW, keyH);
    [retBtn setTitle:@"↵" forState:UIControlStateNormal];
    [retBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    retBtn.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    retBtn.backgroundColor = [UIColor colorWithWhite:0.26 alpha:1.0];
    retBtn.layer.cornerRadius = 6.0;
    [retBtn addTarget:[AutoClickMultiUI class] action:@selector(enterVirtualKbAction) forControlEvents:UIControlEventTouchUpInside];
    [gVirtualKeyboardView addSubview:retBtn];
    curX += retW + 5.0;

    UIButton *sendBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    sendBtn.tag = 2006;
    sendBtn.frame = CGRectMake(curX, bottomY, sendW, keyH);
    [sendBtn setTitle:@"GỬI" forState:UIControlStateNormal];
    [sendBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    sendBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    sendBtn.backgroundColor = [UIColor systemBlueColor];
    sendBtn.layer.cornerRadius = 6.0;
    [sendBtn addTarget:[AutoClickMultiUI class] action:@selector(sendMessengerMessageAction) forControlEvents:UIControlEventTouchUpInside];
    [gVirtualKeyboardView addSubview:sendBtn];
}

static void BuildVirtualKeyboardIfNeeded(void) {
    if (gVirtualKeyboardView || !gOverlayWindow || !gOverlayWindow.rootViewController) return;
    UIView *root = gOverlayWindow.rootViewController.view;
    CGRect b = root.bounds;

    CGFloat w = b.size.width - 6.0;
    CGFloat h = 286.0;
    CGFloat x = 3.0;
    CGFloat y = b.size.height - h - 8.0;

    gVirtualKeyboardView = [[UIView alloc] initWithFrame:CGRectMake(x, y, w, h)];
    gVirtualKeyboardView.backgroundColor = [UIColor colorWithWhite:0.13 alpha:0.98];
    gVirtualKeyboardView.layer.cornerRadius = 12.0;
    gVirtualKeyboardView.layer.borderWidth = 1.2;
    gVirtualKeyboardView.layer.borderColor = [UIColor systemTealColor].CGColor;
    gVirtualKeyboardView.hidden = YES;
    [root addSubview:gVirtualKeyboardView];

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 32.0)];
    header.backgroundColor = [UIColor colorWithWhite:0.20 alpha:1.0];
    header.layer.cornerRadius = 12.0;
    header.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    header.userInteractionEnabled = YES;
    [gVirtualKeyboardView addSubview:header];

    UIPanGestureRecognizer *kbPan = [[UIPanGestureRecognizer alloc] initWithTarget:[AutoClickMultiUI class]
                                                                          action:@selector(handleVirtualKbPan:)];
    [header addGestureRecognizer:kbPan];

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(10, 5, w - 60, 22)];
    lbl.text = @"Bàn phím ảo iOS + Tiếng Việt + Nút GỬI";
    lbl.textColor = [UIColor systemTealColor];
    lbl.font = [UIFont boldSystemFontOfSize:12.0];
    [header addSubview:lbl];

    UIButton *hideBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    hideBtn.frame = CGRectMake(w - 38, 3, 30, 26);
    [hideBtn setTitle:@"✕" forState:UIControlStateNormal];
    [hideBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [hideBtn addTarget:[AutoClickMultiUI class] action:@selector(toggleVirtualKeyboardAction) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:hideBtn];

    gTargetInputField = [[UITextField alloc] initWithFrame:CGRectMake(8, 38, w - 16, 30)];
    gTargetInputField.backgroundColor = [UIColor whiteColor];
    gTargetInputField.textColor = [UIColor blackColor];
    gTargetInputField.font = [UIFont systemFontOfSize:14.0];
    gTargetInputField.layer.cornerRadius = 6.0;
    gTargetInputField.placeholder = @"Gõ nội dung rồi bấm GỬI...";
    [gTargetInputField setValue:CreateZeroInputView() forKey:@"inputView"];
    [gVirtualKeyboardView addSubview:gTargetInputField];

    RebuildVirtualKeyboardKeys();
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
        node.badgeView.hidden = NO;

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
    float waitSec = MAX(0.0001f, node.delaySeconds);

    __block dispatch_block_t block = dispatch_block_create(0, ^{
        if (!gIsRunning || gIsPaused || gNodes.count == 0) return;

        NSInteger idx = gCurrentStepIndex % (NSInteger)gNodes.count;
        ACClickNode *current = gNodes[idx];
        TapAtPoint(current.position);

        gCurrentStepIndex = (idx + 1) % (NSInteger)gNodes.count;
        ScheduleNextNodeStep();
    });

    gPendingStepBlock = block;
    if (waitSec <= 0.0005f) {
        dispatch_async(dispatch_get_main_queue(), block);
    } else {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waitSec * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), block);
    }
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

static void ClearAllNodesToZero(void) {
    for (ACClickNode *n in gNodes) {
        [n.badgeView removeFromSuperview];
    }
    [gNodes removeAllObjects];

    gSelectedNodeIndex = -1;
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
    CGFloat w = MIN(314.0, b.size.width - 20.0);
    CGFloat h = 324.0;
    CGFloat x = (b.size.width - w) * 0.5;
    CGFloat y = 70.0;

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

    gSelectedLabel = [[UILabel alloc] initWithFrame:CGRectMake(14, 86, 114, 22)];
    gSelectedLabel.textColor = [UIColor orangeColor];
    gSelectedLabel.font = [UIFont boldSystemFontOfSize:13.0];
    [gMenuView addSubview:gSelectedLabel];

    gDelayValueLabel = [[UILabel alloc] initWithFrame:CGRectMake(128, 86, w - 142, 22)];
    gDelayValueLabel.textColor = [UIColor whiteColor];
    gDelayValueLabel.font = [UIFont boldSystemFontOfSize:12.0];
    gDelayValueLabel.textAlignment = NSTextAlignmentRight;
    [gMenuView addSubview:gDelayValueLabel];

    UIButton *subSecBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    subSecBtn.frame = CGRectMake(14, 114, 56, 30);
    subSecBtn.tag = -1;
    [subSecBtn setTitle:@"-0.0001" forState:UIControlStateNormal];
    [subSecBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    subSecBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    subSecBtn.backgroundColor = [UIColor darkGrayColor];
    subSecBtn.layer.cornerRadius = 6.0;
    [subSecBtn addTarget:[AutoClickMultiUI class] action:@selector(stepDelayAction:) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:subSecBtn];

    gDelaySlider = [[UISlider alloc] initWithFrame:CGRectMake(74, 114, w - 148, 30)];
    gDelaySlider.minimumValue = 0.0001f;
    gDelaySlider.maximumValue = 10.0f;
    [gDelaySlider addTarget:[AutoClickMultiUI class] action:@selector(delaySliderChanged:) forControlEvents:UIControlEventValueChanged];
    [gMenuView addSubview:gDelaySlider];

    UIButton *addSecBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    addSecBtn.frame = CGRectMake(w - 70, 114, 56, 30);
    addSecBtn.tag = 1;
    [addSecBtn setTitle:@"+0.0001" forState:UIControlStateNormal];
    [addSecBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    addSecBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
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

    CGFloat toggleW = (w - 28.0 - 8.0) * 0.5;
    gBlockRealKbBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    gBlockRealKbBtn.frame = CGRectMake(14, 204, toggleW, 36);
    [gBlockRealKbBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    gBlockRealKbBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    gBlockRealKbBtn.layer.cornerRadius = 8.0;
    [gBlockRealKbBtn addTarget:[AutoClickMultiUI class] action:@selector(toggleBlockSystemKeyboardAction) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:gBlockRealKbBtn];

    gVirtualKbBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    gVirtualKbBtn.frame = CGRectMake(22 + toggleW, 204, toggleW, 36);
    [gVirtualKbBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    gVirtualKbBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    gVirtualKbBtn.layer.cornerRadius = 8.0;
    [gVirtualKbBtn addTarget:[AutoClickMultiUI class] action:@selector(toggleVirtualKeyboardAction) forControlEvents:UIControlEventTouchUpInside];
    [gMenuView addSubview:gVirtualKbBtn];

    UILabel *hintLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 248, w - 24, 66)];
    hintLbl.text = @"• Delay mỗi nút: 0.0001s - 10.0000s • DỪNG luôn về #1\n• Bàn phím ảo cỡ chuẩn iOS + Tiếng Việt + Nút GỬI";
    hintLbl.textColor = [UIColor lightGrayColor];
    hintLbl.font = [UIFont systemFontOfSize:11.0];
    hintLbl.numberOfLines = 2;
    hintLbl.textAlignment = NSTextAlignmentCenter;
    [gMenuView addSubview:hintLbl];

    [AutoClickMultiUI refreshMenuUI];
}

static void CreateOverlayWindow(void) {
    if (gOverlayWindow) {
        EnsureOverlayTop();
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
    gOverlayWindow.windowLevel = 10000000.0;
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

    ClearAllNodesToZero();
    BuildMenuViewIfNeeded();
    BuildVirtualKeyboardIfNeeded();
    EnsureOverlayTop();
}

// ============================================================================
// MARK: - AutoClickMultiUI Implementation
// ============================================================================
@implementation AutoClickMultiUI

+ (void)raiseOverlayTop {
    EnsureOverlayTop();
}

+ (void)handleFloatingPan:(UIPanGestureRecognizer *)g {
    EnsureOverlayTop();
    if (!gFloatingBtn || !gFloatingBtn.superview) return;
    CGPoint p = [g translationInView:gFloatingBtn.superview];
    gFloatingBtn.center = CGPointMake(gFloatingBtn.center.x + p.x, gFloatingBtn.center.y + p.y);
    [g setTranslation:(CGPoint){0, 0} inView:gFloatingBtn.superview];
}

+ (void)handleFloatingTap:(UITapGestureRecognizer *)g {
    EnsureOverlayTop();
    BuildMenuViewIfNeeded();
    if (!gMenuView) return;
    gMenuView.hidden = !gMenuView.hidden;
    if (!gMenuView.hidden) {
        [gMenuView.superview bringSubviewToFront:gMenuView];
        for (ACClickNode *n in gNodes) {
            [n.badgeView.superview bringSubviewToFront:n.badgeView];
        }
        [self refreshMenuUI];
    }
}

+ (void)handleMenuPan:(UIPanGestureRecognizer *)g {
    EnsureOverlayTop();
    if (!gMenuView || !gMenuView.superview) return;
    CGPoint p = [g translationInView:gMenuView.superview];
    gMenuView.center = CGPointMake(gMenuView.center.x + p.x, gMenuView.center.y + p.y);
    [g setTranslation:(CGPoint){0, 0} inView:gMenuView.superview];
}

+ (void)handleVirtualKbPan:(UIPanGestureRecognizer *)g {
    EnsureOverlayTop();
    if (!gVirtualKeyboardView || !gVirtualKeyboardView.superview) return;
    CGPoint p = [g translationInView:gVirtualKeyboardView.superview];
    gVirtualKeyboardView.center = CGPointMake(gVirtualKeyboardView.center.x + p.x,
                                              gVirtualKeyboardView.center.y + p.y);
    [g setTranslation:(CGPoint){0, 0} inView:gVirtualKeyboardView.superview];
}

+ (void)handleNodePan:(UIPanGestureRecognizer *)g {
    EnsureOverlayTop();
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

    [g.view.superview bringSubviewToFront:g.view];
    UpdateNodeVisuals();
    [self refreshMenuUI];
}

+ (void)handleNodeTap:(UITapGestureRecognizer *)g {
    EnsureOverlayTop();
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
                              MIN(b.size.height - 80.0, b.size.height * 0.35 + offset));

    float defaultDelay = 0.0001f;
    if (gSelectedNodeIndex >= 0 && gSelectedNodeIndex < (NSInteger)gNodes.count) {
        defaultDelay = gNodes[gSelectedNodeIndex].delaySeconds;
    }

    CreateNodeAtIndex(newIdx, pos, defaultDelay);
    gSelectedNodeIndex = newIdx;
    UpdateNodeVisuals();
    [self refreshMenuUI];
}

+ (void)removeNodeAction {
    if (gNodes.count == 0) return;
    ACClickNode *last = [gNodes lastObject];
    [last.badgeView removeFromSuperview];
    [gNodes removeLastObject];

    if (gNodes.count == 0) {
        gIsRunning = NO;
        gIsPaused = NO;
        gSelectedNodeIndex = -1;
        gCurrentStepIndex = 0;
        CancelPendingStep();
    } else {
        if (gSelectedNodeIndex >= (NSInteger)gNodes.count) {
            gSelectedNodeIndex = (NSInteger)gNodes.count - 1;
        }
        if (gCurrentStepIndex >= (NSInteger)gNodes.count) {
            gCurrentStepIndex = 0;
        }
    }
    UpdateNodeVisuals();
    [self refreshMenuUI];
}

+ (void)stepDelayAction:(UIButton *)sender {
    if (gNodes.count == 0 || gSelectedNodeIndex < 0 || gSelectedNodeIndex >= (NSInteger)gNodes.count) return;
    float delta = (sender.tag > 0) ? 0.0001f : -0.0001f;
    float val = gNodes[gSelectedNodeIndex].delaySeconds + delta;
    val = roundf(val * 10000.0f) / 10000.0f;
    val = MIN(10.0f, MAX(0.0001f, val));
    gNodes[gSelectedNodeIndex].delaySeconds = val;
    [self refreshMenuUI];
}

+ (void)delaySliderChanged:(UISlider *)s {
    if (gNodes.count == 0 || gSelectedNodeIndex < 0 || gSelectedNodeIndex >= (NSInteger)gNodes.count) return;
    float val = roundf(s.value * 10000.0f) / 10000.0f;
    val = MIN(10.0f, MAX(0.0001f, val));
    gNodes[gSelectedNodeIndex].delaySeconds = val;
    [self refreshMenuUI];
}

+ (void)togglePlayPauseAction {
    if (gNodes.count == 0) return;

    if (!gIsRunning) {
        gIsRunning = YES;
        gIsPaused = NO;
        gCurrentStepIndex = 0;
        gSelectedNodeIndex = 0;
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
    gSelectedNodeIndex = (gNodes.count > 0) ? 0 : -1;
    CancelPendingStep();
    UpdateNodeVisuals();
    [self refreshMenuUI];
}

+ (void)resetAllAction {
    gIsRunning = NO;
    gIsPaused = NO;
    gCurrentStepIndex = 0;
    CancelPendingStep();
    ClearAllNodesToZero();
    [self refreshMenuUI];
}

+ (void)toggleBlockSystemKeyboardAction {
    gBlockSystemKeyboard = !gBlockSystemKeyboard;
    SyncSystemKeyboardBlockState();
    if (gBlockSystemKeyboard) {
        UIResponder *active = FindActiveTextInputResponder();
        if (active && !IsVirtualKeyboardDescendant(active)) {
            PatchResponderInputViewForBlocking(active, YES);
        }
    }
    EnsureOverlayTop();
    [self refreshMenuUI];
}

+ (void)toggleVirtualKeyboardAction {
    BuildVirtualKeyboardIfNeeded();
    if (!gVirtualKeyboardView) return;
    gVirtualKeyboardView.hidden = !gVirtualKeyboardView.hidden;
    if (!gVirtualKeyboardView.hidden) {
        PatchResponderInputViewForBlocking(gTargetInputField, YES);
        [gVirtualKeyboardView.superview bringSubviewToFront:gVirtualKeyboardView];
        for (ACClickNode *n in gNodes) {
            [n.badgeView.superview bringSubviewToFront:n.badgeView];
        }
        [gVirtualKeyboardView.superview bringSubviewToFront:gFloatingBtn];
        if (gMenuView && !gMenuView.hidden) {
            [gMenuView.superview bringSubviewToFront:gMenuView];
        }
    }
    EnsureOverlayTop();
    [self refreshMenuUI];
}

+ (void)virtualKeyPressed:(UIButton *)sender {
    NSString *title = [sender titleForState:UIControlStateNormal];
    if (!title) return;
    if ([title containsString:@"Tiếng Việt"] || [title isEqualToString:@"Space"]) {
        InsertTextToActiveInput(@" ");
    } else {
        InsertTextToActiveInput(title);
    }
    if (gVirtualKbShiftMode) {
        gVirtualKbShiftMode = NO;
        RebuildVirtualKeyboardKeys();
    }
}

+ (void)viToneOrVowelKeyPressed:(UIButton *)sender {
    NSString *title = [sender titleForState:UIControlStateNormal];
    if (!title) return;
    InsertTextToActiveInput(title);
    if (gVirtualKbShiftMode) {
        gVirtualKbShiftMode = NO;
        RebuildVirtualKeyboardKeys();
    }
}

+ (void)toggleVirtualKbLangAction {
    gVirtualKbVietnameseMode = !gVirtualKbVietnameseMode;
    RebuildVirtualKeyboardKeys();
}

+ (void)toggleVirtualKbShiftAction {
    gVirtualKbShiftMode = !gVirtualKbShiftMode;
    RebuildVirtualKeyboardKeys();
}

+ (void)toggleVirtualKbModeAction {
    gVirtualKbSymbolsMode = !gVirtualKbSymbolsMode;
    RebuildVirtualKeyboardKeys();
    for (ACClickNode *n in gNodes) {
        [n.badgeView.superview bringSubviewToFront:n.badgeView];
    }
}

+ (void)backspaceVirtualKbAction {
    DeleteBackwardActiveInput();
}

+ (void)enterVirtualKbAction {
    InsertTextToActiveInput(@"\n");
}

+ (void)sendMessengerMessageAction {
    TriggerMessengerSend();
}

+ (void)refreshMenuUI {
    if (!gMenuView) return;
    gCountLabel.text = [NSString stringWithFormat:@"Nút: %lu / %ld",
                        (unsigned long)gNodes.count, (long)kMaxClickNodes];

    if (gNodes.count > 0 && gSelectedNodeIndex >= 0 && gSelectedNodeIndex < (NSInteger)gNodes.count) {
        ACClickNode *sel = gNodes[gSelectedNodeIndex];
        gSelectedLabel.text = [NSString stringWithFormat:@"Đang chọn: #%ld", (long)sel.index];
        gDelayValueLabel.text = [NSString stringWithFormat:@"Giây: %.4fs", sel.delaySeconds];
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

    if (gBlockRealKbBtn) {
        if (gBlockSystemKeyboard) {
            [gBlockRealKbBtn setTitle:@"CHẶN PHÍM THẬT: ON" forState:UIControlStateNormal];
            gBlockRealKbBtn.backgroundColor = [UIColor systemOrangeColor];
        } else {
            [gBlockRealKbBtn setTitle:@"CHẶN PHÍM THẬT: OFF" forState:UIControlStateNormal];
            gBlockRealKbBtn.backgroundColor = [UIColor darkGrayColor];
        }
    }

    if (gVirtualKbBtn) {
        BOOL vKbVisible = (gVirtualKeyboardView && !gVirtualKeyboardView.hidden);
        if (vKbVisible) {
            [gVirtualKbBtn setTitle:@"PHÍM ẢO: ON" forState:UIControlStateNormal];
            gVirtualKbBtn.backgroundColor = [UIColor systemTealColor];
        } else {
            [gVirtualKbBtn setTitle:@"PHÍM ẢO: OFF" forState:UIControlStateNormal];
            gVirtualKbBtn.backgroundColor = [UIColor darkGrayColor];
        }
    }
}

@end

// ============================================================
// MARK: - Safe Method Swizzling for -[UIWindow makeKeyAndVisible] & -[UIResponder becomeFirstResponder]
// ============================================================
static void SwizzleWindowAndResponderHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class winCls = [UIWindow class];
        SEL winSel = @selector(makeKeyAndVisible);
        Method winMethod = class_getInstanceMethod(winCls, winSel);
        if (winMethod) {
            IMP originalIMP = method_getImplementation(winMethod);
            typedef void (*MakeKeyVisibleIMP)(id, SEL);
            MakeKeyVisibleIMP origFunc = (MakeKeyVisibleIMP)originalIMP;

            IMP newIMP = imp_implementationWithBlock(^(UIWindow *selfObj) {
                if (gBlockSystemKeyboard && IsSystemKeyboardObject(selfObj)) {
                    selfObj.hidden = YES;
                    selfObj.alpha = 0.0;
                    selfObj.userInteractionEnabled = NO;
                    SyncSystemKeyboardBlockState();
                    return;
                }

                origFunc(selfObj, winSel);
                if (!gOverlayWindow && selfObj != gOverlayWindow && !IsSystemKeyboardObject(selfObj)) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        CreateOverlayWindow();
                    });
                } else {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        EnsureOverlayTop();
                    });
                }
            });

            method_setImplementation(winMethod, newIMP);
        }

        Class respCls = [UIResponder class];
        SEL respSel = @selector(becomeFirstResponder);
        Method respMethod = class_getInstanceMethod(respCls, respSel);
        if (respMethod) {
            IMP origRespIMP = method_getImplementation(respMethod);
            typedef BOOL (*BecomeFirstResponderIMP)(id, SEL);
            BecomeFirstResponderIMP origRespFunc = (BecomeFirstResponderIMP)origRespIMP;

            IMP newRespIMP = imp_implementationWithBlock(^(UIResponder *selfObj) {
                if (selfObj == gTargetInputField || (gBlockSystemKeyboard && !IsVirtualKeyboardDescendant(selfObj))) {
                    PatchResponderInputViewForBlocking(selfObj, YES);
                }
                BOOL res = origRespFunc(selfObj, respSel);
                if (gBlockSystemKeyboard && !IsVirtualKeyboardDescendant(selfObj)) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        SyncSystemKeyboardBlockState();
                    });
                }
                return res;
            });

            method_setImplementation(respMethod, newRespIMP);
        }
    });
}

// ============================================================================
// MARK: - Constructor Entry Point
// ============================================================================
__attribute__((constructor))
static void AutoClickMultiDylibInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        SwizzleWindowAndResponderHooks();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            CreateOverlayWindow();
        });
    });
}
