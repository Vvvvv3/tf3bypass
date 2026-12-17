#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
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
typedef struct Il2CppString Il2CppString;

static Il2CppDomain* (*fn_domain_get)(void);
static const Il2CppAssembly** (*fn_domain_get_assemblies)(const Il2CppDomain*, size_t*);
static Il2CppImage* (*fn_assembly_get_image)(const Il2CppAssembly*);
static const char* (*fn_image_get_name)(const Il2CppImage*);
static Il2CppClass* (*fn_class_from_name)(const Il2CppImage*, const char*, const char*);
static const MethodInfo* (*fn_class_get_method_from_name)(Il2CppClass*, const char*, int);
static FieldInfo* (*fn_class_get_fields)(Il2CppClass*, void**);
static const char* (*fn_field_get_name)(FieldInfo*);
static uint32_t (*fn_field_get_flags)(FieldInfo*);
static const Il2CppType* (*fn_field_get_type)(FieldInfo*);
static void (*fn_field_static_get_value)(FieldInfo*, void*);
static void (*fn_field_get_value)(Il2CppObject*, FieldInfo*, void*);
static void (*fn_field_set_value)(Il2CppObject*, FieldInfo*, void*);
static char* (*fn_type_get_name)(const Il2CppType*);
static Il2CppObject* (*fn_runtime_invoke)(const MethodInfo*, void*, void**, Il2CppException**);
static const char* (*fn_class_get_name)(Il2CppClass*);
static const char* (*fn_class_get_namespace)(Il2CppClass*);
static Il2CppClass* (*fn_object_get_class)(Il2CppObject*);
static const Il2CppType* (*fn_method_get_param)(const MethodInfo*, uint32_t);
static const MethodInfo* (*fn_class_get_methods)(Il2CppClass*, void**);
static const char* (*fn_method_get_name)(const MethodInfo*);

static NSMutableString *g_log;
static void *g_ufHandle = NULL;
static BOOL g_resolvedLogged = NO;
static BOOL g_applied = NO;
static int g_pass = 0;

static void logMsg(NSString *fmt, ...) {
    va_list a;
    va_start(a, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:a];
    va_end(a);
    [g_log appendFormat:@"%@\n", s];
    NSLog(@"[TF3IAP] %@", s);
}

static NSString *docPath(NSString *name) {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject
            stringByAppendingPathComponent:name];
}

static void writeLog(void) {
    [g_log writeToFile:docPath(@"tf3_il2cpp_log.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void showAlert(NSString *msg) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *keyWindow = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                    if (w.isKeyWindow) { keyWindow = w; break; }
                }
            }
            if (keyWindow) break;
        }
        UIViewController *root = keyWindow.rootViewController;
        while (root.presentedViewController) root = root.presentedViewController;
        if (!root) return;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"TF3 IAP"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [root presentViewController:a animated:YES completion:nil];
    });
}

static NSString *strFromIl2Cpp(void *s) {
    if (!s) return nil;
    int32_t len = *(int32_t *)((uint8_t *)s + 16);
    if (len < 0 || len > 512) return nil;
    const uint16_t *chars = (const uint16_t *)((uint8_t *)s + 20);
    return [[NSString alloc] initWithCharacters:chars length:len];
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
    R(fn_class_get_method_from_name, "il2cpp_class_get_method_from_name");
    R(fn_class_get_fields, "il2cpp_class_get_fields");
    R(fn_field_get_name, "il2cpp_field_get_name");
    R(fn_field_get_flags, "il2cpp_field_get_flags");
    R(fn_field_get_type, "il2cpp_field_get_type");
    R(fn_field_static_get_value, "il2cpp_field_static_get_value");
    R(fn_field_get_value, "il2cpp_field_get_value");
    R(fn_field_set_value, "il2cpp_field_set_value");
    R(fn_type_get_name, "il2cpp_type_get_name");
    R(fn_runtime_invoke, "il2cpp_runtime_invoke");
    R(fn_class_get_name, "il2cpp_class_get_name");
    R(fn_class_get_namespace, "il2cpp_class_get_namespace");
    R(fn_object_get_class, "il2cpp_object_get_class");
    R(fn_method_get_param, "il2cpp_method_get_param");
    R(fn_class_get_methods, "il2cpp_class_get_methods");
    R(fn_method_get_name, "il2cpp_method_get_name");
#undef R
    if (fn_domain_get && !g_resolvedLogged) {
        g_resolvedLogged = YES;
        logMsg(@"domain_get=%p", fn_domain_get);
    }
}

static FieldInfo *findField(Il2CppClass *klass, const char *name) {
    void *iter = NULL;
    FieldInfo *f;
    while ((f = fn_class_get_fields(klass, &iter))) {
        const char *n = fn_field_get_name(f);
        if (n && strcmp(n, name) == 0) return f;
    }
    return NULL;
}

static void setBoolField(Il2CppObject *obj, Il2CppClass *klass, const char *fname, uint8_t val) {
    FieldInfo *f = findField(klass, fname);
    if (!f) return;
    if (fn_field_get_flags(f) & 0x10) return; // 不碰 static
    fn_field_set_value(obj, f, &val);
    logMsg(@"set %s.%s = %d", fn_class_get_name(klass), fname, val);
}

static void setEntitlementObj(Il2CppObject *ent) {
    if (!ent || !fn_object_get_class) return;
    Il2CppClass *ek = fn_object_get_class(ent);
    if (!ek) return;
    setBoolField(ent, ek, "<IsUnlocked>k__BackingField", 1);
    FieldInfo *srcF = findField(ek, "<Source>k__BackingField");
    if (srcF) {
        int32_t src = 3; // IAPAccessSource.Purchase
        fn_field_set_value(ent, srcF, &src);
        logMsg(@"set entitlement Source = 3");
    }
}

static void callSetPurchaseUnlocked(Il2CppObject *store, const char *label) {
    if (!store || !fn_object_get_class) return;
    Il2CppClass *sk = fn_object_get_class(store);
    if (!sk) return;
    logMsg(@"store class=%s.%s (%s)",
           fn_class_get_namespace(sk) ?: "",
           fn_class_get_name(sk) ?: "?",
           label);
    const MethodInfo *m = fn_class_get_method_from_name(sk, "SetPurchaseUnlocked", 2);
    if (!m) {
        logMsg(@"SetPurchaseUnlocked(args=2) not found");
        return;
    }
    void *keyStr = NULL;
    FieldInfo *pk = findField(sk, "purchaseKey");
    if (pk) fn_field_get_value(store, pk, &keyStr);
    if (!keyStr) {
        FieldInfo *dpk = findField(sk, "DefaultPurchaseKey");
        if (dpk) fn_field_static_get_value(dpk, &keyStr);
    }
    logMsg(@"purchaseKey=%s", [strFromIl2Cpp(keyStr) UTF8String] ?: "(null)");

    uint8_t bTrue = 1;
    void *args[2];
    const char *t0 = NULL;
    if (fn_method_get_param && fn_type_get_name) {
        const Il2CppType *p0 = fn_method_get_param(m, 0);
        if (p0) t0 = fn_type_get_name(p0);
    }
    if (t0 && strstr(t0, "Boolean")) {
        args[0] = &bTrue;
        args[1] = keyStr;
    } else {
        args[0] = keyStr;
        args[1] = &bTrue;
    }
    Il2CppException *exc = NULL;
    fn_runtime_invoke(m, store, args, &exc);
    logMsg(@"SetPurchaseUnlocked invoked, exc=%p", exc);

    const MethodInfo *check = fn_class_get_method_from_name(sk, "IsPurchaseUnlocked", 0);
    if (check) {
        Il2CppException *cexc = NULL;
        Il2CppObject *res = fn_runtime_invoke(check, store, NULL, &cexc);
        logMsg(@"IsPurchaseUnlocked now -> %p (exc=%p)", res, cexc);
    }
}

static void applyIAPStateMainThread(void) {
    if (!fn_domain_get || !fn_domain_get_assemblies || !fn_class_from_name) return;
    Il2CppDomain *domain = fn_domain_get();
    if (!domain) return;
    size_t asmCount = 0;
    const Il2CppAssembly **asms = fn_domain_get_assemblies(domain, &asmCount);
    if (!asms) return;

    Il2CppImage *csImg = NULL;
    for (size_t i = 0; i < asmCount; i++) {
        Il2CppImage *img = fn_assembly_get_image(asms[i]);
        if (!img) continue;
        const char *iname = fn_image_get_name ? fn_image_get_name(img) : NULL;
        if (iname && strcmp(iname, "Assembly-CSharp.dll") == 0) { csImg = img; break; }
    }
    if (!csImg) { logMsg(@"Assembly-CSharp not found"); return; }

    // 1) IAPEntitlement.Locked 静态对象直接设解锁
    Il2CppClass *entClass = fn_class_from_name(csImg, "GZ.IAP", "IAPEntitlement");
    if (entClass) {
        FieldInfo *lockedF = findField(entClass, "Locked");
        if (lockedF) {
            void *lockedObj = NULL;
            fn_field_static_get_value(lockedF, &lockedObj);
            if (lockedObj) {
                setEntitlementObj((Il2CppObject *)lockedObj);
                logMsg(@"IAPEntitlement.Locked obj=%p unlocked", lockedObj);
            }
        }
    }

    // 2) IAPServiceFactory.instance
    Il2CppClass *factory = fn_class_from_name(csImg, "GZ.IAP", "IAPServiceFactory");
    Il2CppObject *service = NULL;
    if (factory) {
        FieldInfo *instF = findField(factory, "instance");
        if (instF) {
            void *v = NULL;
            fn_field_static_get_value(instF, &v);
            if (v) service = (Il2CppObject *)v;
        }
    }
    if (!service) {
        logMsg(@"IAPServiceFactory.instance is null (pass=%d)", g_pass);
        return;
    }

    Il2CppClass *sk = fn_object_get_class(service);
    const char *sns = fn_class_get_namespace(sk) ?: "";
    const char *scn = fn_class_get_name(sk) ?: "?";
    logMsg(@"service instance=%p class=%s.%s (pass=%d)", service, sns, scn, g_pass);

    // 3) 设置服务字段
    setBoolField(service, sk, "isPermanentPurchaseUnlocked", 1);
    setBoolField(service, sk, "wasUnlockedAtStartup", 1);

    // 4) entitlementResolver.Resolve() -> entitlement
    Il2CppObject *ent = NULL;
    FieldInfo *resolverF = findField(sk, "entitlementResolver");
    Il2CppObject *resolver = NULL;
    if (resolverF) {
        fn_field_get_value(service, resolverF, &resolver);
        if (resolver && fn_object_get_class) {
            Il2CppClass *rk = fn_object_get_class(resolver);
            const MethodInfo *resolveM = fn_class_get_method_from_name(rk, "Resolve", 0);
            if (resolveM) {
                Il2CppException *exc = NULL;
                Il2CppObject *r = fn_runtime_invoke(resolveM, resolver, NULL, &exc);
                if (r && !exc) ent = r;
                logMsg(@"Resolver.Resolve() -> %p exc=%p", r, exc);
            }
        }
    }
    FieldInfo *entF = findField(sk, "entitlement");
    if (!ent && entF) {
        fn_field_get_value(service, entF, &ent);
    }
    if (ent) {
        setEntitlementObj(ent);
        if (entF) fn_field_set_value(service, entF, ent);
        logMsg(@"service.entitlement obj=%p unlocked", ent);
    }

    // 5) entitlementStore.SetPurchaseUnlocked
    FieldInfo *storeF = findField(sk, "entitlementStore");
    Il2CppObject *store = NULL;
    if (storeF) {
        fn_field_get_value(service, storeF, &store);
        if (store) {
            callSetPurchaseUnlocked(store, "from service");
        } else {
            logMsg(@"entitlementStore is null");
        }
    }

    // 6) UpdateCachedStoreState（如果存在）
    const MethodInfo *updM = fn_class_get_method_from_name(sk, "UpdateCachedStoreState", 0);
    if (updM) {
        Il2CppException *exc = NULL;
        fn_runtime_invoke(updM, service, NULL, &exc);
        logMsg(@"UpdateCachedStoreState exc=%p", exc);
    }

    g_applied = YES;
    writeLog();
}

static void schedulePasses(void) {
    g_pass++;
    logMsg(@"=== pass %d ===", g_pass);
    dispatch_async(dispatch_get_main_queue(), ^{
        applyIAPStateMainThread();
        if (g_pass == 1) {
            showAlert(@"IAP state patched (pass 1)");
        }
    });
}

static void pollDomain(void) {
    for (int i = 0; i < 240; i++) {
        resolveAPI();
        if (fn_domain_get && fn_domain_get()) {
            logMsg(@"domain ready at iter %d", i);
            break;
        }
        usleep(250000);
    }
    usleep(1500000);
    schedulePasses();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        schedulePasses();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        schedulePasses();
        showAlert(@"IAP patch passes done - check log");
    });
}

__attribute__((constructor))
static void init_bypass(void) {
    g_log = [NSMutableString new];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        pollDomain();
    });
}
