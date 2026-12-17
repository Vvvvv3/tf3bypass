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
typedef struct FieldInfo FieldInfo;
typedef struct Il2CppObject Il2CppObject;
typedef struct Il2CppThread Il2CppThread;

static Il2CppDomain* (*fn_domain_get)(void);
static const Il2CppAssembly** (*fn_domain_get_assemblies)(const Il2CppDomain*, size_t*);
static Il2CppImage* (*fn_assembly_get_image)(const Il2CppAssembly*);
static const char* (*fn_image_get_name)(const Il2CppImage*);
static Il2CppClass* (*fn_class_from_name)(const Il2CppImage*, const char*, const char*);
static FieldInfo* (*fn_class_get_fields)(Il2CppClass*, void**);
static const char* (*fn_field_get_name)(FieldInfo*);
static void (*fn_field_get_value)(Il2CppObject*, FieldInfo*, void*);
static void (*fn_field_static_get_value)(FieldInfo*, void*);
static size_t (*fn_field_get_offset)(FieldInfo*);
static const char* (*fn_class_get_name)(Il2CppClass*);
static const char* (*fn_class_get_namespace)(Il2CppClass*);
static Il2CppClass* (*fn_object_get_class)(Il2CppObject*);
static Il2CppThread* (*fn_thread_attach)(Il2CppDomain*);

static NSMutableString *g_log;
static void *g_ufHandle = NULL;
static BOOL g_firstFound = NO;
static BOOL g_alerted = NO;
static int g_round = 0;
static int g_writeCount = 0;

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
    R(fn_field_get_value, "il2cpp_field_get_value");
    R(fn_field_static_get_value, "il2cpp_field_static_get_value");
    R(fn_field_get_offset, "il2cpp_field_get_offset");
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

static int32_t fieldOffset(FieldInfo *f) {
    if (!f) return -1;
    if (fn_field_get_offset) return (int32_t)fn_field_get_offset(f);
    return *(int32_t *)((uint8_t *)f + 0x18);
}

static void writeBoolAt(Il2CppObject *obj, FieldInfo *f, const char *label, uint8_t val) {
    if (!obj || !f) return;
    int32_t off = fieldOffset(f);
    if (off <= 0 || off > 0x1000) { logMsg(@"bad offset %s=0x%x", label, off); return; }
    *(uint8_t *)((uint8_t *)obj + off) = val;
    g_writeCount++;
}

static void writeInt32At(Il2CppObject *obj, FieldInfo *f, const char *label, int32_t val) {
    if (!obj || !f) return;
    int32_t off = fieldOffset(f);
    if (off <= 0 || off > 0x1000) { logMsg(@"bad offset %s=0x%x", label, off); return; }
    *(int32_t *)((uint8_t *)obj + off) = val;
    g_writeCount++;
}

static void unlockEntitlementObj(Il2CppObject *ent, const char *label, BOOL logIt) {
    if (!ent || !fn_object_get_class) return;
    Il2CppClass *ek = fn_object_get_class(ent);
    if (!ek) return;
    FieldInfo *unlockedF = findField(ek, "<IsUnlocked>k__BackingField");
    FieldInfo *srcF = findField(ek, "<Source>k__BackingField");
    if (logIt) {
        logMsg(@"%s ent=%p offUnlocked=0x%x offSource=0x%x",
               label, ent,
               unlockedF ? fieldOffset(unlockedF) : -1,
               srcF ? fieldOffset(srcF) : -1);
    }
    writeBoolAt(ent, unlockedF, "IsUnlocked", 1);
    writeInt32At(ent, srcF, "Source", 3);
}

static void applyOnce(void) {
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

    // 1) 静态 Locked
    Il2CppClass *entK = fn_class_from_name(csImg, "GZ.IAP", "IAPEntitlement");
    if (entK) {
        FieldInfo *lockF = findField(entK, "Locked");
        if (lockF) {
            void *lockedObj = NULL;
            fn_field_static_get_value(lockF, &lockedObj);
            if (lockedObj) unlockEntitlementObj((Il2CppObject *)lockedObj, "Locked", !g_firstFound);
        }
    }

    // 2) MobileIAPService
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
    if (!service) return;

    Il2CppClass *sk = fn_object_get_class(service);
    if (!g_firstFound) {
        g_firstFound = YES;
        logMsg(@"service=%p class=%s.%s", service,
               fn_class_get_namespace(sk) ?: "",
               fn_class_get_name(sk) ?: "?");
    }

    // 3) service 字段
    FieldInfo *fPerm = findField(sk, "isPermanentPurchaseUnlocked");
    FieldInfo *fStart = findField(sk, "wasUnlockedAtStartup");
    if (!g_alerted) {
        logMsg(@"offsets: perm=0x%x start=0x%x",
               fPerm ? fieldOffset(fPerm) : -1,
               fStart ? fieldOffset(fStart) : -1);
    }
    writeBoolAt(service, fPerm, "isPermanentPurchaseUnlocked", 1);
    writeBoolAt(service, fStart, "wasUnlockedAtStartup", 1);

    // 4) service.entitlement
    FieldInfo *entF = findField(sk, "entitlement");
    if (entF) {
        Il2CppObject *ent = NULL;
        fn_field_get_value(service, entF, &ent);
        if (ent) unlockEntitlementObj(ent, "service.entitlement", !g_firstFound);
    }

    // 5) NSUserDefaults 写 1
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:YES forKey:@"UNLOCK_GAME_PRODUCT_IDENTIFIER"];
    [ud setInteger:1 forKey:@"UNLOCK_GAME_PRODUCT_IDENTIFIER"];
    [ud synchronize];

    if (!g_alerted) {
        g_alerted = YES;
        logMsg(@"first write done, writes=%d", g_writeCount);
        showAlert(@"v7 writing unlock every 0.25s");
    }
}

static void keepWriting(void) {
    for (int i = 0; i < 240; i++) {
        resolveAPI();
        if (fn_domain_get && fn_domain_get()) {
            logMsg(@"domain ready at %d", i);
            break;
        }
        usleep(250000);
    }
    for (int round = 0; round < 360; round++) { // 90 秒
        g_round = round;
        dispatch_async(dispatch_get_main_queue(), ^{
            applyOnce();
        });
        if (round % 40 == 0 && round > 0) {
            logMsg(@"round %d writes=%d", round, g_writeCount);
        }
        usleep(250000);
    }
    logMsg(@"finished rounds, writes=%d", g_writeCount);
    writeLog();
}

__attribute__((constructor))
static void init_bypass(void) {
    g_log = [NSMutableString new];
    logMsg(@"v7 dylib loaded");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        keepWriting();
    });
}
