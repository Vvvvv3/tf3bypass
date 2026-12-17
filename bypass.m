#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <StoreKit/StoreKit.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <dlfcn.h>

static void showAlert(NSString *msg) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *root = [UIApplication sharedApplication].keyWindow.rootViewController;
        while (root.presentedViewController) root = root.presentedViewController;
        if (!root) return;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"TF3Bypass"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [root presentViewController:a animated:YES completion:nil];
    });
}

static NSString *docPath(NSString *name) {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject
            stringByAppendingPathComponent:name];
}

static NSArray<NSString *> *keywords(void) {
    return @[@"StoreKit", @"SK2", @"Purchase", @"Transaction", @"Product", @"Entitlement",
             @"Receipt", @"Unlock", @"Premium", @"Paywall", @"PayWall", @"IAP", @"InApp",
             @"Restore", @"Bought", @"Owned", @"IsFull", @"FullVersion", @"NonConsumable",
             @"IsPaid", @"Verify", @"Entitled", @"License", @"Trial"];
}

static BOOL matches(NSString *s, NSArray<NSString *> *keys) {
    if (s.length < 3 || s.length > 512) return NO;
    for (NSString *k in keys) {
        if ([s rangeOfString:k options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}

static NSString *findImagePath(const char *substr) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, substr)) return [NSString stringWithUTF8String:name];
    }
    return nil;
}

static void dumpUnityStoreClasses(NSMutableString *out) {
    NSArray *names = @[@"UnityFramework.StoreKitManager",
                       @"UnityFramework.TransactionUseCase",
                       @"UnityFramework.TransactionObserverUseCase",
                       @"UnityFramework.StoreKitCallback",
                       @"UnityFramework.TransactionResponse",
                       @"UnityFramework.ProductResponse",
                       @"UnityFramework.ProductUseCase",
                       @"UnityFramework.PurchaseProductOptionsConverter",
                       @"UnityFramework.PurchaseProductResponse"];
    for (NSString *n in names) {
        Class c = NSClassFromString(n);
        [out appendFormat:@"\n=== %@ -> %@ ===\n", n, c ? @"FOUND" : @"nil"];
        if (!c) continue;
        [out appendFormat:@"super: %s\n", class_getSuperclass(c) ? class_getName(class_getSuperclass(c)) : "nil"];
        unsigned int ivc;
        Ivar *ivs = class_copyIvarList(c, &ivc);
        for (unsigned int i = 0; i < ivc; i++) {
            [out appendFormat:@"  ivar: %s (%s)\n", ivar_getName(ivs[i]), ivar_getTypeEncoding(ivs[i])];
        }
        free(ivs);
        unsigned int pc;
        objc_property_t *props = class_copyPropertyList(c, &pc);
        for (unsigned int i = 0; i < pc; i++) {
            [out appendFormat:@"  prop: %s (%s)\n", property_getName(props[i]), property_getAttributes(props[i])];
        }
        free(props);
        unsigned int mc;
        Method *ms = class_copyMethodList(c, &mc);
        for (unsigned int i = 0; i < mc; i++) {
            [out appendFormat:@"  method: %@ types=%s imp=%p\n",
             NSStringFromSelector(method_getName(ms[i])),
             method_getTypeEncoding(ms[i]),
             method_getImplementation(ms[i])];
        }
        free(ms);
    }
}

static void scanMachOSymbols(NSString *path, NSMutableString *out) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!data) { [out appendFormat:@"cannot read %@\n", path]; return; }
    const uint8_t *bytes = data.bytes;
    if (data.length < sizeof(struct mach_header_64)) return;
    const struct mach_header_64 *hdr = (const struct mach_header_64 *)bytes;
    if (hdr->magic != MH_MAGIC_64) return;
    const struct load_command *lc = (const struct load_command *)(bytes + sizeof(*hdr));
    uint64_t textVM = 0;
    const struct symtab_command *symtab = NULL;
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, "__TEXT") == 0) textVM = seg->vmaddr;
        } else if (lc->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)lc;
        }
        lc = (const struct load_command *)((const uint8_t *)lc + lc->cmdsize);
    }
    if (!symtab) { [out appendString:@"no LC_SYMTAB\n"]; return; }
    const struct nlist_64 *syms = (const struct nlist_64 *)(bytes + symtab->symoff);
    const char *strtab = (const char *)(bytes + symtab->stroff);
    NSArray *keys = keywords();
    int count = 0;
    for (uint32_t i = 0; i < symtab->nsyms; i++) {
        uint32_t strx = syms[i].n_un.n_strx;
        if (strx == 0 || strx >= symtab->strsize) continue;
        const char *name = strtab + strx;
        if (!name || !*name) continue;
        NSString *s = [NSString stringWithUTF8String:name];
        if (!s || !matches(s, keys)) continue;
        uint64_t val = syms[i].n_value;
        uint64_t off = (val >= textVM) ? (val - textVM) : val;
        [out appendFormat:@"SYM off=0x%llx vm=0x%llx %@\n", off, val, s];
        if (++count > 8000) break;
    }
    [out appendFormat:@"total matched symbols: %d\n", count];
}

static void scanMetadataStrings(NSString *path, NSMutableString *out) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!data) { [out appendFormat:@"cannot read %@\n", path]; return; }
    const uint8_t *bytes = data.bytes;
    size_t len = data.length;
    NSArray *keys = keywords();
    NSMutableSet *set = [NSMutableSet set];
    size_t i = 0;
    while (i < len) {
        if (bytes[i] < 0x20 || bytes[i] > 0x7e) { i++; continue; }
        size_t start = i;
        while (i < len && bytes[i] >= 0x20 && bytes[i] <= 0x7e) i++;
        size_t slen = i - start;
        if (slen >= 4 && slen <= 256) {
            NSString *s = [[NSString alloc] initWithBytes:bytes + start length:slen encoding:NSASCIIStringEncoding];
            if (s && matches(s, keys)) {
                [set addObject:s];
                if (set.count >= 6000) break;
            }
        }
    }
    for (NSString *s in set) [out appendFormat:@"META: %@\n", s];
    [out appendFormat:@"total meta strings: %lu\n", (unsigned long)set.count];
}

static void scanImageCStrings(const struct mach_header_64 *hdr, NSMutableString *out) {
    const struct load_command *lc = (const struct load_command *)((const uint8_t *)hdr + sizeof(*hdr));
    NSArray *keys = keywords();
    NSMutableSet *set = [NSMutableSet set];
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            const struct section_64 *sec = (const struct section_64 *)((const uint8_t *)seg + sizeof(*seg));
            for (uint32_t j = 0; j < seg->nsects; j++) {
                const char *sname = sec[j].sectname;
                if (strstr(sname, "cstring") || strstr(sname, "objc_methname") ||
                    strstr(sname, "objc_classname") || strstr(sname, "swift5") ||
                    strstr(sname, "const") || strstr(sname, "ustring")) {
                    size_t size = sec[j].size;
                    if (size == 0 || size > 50 * 1024 * 1024) continue;
                    const uint8_t *ptr = (const uint8_t *)sec[j].addr;
                    if (!ptr) continue;
                    size_t k = 0;
                    while (k < size) {
                        if (ptr[k] < 0x20 || ptr[k] > 0x7e) { k++; continue; }
                        size_t st = k;
                        while (k < size && ptr[k] >= 0x20 && ptr[k] <= 0x7e) k++;
                        size_t sl = k - st;
                        if (sl >= 4 && sl <= 256) {
                            NSString *str = [[NSString alloc] initWithBytes:ptr + st length:sl encoding:NSASCIIStringEncoding];
                            if (str && matches(str, keys)) {
                                [set addObject:str];
                                if (set.count >= 6000) break;
                            }
                        }
                    }
                }
            }
        }
        lc = (const struct load_command *)((const uint8_t *)lc + lc->cmdsize);
    }
    for (NSString *s in set) [out appendFormat:@"IMGSTR: %@\n", s];
    [out appendFormat:@"total img strings: %lu\n", (unsigned long)set.count];
}

static void swizzleBoolMethodsOfUnityStoreClasses(NSMutableString *out) {
    int n = objc_getClassList(NULL, 0);
    Class *cls = (Class *)malloc(sizeof(Class) * n);
    n = objc_getClassList(cls, n);
    NSArray *keys = keywords();
    for (int i = 0; i < n; i++) {
        const char *cname = class_getName(cls[i]);
        if (!cname || !strstr(cname, "UnityFramework.")) continue;
        NSString *cn = [NSString stringWithUTF8String:cname];
        if (!matches(cn, keys)) continue;
        unsigned int mc;
        Method *ms = class_copyMethodList(cls[i], &mc);
        for (unsigned int j = 0; j < mc; j++) {
            const char *types = method_getTypeEncoding(ms[j]);
            if (!types || !types[0]) continue;
            char rt = types[0];
            SEL sel = method_getName(ms[j]);
            NSString *sn = NSStringFromSelector(sel);
            if ((rt == 'B' || rt == 'c' || rt == 'i' || rt == 'q') &&
                ([sn rangeOfString:@"purchas" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                 [sn rangeOfString:@"unlock" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                 [sn rangeOfString:@"entitle" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                 [sn rangeOfString:@"own" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                 [sn rangeOfString:@"valid" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                 [sn rangeOfString:@"full" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                 [sn rangeOfString:@"premium" options:NSCaseInsensitiveSearch].location != NSNotFound)) {
                IMP imp = imp_implementationWithBlock(^long(id self) {
                    return 1;
                });
                method_setImplementation(ms[j], imp);
                [out appendFormat:@"SWIZZLED %@ -%@ -> 1\n", cn, sn];
            }
        }
        free(ms);
    }
    free(cls);
}

__attribute__((constructor))
static void init_bypass(void) {
    showAlert(@"TF3Bypass loaded OK (diag v2)");

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSMutableString *classes = [NSMutableString string];
        dumpUnityStoreClasses(classes);
        [classes writeToFile:docPath(@"tf3_unity_store_classes.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSMutableString *swz = [NSMutableString string];
        swizzleBoolMethodsOfUnityStoreClasses(swz);
        [swz writeToFile:docPath(@"tf3_swizzle_log.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSString *ufPath = findImagePath("UnityFramework");
        NSMutableString *syms = [NSMutableString string];
        [syms appendFormat:@"UnityFramework path: %@\n", ufPath];
        if (ufPath) scanMachOSymbols(ufPath, syms);
        [syms writeToFile:docPath(@"tf3_unity_symbols.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSString *metaPath = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"Data/Managed/Metadata/global-metadata.dat"];
        NSMutableString *meta = [NSMutableString string];
        [meta appendFormat:@"meta path: %@\n", metaPath];
        scanMetadataStrings(metaPath, meta);
        [meta writeToFile:docPath(@"tf3_metadata_strings.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSMutableString *img = [NSMutableString string];
        if (ufPath) {
            NSData *d = [NSData dataWithContentsOfFile:ufPath options:NSDataReadingMappedIfSafe error:nil];
            if (d && d.length >= sizeof(struct mach_header_64)) {
                scanImageCStrings((const struct mach_header_64 *)d.bytes, img);
            }
        }
        [img writeToFile:docPath(@"tf3_img_strings.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];

        showAlert(@"scan done! check Documents");
    });
}
