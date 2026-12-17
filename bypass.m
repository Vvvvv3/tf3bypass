#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <string.h>
#import <ctype.h>
#import <stdarg.h>
#import <unistd.h>
#import <stdlib.h>
#import <dispatch/dispatch.h>

typedef struct Il2CppDomain Il2CppDomain;
typedef struct Il2CppAssembly Il2CppAssembly;
typedef struct Il2CppImage Il2CppImage;
typedef struct Il2CppClass Il2CppClass;
typedef struct MethodInfo MethodInfo;
typedef struct FieldInfo FieldInfo;
typedef struct Il2CppType Il2CppType;
typedef struct Il2CppObject Il2CppObject;
typedef struct Il2CppException Il2CppException;
typedef struct Il2CppThread Il2CppThread;

static Il2CppDomain* (*fn_domain_get)(void);
static const Il2CppAssembly** (*fn_domain_get_assemblies)(const Il2CppDomain*, size_t*);
static Il2CppImage* (*fn_assembly_get_image)(const Il2CppAssembly*);
static const char* (*fn_image_get_name)(const Il2CppImage*);
static Il2CppClass* (*fn_class_from_name)(const Il2CppImage*, const char*, const char*);
static FieldInfo* (*fn_class_get_fields)(Il2CppClass*, void**);
static const char* (*fn_field_get_name)(FieldInfo*);
static uint32_t (*fn_field_get_flags)(FieldInfo*);
static const Il2CppType* (*fn_field_get_type)(FieldInfo*);
static void (*fn_field_static_get_value)(FieldInfo*, void*);
static void (*fn_field_get_value)(Il2CppObject*, FieldInfo*, void*);
static void (*fn_field_set_value)(Il2CppObject*, FieldInfo*, void*);
static char* (*fn_type_get_name)(const Il2CppType*);
static const char* (*fn_class_get_name)(Il2CppClass*);
static const char* (*fn_class_get_namespace)(Il2CppClass*);
static Il2CppClass* (*fn_object_get_class)(Il2CppObject*);
static Il2CppThread* (*fn_thread_attach)(Il2CppDomain*);

static NSMutableString *g_log;
static void *g_ufHandle = NULL;
static BOOL g_loggedResolve = NO;
static BOOL g_domainReady = NO;
static int g_editCount = 0;
static BOOL g_patchedOnce = NO;
static BOOL g_alertLoaded = NO;
static BOOL g_alertDone = NO;
static int g_pollCount = 0;

static NSString *docPath(NSString *n) {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject
            stringByAppendingPathComponent:n];
}

static void writeLog(void) {
    if (!g_log) return;
    [g_log writeToFile:docPath(@"tf3_il2cpp_log.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void logMsg(NSString *fmt, ...) {
    va_list a; va_start(a, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:a];
    va_end(a);
    [g_log appendFormat:@"%@\n", s];
    NSLog(@"[TF3IAP] %@", s);
    writeLog();
}

static void showAlert(NSString *title, NSString *msg) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *kw = nil;
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if ([sc isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *w in ((UIWindowScene *)sc).windows) {
                    if (w.isKeyWindow) { kw = w; break; }
                }
            }
            if (kw) break;
        }
        UIViewController *root = kw.rootViewController;
        while (root.presentedViewController) root = root.presentedViewController;
        if (!root) return;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:title
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [root presentViewController:a animated:YES completion:nil];
    });
}

static void *getUnityHandle(void) {
    if (g_ufHandle) return g_ufHandle;
    NSMutableArray *cands = [NSMutableArray array];
    NSString *bp = [[NSBundle mainBundle] bundlePath];
    if (bp) {
        [cands addObject:[bp stringByAppendingPathComponent:@"Frameworks/UnityFramework.framework/UnityFramework"]];
        [cands addObject:[bp stringByAppendingPathComponent:@"UnityFramework.framework/UnityFramework"]];
    }
    NSString *pf = [[NSBundle mainBundle] privateFrameworksPath];
    if (pf) [cands addObject:[pf stringByAppendingPathComponent:@"UnityFramework.framework/UnityFramework"]];
    [cands addObject:@"UnityFramework"];
    for (NSString *p in cands) {
        void *h = dlopen(p.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
        if (h) { g_ufHandle = h; break; }
    }
    if (!g_ufHandle) g_ufHandle = dlopen(NULL, RTLD_NOW);
    return g_ufHandle;
}

static void resolveAPI(void) {
    void *uf = getUnityHandle();
#define R(fn, name) do { \
    void *_p = dlsym(RTLD_DEFAULT, name); \
    if (!_p && uf) _p = dlsym(uf, name); \
    fn = (typeof(fn))_p; \
} while (0)
    R(fn_domain_get, "il2cpp_domain_get");
    R(fn_domain_get_assemblies, "il2cpp_domain_get_assemblies");
    R(fn_assembly_get_image, "il2cpp_assembly_get_image");
    R(fn_image_get_name, "il2cpp_image_get_name");
    R(fn_class_from_name, "il2cpp_class_from_name");
    R(fn_class_get_fields, "il2cpp_class_get_fields");
    R(fn_field_get_name, "il2cpp_field_get_name");
    R(fn_field_get_flags, "il2cpp_field_get_flags");
    R(fn_field_get_type, "il2cpp_field_get_type");
    R(fn_field_static_get_value, "il2cpp_field_static_get_value");
    R(fn_field_get_value, "il2cpp_field_get_value");
    R(fn_field_set_value, "il2cpp_field_set_value");
    R(fn_type_get_name, "il2cpp_type_get_name");
    R(fn_class_get_name, "il2cpp_class_get_name");
    R(fn_class_get_namespace, "il2cpp_class_get_namespace");
    R(fn_object_get_class, "il2cpp_object_get_class");
    R(fn_thread_attach, "il2cpp_thread_attach");
#undef R
    if (fn_domain_get && !g_loggedResolve) {
        g_loggedResolve = YES;
        logMsg(@"api resolved domain_get=%p uf=%p", fn_domain_get, uf);
    }
}

static FieldInfo *findField(Il2CppClass *k, const char *name) {
    void *it = NULL; FieldInfo *f;
    while ((f = fn_class_get_fields(k, &it))) {
        const char *n = fn_field_get_name(f);
        if (n && strcmp(n, name) == 0) return f;
    }
    return NULL;
}

static void unlockEntitlement(Il2CppObject *ent) {
    if (!ent || !fn_object_get_class) return;
    Il2CppClass *ek = fn_object_get_class(ent);
    if (!ek) return;
    FieldInfo *unlockedF = findField(ek, "<IsUnlocked>k__BackingField");
    if (unlockedF) {
        uint8_t v = 1;
        fn_field_set_value(ent, unlockedF, &v);
        g_editCount++;
    }
    FieldInfo *srcF = findField(ek, "<Source>k__BackingField");
    if (srcF) {
        int32_t src = 3;
        fn_field_set_value(ent, srcF, &src);
        g_editCount++;
    }
}

static void tryPatchMainThread(void) {
    g_pollCount++;
    if (!fn_domain_get || !fn_domain_get_assemblies || !fn_class_from_name) {
        logMsg(@"poll %d: api not ready", g_pollCount);
        return;
    }
    Il2CppDomain *d = fn_domain_get();
    if (!d) {
        logMsg(@"poll %d: domain null", g_pollCount);
        return;
    }
    if (fn_thread_attach) fn_thread_attach(d);

    size_t asmCount = 0;
    const Il2CppAssembly **asms = fn_domain_get_assemblies(d, &asmCount);
    if (!asms) return;

    Il2CppImage *csImg = NULL;
    for (size_t i = 0; i < asmCount; i++) {
        Il2CppImage *img = fn_assembly_get_image(asms[i]);
        if (!img) continue;
        const char *iname = fn_image_get_name ? fn_image_get_name(img) : NULL;
        if (iname && strcmp(iname, "Assembly-CSharp.dll") == 0) { csImg = img; break; }
    }
    if (!csImg) { logMsg(@"poll %d: no Assembly-CSharp", g_pollCount); return; }

    // 静态 Locked
    Il2CppClass *entK = fn_class_from_name(csImg, "GZ.IAP", "IAPEntitlement");
    if (entK) {
        FieldInfo *lockF = findField(entK, "Locked");
        if (lockF) {
            void *lockedObj = NULL;
            fn_field_static_get_value(lockF, &lockedObj);
            if (lockedObj) unlockEntitlement((Il2CppObject *)lockedObj);
        }
    }

    // IAPServiceFactory.instance
    Il2CppClass *facK = fn_class_from_name(csImg, "GZ.IAP", "IAPServiceFactory");
    Il2CppObject *service = NULL;
    if (facK) {
        FieldInfo *instF = findField(facK, "instance");
        if (instF) {
            void *v = NULL;
            fn_field_static_get_value(instF, &v);
            if (v) service = (Il2CppObject *)v;
        }
    }
    if (!service) {
        logMsg(@"poll %d: service null", g_pollCount);
        return;
    }

    Il2CppClass *sk = fn_object_get_class(service);
    const char *scn = fn_class_get_name(sk) ?: "?";
    const char *sns = fn_class_get_namespace(sk) ?: "";
    if (!g_patchedOnce) {
        logMsg(@"service found at poll %d: %p class=%s.%s", g_pollCount, service, sns, scn);
    }

    FieldInfo *f1 = findField(sk, "isPermanentPurchaseUnlocked");
    if (f1) { uint8_t v = 1; fn_field_set_value(service, f1, &v); }
    FieldInfo *f2 = findField(sk, "wasUnlockedAtStartup");
    if (f2) { uint8_t v = 1; fn_field_set_value(service, f2, &v); }

    FieldInfo *entF = findField(sk, "entitlement");
    if (entF) {
        Il2CppObject *ent = NULL;
        fn_field_get_value(service, entF, &ent);
        if (ent) unlockEntitlement(ent);
    }

    // 也检查 entitlementStore 里的字段（若为 ProfileIAPEntitlementStore 无 bool，安全）
    FieldInfo *storeF = findField(sk, "entitlementStore");
    if (storeF) {
        Il2CppObject *store = NULL;
        fn_field_get_value(service, storeF, &store);
        if (store) {
            Il2CppClass *stk = fn_object_get_class(store);
            void *it = NULL; FieldInfo *f;
            while ((f = fn_class_get_fields(stk, &it))) {
                if (fn_field_get_flags(f) & 0x10) continue;
                const Il2CppType *ft = fn_field_get_type(f);
                char *tn = (ft && fn_type_get_name) ? fn_type_get_name(ft) : NULL;
                if (tn && strstr(tn, "Boolean")) {
                    uint8_t v = 1;
                    fn_field_set_value(store, f, &v);
                }
                if (tn) free(tn);
            }
        }
    }

    if (!g_patchedOnce) {
        g_patchedOnce = YES;
        logMsg(@"fields patched, edits=%d", g_editCount);
        if (!g_alertDone) {
            g_alertDone = YES;
            showAlert(@"TF3 IAP", [NSString stringWithFormat:@"fields patched (edits=%d)", g_editCount]);
        }
    }
}

static void startPolling(void) {
    // 1) 等 domain
    for (int i = 0; i < 240; i++) {
        resolveAPI();
        if (fn_domain_get) {
            Il2CppDomain *d = fn_domain_get();
            if (d) {
                g_domainReady = YES;
                logMsg(@"domain ready at iter %d", i);
                break;
            }
        }
        if (i % 8 == 0) logMsg(@"waiting domain iter=%d", i);
        usleep(250000);
    }
    if (!g_domainReady) {
        logMsg(@"domain never ready");
        return;
    }

    // 2) 每 0.5 秒在主线程尝试一次，持续 120 次（60 秒）
    for (int i = 0; i < 120 && !g_patchedOnce; i++) {
        dispatch_async(dispatch_get_main_queue(), ^{
            tryPatchMainThread();
        });
        usleep(500000);
    }

    // 3) 即使没拿到 service 也继续低频轮询
    for (int i = 0; i < 60 && !g_patchedOnce; i++) {
        dispatch_async(dispatch_get_main_queue(), ^{
            tryPatchMainThread();
        });
        usleep(1000000);
    }
    logMsg(@"polling finished, patched=%d edits=%d", g_patchedOnce, g_editCount);
}

__attribute__((constructor))
static void init_bypass(void) {
    g_log = [NSMutableString new];
    logMsg(@"v4 dylib loaded");

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!g_alertLoaded) {
            g_alertLoaded = YES;
            showAlert(@"TF3 IAP", @"v4 loaded");
        }
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        startPolling();
    });
}
