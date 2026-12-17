#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <string.h>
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
static char* (*fn_type_get_name)(const Il2CppType*);
static const char* (*fn_class_get_name)(Il2CppClass*);
static const char* (*fn_class_get_namespace)(Il2CppClass*);
static Il2CppClass* (*fn_object_get_class)(Il2CppObject*);
static Il2CppThread* (*fn_thread_attach)(Il2CppDomain*);

static NSMutableString *g_log;
static void *g_ufHandle = NULL;
static BOOL g_done = NO;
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

static void showAlert(NSString *msg) {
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
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"TF3 IAP"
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
    R(fn_type_get_name, "il2cpp_type_get_name");
    R(fn_class_get_name, "il2cpp_class_get_name");
    R(fn_class_get_namespace, "il2cpp_class_get_namespace");
    R(fn_object_get_class, "il2cpp_object_get_class");
    R(fn_thread_attach, "il2cpp_thread_attach");
#undef R
}

static FieldInfo *findField(Il2CppClass *k, const char *name) {
    void *it = NULL; FieldInfo *f;
    while ((f = fn_class_get_fields(k, &it))) {
        const char *n = fn_field_get_name(f);
        if (n && strcmp(n, name) == 0) return f;
    }
    return NULL;
}

static NSString *strFromIl2Cpp(void *s) {
    if (!s) return nil;
    int32_t len = *(int32_t *)((uint8_t *)s + 16);
    if (len < 0 || len > 512) return @"<invalid>";
    const uint16_t *chars = (const uint16_t *)((uint8_t *)s + 20);
    return [[NSString alloc] initWithCharacters:chars length:len];
}

static void printStringField(Il2CppClass *k, Il2CppObject *obj, const char *fname, const char *label) {
    FieldInfo *f = findField(k, fname);
    if (!f) { logMsg(@"%s: field %s not found", label, fname); return; }
    void *strObj = NULL;
    if (obj) fn_field_get_value(obj, f, &strObj);
    else fn_field_static_get_value(f, &strObj);
    NSString *s = strFromIl2Cpp(strObj);
    logMsg(@"%s %s = %@", label, fname, s ?: @"(null)");
}

static void printBoolField(Il2CppClass *k, Il2CppObject *obj, const char *fname) {
    FieldInfo *f = findField(k, fname);
    if (!f) { logMsg(@"field %s not found", fname); return; }
    uint8_t v = 0;
    fn_field_get_value(obj, f, &v);
    logMsg(@"bool %s = %d", fname, v);
}

static void diagOnMainThread(void) {
    g_pollCount++;
    if (!fn_domain_get || !fn_domain_get_assemblies || !fn_class_from_name) return;
    Il2CppDomain *d = fn_domain_get();
    if (!d) return;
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
    if (!csImg) return;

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
        if (g_pollCount % 10 == 0) logMsg(@"poll %d: service null", g_pollCount);
        return;
    }

    // 静态 DefaultPurchaseKey
    Il2CppClass *storeK = fn_class_from_name(csImg, "GZ.IAP", "ProfileIAPEntitlementStore");
    if (storeK) {
        printStringField(storeK, NULL, "DefaultPurchaseKey", "STATIC");
        printStringField(storeK, NULL, "DefaultGooglePlayPassKey", "STATIC");
    }

    Il2CppClass *sk = fn_object_get_class(service);
    logMsg(@"service=%p class=%s.%s",
           service,
           fn_class_get_namespace(sk) ?: "",
           fn_class_get_name(sk) ?: "?");

    printBoolField(sk, service, "isPermanentPurchaseUnlocked");
    printBoolField(sk, service, "wasUnlockedAtStartup");

    // entitlement 当前值
    FieldInfo *entF = findField(sk, "entitlement");
    if (entF) {
        Il2CppObject *ent = NULL;
        fn_field_get_value(service, entF, &ent);
        if (ent) {
            Il2CppClass *ek = fn_object_get_class(ent);
            logMsg(@"entitlement obj=%p class=%s.%s",
                   ent,
                   fn_class_get_namespace(ek) ?: "",
                   fn_class_get_name(ek) ?: "?");
            printBoolField(ek, ent, "<IsUnlocked>k__BackingField");
            FieldInfo *srcF = findField(ek, "<Source>k__BackingField");
            if (srcF) {
                int32_t src = -1;
                fn_field_get_value(ent, srcF, &src);
                logMsg(@"entitlement Source = %d", src);
            }
        } else {
            logMsg(@"entitlement null");
        }
    }

    // entitlementStore 实例和 purchaseKey
    FieldInfo *storeF = findField(sk, "entitlementStore");
    if (storeF) {
        Il2CppObject *store = NULL;
        fn_field_get_value(service, storeF, &store);
        if (store) {
            Il2CppClass *stk = fn_object_get_class(store);
            logMsg(@"store obj=%p class=%s.%s",
                   store,
                   fn_class_get_namespace(stk) ?: "",
                   fn_class_get_name(stk) ?: "?");
            printStringField(stk, store, "purchaseKey", "STORE");
            printStringField(stk, store, "googlePlayPassKey", "STORE");
        } else {
            logMsg(@"store null");
        }
    }

    g_done = YES;
    writeLog();
    showAlert(@"diag done - check log");
}

static void startPolling(void) {
    for (int i = 0; i < 240; i++) {
        resolveAPI();
        if (fn_domain_get && fn_domain_get()) {
            logMsg(@"domain ready at %d", i);
            break;
        }
        usleep(250000);
    }
    for (int i = 0; i < 120 && !g_done; i++) {
        dispatch_async(dispatch_get_main_queue(), ^{
            diagOnMainThread();
        });
        usleep(500000);
    }
    logMsg(@"polling finished done=%d", g_done);
}

__attribute__((constructor))
static void init_bypass(void) {
    g_log = [NSMutableString new];
    logMsg(@"v5 diag loaded");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        startPolling();
    });
}
