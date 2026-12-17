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
static void (*fn_field_set_value)(Il2CppObject*, FieldInfo*, void*);
static char* (*fn_type_get_name)(const Il2CppType*);
static Il2CppObject* (*fn_runtime_invoke)(const MethodInfo*, void*, void**, Il2CppException**);
static const char* (*fn_class_get_name)(Il2CppClass*);
static const char* (*fn_class_get_namespace)(Il2CppClass*);
static size_t (*fn_image_get_class_count)(const Il2CppImage*);
static Il2CppClass* (*fn_image_get_class)(const Il2CppImage*, size_t);
static void* (*fn_method_get_pointer)(const MethodInfo*);

static uintptr_t g_text_start = 0, g_text_end = 0;
static NSMutableString *g_log;
static NSMutableSet *g_patched;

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

static void findTextRange(void) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || !strstr(name, "UnityFramework")) continue;
        const struct mach_header_64 *hdr = (const struct mach_header_64 *)_dyld_get_image_header(i);
        if (!hdr || hdr->magic != MH_MAGIC_64) continue;
        const struct load_command *lc = (const struct load_command *)((const uint8_t *)hdr + sizeof(*hdr));
        for (uint32_t c = 0; c < hdr->ncmds; c++) {
            if (lc->cmd == LC_SEGMENT_64) {
                const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
                if (strcmp(seg->segname, "__TEXT") == 0) {
                    g_text_start = (uintptr_t)seg->vmaddr;
                    g_text_end = (uintptr_t)(seg->vmaddr + seg->vmsize);
                    logMsg(@"UnityFramework __TEXT: 0x%lx - 0x%lx", (unsigned long)g_text_start, (unsigned long)g_text_end);
                    return;
                }
            }
            lc = (const struct load_command *)((const uint8_t *)lc + lc->cmdsize);
        }
    }
}

static void resolveAPI(void) {
#define R(fn, name) fn = (typeof(fn))dlsym(RTLD_DEFAULT, name); if (!fn) logMsg(@"missing %s", name);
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
    R(fn_field_set_value, "il2cpp_field_set_value");
    R(fn_type_get_name, "il2cpp_type_get_name");
    R(fn_runtime_invoke, "il2cpp_runtime_invoke");
    R(fn_class_get_name, "il2cpp_class_get_name");
    R(fn_class_get_namespace, "il2cpp_class_get_namespace");
    R(fn_image_get_class_count, "il2cpp_image_get_class_count");
    R(fn_image_get_class, "il2cpp_image_get_class");
    fn_method_get_pointer = (typeof(fn_method_get_pointer))dlsym(RTLD_DEFAULT, "il2cpp_method_get_pointer");
#undef R
}

static void* getMethodPointer(const MethodInfo *m) {
    if (!m) return NULL;
    if (fn_method_get_pointer) {
        void *p = fn_method_get_pointer(m);
        if (p) return p;
    }
    void **ptrs = (void **)m;
    for (int i = 0; i < 4; i++) {
        uintptr_t p = (uintptr_t)ptrs[i];
        if (p >= g_text_start && p < g_text_end) return (void *)p;
    }
    return NULL;
}

static void patchBool(void *addr, BOOL retTrue) {
    if (!addr) return;
    uintptr_t p = (uintptr_t)addr;
    if (p < g_text_start || p >= g_text_end) return;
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
    ins[0] = retTrue ? 0x52800020u : 0x52800000u; // mov w0, #1 / #0
    ins[1] = 0xd65f03c0u;                          // ret
    sys_icache_invalidate((void *)p, 8);
    vm_protect(mach_task_self(), (vm_address_t)page, (vm_size_t)pgsz, false,
               VM_PROT_READ | VM_PROT_EXECUTE);
    logMsg(@"patched %p -> return %d", addr, retTrue ? 1 : 0);
}

static BOOL isBoolPatchMethod(const char *name) {
    const char *patterns[] = {
        "IsUnlocked", "IsPermanentPurchaseUnlocked", "IsPurchaseUnlocked", "IsGameUnlocked",
        "CheckPurchaseFullVersion", "IsGameAlreadyPurchased", "WasUnlockedAtStartup",
        "IsGameWasPurchased", "HasUnlockPurchase", "IsFull", "IsFullVersion",
        "IsRestored", "IsRestoredPurchases", "IsProductEntitled", "IsEntitled",
        "IsPurchaseExist", "IsPurchased", "HasProLicense", "IsNeedShowPayWall",
        "IsWithoutPurchase", "IsFreeTrial", "IsTrial", "IsUnlockedProduct",
        "CheckActionsUnlock", "CheckEntitlement", "IsUnlock",
        NULL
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
        strstr_ci(mname, "IsTrial")) {
        return NO; // 这些返回 false
    }
    return YES; // 其余返回 true
}

static BOOL isIAPClass(const char *cname, const char *ns) {
    if (!cname) return NO;
    if (ns && strstr(ns, "GZ.IAP")) return YES;
    const char *patterns[] = {"IAP", "Purchase", "PayWall", "Entitlement", "InApp", "CheckPurchase", NULL};
    for (int i = 0; patterns[i]; i++) {
        if (strstr(cname, patterns[i])) return YES;
    }
    return NO;
}

static BOOL isUnlockBoolField(const char *name) {
    if (!name) return NO;
    const char *patterns[] = {"nlock", "urchas", "remium", "full", "wned", "ought", "entitle", "restored", "trial", NULL};
    for (int i = 0; patterns[i]; i++) {
        if (strstr_ci(name, patterns[i])) return YES;
    }
    return NO;
}

static void processInstance(Il2CppClass *klass, const char *ns, const char *cname) {
    Il2CppObject *inst = NULL;
    void *iter = NULL;
    FieldInfo *field;

    // 1) 静态字段找实例
    while ((field = fn_class_get_fields(klass, &iter))) {
        uint32_t flags = fn_field_get_flags ? fn_field_get_flags(field) : 0;
        if (!(flags & 0x0010)) continue;
        const char *fname = fn_field_get_name(field);
        const Il2CppType *ftype = fn_field_get_type(field);
        char *tname = (ftype && fn_type_get_name) ? fn_type_get_name(ftype) : NULL;
        if (tname && (strstr_ci(fname, "instance") || strstr_ci(fname, "current") ||
                      strstr_ci(tname, cname) || strstr_ci(tname, "IAP") ||
                      strstr_ci(tname, "Manager") || strstr_ci(tname, "Resolver") ||
                      strstr_ci(tname, "Store"))) {
            void *val = NULL;
            if (fn_field_static_get_value) {
                fn_field_static_get_value(field, &val);
                if (val) {
                    inst = (Il2CppObject *)val;
                    logMsg(@"%s.%s instance via %s = %p", ns, cname, fname, val);
                }
            }
        }
        if (inst) break;
    }

    // 2) get_Instance / get_instance
    if (!inst && fn_class_get_method_from_name && fn_runtime_invoke) {
        const char *getters[] = {"get_Instance", "get_instance", NULL};
        for (int i = 0; getters[i]; i++) {
            const MethodInfo *m = fn_class_get_method_from_name(klass, getters[i], 0);
            if (m) {
                Il2CppException *exc = NULL;
                Il2CppObject *o = fn_runtime_invoke(m, NULL, NULL, &exc);
                if (o && !exc) {
                    inst = o;
                    logMsg(@"instance via %s = %p", getters[i], o);
                    break;
                }
            }
        }
    }

    if (!inst) {
        logMsg(@"no instance for %s.%s", ns, cname);
        return;
    }

    // 3) 实例字段置 true
    iter = NULL;
    while ((field = fn_class_get_fields(klass, &iter))) {
        uint32_t flags = fn_field_get_flags ? fn_field_get_flags(field) : 0;
        const char *fname = fn_field_get_name(field);
        const Il2CppType *ftype = fn_field_get_type(field);
        char *tname = (ftype && fn_type_get_name) ? fn_type_get_name(ftype) : NULL;
        if (tname && strstr(tname, "Boolean") && isUnlockBoolField(fname)) {
            uint8_t val = 1;
            if (strstr_ci(fname, "without") || strstr_ci(fname, "needshow")) val = 0;
            if (flags & 0x10) {
                if (fn_field_static_set_value) fn_field_static_set_value(field, &val);
            } else {
                if (fn_field_set_value) fn_field_set_value(inst, field, &val);
            }
            logMsg(@"set field %s.%s = %d", cname, fname, val);
        }
    }

    // 4) 调解锁方法
    if (fn_class_get_method_from_name && fn_runtime_invoke) {
        const char *methods[] = {
            "Unlock", "UnlockAllGameplay", "UnlockGame", "SetPurchaseUnlocked",
            "TryUnlockGame", "RefreshEntitlement", "UpdatePurchaseStatus", NULL
        };
        for (int i = 0; methods[i]; i++) {
            const MethodInfo *m = fn_class_get_method_from_name(klass, methods[i], 0);
            if (m) {
                Il2CppException *exc = NULL;
                fn_runtime_invoke(m, inst, NULL, &exc);
                logMsg(@"invoked %s on %s, exc=%p", methods[i], cname, exc);
            }
        }
    }
}

static void processClass(Il2CppClass *klass, const char *ns, const char *cname) {
    logMsg(@"\n=== CLASS %s.%s ===", ns, cname);
    void *iter = NULL;
    FieldInfo *field;
    while ((field = fn_class_get_fields(klass, &iter))) {
        const char *fname = fn_field_get_name(field);
        uint32_t flags = fn_field_get_flags ? fn_field_get_flags(field) : 0;
        const Il2CppType *ftype = fn_field_get_type(field);
        char *tname = (ftype && fn_type_get_name) ? fn_type_get_name(ftype) : NULL;
        logMsg(@"  field %s (static=%d) : %s", fname, (flags & 0x10) != 0, tname ? tname : "?");
    }

    iter = NULL;
    const MethodInfo *m;
    while ((m = fn_class_get_methods(klass, &iter))) {
        const char *mname = fn_method_get_name(m);
        const Il2CppType *rt = fn_method_get_return_type ? fn_method_get_return_type(m) : NULL;
        char *rtname = (rt && fn_type_get_name) ? fn_type_get_name(rt) : NULL;
        int pc = fn_method_get_param_count ? fn_method_get_param_count(m) : 0;
        void *ptr = getMethodPointer(m);
        logMsg(@"  method %s (args=%d) : %s ptr=%p", mname, pc, rtname ? rtname : "?", ptr);
        if (rtname && strstr(rtname, "Boolean") && isBoolPatchMethod(mname) && ptr) {
            BOOL ret = isBoolPatchReturnTrue(mname);
            patchBool(ptr, ret);
        }
    }
}

static void processDomain(Il2CppDomain *domain) {
    if (!fn_domain_get_assemblies || !fn_assembly_get_image || !fn_image_get_name) return;
    size_t asmCount = 0;
    const Il2CppAssembly **asms = fn_domain_get_assemblies(domain, &asmCount);
    if (!asms) return;
    for (size_t i = 0; i < asmCount; i++) {
        Il2CppImage *img = fn_assembly_get_image(asms[i]);
        if (!img) continue;
        const char *iname = fn_image_get_name(img);
        logMsg(@"Image: %s", iname ? iname : "?");

        if (fn_image_get_class_count && fn_image_get_class) {
            size_t cc = fn_image_get_class_count(img);
            for (size_t j = 0; j < cc; j++) {
                Il2CppClass *klass = fn_image_get_class(img, j);
                if (!klass) continue;
                const char *cname = fn_class_get_name(klass);
                const char *ns = fn_class_get_namespace(klass);
                if (cname && isIAPClass(cname, ns)) {
                    processClass(klass, ns ? ns : "", cname);
                    processInstance(klass, ns ? ns : "", cname);
                }
            }
        }
    }
}

static void pollDomain(void) {
    for (int i = 0; i < 80; i++) {
        if (fn_domain_get) {
            Il2CppDomain *d = fn_domain_get();
            if (d) {
                logMsg(@"domain ready at iter %d", i);
                processDomain(d);
                writeLog();
                showAlert(@"IL2CPP patched! Check tf3_il2cpp_log.txt");

                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)),
                               dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    logMsg(@"second pass...");
                    Il2CppDomain *d2 = fn_domain_get();
                    if (d2) processDomain(d2);
                    writeLog();
                    showAlert(@"IL2CPP second pass done");
                });
                return;
            }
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
    findTextRange();
    resolveAPI();

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        pollDomain();
    });
}
