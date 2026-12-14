//
//  MimicSceneHost.m
//  MimicStore
//
//  MimicStore — 以 TrollStore 式面板管理客体应用的容器
//  Copyright (C) 2026 Jonny
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU Affero General Public License for more details.
//
//  机制：RBSProcessHandle 按 pid 找进程 → FBProcessManager 注册审计令牌 →
//  iOS 18+ 用 _UISceneHostingController 托管 scene（键盘事件延迟组件在
//  iOS 27 需要额外配置）；iOS 17 用 FBSceneManager 手工建场景 + presenter。
//  私有类全部经 NSClassFromString 解析，避免链接期依赖私有框架符号；
//  KVC 访问一律 @try 包裹，系统版本差异只会降级、不会崩溃。
//

#import "MimicSceneHost.h"

// ---- 私有接口声明（仅声明用到的成员，类对象运行时解析） ----

// audit_token_t 的等价布局（8 个 uint32），避免依赖私有头文件。
typedef struct {
    unsigned int val[8];
} MimicAuditToken;

@interface RBSProcessPredicate : NSObject
+ (instancetype)predicateMatchingIdentifier:(NSNumber *)identifier;
@end

@interface RBSProcessHandle : NSObject
+ (instancetype)handleForPredicate:(RBSProcessPredicate *)predicate error:(NSError **)error;
@property (nonatomic, readonly) id identity;
@property (nonatomic, readonly) MimicAuditToken auditToken;
@end

@interface FBProcessManager : NSObject
+ (instancetype)sharedInstance;
- (void)registerProcessForAuditToken:(MimicAuditToken)token;
@end

@interface UIApplicationSceneSpecification : NSObject
+ (instancetype)specification;
@end

@interface _UISceneHostingControllerAdvancedConfiguration : NSObject
- (instancetype)initWithProcessIdentity:(id)identity;
@property (nonatomic, strong) id sceneSpecification;
@end

@interface _UISceneHostingController : UIViewController
- (instancetype)initWithAdvancedConfiguration:(id)configuration;
@property (nonatomic, readonly) UIViewController *sceneViewController;
@end

@interface _UISceneEventDeferringHostComponent : NSObject
@property (nonatomic) NSInteger grantBehavior;
@property (nonatomic) NSInteger selectionRequestBehavior;
@end

@interface UIMutableApplicationSceneSettings : NSObject
@property (nonatomic) BOOL foreground;
@property (nonatomic) double level;
@property (nonatomic, copy) NSString *persistenceIdentifier;
@property (nonatomic, strong) id displayConfiguration;
@property (nonatomic) BOOL canShowAlerts;
@property (nonatomic) UIEdgeInsets safeAreaInsetsPortrait;
@end

@interface FBSMutableSceneParameters : NSObject
- (instancetype)initWithSettings:(id)settings otherSettings:(id)otherSettings;
- (void)updateSettingsWithBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block;
@end

@interface FBScene : NSObject
- (void)configureParameters:(void (^)(FBSMutableSceneParameters *parameters))block;
@property (nonatomic, readonly) id uiPresentationManager;
- (void)invalidate;
@end

@interface FBSMutableSceneDefinition : NSObject
+ (instancetype)definition;
@property (nonatomic, strong) id identity;
@property (nonatomic, strong) id clientIdentity;
@property (nonatomic, strong) id specification;
@end

@interface FBSSceneIdentity : NSObject
+ (instancetype)identityForIdentifier:(NSString *)identifier;
@end

@interface FBSSceneClientIdentity : NSObject
+ (instancetype)identityForProcessIdentity:(id)identity;
@end

@interface FBSceneManager : NSObject
+ (instancetype)sharedInstance;
- (FBScene *)createSceneWithDefinition:(FBSMutableSceneDefinition *)definition
                     initialParameters:(FBSMutableSceneParameters *)parameters;
@end

@interface FBScenePresentationManager : NSObject
- (id)createPresenterWithIdentifier:(NSString *)identifier;
@end

@protocol MimicFBScenePresenter <NSObject>
- (void)activate;
- (void)invalidate;
@property (nonatomic, readonly) UIView *presentationView;
@end

@interface UIScreen (MimicPrivate)
@property (nonatomic, readonly) id displayConfiguration;
@end

// ---- MimicSceneHost ----

@interface MimicSceneHost ()
@property (nonatomic, assign) pid_t pid;
@property (nonatomic, copy) NSString *guestID;
@property (nonatomic, readwrite) BOOL isValid;
@property (nonatomic, strong, readwrite) NSError *setupError;
@property (nonatomic, assign) BOOL foreground;
@property (nonatomic, assign) BOOL invalidated;

@property (nonatomic, strong) RBSProcessHandle *handle;
@property (nonatomic, strong) _UISceneHostingController *hostingController;
@property (nonatomic, strong) UIViewController *contentVC;
@property (nonatomic, strong) UIViewController *wrapperVC;
@property (nonatomic, strong) UIViewController *placeholderVC;
@property (nonatomic, strong) FBScene *scene;
@property (nonatomic, strong) id scenePresenter;
@property (nonatomic, strong) id<MimicFBScenePresenter> fallbackPresenter;
@end

@implementation MimicSceneHost

- (instancetype)initWithPID:(pid_t)pid guestID:(NSString *)guestID {
    self = [super init];
    if (self) {
        _pid = pid;
        _guestID = [guestID copy];
        _foreground = YES;
        [self setup];
    }
    return self;
}

- (void)failWithMessage:(NSString *)message {
    self.isValid = NO;
    self.setupError = [NSError errorWithDomain:@"MimicSceneHost" code:1
                                      userInfo:@{NSLocalizedDescriptionKey: message ?: @"场景托管失败"}];
}

- (void)setup {
    @try {
        Class predicateClass = NSClassFromString(@"RBSProcessPredicate");
        Class handleClass = NSClassFromString(@"RBSProcessHandle");
        if (!predicateClass || !handleClass) {
            [self failWithMessage:@"系统缺少 RunningBoard 进程接口，无法托管客体界面"];
            return;
        }
        RBSProcessPredicate *predicate = [predicateClass predicateMatchingIdentifier:@(self.pid)];
        NSError *error = nil;
        RBSProcessHandle *handle = [handleClass handleForPredicate:predicate error:&error];
        if (!handle) {
            [self failWithMessage:[NSString stringWithFormat:
                @"找不到客体进程（pid %d）：%@", self.pid, error.localizedDescription ?: @"未知错误"]];
            return;
        }
        self.handle = handle;

        Class processManagerClass = NSClassFromString(@"FBProcessManager");
        FBProcessManager *processManager = [processManagerClass sharedInstance];
        if (processManager) {
            [processManager registerProcessForAuditToken:handle.auditToken];
        }

        NSInteger majorVersion = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
        if (majorVersion >= 18) {
            [self setupHostingController];
        } else {
            [self setupFallbackScene];
        }
    } @catch (NSException *exception) {
        [self failWithMessage:[NSString stringWithFormat:
            @"场景托管初始化异常：%@", exception.reason ?: exception.name ?: @"未知异常"]];
    }
}

// MARK: - iOS 18+ 托管控制器路径

- (void)setupHostingController {
    Class specClass = NSClassFromString(@"UIApplicationSceneSpecification");
    Class configClass = NSClassFromString(@"_UISceneHostingControllerAdvancedConfiguration");
    Class hostClass = NSClassFromString(@"_UISceneHostingController");
    if (!specClass || !configClass || !hostClass) {
        [self failWithMessage:@"系统缺少场景托管接口（_UISceneHostingController）"];
        return;
    }

    id specification = [specClass specification];
    _UISceneHostingControllerAdvancedConfiguration *config =
        [[configClass alloc] initWithProcessIdentity:self.handle.identity];
    config.sceneSpecification = specification;

    _UISceneHostingController *hosting = [[hostClass alloc] initWithAdvancedConfiguration:config];
    if (!hosting) {
        [self failWithMessage:@"创建场景托管控制器失败"];
        return;
    }
    self.hostingController = hosting;

    UIViewController *content = hosting.sceneViewController;
    if (!content) {
        [self failWithMessage:@"托管控制器没有给出客体界面"];
        return;
    }
    self.contentVC = content;
    [content loadViewIfNeeded];

    [self fetchSceneIfNeeded];
    [self applySettingsForeground:YES];
    [self applyKeyboardFixIfNeeded];
    self.isValid = YES;
}

/// 从托管界面的 _scenePresenter 里取出 FBScene（场景可能在界面出现后才建好，
/// 因此每次用前都尝试补取一次）。
- (void)fetchSceneIfNeeded {
    if (self.scene || !self.contentVC) return;
    @try {
        id presenter = [self.contentVC.view valueForKey:@"_scenePresenter"];
        if (!presenter) return;
        self.scenePresenter = presenter;
        FBScene *scene = nil;
        @try { scene = [presenter valueForKey:@"scene"]; } @catch (NSException *e) {}
        if (!scene) {
            @try { scene = [presenter valueForKey:@"_scene"]; } @catch (NSException *e) {}
        }
        self.scene = scene;
    } @catch (NSException *e) {}
}

/// iOS 27 的键盘事件延迟：不把宿主界面设为第一响应者跟踪目标，
/// 客体里点输入框键盘不会弹。配置全部走 KVC + @try，缺失即跳过。
- (void)applyKeyboardFixIfNeeded {
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27) return;
    if (!self.hostingController || !self.contentVC) return;
    @try {
        id component = [self.hostingController valueForKey:@"_eventDeferringComponent"];
        if (!component) return;
        @try { [component setValue:self.contentVC forKey:@"_firstResponderTrackingSelectionPath"]; }
        @catch (NSException *e) {}
        @try { [component setValue:@(2) forKey:@"grantBehavior"]; }
        @catch (NSException *e) {}
        @try { [component setValue:@(2) forKey:@"selectionRequestBehavior"]; }
        @catch (NSException *e) {}
    } @catch (NSException *e) {}
}

// MARK: - iOS 17 回退路径（手工建 FBScene）

- (void)setupFallbackScene {
    Class definitionClass = NSClassFromString(@"FBSMutableSceneDefinition");
    Class identityClass = NSClassFromString(@"FBSSceneIdentity");
    Class clientIdentityClass = NSClassFromString(@"FBSSceneClientIdentity");
    Class managerClass = NSClassFromString(@"FBSceneManager");
    Class specClass = NSClassFromString(@"UIApplicationSceneSpecification");
    Class paramsClass = NSClassFromString(@"FBSMutableSceneParameters");
    Class settingsClass = NSClassFromString(@"UIMutableApplicationSceneSettings");
    if (!definitionClass || !identityClass || !clientIdentityClass || !managerClass
        || !specClass || !paramsClass || !settingsClass) {
        [self failWithMessage:@"系统缺少 FrontBoard 场景接口，无法托管客体界面"];
        return;
    }

    FBSMutableSceneDefinition *definition = [definitionClass definition];
    definition.identity = [identityClass identityForIdentifier:
        [NSString stringWithFormat:@"mimic:%@", self.guestID]];
    definition.clientIdentity = [clientIdentityClass identityForProcessIdentity:self.handle.identity];
    definition.specification = [specClass specification];

    UIMutableApplicationSceneSettings *settings = [[settingsClass alloc] init];
    [self configureSettings:settings foreground:YES
                    guestID:self.guestID
                     insets:[self hostSafeAreaInsets]
            displayConfig:[self hostDisplayConfiguration]];
    FBSMutableSceneParameters *params = [[paramsClass alloc] initWithSettings:settings otherSettings:nil];

    FBSceneManager *manager = [managerClass sharedInstance];
    FBScene *scene = [manager createSceneWithDefinition:definition initialParameters:params];
    if (!scene) {
        [self failWithMessage:@"创建客体场景失败"];
        return;
    }
    self.scene = scene;

    FBScenePresentationManager *presentationManager = scene.uiPresentationManager;
    id<MimicFBScenePresenter> presenter =
        [presentationManager createPresenterWithIdentifier:@"mimic-presenter"];
    if (!presenter) {
        [self failWithMessage:@"创建客体场景 presenter 失败"];
        return;
    }
    self.fallbackPresenter = presenter;
    [presenter activate];

    UIViewController *wrapper = [[UIViewController alloc] init];
    wrapper.view.backgroundColor = UIColor.blackColor;
    UIView *presentationView = presenter.presentationView;
    if (presentationView) {
        presentationView.translatesAutoresizingMaskIntoConstraints = NO;
        [wrapper.view addSubview:presentationView];
        [NSLayoutConstraint activateConstraints:@[
            [presentationView.leadingAnchor constraintEqualToAnchor:wrapper.view.leadingAnchor],
            [presentationView.trailingAnchor constraintEqualToAnchor:wrapper.view.trailingAnchor],
            [presentationView.topAnchor constraintEqualToAnchor:wrapper.view.topAnchor],
            [presentationView.bottomAnchor constraintEqualToAnchor:wrapper.view.bottomAnchor],
        ]];
    }
    self.wrapperVC = wrapper;
    self.isValid = YES;
}

// MARK: - 场景设置

- (UIEdgeInsets)hostSafeAreaInsets {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow) return window.safeAreaInsets;
        }
        if (windowScene.windows.firstObject) return windowScene.windows.firstObject.safeAreaInsets;
    }
    return UIEdgeInsetsZero;
}

- (id)hostDisplayConfiguration {
    id config = nil;
    @try { config = UIScreen.mainScreen.displayConfiguration; } @catch (NSException *e) {}
    return config;
}

- (void)configureSettings:(UIMutableApplicationSceneSettings *)settings
               foreground:(BOOL)foreground
                  guestID:(NSString *)guestID
                   insets:(UIEdgeInsets)insets
            displayConfig:(id)displayConfig {
    settings.foreground = foreground;
    settings.level = 1;
    settings.persistenceIdentifier = guestID;
    settings.canShowAlerts = YES;
    if (displayConfig) settings.displayConfiguration = displayConfig;
    settings.safeAreaInsetsPortrait = insets;
}

- (void)applySettingsForeground:(BOOL)foreground {
    [self fetchSceneIfNeeded];
    FBScene *scene = self.scene;
    if (!scene) return;
    NSString *guestID = self.guestID;
    UIEdgeInsets insets = [self hostSafeAreaInsets];
    id displayConfig = [self hostDisplayConfiguration];
    __weak typeof(self) weakSelf = self;
    @try {
        [scene configureParameters:^(FBSMutableSceneParameters *params) {
            [params updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (strongSelf) {
                    [strongSelf configureSettings:settings foreground:foreground
                                          guestID:guestID insets:insets
                                  displayConfig:displayConfig];
                } else {
                    settings.foreground = foreground;
                }
            }];
        }];
    } @catch (NSException *e) {}
}

// MARK: - 对外接口

- (UIViewController *)placeholderViewController {
    if (self.placeholderVC) return self.placeholderVC;
    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = UIColor.blackColor;
    UILabel *label = [[UILabel alloc] init];
    label.text = self.setupError.localizedDescription ?: @"客体界面加载失败";
    label.textColor = UIColor.whiteColor;
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [vc.view addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.centerXAnchor constraintEqualToAnchor:vc.view.centerXAnchor],
        [label.centerYAnchor constraintEqualToAnchor:vc.view.centerYAnchor],
        [label.leadingAnchor constraintEqualToAnchor:vc.view.leadingAnchor constant:24],
        [label.trailingAnchor constraintEqualToAnchor:vc.view.trailingAnchor constant:-24],
    ]];
    self.placeholderVC = vc;
    return vc;
}

- (UIViewController *)viewController {
    if (self.invalidated || !self.isValid) return [self placeholderViewController];
    if (self.contentVC) {
        [self fetchSceneIfNeeded];
        return self.contentVC;
    }
    if (self.wrapperVC) return self.wrapperVC;
    return [self placeholderViewController];
}

- (void)setForeground:(BOOL)foreground {
    self.foreground = foreground;
    if (self.invalidated) return;
    [self applySettingsForeground:foreground];
}

- (void)invalidate {
    if (self.invalidated) return;
    self.invalidated = YES;
    [self applySettingsForeground:NO];
    @try {
        if ([self.fallbackPresenter respondsToSelector:@selector(invalidate)]) {
            [self.fallbackPresenter invalidate];
        }
    } @catch (NSException *e) {}
    @try {
        if ([self.scene respondsToSelector:@selector(invalidate)]) {
            [self.scene invalidate];
        }
    } @catch (NSException *e) {}
    self.fallbackPresenter = nil;
    self.scenePresenter = nil;
    self.scene = nil;
    self.hostingController = nil;
    self.contentVC = nil;
    self.wrapperVC = nil;
    self.handle = nil;
}

@end
