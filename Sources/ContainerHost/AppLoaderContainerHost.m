// AppLoaderContainerHost.m
// Host-side Objective-C adapter bridging AppLoader (SwiftUI) to upstream LiveContainer
// runtime (commit f7965ef83fe281f008de180c2ac4a90f093451f9, AGPL-3.0).
//
// Security invariant:
// - Guest apps ALWAYS launch inside an isolated `LiveProcess.appex` OS process.
// - Security-Scoped Bookmarks are strictly limited to the specific guest bundle + guest data dir.
// - AppLoader's private admin dir (`Documents/iLoaderIOS`) and Keychain are NEVER shared with guests.

#import "../CContainerHost/include/AppLoaderContainerHost.h"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <mach-o/loader.h>
#import <signal.h>
#import <unistd.h>
#import "FoundationPrivate.h"
#import "LCMachOUtils.h"
#import "LCSharedUtils.h"
#import "utils.h"
#import "UIKitPrivate+MultitaskSupport.h"

extern void UIKitFixesInit(void);

@interface NSExtension (AppLoaderCompletion)
- (void)setRequestCompletionBlock:(void (^)(NSUUID *requestIdentifier, NSArray *extensionItems))block;
@end

static void copy_cstr(const char *src, char *dst, size_t cap) {
    if (!dst || cap == 0) return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    strlcpy(dst, src, cap);
}

static NSString *resolveLiveProcessIdentifier(void) {
    NSString *mainId = NSBundle.mainBundle.bundleIdentifier;
    if (mainId.length > 0) {
        NSString *candidate = [mainId stringByAppendingString:@".LiveProcess"];
        if ([NSExtension extensionWithIdentifier:candidate error:nil]) {
            return candidate;
        }
    }
    NSString *team = LCSharedUtils.teamIdentifier;
    if (mainId.length > 0 && team.length > 0) {
        NSString *alt = [NSString stringWithFormat:@"%@.%@.LiveProcess", mainId, team];
        if ([NSExtension extensionWithIdentifier:alt error:nil]) {
            return alt;
        }
    }
    NSURL *plugInsURL = NSBundle.mainBundle.builtInPlugInsURL;
    NSURL *lpURL = [plugInsURL URLByAppendingPathComponent:@"LiveProcess.appex"];
    NSBundle *lpBundle = [NSBundle bundleWithURL:lpURL];
    if (lpBundle.bundleIdentifier.length > 0) {
        if ([NSExtension extensionWithIdentifier:lpBundle.bundleIdentifier error:nil]) {
            return lpBundle.bundleIdentifier;
        }
    }
    return nil;
}

bool al_liveprocess_bundle_id(char *out_buf, size_t out_cap) {
    @autoreleasepool {
        NSString *bid = resolveLiveProcessIdentifier();
        if (bid.length == 0) {
            copy_cstr("", out_buf, out_cap);
            return false;
        }
        copy_cstr(bid.UTF8String, out_buf, out_cap);
        return true;
    }
}

int al_patch_macho_for_container(
    const char *exec_path,
    bool inject_tweaks,
    char *err_buf,
    size_t err_cap
) {
    @autoreleasepool {
        if (!exec_path || exec_path[0] == '\0') {
            copy_cstr("Missing guest executable path", err_buf, err_cap);
            return -2;
        }
        __block BOOL isEncrypted = NO;
        __block int patchFlags = 0;

        NSString *parseErr = LCParseMachO(exec_path, false, ^(const char *path, struct mach_header_64 *header, int fd, void *filePtr) {
            if (LCIsMachOEncrypted(header)) {
                isEncrypted = YES;
                return;
            }
            patchFlags |= LCPatchExecSlice(path, header, inject_tweaks);
            LCPatchAddRPath(path, header);
        });

        if (isEncrypted) {
            copy_cstr("Binario cifrado con FairPlay DRM (App Store). AppLoader no elude FairPlay; usa un IPA propio o sin cifrar.", err_buf, err_cap);
            return -1;
        }
        if (parseErr != nil) {
            copy_cstr(parseErr.UTF8String, err_buf, err_cap);
            return -2;
        }
        if (patchFlags != 0) {
            NSString *note = [NSString stringWithFormat:@"patched_flags=%d", patchFlags];
            copy_cstr(note.UTF8String, err_buf, err_cap);
        } else {
            copy_cstr("ok", err_buf, err_cap);
        }
        return 0;
    }
}

static NSString *al_probe_macho_lv(const char *path) {
    __block BOOL foundArm64 = NO;
    __block int addRc = -999;
    __block int addErr = 0;
    __block int lvRc = -999;
    __block int lvErr = 0;
    __block NSString *lvMsg = @"";
    __block uint32_t csOff = 0;
    __block uint32_t csSize = 0;

    NSString *parseErr = LCParseMachO(path, true, ^(const char *p, struct mach_header_64 *header, int fd, void *filePtr) {
        if (foundArm64 || header->cputype != CPU_TYPE_ARM64) return;
        foundArm64 = YES;

        uint8_t *lcPtr = (uint8_t *)header + sizeof(struct mach_header_64);
        struct linkedit_data_command *csCmd = NULL;
        for (uint32_t i = 0; i < header->ncmds; i++) {
            struct load_command *lc = (struct load_command *)lcPtr;
            if (lc->cmd == LC_CODE_SIGNATURE) {
                csCmd = (struct linkedit_data_command *)lc;
                break;
            }
            lcPtr += lc->cmdsize;
        }
        if (!csCmd) {
            lvMsg = @"no LC_CODE_SIGNATURE";
            return;
        }
        csOff = csCmd->dataoff;
        csSize = csCmd->datasize;

        off_t sliceOffset = (off_t)((uint8_t *)header - (uint8_t *)filePtr);
        fsignatures_t siginfo;
        memset(&siginfo, 0, sizeof(siginfo));
        siginfo.fs_file_start = sliceOffset;
        siginfo.fs_blob_start = (void *)(uintptr_t)csCmd->dataoff;
        siginfo.fs_blob_size = csCmd->datasize;
        errno = 0;
        addRc = fcntl(fd, F_ADDFILESIGS_RETURN, &siginfo);
        addErr = (addRc == -1) ? errno : 0;

        fchecklv_t checkInfo;
        char messageBuffer[512];
        memset(&checkInfo, 0, sizeof(checkInfo));
        memset(messageBuffer, 0, sizeof(messageBuffer));
        checkInfo.lv_error_message_size = sizeof(messageBuffer);
        checkInfo.lv_error_message = messageBuffer;
        checkInfo.lv_file_start = sliceOffset;
        errno = 0;
        lvRc = fcntl(fd, F_CHECK_LV, &checkInfo);
        lvErr = (lvRc == -1) ? errno : 0;
        if (messageBuffer[0] != '\0') {
            lvMsg = [NSString stringWithUTF8String:messageBuffer] ?: @"";
        }
    });

    if (parseErr != nil) {
        return [NSString stringWithFormat:@"parseErr=%@", parseErr];
    }
    if (!foundArm64) {
        return @"no arm64 slice";
    }
    return [NSString stringWithFormat:@"cs=0x%x+0x%x addSigs=%d(e=%d) checkLV=%d(e=%d) lvMsg=\"%@\"",
            csOff, csSize, addRc, addErr, lvRc, lvErr, lvMsg];
}

int al_run_jitless_dylib_test(
    const char *signed_dylib_path,
    char *detail_buf,
    size_t detail_cap
) {
    @autoreleasepool {
        if (!signed_dylib_path || signed_dylib_path[0] == '\0') {
            copy_cstr("Missing signed TestJITLess.dylib path", detail_buf, detail_cap);
            return -1;
        }
        unsetenv("LC_JITLESS_TEST_LOADED");
        void *handle = dlopen(signed_dylib_path, RTLD_NOW);
        if (!handle) {
            const char *err = dlerror();
            NSString *dlErrStr = err ? [NSString stringWithUTF8String:err] : @"dlopen returned NULL";
            NSString *rustProbe = al_probe_macho_lv(signed_dylib_path);

            // Control A/B: probar copia SIN modificar de Frameworks/TestJITLess.dylib (firmada con el cert del host)
            NSString *ctrlSummary = @"ctrl=skipped";
            NSString *bundled = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/TestJITLess.dylib"];
            NSString *signedDir = [[NSString stringWithUTF8String:signed_dylib_path] stringByDeletingLastPathComponent];
            NSString *ctrlPath = [signedDir stringByAppendingPathComponent:
                [NSString stringWithFormat:@"TestJITLess_hostctrl_%ld.dylib", (long)time(NULL)]];
            if ([NSFileManager.defaultManager fileExistsAtPath:bundled]) {
                [NSFileManager.defaultManager removeItemAtPath:ctrlPath error:nil];
                if ([NSFileManager.defaultManager copyItemAtPath:bundled toPath:ctrlPath error:nil]) {
                    NSString *ctrlLV = al_probe_macho_lv(ctrlPath.UTF8String);
                    unsetenv("LC_JITLESS_TEST_LOADED");
                    void *ch = dlopen(ctrlPath.UTF8String, RTLD_NOW);
                    const char *cerr = ch ? NULL : dlerror();
                    const char *cflag = getenv("LC_JITLESS_TEST_LOADED");
                    BOOL cLoaded = (ch != NULL && cflag != NULL && strcmp(cflag, "1") == 0);
                    ctrlSummary = [NSString stringWithFormat:@"hostCtrl(%@) dlopen=%@",
                                   ctrlLV,
                                   cLoaded ? @"PASS(LC_JITLESS_TEST_LOADED=1)" :
                                   (ch ? @"LOADED_NO_CTOR" : (cerr ? [NSString stringWithUTF8String:cerr] : @"FAIL"))];
                    [NSFileManager.defaultManager removeItemAtPath:ctrlPath error:nil];
                }
            }

            NSString *full = [NSString stringWithFormat:@"[KERNEL rust] %@\n[KERNEL %@]\ndlopen: %@",
                              rustProbe, ctrlSummary, dlErrStr];
            NSString *reportPath = [signedDir stringByAppendingPathComponent:@"last_lc04_report.txt"];
            [full writeToFile:reportPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            copy_cstr(full.UTF8String, detail_buf, detail_cap);
            return -2;
        }
        const char *flag = getenv("LC_JITLESS_TEST_LOADED");
        if (flag && strcmp(flag, "1") == 0) {
            copy_cstr("PASS: TestJITLess.dylib cargado sin JIT (LC_JITLESS_TEST_LOADED=1)", detail_buf, detail_cap);
            return 0;
        }
        copy_cstr("dlopen cargó el binario pero el constructor no fijó LC_JITLESS_TEST_LOADED=1", detail_buf, detail_cap);
        return -3;
    }
}

void al_run_liveprocess_security_audit(
    const char *private_admin_dir,
    const char *keychain_service,
    const char *signed_test_dylib_path,
    al_audit_callback_t callback,
    void *ctx
) {
    @autoreleasepool {
        if (!callback) return;
        NSString *extId = resolveLiveProcessIdentifier();
        if (extId.length == 0) {
            callback(false, false, false, false, 0, "{\"error\":\"LiveProcess.appex no encontrada o no registrada\"}", ctx);
            return;
        }
        NSError *extErr = nil;
        NSExtension *ext = [NSExtension extensionWithIdentifier:extId error:&extErr];
        if (!ext || extErr) {
            NSString *msg = [NSString stringWithFormat:@"{\"error\":\"%@\"}", extErr.localizedDescription ?: @"No se pudo inicializar NSExtension"];
            callback(false, false, false, false, 0, msg.UTF8String, ctx);
            return;
        }

        NSMutableArray *bookmarks = [NSMutableArray array];
        NSMutableDictionary *userInfo = [@{
            @"auditProbe": @YES,
            @"auditPrivateAdminDir": private_admin_dir ? [NSString stringWithUTF8String:private_admin_dir] : @"",
            @"auditKeychainService": keychain_service ? [NSString stringWithUTF8String:keychain_service] : @"dev.isyco.iloaderios.appleid",
            @"bookmarks": bookmarks,
        } mutableCopy];

        if (signed_test_dylib_path && signed_test_dylib_path[0] != '\0') {
            NSString *dylibStr = [NSString stringWithUTF8String:signed_test_dylib_path];
            NSURL *dylibURL = [NSURL fileURLWithPath:dylibStr];
            NSData *bm = [dylibURL bookmarkDataWithOptions:(1 << 11) includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
            if (bm) {
                [bookmarks addObject:bm];
                userInfo[@"auditJitlessDylibPath"] = dylibStr;
            }
        }

        NSExtensionItem *item = [NSExtensionItem new];
        item.userInfo = userInfo;

        __block BOOL finished = NO;
        [ext setRequestCompletionBlock:^(NSUUID *requestIdentifier, NSArray *extensionItems) {
            if (finished) return;
            finished = YES;
            NSExtensionItem *first = extensionItems.firstObject;
            NSDictionary *reply = first.userInfo ?: @{};
            BOOL sandboxBlocked = [reply[@"sandboxBlocked"] boolValue];
            BOOL keychainBlocked = [reply[@"keychainBlocked"] boolValue];
            BOOL jitlessLoaded = [reply[@"jitlessLoaded"] boolValue];
            int childPid = [reply[@"pid"] intValue];
            NSData *jsonData = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
            NSString *jsonStr = jsonData ? [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding] : @"{}";
            callback(true, sandboxBlocked, keychainBlocked, jitlessLoaded, childPid, jsonStr.UTF8String, ctx);
        }];
        [ext setRequestCancellationBlock:^(NSUUID *requestIdentifier, NSError *error) {
            if (finished) return;
            finished = YES;
            NSString *msg = [NSString stringWithFormat:@"{\"error\":\"Audit cancelado: %@\"}", error.localizedDescription ?: @"desconocido"];
            callback(true, false, false, false, 0, msg.UTF8String, ctx);
        }];
        [ext setRequestInterruptionBlock:^(NSUUID *requestIdentifier) {
            if (finished) return;
            finished = YES;
            callback(true, false, false, false, 0, "{\"error\":\"LiveProcess interrumpido antes de responder\"}", ctx);
        }];

        [ext beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *identifier) {
            if (!identifier && !finished) {
                finished = YES;
                callback(true, false, false, false, 0, "{\"error\":\"No se pudo iniciar LiveProcess para auditoría\"}", ctx);
            }
        }];
    }
}

// MARK: - AppLoaderGuestSceneViewController (Isolated LiveProcess Scene Host)

@interface AppLoaderGuestSceneViewController : UIViewController<_UISceneSettingsDiffAction>
@property(nonatomic, copy) NSString *guestFolderName;
@property(nonatomic, copy) NSString *dataUUID;
@property(nonatomic, copy) NSString *lcHomePath;
@property(nonatomic, copy) NSString *guestBundlePath;
@property(nonatomic, copy) NSString *guestDataPath;
@property(nonatomic, assign) BOOL jitlessEnabled;
/// Permisos prestados por AppLoader cuando quien abre la app es AppLoader 2.
@property(nonatomic, copy) NSArray<NSString *> *permits;
@property(nonatomic, assign) al_scene_event_callback_t eventCallback;
@property(nonatomic, assign) void *eventCtx;

@property(nonatomic, strong) NSExtension *extension;
@property(nonatomic, strong) NSUUID *requestIdentifier;
@property(nonatomic, assign) int pid;
@property(nonatomic, copy) NSString *sceneID;
@property(nonatomic, strong) UIView *contentView;
@property(nonatomic, strong) _UIScenePresenter *presenter;
@property(nonatomic, strong) _UISceneHostingController *hostingController API_AVAILABLE(ios(17.0));
@property(nonatomic, assign) BOOL cleanupCalled;
@property(nonatomic, assign) BOOL launched;
@property(nonatomic, assign) BOOL reportedError;
@property(nonatomic, assign) BOOL terminated;
@property(nonatomic, weak) UIWindowScene *observedScene;
- (void)terminateGuest;
@end

@implementation AppLoaderGuestSceneViewController

- (instancetype)initWithGuestFolder:(NSString *)folder
                           dataUUID:(NSString *)dataUUID
                         lcHomePath:(NSString *)lcHomePath
                    guestBundlePath:(NSString *)bundlePath
                      guestDataPath:(NSString *)dataPath
                     jitlessEnabled:(BOOL)jitlessEnabled
                           callback:(al_scene_event_callback_t)callback
                                ctx:(void *)ctx {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _guestFolderName = [folder copy];
        _dataUUID = [dataUUID copy];
        _lcHomePath = [lcHomePath copy];
        _guestBundlePath = [bundlePath copy];
        _guestDataPath = [dataPath copy];
        _jitlessEnabled = jitlessEnabled;
        _eventCallback = callback;
        _eventCtx = ctx;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self launchIfNeeded];
    [self observeWindowScene];
}

- (void)launchIfNeeded {
    if (self.launched || self.terminated) return;
    self.launched = YES;
    [self startIsolatedGuestProcess];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self setGuestForeground:YES];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    // Oculta, pero viva: para el invitado es como pasar a segundo plano.
    [self setGuestForeground:NO];
}

- (void)setGuestForeground:(BOOL)foreground {
    [self.presenter.scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.foreground = foreground;
    }];
}

- (void)observeWindowScene {
    UIWindowScene *scene = self.view.window.windowScene;
    if (!self.sceneID || !scene || self.cleanupCalled || self.observedScene == scene) return;
    [self.observedScene _unregisterSettingsDiffActionArrayForKey:self.sceneID];
    [scene _registerSettingsDiffActionArray:@[self] forKey:self.sceneID];
    self.observedScene = scene;
}

- (void)emitEvent:(int)kind pid:(int)pid message:(NSString *)msg {
    NSString *safeMsg = msg ?: @"";
    dispatch_async(dispatch_get_main_queue(), ^{
        // Se lee aquí: terminateGuest lo anula antes de que Swift libere ctx.
        al_scene_event_callback_t cb = self.eventCallback;
        if (cb) cb(kind, pid, safeMsg.UTF8String, self.eventCtx);
    });
}

- (void)startIsolatedGuestProcess {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIKitFixesInit();
    });

    NSString *extId = resolveLiveProcessIdentifier();
    if (extId.length == 0) {
        [self emitEvent:1 pid:0 message:@"No se encontró la extensión LiveProcess.appex. Reinstala AppLoader manteniendo todas las extensiones."];
        return;
    }

    NSError *err = nil;
    self.extension = [NSExtension extensionWithIdentifier:extId error:&err];
    if (!self.extension || err) {
        [self emitEvent:1 pid:0 message:err.localizedDescription ?: @"No se pudo crear NSExtension para LiveProcess."];
        return;
    }
    self.extension.preferredLanguages = @[];

    // Strictly scoped bookmarks: ONLY this guest's .app bundle and its own Data/Application/<UUID>.
    // AppLoader's Documents/iLoaderIOS (pairing, Apple ID, Rust signing keys) is NEVER bookmarked.
    NSMutableArray *bookmarks = [NSMutableArray array];
    NSURL *bundleURL = [NSURL fileURLWithPath:self.guestBundlePath];
    NSURL *dataURL = [NSURL fileURLWithPath:self.guestDataPath];
    NSData *bundleBM = [bundleURL bookmarkDataWithOptions:(1 << 11) includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
    NSData *dataBM = [dataURL bookmarkDataWithOptions:(1 << 11) includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
    if (bundleBM) [bookmarks addObject:bundleBM];
    if (dataBM) [bookmarks addObject:dataBM];
    // Un marcador solo le sirve a la app que lo creó; los permisos prestados van aparte.
    if (self.permits) [bookmarks removeAllObjects];
    NSString *hostScheme = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"][0][@"CFBundleURLSchemes"][0];

    NSExtensionItem *item = [NSExtensionItem new];
    item.userInfo = @{
        @"hostUrlScheme": hostScheme ?: @"apploader",
        @"selected": self.guestFolderName,
        @"selectedContainer": self.dataUUID,
        @"lcHomePath": self.lcHomePath,
        @"bookmarks": bookmarks,
        @"permits": self.permits ?: @[],
        @"jitlessEnabled": @(self.jitlessEnabled),
    };

    __weak typeof(self) weakSelf = self;
    [self.extension setRequestCancellationBlock:^(NSUUID *uuid, NSError *error) {
        weakSelf.reportedError = YES;
        [weakSelf cleanupScene];
        [weakSelf emitEvent:1 pid:0 message:error.localizedDescription ?: @"El proceso invitado se detuvo."];
    }];
    [self.extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf cleanupScene];
        if (!weakSelf.reportedError) {
            [weakSelf emitEvent:1 pid:0 message:@"El proceso invitado LiveProcess se cerró inesperadamente al arrancar. Verifica el diagnóstico LC-04 (JIT-less) y el perfil de firma."];
        }
    }];

    NSExtension *extension = self.extension;
    [extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *identifier) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.terminated) {
                // Se cerró antes de que iOS entregara el PID: sin esto quedaría un proceso sin dueño.
                if (identifier) [extension _kill:SIGKILL];
                return;
            }
            if (!identifier) {
                [strongSelf emitEvent:1 pid:0 message:@"No se pudo iniciar el proceso aislado LiveProcess (cierre inesperado al arrancar)."];
                return;
            }
            strongSelf.requestIdentifier = identifier;
            strongSelf.pid = [extension pidForRequestIdentifier:identifier];
            [strongSelf emitEvent:0 pid:strongSelf.pid message:@"Ejecutando en LiveProcess aislado"];
            [strongSelf setupScenePresenter];
        });
    }];
}

- (void)setupScenePresenter {
    if (self.pid <= 0 || self.terminated) return;

    RBSProcessPredicate *predicate = [PrivClass(RBSProcessPredicate) predicateMatchingIdentifier:@(self.pid)];
    FBProcessManager *manager = [PrivClass(FBProcessManager) sharedInstance];
    RBSProcessHandle *processHandle = [PrivClass(RBSProcessHandle) handleForPredicate:predicate error:nil];
    if (!processHandle) {
        [self emitEvent:1 pid:self.pid message:@"No se pudo obtener RBSProcessHandle para el proceso invitado."];
        return;
    }
    [manager registerProcessForAuditToken:processHandle.auditToken];

    UIApplicationSceneSpecification *specification = [PrivClass(UIApplicationSceneSpecification) specification];
    CGRect bounds = self.view.bounds;
    UIEdgeInsets safeArea = self.view.safeAreaInsets;

    void (^updateSceneSettings)(id) = ^void(UIMutableApplicationSceneSettings *settings) {
        settings.canShowAlerts = YES;
        settings.displayConfiguration = UIScreen.mainScreen.displayConfiguration;
        settings.foreground = YES;
        settings.level = 1;
        settings.persistenceIdentifier = self.dataUUID;
        settings.statusBarDisabled = YES;
        settings.frame = bounds;
        settings.safeAreaInsetsPortrait = safeArea;
    };
    void (^updateSceneClientSettings)(id) = ^void(UIMutableApplicationSceneClientSettings *clientSettings) {
        clientSettings.interfaceOrientation = UIInterfaceOrientationPortrait;
        clientSettings.statusBarStyle = 0;
    };

    if (@available(iOS 18.0, *)) {
        _UISceneHostingControllerAdvancedConfiguration *config = [[PrivClass(_UISceneHostingControllerAdvancedConfiguration) alloc] initWithProcessIdentity:processHandle.identity];
        config.sceneSpecification = specification;
        if (@available(iOS 27.0, *)) {
        } else {
            config.additionalExtensions = [NSOrderedSet orderedSetWithArray:@[
                PrivClass(_UISceneHostingEventDeferringExtension),
            ]];
        }
        self.hostingController = [[PrivClass(_UISceneHostingController) alloc] initWithAdvancedConfiguration:config];
        self.contentView = self.hostingController.sceneViewController.view;
        self.contentView.frame = bounds;
        self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.presenter = [self.contentView valueForKey:@"_scenePresenter"];
        self.sceneID = self.presenter.identifier;
        FBScene *scene = self.presenter.scene;
        [scene configureParameters:^(FBSMutableSceneParameters *parameters) {
            [parameters updateSettingsWithBlock:updateSceneSettings];
            [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        }];
        _UISceneEventDeferringHostComponent *deferring = self.hostingController._eventDeferringComponent;
        if (@available(iOS 27.0, *)) {
            if (deferring) {
                [deferring setValue:self forKey:@"_firstResponderTrackingSelectionPath"];
                deferring.grantBehavior = 2;
                deferring.selectionRequestBehavior = 2;
            }
        }
        [self addChildViewController:self.hostingController.sceneViewController];
        [self.view addSubview:self.contentView];
        [self.hostingController.sceneViewController didMoveToParentViewController:self];

        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center removeObserver:self.extension name:UIApplicationDidBecomeActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillEnterForegroundNotification object:UIApp];
    } else {
        self.sceneID = [NSString stringWithFormat:@"sceneID:AppLoader-%@", self.dataUUID];
        FBSMutableSceneDefinition *definition = [PrivClass(FBSMutableSceneDefinition) definition];
        definition.identity = [PrivClass(FBSSceneIdentity) identityForIdentifier:self.sceneID];
        definition.clientIdentity = [PrivClass(FBSSceneClientIdentity) identityForProcessIdentity:processHandle.identity];
        definition.specification = specification;

        FBSMutableSceneParameters *parameters = [PrivClass(FBSMutableSceneParameters) parametersForSpecification:specification];
        [parameters updateSettingsWithBlock:updateSceneSettings];
        [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        FBScene *scene = [[PrivClass(FBSceneManager) sharedInstance] createSceneWithDefinition:definition initialParameters:parameters];
        self.presenter = [scene.uiPresentationManager createPresenterWithIdentifier:self.sceneID];
        [self.presenter modifyPresentationContext:^(UIMutableScenePresentationContext *context) {
            context.appearanceStyle = 2;
        }];
        [self.presenter activate];

        self.contentView = [[UIView alloc] initWithFrame:bounds];
        self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        UIView *pView = self.presenter.presentationView;
        pView.frame = bounds;
        pView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.contentView addSubview:pView];
        [self.view addSubview:self.contentView];
    }

    [self observeWindowScene];
    if (!self.view.window) [self setGuestForeground:NO];
}

- (void)_performActionsForUIScene:(UIScene *)scene
              withUpdatedFBSScene:(id)fbsScene
                     settingsDiff:(FBSSceneSettingsDiff *)diff
                     fromSettings:(UIApplicationSceneSettings *)settings
                transitionContext:(id)context
              lifecycleActionType:(uint32_t)actionType {
    if (self.pid > 0 && getpgid(self.pid) <= 0) {
        [self cleanupScene];
        [self emitEvent:2 pid:0 message:@"Aplicación contenida finalizada."];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // Al volver de otra app, iOS puede colocar la vista sin avisar con viewDidAppear.
    if (self.view.window && !CGRectIsEmpty(self.view.bounds)) [self launchIfNeeded];
    if (self.contentView) {
        self.contentView.frame = self.view.bounds;
    }
    BOOL hasHostingController = NO;
    if (@available(iOS 17.0, *)) {
        hasHostingController = (self.hostingController != nil);
    }
    if (!hasHostingController && self.presenter.scene) {
        CGRect bounds = self.view.bounds;
        UIEdgeInsets insets = self.view.safeAreaInsets;
        [self.presenter.scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.frame = bounds;
            settings.safeAreaInsetsPortrait = insets;
        }];
    }
}

- (void)cleanupScene {
    if (self.cleanupCalled) return;
    self.cleanupCalled = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.sceneID) {
            // Oculta ya no tiene ventana: se usa la escena donde se registró.
            [self.observedScene _unregisterSettingsDiffActionArrayForKey:self.sceneID];
            [[PrivClass(FBSceneManager) sharedInstance] destroyScene:self.sceneID withTransitionContext:nil];
        }
        [self.presenter invalidate];
        self.presenter = nil;
        if (@available(iOS 17.0, *)) {
            [self.hostingController invalidate];
            [self.hostingController.sceneViewController removeFromParentViewController];
            self.hostingController = nil;
        }
    });
}

- (void)terminateGuest {
    self.terminated = YES;
    self.reportedError = YES;
    self.eventCallback = NULL;
    if (self.extension && self.pid > 0 && getpgid(self.pid) > 0) {
        [self.extension _kill:SIGTERM];
        NSExtension *ext = self.extension;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [ext _kill:SIGKILL];
        });
    }
    [self cleanupScene];
}

- (void)dealloc {
    [self terminateGuest];
}

@end

void *al_create_guest_scene_controller(
    const char *guest_folder_name,
    const char *data_uuid,
    const char *lc_home_path,
    const char *guest_bundle_path,
    const char *guest_data_path,
    bool jitless_enabled,
    al_scene_event_callback_t callback,
    void *ctx
) {
    @autoreleasepool {
        AppLoaderGuestSceneViewController *vc = [[AppLoaderGuestSceneViewController alloc]
            initWithGuestFolder:[NSString stringWithUTF8String:guest_folder_name ?: ""]
                       dataUUID:[NSString stringWithUTF8String:data_uuid ?: ""]
                     lcHomePath:[NSString stringWithUTF8String:lc_home_path ?: ""]
                guestBundlePath:[NSString stringWithUTF8String:guest_bundle_path ?: ""]
                  guestDataPath:[NSString stringWithUTF8String:guest_data_path ?: ""]
                 jitlessEnabled:jitless_enabled
                       callback:callback
                            ctx:ctx];
        return (__bridge_retained void *)vc;
    }
}

void al_set_guest_permits(void *controller_ptr, const void *plist, size_t length) {
    if (!controller_ptr || !plist) return;
    AppLoaderGuestSceneViewController *vc = (__bridge AppLoaderGuestSceneViewController *)controller_ptr;
    NSData *data = [NSData dataWithBytes:plist length:length];
    NSArray *list = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    if ([list isKindOfClass:NSArray.class]) vc.permits = list;
}

void al_terminate_guest_scene_controller(void *controller_ptr) {
    if (!controller_ptr) return;
    @autoreleasepool {
        AppLoaderGuestSceneViewController *vc = (__bridge AppLoaderGuestSceneViewController *)controller_ptr;
        [vc terminateGuest];
    }
}
