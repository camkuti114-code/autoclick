#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// ==========================================
// 1. Cấu hình & Lưu trữ (NSUserDefaults)
// ==========================================
static NSString * const kZHEnabledKey    = @"ZH_enabled";
static NSString * const kZHHeartCountKey = @"ZH_heartCount";

static UIView *zh_menuCardView = nil;
static UIButton *zh_floatingBtn = nil;
static UITextField *zh_liveCountField = nil;
static UILabel *zh_liveInfoLabel = nil;

static NSInteger zh_getHeartPerTap(void) {
    NSInteger v = [[NSUserDefaults standardUserDefaults] integerForKey:kZHHeartCountKey];
    return v > 0 ? v : 100;
}

static void zh_setHeartPerTap(NSInteger count) {
    if (count < 1) count = 1;
    if (count > 100000) count = 100000;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:count forKey:kZHHeartCountKey];
    [ud setBool:YES forKey:kZHEnabledKey];
    [ud synchronize];
}

static BOOL zh_isEnabled(void) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kZHEnabledKey];
    if (!v) return YES;
    return [v boolValue];
}

static void zh_setEnabled(BOOL enabled) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:enabled forKey:kZHEnabledKey];
    [ud synchronize];
}

// ==========================================
// 2. Lấy Window Hoạt Động Tốt Nhất
// ==========================================
static UIWindow *zh_activeWindow(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow && !w.hidden && w.bounds.size.width > 0) {
                    return w;
                }
            }
            for (UIWindow *w in ws.windows) {
                if (!w.hidden && w.bounds.size.width > 0) {
                    return w;
                }
            }
        }
    }

    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (!w.hidden && w.bounds.size.width > 0) {
            return w;
        }
    }

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return [UIApplication sharedApplication].keyWindow;
#pragma clang diagnostic pop
}

// ==========================================
// 3. Handler Cho Nút Nổi & Menu Kéo Thả Được
// ==========================================
@interface ZHMenuController : NSObject <UITextFieldDelegate>
+ (instancetype)shared;
- (void)toggleMenu;
- (void)closeMenu;
- (void)saveCount;
- (void)switchToggled:(UISwitch *)sender;
- (void)presetClicked:(UIButton *)sender;
- (void)handleDragButton:(UIPanGestureRecognizer *)pan;
- (void)handleDragMenu:(UIPanGestureRecognizer *)pan;
@end

@implementation ZHMenuController

+ (instancetype)shared {
    static ZHMenuController *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[ZHMenuController alloc] init];
    });
    return inst;
}

- (void)zh_refreshStatus {
    if (!zh_liveInfoLabel) return;
    if (zh_isEnabled()) {
        zh_liveInfoLabel.text = [NSString stringWithFormat:@"Bật • 1 nhấp = %ld tim", (long)zh_getHeartPerTap()];
        zh_liveInfoLabel.textColor = [UIColor systemGreenColor];
    } else {
        zh_liveInfoLabel.text = @"Đang tắt";
        zh_liveInfoLabel.textColor = [UIColor systemOrangeColor];
    }
}

- (void)toggleMenu {
    UIWindow *host = zh_activeWindow();
    if (!host) return;

    if (zh_menuCardView && zh_menuCardView.superview == host) {
        BOOL nextHidden = !zh_menuCardView.hidden;
        zh_menuCardView.hidden = nextHidden;
        if (!nextHidden) {
            zh_liveCountField.text = [NSString stringWithFormat:@"%ld", (long)zh_getHeartPerTap()];
            [self zh_refreshStatus];
            [host bringSubviewToFront:zh_menuCardView];
        }
        return;
    }

    [zh_menuCardView removeFromSuperview];
    zh_menuCardView = nil;

    CGFloat cardW = MIN(310.0, host.bounds.size.width - 32.0);
    CGFloat cardH = 292.0;
    CGFloat startX = (host.bounds.size.width - cardW) * 0.5;
    CGFloat startY = 130.0;

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(startX, startY, cardW, cardH)];
    card.backgroundColor = [UIColor colorWithRed:0.11 green:0.12 blue:0.15 alpha:0.97];
    card.layer.cornerRadius = 16.0;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.45;
    card.layer.shadowRadius = 12.0;
    card.layer.shadowOffset = CGSizeMake(0, 6);

    // Thanh tiêu đề kéo di chuyển menu
    UIView *dragBar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, cardW, 46)];
    dragBar.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    dragBar.layer.cornerRadius = 16.0;
    dragBar.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(14, 0, cardW - 84, 46)];
    title.text = @"❤️ Tim / Lần Nhấp (Kéo tôi)";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:15];
    [dragBar addSubview:title];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(cardW - 65, 7, 51, 31)];
    sw.on = zh_isEnabled();
    [sw addTarget:self action:@selector(switchToggled:) forControlEvents:UIControlEventValueChanged];
    [dragBar addSubview:sw];

    UIPanGestureRecognizer *menuPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDragMenu:)];
    [dragBar addGestureRecognizer:menuPan];
    [card addSubview:dragBar];

    // Ô nhập số tim cho 1 lần nhấp
    UITextField *tf = [[UITextField alloc] initWithFrame:CGRectMake(16, 58, cardW - 32, 44)];
    tf.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    tf.textColor = [UIColor whiteColor];
    tf.placeholder = @"Nhập số tim (vd: 100)";
    tf.keyboardType = UIKeyboardTypeNumberPad;
    tf.textAlignment = NSTextAlignmentCenter;
    tf.font = [UIFont monospacedDigitSystemFontOfSize:20 weight:UIFontWeightBold];
    tf.layer.cornerRadius = 10.0;
    tf.layer.borderWidth = 1.0;
    tf.layer.borderColor = [UIColor systemBlueColor].CGColor;
    tf.text = [NSString stringWithFormat:@"%ld", (long)zh_getHeartPerTap()];
    tf.delegate = self;
    [card addSubview:tf];
    zh_liveCountField = tf;

    // Nút chọn nhanh
    NSArray<NSNumber *> *presets = @[@100, @500, @1000, @5000];
    CGFloat gap = 8.0;
    CGFloat pBtnW = (cardW - 32.0 - gap * (presets.count - 1)) / presets.count;
    for (NSUInteger i = 0; i < presets.count; i++) {
        NSInteger val = presets[i].integerValue;
        UIButton *pb = [UIButton buttonWithType:UIButtonTypeSystem];
        pb.frame = CGRectMake(16 + i * (pBtnW + gap), 112, pBtnW, 32);
        pb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
        [pb setTitle:[NSString stringWithFormat:@"%ld", (long)val] forState:UIControlStateNormal];
        [pb setTitleColor:[UIColor systemTealColor] forState:UIControlStateNormal];
        pb.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        pb.layer.cornerRadius = 8.0;
        pb.tag = val;
        [pb addTarget:self action:@selector(presetClicked:) forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:pb];
    }

    // Dòng trạng thái
    UILabel *info = [[UILabel alloc] initWithFrame:CGRectMake(16, 152, cardW - 32, 24)];
    info.textAlignment = NSTextAlignmentCenter;
    info.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [card addSubview:info];
    zh_liveInfoLabel = info;
    [self zh_refreshStatus];

    // Nút Lưu
    UIButton *saveBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    saveBtn.frame = CGRectMake(16, 186, cardW - 32, 42);
    saveBtn.backgroundColor = [UIColor systemBlueColor];
    [saveBtn setTitle:@"💾 Lưu số tim" forState:UIControlStateNormal];
    [saveBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    saveBtn.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    saveBtn.layer.cornerRadius = 10.0;
    [saveBtn addTarget:self action:@selector(saveCount) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:saveBtn];

    // Nút Ẩn menu
    UIButton *hideBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    hideBtn.frame = CGRectMake(16, 236, cardW - 32, 38);
    hideBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    [hideBtn setTitle:@"Ẩn menu" forState:UIControlStateNormal];
    [hideBtn setTitleColor:[UIColor lightGrayColor] forState:UIControlStateNormal];
    hideBtn.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    hideBtn.layer.cornerRadius = 10.0;
    [hideBtn addTarget:self action:@selector(closeMenu) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:hideBtn];

    [host addSubview:card];
    zh_menuCardView = card;
}

- (void)closeMenu {
    [zh_menuCardView endEditing:YES];
    zh_menuCardView.hidden = YES;
}

- (void)saveCount {
    [zh_menuCardView endEditing:YES];
    NSInteger val = [zh_liveCountField.text integerValue];
    zh_setHeartPerTap(val);
    zh_liveCountField.text = [NSString stringWithFormat:@"%ld", (long)zh_getHeartPerTap()];
    [self zh_refreshStatus];
}

- (void)switchToggled:(UISwitch *)sender {
    zh_setEnabled(sender.isOn);
    [self zh_refreshStatus];
}

- (void)presetClicked:(UIButton *)sender {
    zh_liveCountField.text = [NSString stringWithFormat:@"%ld", (long)sender.tag];
    zh_setHeartPerTap(sender.tag);
    [self zh_refreshStatus];
}

- (void)handleDragMenu:(UIPanGestureRecognizer *)pan {
    UIView *card = zh_menuCardView;
    UIView *superview = card.superview;
    if (!card || !superview) return;

    CGPoint delta = [pan translationInView:superview];
    CGFloat halfW = card.bounds.size.width * 0.5;
    CGFloat halfH = card.bounds.size.height * 0.5;

    CGFloat nx = card.center.x + delta.x;
    CGFloat ny = card.center.y + delta.y;

    if (nx < halfW + 6.0) nx = halfW + 6.0;
    if (nx > superview.bounds.size.width - halfW - 6.0) nx = superview.bounds.size.width - halfW - 6.0;
    if (ny < halfH + 36.0) ny = halfH + 36.0;
    if (ny > superview.bounds.size.height - halfH - 36.0) ny = superview.bounds.size.height - halfH - 36.0;

    card.center = CGPointMake(nx, ny);
    [pan setTranslation:CGPointMake(0.0, 0.0) inView:superview];
}

- (void)handleDragButton:(UIPanGestureRecognizer *)pan {
    UIView *btn = pan.view;
    UIView *superview = btn.superview;
    if (!btn || !superview) return;

    CGPoint delta = [pan translationInView:superview];
    CGFloat halfW = btn.bounds.size.width * 0.5;
    CGFloat halfH = btn.bounds.size.height * 0.5;

    CGFloat nx = btn.center.x + delta.x;
    CGFloat ny = btn.center.y + delta.y;

    if (nx < halfW + 6.0) nx = halfW + 6.0;
    if (nx > superview.bounds.size.width - halfW - 6.0) nx = superview.bounds.size.width - halfW - 6.0;
    if (ny < halfH + 36.0) ny = halfH + 36.0;
    if (ny > superview.bounds.size.height - halfH - 36.0) ny = superview.bounds.size.height - halfH - 36.0;

    btn.center = CGPointMake(nx, ny);
    [pan setTranslation:CGPointMake(0.0, 0.0) inView:superview];
}

- (BOOL)textField:(UITextField *)textField shouldChangeCharactersInRange:(NSRange)range replacementString:(NSString *)string {
    if (string.length == 0) return YES;
    NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
    return [string rangeOfCharacterFromSet:digits].location != NSNotFound;
}

@end

// ==========================================
// 4. Đảm Bảo Nút Nổi Luôn Xuất Hiện & Kéo Được
// ==========================================
static void zh_ensureFloatingButtonNow(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            zh_ensureFloatingButtonNow();
        });
        return;
    }

    UIWindow *host = zh_activeWindow();
    if (!host) return;

    if (zh_floatingBtn && zh_floatingBtn.superview == host) {
        [host bringSubviewToFront:zh_floatingBtn];
        if (zh_menuCardView && zh_menuCardView.superview == host && !zh_menuCardView.hidden) {
            [host bringSubviewToFront:zh_menuCardView];
        }
        return;
    }

    [zh_floatingBtn removeFromSuperview];

    CGFloat w = host.bounds.size.width;
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.frame = CGRectMake(w - 68.0, 100.0, 52.0, 52.0);
    btn.backgroundColor = [UIColor colorWithRed:0.0 green:0.48 blue:1.0 alpha:0.95];
    btn.layer.cornerRadius = 26.0;
    btn.layer.shadowColor = [UIColor blackColor].CGColor;
    btn.layer.shadowOpacity = 0.4;
    btn.layer.shadowRadius = 6.0;
    btn.layer.shadowOffset = CGSizeMake(0, 3);
    [btn setTitle:@"❤️" forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:24];

    [btn addTarget:[ZHMenuController shared] action:@selector(toggleMenu) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:[ZHMenuController shared] action:@selector(handleDragButton:)];
    [btn addGestureRecognizer:pan];

    [host addSubview:btn];
    zh_floatingBtn = btn;

    if (zh_menuCardView && zh_menuCardView.superview != host) {
        [zh_menuCardView removeFromSuperview];
        [host addSubview:zh_menuCardView];
    }
}

static void zh_startOverlayWatcher(void) {
    zh_ensureFloatingButtonNow();

    __block int ticks = 0;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), (uint64_t)(2.0 * NSEC_PER_SEC), (uint64_t)(0.3 * NSEC_PER_SEC));
    dispatch_source_set_event_handler(timer, ^{
        zh_ensureFloatingButtonNow();
        ticks++;
        if (ticks >= 30) {
            dispatch_source_cancel(timer);
        }
    });
    dispatch_resume(timer);
}

__attribute__((constructor))
static void zh_entry(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        zh_startOverlayWatcher();
    });
}
