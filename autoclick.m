#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// ==== UserDefaults keys ====
static NSString * const kZHHeartEnabledKey = @"ZH_enabled";
static NSString * const kZHHeartCountKey   = @"ZH_heartCount";

static UIWindow *zh_menuWindow = nil;

static NSInteger zh_getHeartCount(void) {
    NSInteger v = [[NSUserDefaults standardUserDefaults] integerForKey:kZHHeartCountKey];
    return v > 0 ? v : 1000;
}

static BOOL zh_isEnabled(void) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kZHHeartEnabledKey];
    if (!v) return YES;
    return [v boolValue];
}

// ====== Giao diện menu ======
@interface ZHMenuViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) UITextField *countField;
@end

@implementation ZHMenuViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.95];

    CGFloat w = self.view.bounds.size.width;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20, 60, w - 40, 40)];
    title.text = @"⚙️ Zalo Heart Tweak";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:22];
    title.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:title];

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(20, 130, w - 40, 30)];
    label.text = @"Số tim mỗi tin nhắn:";
    label.textColor = [UIColor lightGrayColor];
    label.font = [UIFont systemFontOfSize:16];
    [self.view addSubview:label];

    self.countField = [[UITextField alloc] initWithFrame:CGRectMake(20, 170, w - 40, 50)];
    self.countField.backgroundColor = [UIColor colorWithWhite:0.2 alpha:1];
    self.countField.textColor = [UIColor whiteColor];
    self.countField.layer.cornerRadius = 10;
    self.countField.keyboardType = UIKeyboardTypeNumberPad;
    self.countField.textAlignment = NSTextAlignmentCenter;
    self.countField.font = [UIFont boldSystemFontOfSize:20];
    self.countField.text = [NSString stringWithFormat:@"%ld", (long)zh_getHeartCount()];
    self.countField.delegate = self;
    [self.view addSubview:self.countField];

    UIButton *saveBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    saveBtn.frame = CGRectMake(20, 240, w - 40, 50);
    saveBtn.backgroundColor = [UIColor systemBlueColor];
    [saveBtn setTitle:@"💾 Lưu" forState:UIControlStateNormal];
    [saveBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    saveBtn.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    saveBtn.layer.cornerRadius = 10;
    [saveBtn addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:saveBtn];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(20, 310, w - 40, 50);
    closeBtn.backgroundColor = [UIColor colorWithWhite:0.3 alpha:1];
    [closeBtn setTitle:@"✖️ Đóng" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    closeBtn.layer.cornerRadius = 10;
    [closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:closeBtn];
}

- (void)saveTapped {
    [self.view endEditing:YES];
    NSInteger v = [self.countField.text integerValue];
    if (v < 1) v = 1;
    if (v > 100000) v = 100000;

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:v forKey:kZHHeartCountKey];
    [ud setBool:YES forKey:kZHHeartEnabledKey];
    [ud synchronize];

    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"✅ Đã lưu"
                                                            message:[NSString stringWithFormat:@"Số tim: %ld", (long)v]
                                                     preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)closeTapped {
    zh_menuWindow.hidden = YES;
    zh_menuWindow = nil;
}

- (BOOL)textField:(UITextField *)textField shouldChangeCharactersInRange:(NSRange)range replacementString:(NSString *)string {
    if (string.length == 0) return YES;
    NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
    return [string rangeOfCharacterFromSet:digits].location != NSNotFound;
}

@end

// ====== Floating button ======
static void zh_showMenu(void) {
    if (zh_menuWindow) {
        zh_menuWindow.hidden = NO;
        [zh_menuWindow makeKeyAndVisible];
        return;
    }

    UIWindowScene *activeScene = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:[UIWindowScene class]]) {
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

@interface UIButton (ZHFloating)
- (void)zh_openMenuTapped;
- (void)zh_pan:(UIPanGestureRecognizer *)pan;
@end

@implementation UIButton (ZHFloating)
- (void)zh_openMenuTapped {
    zh_showMenu();
}

- (void)zh_pan:(UIPanGestureRecognizer *)pan {
    CGPoint t = [pan translationInView:self.superview];
    self.center = CGPointMake(self.center.x + t.x, self.center.y + t.y);
    [pan setTranslation:CGPointZero inView:self.superview];
}
@end

static UIWindow *zh_currentHostWindow(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow && w != zh_menuWindow) return w;
            }
            return ws.windows.firstObject;
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return [UIApplication sharedApplication].keyWindow;
#pragma clang diagnostic pop
}

static void zh_installFloatingButton(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!zh_isEnabled()) return;
        UIWindow *hostWindow = zh_currentHostWindow();
        if (!hostWindow) return;

        // Tránh gắn trùng nút
        for (UIView *sub in hostWindow.subviews) {
            if (objc_getAssociatedObject(sub, "zh_floating_btn")) return;
        }

        CGFloat w = hostWindow.bounds.size.width;
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(w - 70, 100, 55, 55);
        btn.backgroundColor = [UIColor colorWithRed:0.0 green:0.48 blue:1.0 alpha:0.9];
        btn.layer.cornerRadius = 27.5;
        btn.layer.shadowColor = [UIColor blackColor].CGColor;
        btn.layer.shadowOpacity = 0.4;
        btn.layer.shadowRadius = 5;
        btn.layer.shadowOffset = CGSizeMake(0, 2);
        [btn setTitle:@"❤️" forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:26];
        [btn addTarget:btn action:@selector(zh_openMenuTapped) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(btn, "zh_floating_btn", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [hostWindow addSubview:btn];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:btn action:@selector(zh_pan:)];
        [btn addGestureRecognizer:pan];
    });
}

%hook UIApplication
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    BOOL r = %orig;
    zh_installFloatingButton();
    return r;
}
%end

%ctor {
    %init;
}
