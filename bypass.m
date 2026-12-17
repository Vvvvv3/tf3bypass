#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <sys/mman.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <string.h>
#import <ctype.h>
#import <stdarg.h>
#import <stdio.h>
#import <unistd.h>
#import <stdlib.h>
#import <dispatch/dispatch.h>
#import <libkern/OSCacheControl.h>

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
static const MethodInfo* (*fn_class_get_methods)(Il2CppClass*, void**);
static const MethodInfo* (*fn_class_get_method_from_name)(Il2CppClass*, const char*, int);
static const char* (*fn_method_get_name)(const MethodInfo*);
static int (*fn_method_get_param_count)(const MethodInfo*);
static const Il2CppType* (*fn_method_get_return_type)(const MethodInfo*);
static FieldInfo* (*fn_class_get_fields)(Il2CppClass*, void**);
static const char* (*fn_field_get_name)(FieldInfo*);
static uint32_t (*fn_field_get_flags)(FieldInfo*);
static const Il2CppType* (*fn_field_get_type)(FieldInfo*);
static void (*fn_field_static_get_value)(FieldInfo*, void*);
static void (*fn_field_static_set_value)(FieldInfo*, void*);
static void (*fn_field_get_value)(Il2CppObject*, FieldInfo*, void*);
static void (*fn_field_set_value)(Il2CppObject*, FieldInfo*, void*);
static char* (*fn_type_get_name)(const Il2CppType*);
static Il2CppObject* (*fn_runtime_invoke)(const MethodInfo*, void*, void**, Il2CppException**);
static const char* (*fn_class_get_name)(Il2CppClass*);
static const char* (*fn_class_get_namespace)(Il2CppClass*);
static size_t (*fn_image_get_class_count)(const Il2CppImage*);
static Il2CppClass* (*fn_image_get_class)(const Il2CppImage*, size_t);
static Il2CppThread* (*fn_thread_attach)(Il2CppDomain*);
static Il2CppClass* (*fn_object_get_class)(Il2CppObject*);

static const struct mach_header_64 *g_ufHdr = NULL;
static uintptr_t g_ufSlide = 0;
static char *g_ufPath = NULL;
static void *g_ufHandle = NULL;
static uintptr_t g_text_start = 0, g_text_end = 0;

static NSMutableString *g_log;
static NSMutableSet *g_patched;
static NSMutableSet *g_seenClasses;
static int g_patchCount = 0, g_fieldCount = 0, g_invokeCount = 0;
static BOOL g_resolvedLogged = NO;
static BOOL g_imagesLogged = NO;
static Il2CppImage *g_assemblyCSharp = NULL;

static BOOL strstr_ci(const char *hay, const char *needle) {
    if (!hay || !needle) return NO;
    char h[256], n[256];
    strncpy(h, hay, 255); h[255] = 0;
    strncpy(n, needle, 255); n[255] = 0;
    for (int i = 0; h[i]; i++) h[i] = (char)tolower((unsigned char)h[i]);
    for (int i = 0; n[i]; i++) n[i] = (char)tolower((unsigned char)n[i]);
    return strstr(h, n) != NULL;
}

static void logMsg(NSString *fmt, ...) {
    va_list a;
    va_start(a, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:a];
    va_end(a);
    [g_log appendFormat:@"%@\n", s];
    NSLog(@"[TF3IL2CPP] %@", s);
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
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"TF3 IL2CPP"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [root presentViewController:a animated:YES completion:nil];
    });
}

static BOOL setTextFromHeader(const struct mach_header_64 *hdr, const char *path) {
    if (!hdr || hdr->magic != MH_MAGIC_64) return NO;
    const struct load_command *lc = (const struct load_command *)((const uint8_t *)hdr + sizeof(*hdr));
    for (uint32_t c = 0; c < hdr->ncmds; c++) {
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, "__TEXT") == 0) {
                uintptr_t slide = (uintptr_t)hdr - (uintptr_t)seg->vmaddr;
                g_ufHdr = hdr;
                g_ufSlide = slide;
                if (path && !g_ufPath) g_ufPath = strdup(path);
                g_text_start = 0;
                g_text_end = 0;
                const struct section_64 *sec = (const struct section_64 *)((const uint8_t *)seg + sizeof(*seg));
                for (uint32_t s = 0; s < seg->nsects; s++) {
                    if (strcmp(sec[s].sectname, "__text") == 0) {
                        g_text_start = (uintptr_t)sec[s].addr + slide;
                        g_text_end = g_text_start + (uintptr_t)sec[s].size;
                        break;
                    }
                }
                if (!g_text_start) {
                    g_text_start = (uintptr_t)seg->vmaddr + slide;
                    g_text_end = g_text_start + (uintptr_t)seg->vmsize;
                }
                logMsg(@"found UnityFramework hdr=%p slide=0x%lx text=0x%lx-0x%lx",
                       hdr, (unsigned long)slide,
                       (unsigned long)g_text_start, (unsigned long)g_text_end);
                return YES;
            }
        }
        lc = (const struct load_command *)((const uint8_t *)lc + lc->cmdsize);
    }
    return NO;
}

static void findUnityImage(void) {
    if (g_ufHdr) return;
    if (fn_domain_get) {
        Dl_info info;
        if (dladdr((void *)fn_domain_get, &info) && info.dli_fbase) {
            if (setTextFromHeader((const struct mach_header_64 *)info.dli_fbase, info.dli_fname)) return;
        }
    }
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || !strstr(name, "UnityFramework")) continue;
        const struct mach_header_64 *hdr = (const struct mach_header_64 *)_dyld_get_image_header(i);
        if (setTextFromHeader(hdr, name)) return;
    }
}

static void *getUnityHandle(void) {
    if (g_ufHandle) return g_ufHandle;
    findUnityImage();
    NSMutableArray *cands = [NSMutableArray array];
    if (g_ufPath) [cands addObject:[NSString stringWithUTF8String:g_ufPath]];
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
        if (h) {
            g_ufHandle = h;
            break;
        }
    }
    if (!g_ufHandle) g_ufHandle = dlopen(NULL, RTLD_NOW);
    return g_ufHandle;
}

static void resolveAPI(void) {
    findUnityImage();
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
    R(fn_class_get_methods, "il2cpp_class_get_methods");
    R(fn_class_get_method_from_name, "il2cpp_class_get_method_from_name");
    R(fn_method_get_name, "il2cpp_method_get_name");
    R(fn_method_get_param_count, "il2cpp_method_get_param_count");
    R(fn_method_get_return_type, "il2cpp_method_get_return_type");
    R(fn_class_get_fields, "il2cpp_class_get_fields");
    R(fn_field_get_name, "il2cpp_field_get_name");
    R(fn_field_get_flags, "il2cpp_field_get_flags");
    R(fn_field_get_type, "il2cpp_field_get_type");
    R(fn_field_static_get_value, "il2cpp_field_static_get_value");
    R(fn_field_static_set_value, "il2cpp_field_static_set_value");
    R(fn_field_get_value, "il2cpp_field_get_value");
    R(fn_field_set_value, "il2cpp_field_set_value");
    R(fn_type_get_name, "il2cpp_type_get_name");
    R(fn_runtime_invoke, "il2cpp_runtime_invoke");
    R(fn_class_get_name, "il2cpp_class_get_name");
    R(fn_class_get_namespace, "il2cpp_class_get_namespace");
    R(fn_image_get_class_count, "il2cpp_image_get_class_count");
    R(fn_image_get_class, "il2cpp_image_get_class");
    R(fn_thread_attach, "il2cpp_thread_attach");
    R(fn_object_get_class, "il2cpp_object_get_class");
#undef R
    if (fn_domain_get && !g_resolvedLogged) {
        g_resolvedLogged = YES;
        logMsg(@"il2cpp_domain_get=%p hdr=%p text=0x%lx-0x%lx",
               fn_domain_get, g_ufHdr,
               (unsigned long)g_text_start, (unsigned long)g_text_end);
    }
}

static void *getMethodPointer(const MethodInfo *m) {
    if (!m || !g_text_start) return NULL;
    uintptr_t p = (uintptr_t)((void **)m)[0];
    if (p >= g_text_start && p < g_text_end) return (void *)p;
    return NULL;
}

static void patchBool(void *addr, BOOL retTrue) {
    if (!addr || !g_text_start) return;
    uintptr_t p = (uintptr_t)addr;
    if (p < g_text_start || p >= g_text_end || (p & 3)) return;
    NSString *key = [NSString stringWithFormat:@"%lx", (unsigned long)p];
    if ([g_patched containsObject:key]) return;
    [g_patched addObject:key];

    size_t pgsz = (size_t)getpagesize();
    uintptr_t page = p & ~(uintptr_t)(pgsz - 1);
    kern_return_t kr = vm_protect(mach_task_self(), (vm_address_t)page, (vm_size_t)pgsz, false,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        logMsg(@"vm_protect fail %d at %p", kr, addr);
        return;
    }
    uint32_t *ins = (uint32_t *)p;
    ins[0] = retTrue ? 0x52800020u : 0x52800000u;
    ins[1] = 0xd65f03c0u;
    sys_icache_invalidate((void *)p, 8);
    vm_protect(mach_task_self(), (vm_address_t)page, (vm_size_t)pgsz, false,
               VM_PROT_READ | VM_PROT_EXECUTE);
    g_patchCount++;
    logMsg(@"patched %p -> %d", addr, retTrue ? 1 : 0);
}

static BOOL isBoolPatchMethod(const char *name) {
    if (!name) return NO;
    const char *patterns[] = {
        "IsUnlocked", "Unlocked", "IsPermanentPurchaseUnlocked",
        "IsPurchaseUnlocked", "IsGameUnlocked", "CheckPurchaseFullVersion",
        "IsGameAlreadyPurchased", "IsGameWasPurchases", "WasUnlockedAtStartup",
        "HasUnlockPurchase", "IsFull", "IsFullVersion", "IsRestored",
        "IsRestoredPurchases", "IsProductEntitled", "IsEntitled",
        "IsPurchaseExist", "IsPurchased", "HasProLicense", "IsNeedShowPayWall",
        "IsWithoutPurchase", "IsFreeTrial", "IsTrial", "CheckActionsUnlock",
        "CheckEntitlement", "IsUnlock", "IsBought", "IsOwned", NULL
    };
    for (int i = 0; patterns[i]; i++) {
        if (strstr(name, patterns[i])) return YES;
    }
    return NO;
}

static BOOL isBoolPatchReturnTrue(const char *mname) {
    if (strstr_ci(mname, "IsNeedShowPayWall") ||
        strstr_ci(mname, "IsWithoutPurchase") ||
        strstr_ci(mname, "IsFreeTrial") ||
        strstr_ci(mname, "IsTrial") ||
        strstr_ci(mname, "ShowPayWall")) {
        return NO;
    }
    return YES;
}

static BOOL isUnlockBoolField(const char *name) {
    if (!name) return NO;
    const char *patterns[] = {
        "nlock", "urchas", "remium", "full", "wned", "ought", "entitle",
        "restored", "trial", "license", "showpaywall", "init", "billing", NULL
    };
    for (int i = 0; patterns[i]; i++) {
        if (strstr_ci(name, patterns[i])) return YES;
    }
    return NO;
}

static void setBoolField(Il2CppClass *klass, Il2CppObject *inst, const char *fname, BOOL val) {
    void *iter = NULL;
    FieldInfo *field;
    while ((field = fn_class_get_fields(klass, &iter))) {
        const char *name = fn_field_get_name(field);
        if (name && strcmp(name, fname) == 0) {
            uint8_t v = val ? 1 : 0;
            if (inst) fn_field_set_value(inst, field, &v);
            else fn_field_static_set_value(field, &v);
            return;
        }
    }
}

static void setEntitlementUnlocked(Il2CppObject *ent) {
    if (!ent || !fn_object_get_class || !fn_class_get_fields || !fn_field_set_value) return;
    Il2CppClass *ek = fn_object_get_class(ent);
    if (!ek) return;
    void *iter = NULL;
    FieldInfo *field;
    while ((field = fn_class_get_fields(ek, &iter))) {
        const char *fname = fn_field_get_name(field);
        const Il2CppType *ftype = fn_field_get_type(field);
        char *tname = (ftype && fn_type_get_name) ? fn_type_get_name(ftype) : NULL;
        if (tname && strstr(tname, "Boolean") && fname &&
            (strstr(fname, "IsUnlocked") || strstr(fname, "Unlocked"))) {
            uint8_t v = 1;
            fn_field_set_value(ent, field, &v);
            logMsg(@"set entitlement.%s = 1", fname);
        }
    }
}

static void applyUnlockToObject(Il2CppObject *obj, const char *label) {
    if (!obj || !fn_object_get_class || !fn_class_get_fields || !fn_field_set_value) return;
    Il2CppClass *klass = fn_object_get_class(obj);
    if (!klass) return;
    const char *cname = fn_class_get_name ? fn_class_get_name(klass) : "?";
    const char *ns = fn_class_get_namespace ? fn_class_get_namespace(klass) : "";
    logMsg(@"applyUnlock %s.%s (%s) obj=%p", ns ? ns : "", cname ? cname : "?", label, obj);

    void *iter = NULL;
    FieldInfo *field;
    while ((field = fn_class_get_fields(klass, &iter))) {
        uint32_t flags = fn_field_get_flags ? fn_field_get_flags(field) : 0;
        if (flags & 0x10) continue;
        const char *fname = fn_field_get_name(field);
        const Il2CppType *ftype = fn_field_get_type(field);
        char *tname = (ftype && fn_type_get_name) ? fn_type_get_name(ftype) : NULL;
        if (!fname) continue;
        if (tname && strstr(tname, "Boolean")) {
            if (isUnlockBoolField(fname)) {
                BOOL neg = strstr_ci(fname, "without") || strstr_ci(fname, "needshow") ||
                           strstr_ci(fname, "showpaywall") || strstr_ci(fname, "demo");
                uint8_t v = neg ? 0 : 1;
                fn_field_set_value(obj, field, &v);
                g_fieldCount++;
                logMsg(@"  set %s.%s = %d", cname, fname, v);
            }
        } else if (tname && strstr(tname, "IAPEntitlement")) {
            Il2CppObject *ent = NULL;
            if (fn_field_get_value) {
                fn_field_get_value(obj, field, &ent);
                if (ent) setEntitlementUnlocked(ent);
            }
        }
        if (tname) free(tname);
    }

    if (fn_class_get_method_from_name && fn_runtime_invoke) {
        const char *methods[] = {
            "UnlockAllGameplay", "UnLockGameplay", "UnlockGameplay", "UnlockGame",
            "TryUnlockGame", "Unlock", "RefreshEntitlement", "UpdatePurchaseStatus",
            "CheckActionsUnlock", NULL
        };
        for (int i = 0; methods[i]; i++) {
            const MethodInfo *m = fn_class_get_method_from_name(klass, methods[i], 0);
            if (m) {
                Il2CppException *exc = NULL;
                fn_runtime_invoke(m, obj, NULL, &exc);
                g_invokeCount++;
                logMsg(@"  invoked %s on %s, exc=%p", methods[i], cname, exc);
            }
        }
    }
}

static void processInstance(Il2CppClass *klass, const char *ns, const char *cname) {
    Il2CppObject *inst = NULL;
    void *iter = NULL;
    FieldInfo *field;

    while ((field = fn_class_get_fields(klass, &iter))) {
        uint32_t flags = fn_field_get_flags ? fn_field_get_flags(field) : 0;
        if (!(flags & 0x0010)) continue;
        const char *fname = fn_field_get_name(field);
        const Il2CppType *ftype = fn_field_get_type(field);
        char *tname = (ftype && fn_type_get_name) ? fn_type_get_name(ftype) : NULL;
        if (tname && (strstr_ci(fname, "instance") || strstr_ci(fname, "current") ||
                      strstr_ci(fname, "locked") || strstr_ci(tname, cname) ||
                      strstr_ci(tname, "IAP") || strstr_ci(tname, "Manager") ||
                      strstr_ci(tname, "Resolver") || strstr_ci(tname, "Store"))) {
            void *val = NULL;
            if (fn_field_static_get_value) {
                fn_field_static_get_value(field, &val);
                if (val) {
                    inst = (Il2CppObject *)val;
                    logMsg(@"%s.%s static %s = %p", ns, cname, fname, val);
                }
            }
        }
        if (tname) free(tname);
        if (inst) break;
    }

    if (!inst && fn_class_get_method_from_name && fn_runtime_invoke) {
        const char *getters[] = {"get_Instance", "get_instance", NULL};
        for (int i = 0; getters[i]; i++) {
            const MethodInfo *m = fn_class_get_method_from_name(klass, getters[i], 0);
            if (m) {
                Il2CppException *exc = NULL;
                Il2CppObject *o = fn_runtime_invoke(m, NULL, NULL, &exc);
                if (o && !exc) { inst = o; break; }
            }
        }
    }

    if (inst) {
        applyUnlockToObject(inst, "instance");
    } else if (strcmp(cname, "IAPServiceFactory") == 0 || strcmp(cname, "ProfileIAPEntitlementStore") == 0) {
        logMsg(@"no instance yet for %s.%s", ns, cname);
    }
}

static void processClass(Il2CppClass *klass, const char *ns, const char *cname, BOOL detailed) {
    if (!klass) return;
    BOOL firstTime = NO;
    NSString *key = [NSString stringWithFormat:@"%p", (void *)klass];
    if (![g_seenClasses containsObject:key]) {
        [g_seenClasses addObject:key];
        firstTime = YES;
    }
    if (detailed && firstTime) logMsg(@"=== CLASS %s.%s ===", ns, cname);

    void *iter = NULL;
    FieldInfo *field;
    while ((field = fn_class_get_fields(klass, &iter))) {
        const char *fname = fn_field_get_name(field);
        uint32_t flags = fn_field_get_flags ? fn_field_get_flags(field) : 0;
        const Il2CppType *ftype = fn_field_get_type(field);
        char *tname = (ftype && fn_type_get_name) ? fn_type_get_name(ftype) : NULL;
        if (detailed && firstTime) logMsg(@"  field %s (static=%d) : %s", fname, (flags & 0x10) != 0, tname ? tname : "?");
        if (tname) free(tname);
    }

    iter = NULL;
    const MethodInfo *m;
    while ((m = fn_class_get_methods(klass, &iter))) {
        const char *mname = fn_method_get_name(m);
        const Il2CppType *rt = fn_method_get_return_type ? fn_method_get_return_type(m) : NULL;
        char *rtname = (rt && fn_type_get_name) ? fn_type_get_name(rt) : NULL;
        int pc = fn_method_get_param_count ? fn_method_get_param_count(m) : 0;
        void *ptr = getMethodPointer(m);
        if (detailed && firstTime) {
            logMsg(@"  method %s (args=%d) : %s ptr=%p", mname, pc, rtname ? rtname : "?", ptr);
        }
        if (rtname && strstr(rtname, "Boolean") && isBoolPatchMethod(mname) && ptr) {
            patchBool(ptr, isBoolPatchReturnTrue(mname));
        }
        if (rtname) free(rtname);
    }
}

static void processKnownClasses(Il2CppDomain *domain) {
    if (!fn_domain_get_assemblies || !fn_assembly_get_image || !fn_class_from_name) return;
    size_t asmCount = 0;
    const Il2CppAssembly **asms = fn_domain_get_assemblies(domain, &asmCount);
    if (!asms) return;

    NSMutableArray *imgs = [NSMutableArray array];
    for (size_t i = 0; i < asmCount; i++) {
        Il2CppImage *img = fn_assembly_get_image(asms[i]);
        if (!img) continue;
        const char *iname = fn_image_get_name ? fn_image_get_name(img) : "?";
        if (iname && strcmp(iname, "Assembly-CSharp.dll") == 0) g_assemblyCSharp = img;
        if (!g_imagesLogged && iname) logMsg(@"Image[%zu]: %s", i, iname);
        [imgs addObject:[NSValue valueWithPointer:img]];
    }
    g_imagesLogged = YES;

    const char *known[][2] = {
        {"GZ.IAP", "ProfileIAPEntitlementStore"},
        {"GZ.IAP", "IAPEntitlementResolver"},
        {"GZ.IAP", "AlwaysUnlockedIAPService"},
        {"GZ.IAP", "MobileIAPService"},
        {"GZ.IAP", "UnityIAPBillingClient"},
        {"GZ.IAP", "IAPServiceFactory"},
        {"GZ.IAP", "IAPNetworkRetryService"},
        {"GZ.IAP", "ResourceIAPCatalogProvider"},
        {"GZ.IAP", "IAPCatalogConfig"},
        {"GZ.IAP", "IAPEntitlement"},
        {"GZ.JmpSwitchFullVersionURL"},
        {"GZ", "PageChangePayWall"},
        {"", "InAppPurchaseManagerUnity"},
        {"", "InAppPurchaseManagerStandalone"},
        {"", "InAppPurchaseManagerBase"},
        {"", "CheckPurchaseFullVersion"},
        {"", "PayWallButtonChecker"},
        {"", "IapPayWallClick"},
        {"", "IapPayWallClose"},
        {"", "IapDemoEndPayWall"},
        {"", "IapPurchaseClick"},
        {"", "IapActiveSelect"},
        {"", "UIButton_PayWallBuyNow"},
        {"", "EventsPayWall"},
        {NULL, NULL}
    };

    for (int k = 0; known[k][0] || known[k][1]; k++) {
        const char *ns = known[k][0] ? known[k][0] : "";
        const char *cn = known[k][1];
        if (!cn) continue;
        Il2CppClass *klass = NULL;
        Il2CppImage *foundImg = NULL;
        if (g_assemblyCSharp) {
            klass = fn_class_from_name(g_assemblyCSharp, ns, cn);
            foundImg = g_assemblyCSharp;
        }
        if (!klass) {
            for (NSValue *v in imgs) {
                Il2CppImage *img = (Il2CppImage *)v.pointerValue;
                klass = fn_class_from_name(img, ns, cn);
                if (klass) { foundImg = img; break; }
            }
        }
        if (klass) {
            BOOL first = ![g_seenClasses containsObject:[NSString stringWithFormat:@"%p", (void *)klass]];
            if (first) {
                const char *iname = (foundImg && fn_image_get_name) ? fn_image_get_name(foundImg) : "?";
                logMsg(@"FOUND %s.%s in %s", ns, cn, iname ? iname : "?");
            }
            processClass(klass, ns, cn, YES);
            processInstance(klass, ns, cn);
        }
    }
}

static void processDomain(Il2CppDomain *domain) {
    if (!domain) return;
    if (fn_thread_attach) fn_thread_attach(domain);
    if (!g_ufHdr) findUnityImage();
    processKnownClasses(domain);
}

static void pollDomain(void) {
    for (int i = 0; i < 240; i++) {
        resolveAPI();
        if (fn_domain_get) {
            Il2CppDomain *d = fn_domain_get();
            if (d) {
                logMsg(@"domain ready at iter %d", i);
                processDomain(d);
                writeLog();
                dispatch_async(dispatch_get_main_queue(), ^{
                    showAlert([NSString stringWithFormat:@"IL2CPP patch=%d field=%d invoke=%d",
                               g_patchCount, g_fieldCount, g_invokeCount]);
                });
                for (int pass = 0; pass < 15; pass++) {
                    usleep(2 * 1000000);
                    Il2CppDomain *d2 = fn_domain_get();
                    if (d2) {
                        processDomain(d2);
                        writeLog();
                    }
                }
                return;
            }
        }
        if (i % 8 == 0) {
            logMsg(@"waiting... iter=%d domain_get=%p hdr=%p", i, fn_domain_get, g_ufHdr);
            writeLog();
        }
        usleep(250000);
    }
    writeLog();
    showAlert(@"IL2CPP domain timeout");
}

__attribute__((constructor))
static void init_bypass(void) {
    g_log = [NSMutableString new];
    g_patched = [NSMutableSet new];
    g_seenClasses = [NSMutableSet new];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        pollDomain();
    });
}
