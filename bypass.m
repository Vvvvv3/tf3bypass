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
static BOOL g_logged = NO;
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

static void writeBool(Il2CppObject *obj, FieldInfo *f, uint8_t val) {
    if (!obj || !f) return;
    int32_t off = fieldOffset(f);
    if (off <= 0 || off > 0x1000) return;
    *(uint8_t *)((uint8_t *)obj + off) = val;
    g_writeCount++;
}

static void writeInt32(Il2CppObject *obj, FieldInfo *f, int32_t val) {
    if (!obj || !f) return;
    int32_t off = fieldOffset(f);
    if (off <= 0 || off > 0x1000) return;
    *(int32_t *)((uint8_t *)obj + off) = val;
    g_writeCount++;
}

static void unlockEntitlement(Il2CppObject *ent) {
    if (!ent || !fn_object_get_class) return;
    Il2CppClass *ek = fn_object_get_class(ent);
    if (!ek) return;
    writeBool(ent, findField(ek, "<IsUnlocked>k__BackingField"), 1);
    writeInt32(ent, findField(ek, "<Source>k__BackingField"), 3);
}

static void applyUnlock(void) {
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
    if (!service) return;

    Il2CppClass *sk = fn_object_get_class(service);
    if (!g_logged) {
        g_logged = YES;
        logMsg(@"service=%p class=%s.%s", service,
               fn_class_get_namespace(sk) ?: "",
               fn_class_get_name(sk) ?: "?");
    }

    writeBool(service, findField(sk, "isPermanentPurchaseUnlocked"), 1);
    writeBool(service, findField(sk, "wasUnlockedAtStartup"), 1);

    FieldInfo *entF = findField(sk, "entitlement");
    if (entF) {
        Il2CppObject *ent = NULL;
        fn_field_get_value(service, entF, &ent);
        if (ent) unlockEntitlement(ent);
    }

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:1 forKey:@"UNLOCK_GAME_PRODUCT_IDENTIFIER"];
    [ud synchronize];
}

static void residentLoop(void) {
    for (int i = 0; i < 240; i++) {
        resolveAPI();
        if (fn_domain_get && fn_domain_get()) break;
        usleep(250000);
    }

    // 常驻：每 0.5 秒写一次，不停止
    for (;;) {
        dispatch_async(dispatch_get_main_queue(), ^{
            applyUnlock();
        });
        usleep(500000);
    }
}

__attribute__((constructor))
static void init_bypass(void) {
    g_log = [NSMutableString new];
    logMsg(@"v8 resident loaded");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        residentLoop();
    });
}
