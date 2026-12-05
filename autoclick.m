#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

// ==========================================
// 1. Cấu hình & Lưu trữ (NSUserDefaults)
// ==========================================
static NSString * const kZHEnabledKey    = @"ZH_enabled";
static NSString * const kZHHeartCountKey = @"ZH_heartCount";

static UIWindow *zh_menuWindow = nil;
static __weak UIButton *zh_floatingButton = nil;

static NSInteger zh_getHeartCount(void) {
    NSInteger v = [[NSUserDefaults standardUserDefaults] integerForKey:kZHHeartCountKey];
    return v > 0 ? v : 1000;
}

static void zh_setHeartCount(NSInteger count) {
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
// 2. Giao diện Menu Chỉnh Số Tim
// ==========================================
@interface ZHMenuViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) UITextField *countField;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, strong) UILabel *statusLabel;
@end

@implementation ZHMenuViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.95];

    CGFloat w = self.view.bounds.size.width;
    CGFloat pad = 24.0;
    CGFloat contentW = w - pad * 2;

    // Tiêu đề
    UILabel *titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(pad, 70, contentW, 36)];
    titleLabel.text = @"❤️ Zalo Heart Menu";
    titleLabel.textColor = [UIColor whiteColor];
    titleLabel.font = [UIFont boldSystemFontOfSize:24];
    titleLabel.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:titleLabel];

    // Dòng bật/tắt tweak
    UILabel *switchTitle = [[UILabel alloc] initWithFrame:CGRectMake(pad, 130, contentW - 70, 34)];
    switchTitle.text = @"Bật chỉnh số tim:";
    switchTitle.textColor = [UIColor colorWithWhite:0.9 alpha:1.0];
    switchTitle.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    [self.view addSubview:switchTitle];

    self.enableSwitch = [[UISwitch alloc] initWithFrame:CGRectMake(w - pad - 51, 132, 51, 31)];
    self.enableSwitch.on = zh_isEnabled();
    [self.enableSwitch addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:self.enableSwitch];

    // Nhãn nhập số tim
    UILabel *countLabel = [[UILabel alloc] initWithFrame:CGRectMake(pad, 185, contentW, 28)];
    countLabel.text = @"Số tim mỗi tin nhắn (1 - 100.000):";
    countLabel.textColor = [UIColor lightGrayColor];
    countLabel.font = [UIFont systemFontOfSize:15];
    [self.view addSubview:countLabel];

    // Ô nhập số tim
    self.countField = [[UITextField alloc] initWithFrame:CGRectMake(pad, 222, contentW, 52)];
    self.countField.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];
    self.countField.textColor = [UIColor whiteColor];
    self.countField.layer.cornerRadius = 12;
    self.countField.layer.borderWidth = 1.0;
    self.countField.layer.borderColor = [UIColor colorWithWhite:0.3 alpha:1.0].CGColor;
    self.countField.keyboardType = UIKeyboardTypeNumberPad;
    self.countField.textAlignment = NSTextAlignmentCenter;
    self.countField.font = [UIFont monospacedDigitSystemFontOfSize:22 weight:UIFontWeightBold];
    self.countField.text = [NSString stringWithFormat:@"%ld", (long)zh_getHeartCount()];
    self.countField.delegate = self;
    [self.view addSubview:self.countField];

    // Nút chọn nhanh preset
    NSArray<NSNumber *> *presets = @[@100, @999, @5000, @99999];
    CGFloat spacing = 10.0;
    CGFloat btnW = (contentW - spacing * (presets.count - 1)) / presets.count;

    for (NSUInteger i = 0; i < presets.count; i++) {
        NSInteger val = presets[i].integerValue;
        UIButton *pBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        pBtn.frame = CGRectMake(pad + i * (btnW + spacing), 286, btnW, 38);
        pBtn.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1.0];
        [pBtn setTitle:[NSString stringWithFormat:@"%ld", (long)val] forState:UIControlStateNormal];
        [pBtn setTitleColor:[UIColor systemTealColor] forState:UIControlStateNormal];
        pBtn.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        pBtn.layer.cornerRadius = 8;
        pBtn.tag = val;
        [pBtn addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:pBtn];
    }

    // Trạng thái hiện tại
    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(pad, 338, contentW, 24)];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.font = [UIFont systemFontOfSize:14];
    [self zh_refreshStatusLabel];
    [self.view addSubview:self.statusLabel];

    // Nút Lưu
    UIButton *saveBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    saveBtn.frame = CGRectMake(pad, 380, contentW, 50);
    saveBtn.backgroundColor = [UIColor systemBlueColor];
    [saveBtn setTitle:@"💾 Lưu cấu hình" forState:UIControlStateNormal];
    [saveBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    saveBtn.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    saveBtn.layer.cornerRadius = 12;
    [saveBtn addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:saveBtn];

    // Nút Đóng
    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(pad, 444, contentW, 50);
    closeBtn.backgroundColor = [UIColor colorWithWhite:0.26 alpha:1.0];
    [closeBtn setTitle:@"✖️ Đóng menu" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    closeBtn.layer.cornerRadius = 12;
    [closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:closeBtn];

    // Chạm nền để ẩn bàn phím
    UITapGestureRecognizer *tapBg = [[UITapGestureRecognizer alloc] initWithTarget:self.view action:@selector(endEditing:)];
    tapBg.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:tapBg];
}

- (void)zh_refreshStatusLabel {
    if (zh_isEnabled()) {
        self.statusLabel.text = [NSString stringWithFormat:@"Đang bật • Số tim áp dụng: %ld", (long)zh_getHeartCount()];
        self.statusLabel.textColor = [UIColor systemGreenColor];
    } else {
        self.statusLabel.text = @"Đang tắt";
        self.statusLabel.textColor = [UIColor systemOrangeColor];
    }
}

- (void)switchChanged:(UISwitch *)sender {
    zh_setEnabled(sender.isOn);
    [self zh_refreshStatusLabel];
}

- (void)presetTapped:(UIButton *)sender {
    self.countField.text = [NSString stringWithFormat:@"%ld", (long)sender.tag];
}

- (void)saveTapped {
    [self.view endEditing:YES];
    NSInteger v = [self.countField.text integerValue];
    zh_setHeartCount(v);
    self.enableSwitch.on = YES;
    self.countField.text = [NSString stringWithFormat:@"%ld", (long)zh_getHeartCount()];
    [self zh_refreshStatusLabel];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"✅ Đã lưu"
                                                                  message:[NSString stringWithFormat:@"Số tim hiện tại: %ld", (long)zh_getHeartCount()]
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)closeTapped {
    [self.view endEditing:YES];
    zh_menuWindow.hidden = YES;
    zh_menuWindow = nil;
}

- (BOOL)textField:(UITextField *)textField shouldChangeCharactersInRange:(NSRange)range replacementString:(NSString *)string {
    if (string.length == 0) return YES;
    NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
    return [string rangeOfCharacterFromSet:digits].location != NSNotFound;
}

@end

// ==========================================
// 3. Nút Nổi (Floating Button) & Hiển Thị Menu
// ==========================================
static void zh_showMenu(void) {
    if (zh_menuWindow) {
        zh_menuWindow.hidden = NO;
        [zh_menuWindow makeKeyAndVisible];
        return;
    }

    UIWindowScene *activeScene = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            activeScene = (UIWindowScene *)scene;
            break;
        }
    }

    if (activeScene) {
        zh_menuWindow = [[UIWindow alloc] initWithWindowScene:activeScene];
        zh_menuWindow.frame = activeScene.coordinateSpace.bounds;
    } else {
        zh_menuWindow = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }

    zh_menuWindow.windowLevel = UIWindowLevelAlert + 1;
    zh_menuWindow.backgroundColor = [UIColor clearColor];
    zh_menuWindow.rootViewController = [[ZHMenuViewController alloc] init];
    [zh_menuWindow makeKeyAndVisible];
}

@interface UIButton (ZHFloatingAction)
- (void)zh_onFloatingButtonTap;
- (void)zh_onFloatingButtonPan:(UIPanGestureRecognizer *)pan;
@end

@implementation UIButton (ZHFloatingAction)

- (void)zh_onFloatingButtonTap {
    zh_showMenu();
}

- (void)zh_onFloatingButtonPan:(UIPanGestureRecognizer *)pan {
    UIView *superview = self.superview;
    if (!superview) return;

    CGPoint delta = [pan translationInView:superview];
    CGFloat halfW = self.bounds.size.width * 0.5;
    CGFloat halfH = self.bounds.size.height * 0.5;

    CGFloat newX = self.center.x + delta.x;
    CGFloat newY = self.center.y + delta.y;

    newX = MAX(halfW + 8.0, MIN(superview.bounds.size.width - halfW - 8.0, newX));
    newY = MAX(halfH + 44.0, MIN(superview.bounds.size.height - halfH - 44.0, newY));

    self.center = CGPointMake(newX, newY);
    [pan setTranslation:CGPointZero inView:superview];
}

@end

static UIWindow *zh_pickHostWindow(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow && w != zh_menuWindow && !w.hidden) {
                    return w;
                }
            }
            for (UIWindow *w in ws.windows) {
                if (w != zh_menuWindow && !w.hidden) {
                    return w;
                }
            }
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return [UIApplication sharedApplication].keyWindow;
#pragma clang diagnostic pop
}

static void zh_ensureFloatingButton(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            zh_ensureFloatingButton();
        });
        return;
    }

    UIWindow *host = zh_pickHostWindow();
    if (!host) return;

    if (zh_floatingButton && zh_floatingButton.superview == host) {
        [host bringSubviewToFront:zh_floatingButton];
        return;
    }

    if (zh_floatingButton) {
        [zh_floatingButton removeFromSuperview];
    }

    CGFloat w = host.bounds.size.width;
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.frame = CGRectMake(w - 72.0, 110.0, 54.0, 54.0);
    btn.backgroundColor = [UIColor colorWithRed:0.0 green:0.48 blue:1.0 alpha:0.92];
    btn.layer.cornerRadius = 27.0;
    btn.layer.shadowColor = [UIColor blackColor].CGColor;
    btn.layer.shadowOpacity = 0.35;
    btn.layer.shadowRadius = 6.0;
    btn.layer.shadowOffset = CGSizeMake(0, 3);
    [btn setTitle:@"❤️" forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:25];

    [btn addTarget:btn action:@selector(zh_onFloatingButtonTap) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:btn action:@selector(zh_onFloatingButtonPan:)];
    [btn addGestureRecognizer:pan];

    [host addSubview:btn];
    zh_floatingButton = btn;
}

// ==========================================
// 4. Hook Vòng Đời App & Vị Trí Hook Reaction
// ==========================================
static BOOL (*zh_orig_didFinishLaunching)(id, SEL, id, id) = NULL;

static BOOL zh_swizzled_didFinishLaunching(UIApplication *self, SEL _cmd, UIApplication *application, NSDictionary *launchOptions) {
    BOOL result = zh_orig_didFinishLaunching ? zh_orig_didFinishLaunching(self, _cmd, application, launchOptions) : YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        zh_ensureFloatingButton();
    });
    return result;
}

/*
 * Hướng dẫn gắn hook đúng class/method reaction của Zalo:
 * Khi bạn dump/tìm được tên Class và Selector xử lý reaction trên phiên bản Zalo mục tiêu,
 * hãy thay thế ví dụ dưới đây bằng class và selector thực tế.
 */
static NSInteger (*zh_orig_reactionCount)(id, SEL) = NULL;

static NSInteger zh_swizzled_reactionCount(id self, SEL _cmd) {
    NSInteger origVal = zh_orig_reactionCount ? zh_orig_reactionCount(self, _cmd) : 0;
    if (!zh_isEnabled()) return origVal;
    NSInteger customCount = zh_getHeartCount();
    return origVal > 0 ? (origVal + customCount - 1) : customCount;
}

static void zh_installReactionHooks(void) {
    // Ví dụ minh họa (chỉ chạy nếu class/selector tồn tại ở runtime):
    // Class reactionCls = NSClassFromString(@"TenClassReactionCuaZalo");
    // SEL targetSel = @selector(tenMethodTraVeSoLuongReaction);
    // Method m = class_getInstanceMethod(reactionCls, targetSel);
    // if (m) {
    //     zh_orig_reactionCount = (NSInteger (*)(id, SEL))method_getImplementation(m);
    //     method_setImplementation(m, (IMP)zh_swizzled_reactionCount);
    // }
    (void)zh_swizzled_reactionCount;
}

__attribute__((constructor))
static void zh_tweak_init(void) {
    Method appLaunchMethod = class_getInstanceMethod([UIApplication class], @selector(application:didFinishLaunchingWithOptions:));
    if (appLaunchMethod) {
        zh_orig_didFinishLaunching = (BOOL (*)(id, SEL, id, id))method_getImplementation(appLaunchMethod);
        method_setImplementation(appLaunchMethod, (IMP)zh_swizzled_didFinishLaunching);
    }

    zh_installReactionHooks();
}
