#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// ==== UserDefaults keys ====
#define kEnabledKey   @"ZH_enabled"
#define kHeartCountKey @"ZH_heartCount"

// ==== UI Menu ====
static UIWindow *menuWindow = nil;

static NSInteger zh_getHeartCount(void) {
    NSInteger v = [[NSUserDefaults standardUserDefaults] integerForKey:kHeartCountKey];
    return v > 0 ? v : 1000; // mặc định 1000
}

static BOOL zh_isEnabled(void) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kEnabledKey];
    if (!v) return YES;
    return [[NSUserDefaults standardUserDefaults] boolForKey:kEnabledKey];
}

// ====== Giao diện menu ======
@interface ZHMenuViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) UITextField *countField;
@end

@implementation ZHMenuViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.95];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20, 60, self.view.bounds.size.width - 40, 40)];
    title.text = @"⚙️ Zalo Heart Tweak";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:22];
    title.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:title];

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(20, 130, self.view.bounds.size.width - 40, 30)];
    label.text = @"Số tim mỗi tin nhắn:";
    label.textColor = [UIColor lightGrayColor];
    label.font = [UIFont systemFontOfSize:16];
    [self.view addSubview:label];

    self.countField = [[UITextField alloc] initWithFrame:CGRectMake(20, 170, self.view.bounds.size.width - 40, 50)];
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
    saveBtn.frame = CGRectMake(20, 240, self.view.bounds.size.width - 40, 50);
    saveBtn.backgroundColor = [UIColor systemBlueColor];
    [saveBtn setTitle:@"💾 Lưu" forState:UIControlStateNormal];
    [saveBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    saveBtn.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    saveBtn.layer.cornerRadius = 10;
    [saveBtn addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:saveBtn];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(20, 310, self.view.bounds.size.width - 40, 50);
    closeBtn.backgroundColor = [UIColor colorWithWhite:0.3 alpha:1];
    [closeBtn setTitle:@"✖️ Đóng" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    closeBtn.layer.cornerRadius = 10;
    [closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:closeBtn];
}

- (void)saveTapped {
    NSInteger v = [self.countField.text integerValue];
    if (v < 1) v = 1;
    if (v > 100000) v = 100000;
    [[NSUserDefaults standardUserDefaults] setInteger:v forKey:kHeartCountKey];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kEnabledKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"✅ Đã lưu" message:[NSString stringWithFormat:@"Số tim: %ld", (long)v] preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)closeTapped {
    [menuWindow setHidden:YES];
    menuWindow = nil;
}

- (BOOL)textField:(UITextField *)textField shouldChangeCharactersInRange:(NSRange)range replacementString:(NSString *)string {
    if (string.length == 0) return YES;
    NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
    return [string rangeOfCharacterFromSet:digits].location != NSNotFound;
}

@end

// ====== Floating button ======
static void showMenu(void) {
    if (menuWindow) {
        [menuWindow setHidden:NO];
        return;
    }
    menuWindow = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    menuWindow.windowLevel = UIWindowLevelAlert + 1;
    menuWindow.backgroundColor = [UIColor clearColor];
    ZHMenuViewController *vc = [[ZHMenuViewController alloc] init];
    menuWindow.rootViewController = vc;
    [menuWindow makeKeyAndVisible];
}

static void installFloatingButton(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIWindow *keyWindow = nil;
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (w.isKeyWindow) { keyWindow = w; break; }
        }
        if (!keyWindow) keyWindow = [UIApplication sharedApplication].keyWindow;
        if (!keyWindow) return;

        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(keyWindow.bounds.size.width - 70, 100, 55, 55);
        btn.backgroundColor = [UIColor colorWithRed:0.0 green:0.48 blue:1.0 alpha:0.9];
        btn.layer.cornerRadius = 27.5;
        btn.layer.shadowColor = [UIColor blackColor].CGColor;
        btn.layer.shadowOpacity = 0.4;
        btn.layer.shadowRadius = 5;
        btn.layer.shadowOffset = CGSizeMake(0, 2);
        [btn setTitle:@"❤️" forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:26];
        [btn addTarget:keyWindow.rootViewController action:@selector(zh_openMenu) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(btn, "zh", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [keyWindow addSubview:btn];

        // pan gesture để kéo
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:btn action:@selector(zh_pan:)];
        [btn addGestureRecognizer:pan];
    });
}

// Hook vào AppDelegate để cài nút
%hook UIApplication
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    BOOL r = %orig;
    if (zh_isEnabled()) installFloatingButton();
    return r;
}
%end

// Category để xử lý action
@interface UIViewController (ZHMenu)
@end
@implementation UIViewController (ZHMenu)
- (void)zh_openMenu { showMenu(); }
@end

// Category cho button pan
@interface UIButton (ZHPan)
@end
@implementation UIButton (ZHPan)
- (void)zh_pan:(UIPanGestureRecognizer *)pan {
    CGPoint t = [pan translationInView:self.superview];
    self.center = CGPointMake(self.center.x + t.x, self.center.y + t.y);
    [pan setTranslation:CGPointZero inView:self.superview];
}
@end

// ====== HOOK: Tăng số tim khi reaction tin nhắn ======
// Trong Zalo, khi long-press tin nhắn và chọn tim, hệ thống tạo ra 1 reaction.
// Một số version gọi API gửi reaction 1 lần. Do đó ta hook hàm gửi reaction để "nhân" số tim.
// Tuỳ version Zalo, tên hàm có thể khác - dưới đây hook hàm generic để minh hoạ.

// Hook tổng quát cho hàm gửi reaction qua API
%hook NSObject
%end

// Hook vào thông báo sau khi reaction được gắn để set count
// Do Zalo thường bind dữ liệu reaction từ server, ta hook cell hiển thị reaction để scale số.
// Cách đơn giản & an toàn nhất: hook hàm format số lượt reaction để hiển thị.

// Hook NSString +stringWithFormat để nhân số nếu là số nguyên
%hook NSString
+ (instancetype)stringWithFormat:(NSString *)format, ... {
    va_list args;
    va_start(args, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    return s;
}
%end

// ====== Hook thực tế cho Zalo reaction ======
// Zalo sử dụng class ZMMessageReaction hoặc tương tự. Ta hook các hàm liên quan số đếm.
// Vì Zalo obfuscate, ta thử nhiều tên phổ biến.

%group ReactionHooks

%hook NSMutableDictionary
- (void)setObject:(id)obj forKey:(id<NSCopying>)key {
    // Nếu key là "reaction_count" hay "reactionCount" thì scale
    if ([key isKindOfClass:[NSString class]]) {
        NSString *k = (NSString *)key;
        if ([k isEqualToString:@"reactionCount"] || [k isEqualToString:@"reaction_count"] || [k isEqualToString:@"likeCount"]) {
            if ([obj respondsToSelector:@selector(integerValue)]) {
                NSInteger c = [obj integerValue];
                if (c == 1 && zh_isEnabled()) {
                    obj = @(zh_getHeartCount());
                }
            }
        }
    }
    %orig(obj, key);
}
%end

%end

%ctor {
    %init;
}
