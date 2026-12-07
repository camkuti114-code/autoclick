#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

@interface NaturalFemaleVoiceEngine : NSObject <AVSpeechSynthesizerDelegate>
@property (nonatomic, strong) AVAudioEngine *engine;
@property (nonatomic, strong) AVAudioPlayerNode *playerNode;
@property (nonatomic, strong) AVAudioUnitTimePitch *pitchNode;
@property (nonatomic, strong) AVAudioUnitEQ *eqNode;
@property (nonatomic, strong) AVAudioConverter *audioConverter;
@property (nonatomic, strong) AVSpeechSynthesizer *synth;

@property (nonatomic, assign) BOOL active;
@property (nonatomic, assign) BOOL tapInstalled;
@property (nonatomic, assign) BOOL inSessionHook;
@property (nonatomic, assign) float pitchSemitones; // +3.5 .. +4.5 cho giong nu tu nhien
@property (nonatomic, assign) float lowCutHz;       // Tan so cat tram: 80 .. 320 Hz
+ (instancetype)shared;
- (void)toggleActive;
- (void)applyNaturalFemalePreset;
- (void)speakFemaleText:(NSString *)text;
- (void)reassertSessionIfNeeded;
@end

@implementation NaturalFemaleVoiceEngine

+ (instancetype)shared {
    static NaturalFemaleVoiceEngine *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[NaturalFemaleVoiceEngine alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _pitchSemitones = 4.0f;
        _lowCutHz = 200.0f;
        _active = NO;
        _tapInstalled = NO;
        _inSessionHook = NO;

        _engine = [[AVAudioEngine alloc] init];
        _playerNode = [[AVAudioPlayerNode alloc] init];

        _pitchNode = [[AVAudioUnitTimePitch alloc] init];
        _pitchNode.pitch = _pitchSemitones * 100.0f;
        _pitchNode.rate = 1.0f;
        _pitchNode.overlap = 8.0f;

        _eqNode = [[AVAudioUnitEQ alloc] initWithNumberOfBands:2];
        [self configureEQBands];

        _synth = [[AVSpeechSynthesizer alloc] init];
        _synth.delegate = self;

        [self buildAudioGraph];
    }
    return self;
}

- (void)configureEQBands {
    if (_eqNode.bands.count >= 2) {
        AVAudioUnitEQFilterParameters *lowCutBand = _eqNode.bands[0];
        lowCutBand.filterType = AVAudioUnitEQFilterTypeHighPass;
        lowCutBand.frequency = _lowCutHz;
        lowCutBand.bandwidth = 0.7f;
        lowCutBand.bypass = NO;

        AVAudioUnitEQFilterParameters *softHighBand = _eqNode.bands[1];
        softHighBand.filterType = AVAudioUnitEQFilterTypeHighShelf;
        softHighBand.frequency = 5200.0f;
        softHighBand.gain = -2.5f;
        softHighBand.bypass = NO;
    }
}

- (void)buildAudioGraph {
    [_engine attachNode:_playerNode];
    [_engine attachNode:_pitchNode];
    [_engine attachNode:_eqNode];

    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:24000 channels:1];
    [_engine connect:_playerNode to:_pitchNode format:format];
    [_engine connect:_pitchNode to:_eqNode format:format];
    [_engine connect:_eqNode to:_engine.mainMixerNode format:format];
    _engine.mainMixerNode.outputVolume = 1.15f;
    [_engine prepare];
}

- (void)configureSession:(BOOL)enable {
    if (_inSessionHook) return;
    _inSessionHook = YES;

    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *err = nil;
    if (enable) {
        [session setCategory:AVAudioSessionCategoryPlayAndRecord
                 withOptions:(AVAudioSessionCategoryOptionDefaultToSpeaker |
                              AVAudioSessionCategoryOptionAllowBluetooth |
                              AVAudioSessionCategoryOptionMixWithOthers)
                       error:&err];
        [session setMode:AVAudioSessionModeVoiceChat error:&err];
        [session setPreferredIOBufferDuration:0.02 error:&err];
        [session setActive:YES withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:&err];
    } else {
        [session setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:&err];
    }

    _inSessionHook = NO;
}

- (void)reassertSessionIfNeeded {
    if (!_active || _inSessionHook) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.active || self.inSessionHook) return;
        [self configureSession:YES];
        if (!self.engine.isRunning) {
            NSError *err = nil;
            [self.engine startAndReturnError:&err];
            [self.playerNode play];
        }
    });
}

- (void)setPitchSemitones:(float)pitchSemitones {
    _pitchSemitones = pitchSemitones;
    _pitchNode.pitch = pitchSemitones * 100.0f;
}

- (void)setLowCutHz:(float)lowCutHz {
    _lowCutHz = lowCutHz;
    if (_eqNode.bands.count >= 1) {
        _eqNode.bands[0].frequency = lowCutHz;
    }
}

- (void)applyNaturalFemalePreset {
    self.pitchSemitones = 4.0f;
    self.lowCutHz = 200.0f;
}

- (void)toggleActive {
    _active ? [self stopEngine] : [self startEngine];
}

- (void)startEngine {
    if (_active) return;
    [self configureSession:YES];

    AVAudioInputNode *input = _engine.inputNode;
    AVAudioFormat *inFormat = [input outputFormatForBus:0];
    AVAudioFormat *targetFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:24000 channels:1];

    if (inFormat.sampleRate <= 0 || inFormat.channelCount == 0) {
        return;
    }

    _audioConverter = [[AVAudioConverter alloc] initFromFormat:inFormat toFormat:targetFormat];
    if (!_audioConverter) {
        return;
    }

    if (!_tapInstalled) {
        __weak typeof(self) weakSelf = self;
        [input installTapOnBus:0 bufferSize:512 format:inFormat block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.active || !strongSelf.audioConverter || buffer.frameLength == 0) return;

            AVAudioFrameCount cap = (AVAudioFrameCount)(buffer.frameLength * (targetFormat.sampleRate / inFormat.sampleRate)) + 16;
            AVAudioPCMBuffer *converted = [[AVAudioPCMBuffer alloc] initWithPCMFormat:targetFormat frameCapacity:cap];
            if (!converted) return;

            __block BOOL sent = NO;
            NSError *convErr = nil;
            [strongSelf.audioConverter convertToBuffer:converted error:&convErr withInputFromBlock:^AVAudioBuffer * _Nullable(AVAudioPacketCount inNumPackets, AVAudioConverterInputStatus * _Nonnull outStatus) {
                if (sent) {
                    *outStatus = AVAudioConverterInputStatus_EndOfStream;
                    return nil;
                }
                sent = YES;
                *outStatus = AVAudioConverterInputStatus_HaveData;
                return buffer;
            }];

            if (!convErr && converted.frameLength > 0) {
                [strongSelf.playerNode scheduleBuffer:converted completionHandler:nil];
            }
        }];
        _tapInstalled = YES;
    }

    NSError *err = nil;
    if (!_engine.isRunning) {
        [_engine startAndReturnError:&err];
        if (err) {
            NSLog(@"[FemaleVoice] Start error: %@", err.localizedDescription);
            return;
        }
    }
    [_playerNode play];
    _active = YES;
}

- (void)stopEngine {
    _active = NO;
    if (_tapInstalled) {
        @try {
            [_engine.inputNode removeTapOnBus:0];
        } @catch (__unused NSException *ex) {}
        _tapInstalled = NO;
    }
    _audioConverter = nil;
    [_playerNode stop];
    [_engine stop];
    [_synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    [self configureSession:NO];
}

- (void)speakFemaleText:(NSString *)text {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return;

    [self configureSession:YES];
    [_synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];

    AVSpeechUtterance *utt = [AVSpeechUtterance speechUtteranceWithString:trimmed];
    utt.rate = 0.50f;
    utt.pitchMultiplier = 1.22f;
    utt.volume = 1.0f;

    AVSpeechSynthesisVoice *viVoice = [AVSpeechSynthesisVoice voiceWithLanguage:@"vi-VN"];
    if (viVoice) {
        utt.voice = viVoice;
    } else {
        for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
            if (v.gender == AVSpeechSynthesisVoiceGenderFemale) {
                utt.voice = v;
                break;
            }
        }
    }
    [_synth speakUtterance:utt];
}

@end

@interface FemaleVoiceOverlayMenu : UIView <UITextFieldDelegate>
@property (nonatomic, strong) UIButton *bubbleBtn;
@property (nonatomic, strong) UIView *panelView;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, strong) UISlider *pitchSlider;
@property (nonatomic, strong) UISlider *lowCutSlider;
@property (nonatomic, strong) UILabel *pitchLabel;
@property (nonatomic, strong) UILabel *lowCutLabel;
@property (nonatomic, strong) UITextField *ttsField;
@property (nonatomic, assign) BOOL isExpanded;
+ (instancetype)sharedMenu;
- (void)attachToActiveWindow;
@end

@implementation FemaleVoiceOverlayMenu

+ (instancetype)sharedMenu {
    static FemaleVoiceOverlayMenu *menu = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        menu = [[FemaleVoiceOverlayMenu alloc] initWithFrame:CGRectMake(20, 140, 54, 54)];
    });
    return menu;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _isExpanded = NO;
        self.backgroundColor = [UIColor clearColor];
        [self setupUI];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [self addGestureRecognizer:pan];
    }
    return self;
}

- (void)setupUI {
    _bubbleBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _bubbleBtn.frame = CGRectMake(0, 0, 54, 54);
    _bubbleBtn.layer.cornerRadius = 27;
    _bubbleBtn.backgroundColor = [UIColor colorWithRed:0.95 green:0.24 blue:0.58 alpha:0.95];
    _bubbleBtn.layer.borderWidth = 2.0;
    _bubbleBtn.layer.borderColor = [UIColor whiteColor].CGColor;
    [_bubbleBtn setTitle:@"NỮ" forState:UIControlStateNormal];
    [_bubbleBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _bubbleBtn.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [_bubbleBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_bubbleBtn];

    _panelView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 272, 255)];
    _panelView.backgroundColor = [UIColor colorWithRed:0.11 green:0.11 blue:0.15 alpha:0.96];
    _panelView.layer.cornerRadius = 14;
    _panelView.layer.borderWidth = 1.0;
    _panelView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    _panelView.hidden = YES;
    [self addSubview:_panelView];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(14, 10, 200, 22)];
    title.text = @"Giong Nu + Cat Tram";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:14];
    [_panelView addSubview:title];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(230, 8, 32, 26);
    [closeBtn setTitle:@"X" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor systemPinkColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [closeBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [_panelView addSubview:closeBtn];

    UILabel *swLabel = [[UILabel alloc] initWithFrame:CGRectMake(14, 40, 150, 26)];
    swLabel.text = @"Bat xu ly giong";
    swLabel.textColor = [UIColor whiteColor];
    swLabel.font = [UIFont systemFontOfSize:13];
    [_panelView addSubview:swLabel];

    _enableSwitch = [[UISwitch alloc] initWithFrame:CGRectMake(202, 38, 51, 31)];
    [_enableSwitch addTarget:self action:@selector(onSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [_panelView addSubview:_enableSwitch];

    _pitchLabel = [[UILabel alloc] initWithFrame:CGRectMake(14, 72, 244, 18)];
    _pitchLabel.text = @"Pitch: +4.0 semitone";
    _pitchLabel.textColor = [UIColor systemPinkColor];
    _pitchLabel.font = [UIFont systemFontOfSize:12];
    [_panelView addSubview:_pitchLabel];

    _pitchSlider = [[UISlider alloc] initWithFrame:CGRectMake(14, 90, 244, 24)];
    _pitchSlider.minimumValue = -6.0f;
    _pitchSlider.maximumValue = 8.0f;
    _pitchSlider.value = [NaturalFemaleVoiceEngine shared].pitchSemitones;
    [_pitchSlider addTarget:self action:@selector(onPitchChanged:) forControlEvents:UIControlEventValueChanged];
    [_panelView addSubview:_pitchSlider];

    _lowCutLabel = [[UILabel alloc] initWithFrame:CGRectMake(14, 118, 244, 18)];
    _lowCutLabel.text = @"Giam tram (High-Pass): 200 Hz";
    _lowCutLabel.textColor = [UIColor cyanColor];
    _lowCutLabel.font = [UIFont systemFontOfSize:12];
    [_panelView addSubview:_lowCutLabel];

    _lowCutSlider = [[UISlider alloc] initWithFrame:CGRectMake(14, 136, 244, 24)];
    _lowCutSlider.minimumValue = 80.0f;
    _lowCutSlider.maximumValue = 320.0f;
    _lowCutSlider.value = [NaturalFemaleVoiceEngine shared].lowCutHz;
    [_lowCutSlider addTarget:self action:@selector(onLowCutChanged:) forControlEvents:UIControlEventValueChanged];
    [_panelView addSubview:_lowCutSlider];

    UIButton *presetBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    presetBtn.frame = CGRectMake(14, 166, 244, 28);
    presetBtn.backgroundColor = [UIColor systemPinkColor];
    presetBtn.layer.cornerRadius = 7;
    [presetBtn setTitle:@"Preset Giong Nu Tu Nhien (+4.0 / 200Hz)" forState:UIControlStateNormal];
    [presetBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    presetBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [presetBtn addTarget:self action:@selector(onPresetTapped) forControlEvents:UIControlEventTouchUpInside];
    [_panelView addSubview:presetBtn];

    _ttsField = [[UITextField alloc] initWithFrame:CGRectMake(14, 202, 174, 34)];
    _ttsField.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    _ttsField.textColor = [UIColor whiteColor];
    _ttsField.font = [UIFont systemFontOfSize:13];
    _ttsField.layer.cornerRadius = 8;
    _ttsField.placeholder = @"Nhap chu de doc...";
    _ttsField.returnKeyType = UIReturnKeyDone;
    _ttsField.delegate = self;
    UIView *leftPad = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 8, 34)];
    _ttsField.leftView = leftPad;
    _ttsField.leftViewMode = UITextFieldViewModeAlways;
    [_panelView addSubview:_ttsField];

    UIButton *speakBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    speakBtn.frame = CGRectMake(196, 202, 62, 34);
    speakBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    speakBtn.layer.cornerRadius = 8;
    [speakBtn setTitle:@"Doc" forState:UIControlStateNormal];
    [speakBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    speakBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    [speakBtn addTarget:self action:@selector(onSpeakTapped) forControlEvents:UIControlEventTouchUpInside];
    [_panelView addSubview:speakBtn];
}

- (void)togglePanel {
    _isExpanded = !_isExpanded;
    _panelView.hidden = !_isExpanded;
    _bubbleBtn.hidden = _isExpanded;

    CGRect f = self.frame;
    f.size = _isExpanded ? CGSizeMake(272, 255) : CGSizeMake(54, 54);
    if (CGRectGetMaxX(f) > UIScreen.mainScreen.bounds.size.width - 10) {
        f.origin.x = MAX(10, UIScreen.mainScreen.bounds.size.width - f.size.width - 10);
    }
    self.frame = f;
    if (!_isExpanded) {
        [_ttsField resignFirstResponder];
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)g {
    if (!self.superview) return;
    CGPoint d = [g translationInView:self.superview];
    self.center = CGPointMake(self.center.x + d.x, self.center.y + d.y);
    [g setTranslation:CGPointZero inView:self.superview];
}

- (void)onSwitchChanged:(UISwitch *)sender {
    NaturalFemaleVoiceEngine *eng = [NaturalFemaleVoiceEngine shared];
    if (sender.isOn != eng.active) {
        [eng toggleActive];
    }
    sender.on = eng.active;
    _bubbleBtn.backgroundColor = sender.isOn
        ? [UIColor colorWithRed:0.12 green:0.74 blue:0.38 alpha:0.95]
        : [UIColor colorWithRed:0.95 green:0.24 blue:0.58 alpha:0.95];
}

- (void)onPitchChanged:(UISlider *)sender {
    float p = roundf(sender.value * 10.0f) / 10.0f;
    [NaturalFemaleVoiceEngine shared].pitchSemitones = p;
    _pitchLabel.text = [NSString stringWithFormat:@"Pitch: %+.1f semitone", p];
}

- (void)onLowCutChanged:(UISlider *)sender {
    float hz = roundf(sender.value / 10.0f) * 10.0f;
    [NaturalFemaleVoiceEngine shared].lowCutHz = hz;
    _lowCutLabel.text = [NSString stringWithFormat:@"Giam tram (High-Pass): %.0f Hz", hz];
}

- (void)onPresetTapped {
    [[NaturalFemaleVoiceEngine shared] applyNaturalFemalePreset];
    _pitchSlider.value = 4.0f;
    _lowCutSlider.value = 200.0f;
    _pitchLabel.text = @"Pitch: +4.0 semitone";
    _lowCutLabel.text = @"Giam tram (High-Pass): 200 Hz";
}

- (void)onSpeakTapped {
    [_ttsField resignFirstResponder];
    [[NaturalFemaleVoiceEngine shared] speakFemaleText:_ttsField.text];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    [[NaturalFemaleVoiceEngine shared] speakFemaleText:textField.text];
    return YES;
}

- (void)attachToActiveWindow {
    UIWindow *target = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow) {
                    target = w;
                    break;
                }
            }
            if (!target && ws.windows.count > 0) {
                target = ws.windows.firstObject;
            }
            break;
        }
    }
    if (!target) return;
    if (self.superview != target) {
        [self removeFromSuperview];
        [target addSubview:self];
    }
    [target bringSubviewToFront:self];
}

@end

static BOOL (*orig_sessionSetCategory)(id, SEL, AVAudioSessionCategory, AVAudioSessionCategoryOptions, NSError **) = NULL;
static BOOL hooked_sessionSetCategory(id self, SEL _cmd, AVAudioSessionCategory category, AVAudioSessionCategoryOptions options, NSError **outError) {
    AVAudioSessionCategoryOptions mergedOptions = options | AVAudioSessionCategoryOptionMixWithOthers | AVAudioSessionCategoryOptionDefaultToSpeaker;
    BOOL ok = orig_sessionSetCategory ? orig_sessionSetCategory(self, _cmd, category, mergedOptions, outError) : NO;
    [[NaturalFemaleVoiceEngine shared] reassertSessionIfNeeded];
    return ok;
}

static void (*orig_vcViewDidAppear)(id, SEL, BOOL) = NULL;
static void hooked_vcViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (orig_vcViewDidAppear) {
        orig_vcViewDidAppear(self, _cmd, animated);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [[FemaleVoiceOverlayMenu sharedMenu] attachToActiveWindow];
    });
}

__attribute__((constructor))
static void InitFemaleVoiceDylib(void) {
    Method vcMethod = class_getInstanceMethod([UIViewController class], @selector(viewDidAppear:));
    if (vcMethod) {
        orig_vcViewDidAppear = (void (*)(id, SEL, BOOL))method_getImplementation(vcMethod);
        method_setImplementation(vcMethod, (IMP)hooked_vcViewDidAppear);
    }

    Method sessMethod = class_getInstanceMethod([AVAudioSession class], @selector(setCategory:withOptions:error:));
    if (sessMethod) {
        orig_sessionSetCategory = (BOOL (*)(id, SEL, AVAudioSessionCategory, AVAudioSessionCategoryOptions, NSError **))method_getImplementation(sessMethod);
        method_setImplementation(sessMethod, (IMP)hooked_sessionSetCategory);
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [NaturalFemaleVoiceEngine shared];
        [[FemaleVoiceOverlayMenu sharedMenu] attachToActiveWindow];
    });

    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *note) {
        [[FemaleVoiceOverlayMenu sharedMenu] attachToActiveWindow];
    }];
}
