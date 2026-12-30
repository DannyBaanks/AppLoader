// AppLoaderLiveProcessMain.m
// Derived from LiveContainer/LiveProcess/main.m (upstream commit f7965ef83fe281f008de180c2ac4a90f093451f9, AGPL-3.0).
// Hardened for AppLoader credential isolation:
// - Never receives or stores Apple ID passwords, signing private keys, or pairing files.
// - Activates JIT-less bootstrap via a non-secret sentinel flag (`jitlessEnabled`).
// - Provides an empirical kernel sandbox + Keychain isolation audit probe (`auditProbe`).

#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <unistd.h>
#import <Security/Security.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import "utils.h"
#import "Tweaks/Tweaks.h"
#import "LivePlugInSupport/PrivateXPC.h"
#import "LivePlugInSupport/LivePlugInServer.h"
#import "LCSharedUtils.h"

@interface LiveProcessHandler : NSObject<NSExtensionRequestHandling>
@end

@implementation LiveProcessHandler
static NSExtensionContext *extensionContext;
static NSDictionary *retrievedAppInfo;

+ (NSExtensionContext *)extensionContext {
    return extensionContext;
}

+ (NSDictionary *)retrievedAppInfo {
    return retrievedAppInfo;
}

- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
    extensionContext = context;
    retrievedAppInfo = [context.inputItems.firstObject userInfo];
    CFRunLoopStop(CFRunLoopGetMain());
}
@end

extern int LiveContainerMain(int argc, char *argv[]);
static char **_envp = NULL, **_apple = NULL;

static int runSecurityBoundaryAuditProbe(NSDictionary *appInfo) {
    NSString *privateAdminDir = appInfo[@"auditPrivateAdminDir"];
    NSString *keychainService = appInfo[@"auditKeychainService"] ?: @"dev.isyco.iloaderios.appleid";

    // 1. Attempt raw POSIX read of AppLoader's private admin directory and sealed credentials (outside bookmarks)
    BOOL sandboxBlocked = YES;
    NSString *fsDetail = @"not-provided";
    BOOL sealedCredsBlocked = YES;
    NSString *sealedDetail = @"not-provided";
    if (privateAdminDir.length > 0) {
        int fd = open(privateAdminDir.fileSystemRepresentation, O_RDONLY);
        if (fd >= 0) {
            close(fd);
            sandboxBlocked = NO;
            fsDetail = [NSString stringWithFormat:@"EXPOSED: open(%@) succeeded", privateAdminDir];
        } else {
            int err = errno;
            sandboxBlocked = YES;
            fsDetail = [NSString stringWithFormat:@"BLOCKED (errno=%d: %s)", err, strerror(err)];
        }

        NSString *sealedPath = [privateAdminDir stringByAppendingPathComponent:@".appleid.sealed"];
        int sfd = open(sealedPath.fileSystemRepresentation, O_RDONLY);
        if (sfd >= 0) {
            close(sfd);
            sealedCredsBlocked = NO;
            sealedDetail = @"EXPOSED: open(.appleid.sealed) succeeded";
        } else {
            int serr = errno;
            sealedCredsBlocked = YES;
            sealedDetail = [NSString stringWithFormat:@"BLOCKED (errno=%d: %s)", serr, strerror(serr)];
        }
    }

    // 2. Attempt Keychain read of AppLoader's Apple ID credentials (must NOT exist in shared Keychain)
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: keychainService,
        (__bridge id)kSecAttrAccount: @"primary",
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    OSStatus kcStatus = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    BOOL keychainBlocked = (kcStatus != errSecSuccess) && sealedCredsBlocked;
    if (result) {
        CFRelease(result);
    }
    NSString *kcDetail = (kcStatus != errSecSuccess)
        ? [NSString stringWithFormat:@"BLOCKED (Keychain OSStatus=%d; sealedFile=%@)", (int)kcStatus, sealedDetail]
        : @"EXPOSED: SecItemCopyMatching returned plaintext credential data";

    // 3. Optionally test dlopen of signed TestJITLess.dylib inside LiveProcess kernel sandbox
    BOOL jitlessLoaded = NO;
    NSString *jitlessDetail = @"skipped";
    NSString *testDylibPath = appInfo[@"auditJitlessDylibPath"];
    NSArray *bookmarks = appInfo[@"bookmarks"];
    NSMutableArray<NSURL *> *scopedURLs = [NSMutableArray array];
    for (NSData *bm in bookmarks) {
        BOOL stale = NO;
        NSURL *u = [NSURL URLByResolvingBookmarkData:bm options:0 relativeToURL:nil bookmarkDataIsStale:&stale error:nil];
        if (u && [u startAccessingSecurityScopedResource]) {
            [scopedURLs addObject:u];
        }
    }
    if (testDylibPath.length > 0) {
        unsetenv("LC_JITLESS_TEST_LOADED");
        void *h = dlopen(testDylibPath.fileSystemRepresentation, RTLD_NOW);
        if (h) {
            const char *flag = getenv("LC_JITLESS_TEST_LOADED");
            jitlessLoaded = (flag != NULL && strcmp(flag, "1") == 0);
            jitlessDetail = jitlessLoaded ? @"LOADED (LC_JITLESS_TEST_LOADED=1)" : @"dlopen ok, constructor flag missing";
        } else {
            const char *err = dlerror();
            jitlessDetail = err ? [NSString stringWithUTF8String:err] : @"dlopen failed";
        }
    }

    NSExtensionItem *reply = [NSExtensionItem new];
    reply.userInfo = @{
        @"pid": @(getpid()),
        @"sandboxBlocked": @(sandboxBlocked),
        @"fsDetail": fsDetail,
        @"keychainBlocked": @(keychainBlocked),
        @"kcDetail": kcDetail,
        @"jitlessLoaded": @(jitlessLoaded),
        @"jitlessDetail": jitlessDetail,
    };
    [[LiveProcessHandler extensionContext] completeRequestReturningItems:@[reply] completionHandler:^(BOOL expired) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(100 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            exit(0);
        });
    }];
    CFRunLoopRun();
    return 0;
}

int LiveProcessMain(int argc, char *argv[]) {
    CFRunLoopRun();
    NSDictionary *appInfo = LiveProcessHandler.retrievedAppInfo;
    NSCAssert(appInfo, @"Failed to retrieve app info");

    if ([appInfo[@"auditProbe"] boolValue]) {
        return runSecurityBoundaryAuditProbe(appInfo);
    }

    NSString *customPayloadDylib = appInfo[@"customPayloadDylib"];
    if (customPayloadDylib) {
        void *handle = dlopen(customPayloadDylib.fileSystemRepresentation, RTLD_LAZY);
        NSCAssert(handle != NULL, @"Failed to load custom payload dylib at path: %@", customPayloadDylib);
        NSString *customPayloadEntry = appInfo[@"customPayloadEntry"];
        NSCAssert(customPayloadEntry, @"Missing customPayloadEntry");
        int (*payloadEntry)(int, char **, char **, char **) = dlsym(handle, customPayloadEntry.UTF8String);
        return payloadEntry(argc, argv, _envp, _apple);
    }

    NSLog(@"[AppLoader-LiveProcess] Launching isolated guest: %@", appInfo[@"selected"]);
    setenv("LP_HOME_PATH", getenv("HOME"), 1);
    const char *overrideHomePath = [appInfo[@"lcHomePath"] fileSystemRepresentation];
    if (overrideHomePath) {
        setenv("LC_HOME_PATH", overrideHomePath, 1);
    }

    NSUserDefaults *lcUserDefaults = NSUserDefaults.standardUserDefaults;
    [lcUserDefaults setObject:appInfo[@"hostUrlScheme"] forKey:@"hostUrlScheme"];
    [lcUserDefaults setObject:appInfo[@"launchAppUrlScheme"] forKey:@"launchAppUrlScheme"];
    [lcUserDefaults setObject:appInfo[@"selected"] forKey:@"selected"];
    [lcUserDefaults setObject:appInfo[@"selectedContainer"] forKey:@"selectedContainer"];

    // Non-secret JIT-less marker: tells LCBootstrap that guest binaries are signed with the
    // host team certificate (JIT-less mode) without ever passing a real password or private key.
    NSUserDefaults *sharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:[LCSharedUtils appGroupID]];
    if ([appInfo[@"jitlessEnabled"] boolValue]) {
        [lcUserDefaults setObject:@"APPLOADER_JITLESS_MANAGED" forKey:@"LCCertificatePassword"];
        [sharedDefaults setObject:@"APPLOADER_JITLESS_MANAGED" forKey:@"LCCertificatePassword"];
    } else {
        [lcUserDefaults removeObjectForKey:@"LCCertificatePassword"];
        [sharedDefaults removeObjectForKey:@"LCCertificatePassword"];
    }

    NSArray *bookmarks = appInfo[@"bookmarks"];
    static NSMutableArray<NSURL *> *bookmarkedUrls;
    bookmarkedUrls = [NSMutableArray array];
    for (NSData *bm in bookmarks) {
        BOOL isStale = NO;
        NSError *error = nil;
        NSURL *resolved = [NSURL URLByResolvingBookmarkData:bm options:0 relativeToURL:nil bookmarkDataIsStale:&isStale error:&error];
        if (resolved && [resolved startAccessingSecurityScopedResource]) {
            [bookmarkedUrls addObject:resolved];
        } else {
            NSLog(@"[AppLoader-LiveProcess] Bookmark resolution warning: %@", error);
        }
    }
    // AppLoader 2 hosts guests stored in AppLoader's container; it forwards raw sandbox extensions.
    int64_t (*consume)(const char *) = dlsym(RTLD_DEFAULT, "sandbox_extension_consume");
    for (NSString *permit in appInfo[@"permits"]) {
        if (!consume || consume(permit.UTF8String) < 0) {
            NSLog(@"[AppLoader-LiveProcess] Sandbox extension rejected (errno=%d)", errno);
        }
    }

    return LiveContainerMain(argc, argv);
}

__attribute__((visibility("default")))
int UIApplicationMain(int argc, char *argv[], NSString *principalClassName, NSString *delegateClassName) {
    return LiveProcessMain(argc, argv);
}

static void *(*orig_dlopen)(void *dyldApiInstancePtr, const char *path, int mode);
static void *hook_dlopen(void *dyldApiInstancePtr, const char *path, int mode) {
    const char *UIKitFrameworkPath = "/System/Library/Frameworks/UIKit.framework/UIKit";
    if (path && !strncmp(path, UIKitFrameworkPath, strlen(UIKitFrameworkPath))) {
        performHookDyldApi("dlopen", 2, (void **)&orig_dlopen, orig_dlopen);
        return RTLD_MAIN_ONLY;
    } else {
        __attribute__((musttail)) return orig_dlopen(dyldApiInstancePtr, path, mode);
    }
}

extern int LivePlugInMain(int argc, char *argv[], char *envp[], char *apple[]);

int NSExtensionMain(int argc, char *argv[], char *envp[], char *apple[]) {
    xpc_object_t properties = launch_copy_extension_properties_for_pid(getpid());
    pid_t expectedHostPID = (pid_t)xpc_dictionary_get_int64(properties, "XPCExtensionHostPID");

    NSString *appGroup = LCSharedUtils.appGroupID;
    if (appGroup.length > 0) {
        NSString *service = LCLivePlugInServiceName(appGroup, expectedHostPID);
        mach_port_t port = MACH_PORT_NULL;
        kern_return_t status = bootstrap_look_up(bootstrap_port, service.UTF8String, &port);
        if (status == KERN_SUCCESS && MACH_PORT_VALID(port)) {
            mach_port_deallocate(mach_task_self(), port);
            return LivePlugInMain(argc, argv, envp, apple);
        }
    }

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
    method_setImplementation(
        class_getInstanceMethod(NSClassFromString(@"NSXPCDecoder"), @selector(_validateAllowedClass:forKey:allowingInvocations:)),
        (IMP)hook_do_nothing
    );
#pragma clang diagnostic pop

    performHookDyldApi("dlopen", 2, (void **)&orig_dlopen, hook_dlopen);
    _envp = envp;
    _apple = apple;
    int (*orig_NSExtensionMain)(int argc, char *argv[]) = dlsym(RTLD_NEXT, "NSExtensionMain");
    return orig_NSExtensionMain(argc, argv);
}
