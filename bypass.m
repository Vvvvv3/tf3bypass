#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <StoreKit/StoreKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>

#define LOG(fmt, ...) NSLog(@"[TF3Bypass] " fmt, ##__VA_ARGS__)

static NSMutableArray *g_observers = nil;
static NSMutableDictionary *g_requestIDs = nil;
static NSMutableArray *g_payments = nil;

static void setIvarObj(id obj, const char *name, id v) {
    Class c = object_getClass(obj);
    while (c) {
        Ivar iv = class_getInstanceVariable(c, name);
        if (iv) { object_setIvar(obj, iv, v); return; }
        c = class_getSuperclass(c);
    }
}

static void setIvarLong(id obj, const char *name, long v) {
    Class c = object_getClass(obj);
    while (c) {
        Ivar iv = class_getInstanceVariable(c, name);
        if (iv) {
            *(long *)((uint8_t *)(__bridge void *)obj + ivar_getOffset(iv)) = v;
            return;
        }
        c = class_getSuperclass(c);
    }
}

#pragma mark - StoreKit 1

static void (*orig_addObserver)(id, SEL, id);

static void hook_addObserver(id self, SEL _cmd, id observer) {
    if (!g_observers) g_observers = [NSMutableArray new];
    if (observer && ![g_observers containsObject:observer]) {
        [g_observers addObject:observer];
        LOG(@"observer + %@", object_getClass(observer));
    }
    if (orig_addObserver) orig_addObserver(self, _cmd, observer);
}

static id makeFakeTx(id payment) {
    Class cls = NSClassFromString(@"SKPaymentTransaction");
    if (!cls) return nil;
    id tx = [[cls alloc] init];
    setIvarObj(tx, "_payment", payment);
    setIvarLong(tx, "_transactionState", 1);
    setIvarObj(tx, "_transactionIdentifier", [[NSUUID UUID] UUIDString]);
    setIvarObj(tx, "_transactionDate", [NSDate date]);
    setIvarObj(tx, "_transactionReceipt", [@"{\"status\":0}" dataUsingEncoding:NSUTF8StringEncoding]);
    return tx;
}

static void deliverTx(id queue, id tx) {
    for (id o in [g_observers copy] ?: @[]) {
        if ([o respondsToSelector:@selector(paymentQueue:updatedTransactions:)]) {
            [(id<SKPaymentTransactionObserver>)o paymentQueue:queue updatedTransactions:@[tx]];
            LOG(@"delivered fake tx -> %@", object_getClass(o));
        }
    }
}

static void hook_addPayment(id self, SEL _cmd, id payment) {
    if (!g_payments) g_payments = [NSMutableArray new];
    if (payment) [g_payments addObject:payment];
    LOG(@"addPayment: %@", [payment valueForKey:@"productIdentifier"]);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id tx = makeFakeTx(payment);
        deliverTx(self, tx);
    });
}

static void hook_restore(id self, SEL _cmd) {
    LOG(@"restoreCompletedTransactions");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        for (id p in [g_payments copy] ?: @[]) {
            deliverTx(self, makeFakeTx(p));
        }
        for (id o in [g_observers copy] ?: @[]) {
            if ([o respondsToSelector:@selector(paymentQueueRestoreCompletedTransactionsFinished:)]) {
                [(id<SKPaymentTransactionObserver>)o paymentQueueRestoreCompletedTransactionsFinished:self];
            }
        }
    });
}

static NSInteger imp_txState(id self, SEL _cmd)  { return 1; }
static id        imp_txID(id self, SEL _cmd)     { return [[NSUUID UUID] UUIDString]; }
static id        imp_txReceipt(id self, SEL _cmd){ return [@"{\"status\":0}" dataUsingEncoding:NSUTF8StringEncoding]; }
static BOOL      imp_canMakePayments(id self, SEL _cmd) { return YES; }

static void imp_finish(id self, SEL _cmd, id tx) {
    for (id o in [g_observers copy] ?: @[]) {
        if ([o respondsToSelector:@selector(paymentQueue:removedTransactions:)]) {
            [(id<SKPaymentTransactionObserver>)o paymentQueue:self removedTransactions:@[tx]];
        }
    }
}

static void hookStoreKit1(void) {
    Class q = NSClassFromString(@"SKPaymentQueue");
    if (q) {
        Method m;
        if ((m = class_getInstanceMethod(q, @selector(addTransactionObserver:))))
            orig_addObserver = (void(*)(id,SEL,id))method_setImplementation(m, (IMP)hook_addObserver);
        if ((m = class_getInstanceMethod(q, @selector(addPayment:))))
            method_setImplementation(m, (IMP)hook_addPayment);
        if ((m = class_getInstanceMethod(q, @selector(restoreCompletedTransactions))))
            method_setImplementation(m, (IMP)hook_restore);
        if ((m = class_getInstanceMethod(q, @selector(finishTransaction:))))
            method_setImplementation(m, (IMP)imp_finish);
        Method cm = class_getClassMethod(q, @selector(canMakePayments));
        if (cm) method_setImplementation(cm, (IMP)imp_canMakePayments);
        LOG(@"SK1 queue hooked");
    }
    Class tx = NSClassFromString(@"SKPaymentTransaction");
    if (tx) {
        Method m;
        if ((m = class_getInstanceMethod(tx, @selector(transactionState))))
            method_setImplementation(m, (IMP)imp_txState);
        if ((m = class_getInstanceMethod(tx, @selector(transactionIdentifier))))
            method_setImplementation(m, (IMP)imp_txID);
        if ((m = class_getInstanceMethod(tx, @selector(transactionReceipt))))
            method_setImplementation(m, (IMP)imp_txReceipt);
    }
}

#pragma mark - Product fetch

static id (*orig_initWithIDs)(id, SEL, NSSet *);

static id hook_initWithIDs(id self, SEL _cmd, NSSet *ids) {
    id r = orig_initWithIDs(self, _cmd, ids);
    if (!g_requestIDs) g_requestIDs = [NSMutableDictionary new];
    g_requestIDs[[NSValue valueWithPointer:(__bridge void *)self]] = ids;
    return r;
}

static id makeFakeProduct(NSString *pid) {
    Class cls = NSClassFromString(@"SKProduct");
    if (!cls) return nil;
    id p = [[cls alloc] init];
    setIvarObj(p, "_productIdentifier", pid);
    setIvarObj(p, "_localizedTitle", @"Full Unlock");
    setIvarObj(p, "_localizedDescription", @"Unlock full game");
    setIvarObj(p, "_price", [NSDecimalNumber decimalNumberWithString:@"0.00"]);
    setIvarObj(p, "_priceLocale", [NSLocale localeWithLocaleIdentifier:@"en_US"]);
    return p;
}

static void hook_start(id self, SEL _cmd) {
    id delegate = nil;
    @try { delegate = [self valueForKey:@"delegate"]; } @catch (id e) {}
    NSSet *ids = g_requestIDs[[NSValue valueWithPointer:(__bridge void *)self]] ?: [NSSet set];
    NSMutableArray *products = [NSMutableArray new];
    for (NSString *pid in ids) {
        id p = makeFakeProduct(pid);
        if (p) [products addObject:p];
    }
    Class respCls = NSClassFromString(@"SKProductsResponse");
    id resp = respCls ? [[respCls alloc] init] : nil;
    if (resp) {
        setIvarObj(resp, "_products", products);
        setIvarObj(resp, "_invalidProductIdentifiers", @[]);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (delegate && [delegate respondsToSelector:@selector(productsRequest:didReceiveResponse:)]) {
            [delegate productsRequest:self didReceiveResponse:resp];
            LOG(@"fake products -> %lu", (unsigned long)products.count);
        }
        if (delegate && [delegate respondsToSelector:@selector(requestDidFinish:)]) {
            [delegate requestDidFinish:self];
        }
    });
}

static void hookProductFetch(void) {
    Class reqCls = NSClassFromString(@"SKProductsRequest");
    if (!reqCls) return;
    Method m;
    if ((m = class_getInstanceMethod(reqCls, @selector(initWithProductIdentifiers:))))
        orig_initWithIDs = (id(*)(id,SEL,NSSet*))method_setImplementation(m, (IMP)hook_initWithIDs);
    if ((m = class_getInstanceMethod(reqCls, @selector(start))))
        method_setImplementation(m, (IMP)hook_start);
    LOG(@"product fetch hooked");
}

#pragma mark - Receipt + URLProtocol

@interface TF3FakeReceiptProtocol : NSURLProtocol @end
@implementation TF3FakeReceiptProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)req {
    NSString *u = req.URL.absoluteString.lowercaseString;
    return [u containsString:@"receipt"] || [u containsString:@"verify"] ||
           [u containsString:@"purchase"] || [u containsString:@"iap"];
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)req { return req; }
- (void)startLoading {
    NSData *body = [@"{\"status\":0,\"environment\":\"Production\"}" dataUsingEncoding:NSUTF8StringEncoding];
    NSHTTPURLResponse *r = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL
                                                        statusCode:200
                                                       HTTPVersion:@"HTTP/1.1"
                                                      headerFields:@{@"Content-Type":@"application/json"}];
    [self.client URLProtocol:self didReceiveResponse:r cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:body];
    [self.client URLProtocolDidFinishLoading:self];
    LOG(@"faked response: %@", self.request.URL);
}
- (void)stopLoading {}
@end

static NSURL *imp_receiptURL(id self, SEL _cmd) {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"fakereceipt"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [@"{\"status\":0}" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    return [NSURL fileURLWithPath:path];
}

#pragma mark - Pattern swizzle

static const char *kMethodPatterns[] = {
    "isPurchased","hasPurchased","isPremium","isPro","isVIP",
    "isFullVersion","isFull","isPaid","isUnlocked","isSubscribed",
    "isTrial","isLicensed","isActivated","hasLicense","hasUnlocked",
    "isBought","isOwned","isProductPurchased","hasPurchasedProduct",
    "verifyReceipt","validateReceipt","checkReceipt",
    "verifyPurchase","validatePurchase",
    "purchaseSucceeded","purchaseCompleted","purchaseSuccessful",
    "canPurchase","canBuy","purchaseRestored",
    NULL
};

static const char *kClassPatterns[] = {
    "StoreKit","Purchase","IAP","InApp","Transaction",
    "Receipt","Billing","Paywall","Premium","UnityStoreKit",
    "SK2","ProductFetcher","ProductRequest",
    NULL
};

static char returnTypeOf(Method m) {
    const char *t = method_getTypeEncoding(m);
    if (!t || !*t) return 0;
    while (*t && (*t=='r'||*t=='n'||*t=='N'||*t=='o'||*t=='O'||*t=='R'||*t=='V')) t++;
    return *t;
}

static BOOL imp_true(id self, SEL _cmd) { return YES; }
static int  imp_one(id self, SEL _cmd)  { return 1; }

static void swizzlePatternedMethods(void) {
    int n = objc_getClassList(NULL, 0);
    Class *cls = (Class *)malloc(sizeof(Class) * n);
    n = objc_getClassList(cls, n);
    int count = 0;
    for (int i = 0; i < n; i++) {
        Class c = cls[i];
        const char *cname = class_getName(c);
        if (!cname) continue;
        NSString *cn = [NSString stringWithUTF8String:cname];
        BOOL cmatch = NO;
        for (int j = 0; kClassPatterns[j]; j++)
            if ([cn rangeOfString:[NSString stringWithUTF8String:kClassPatterns[j]]
                          options:NSCaseInsensitiveSearch].location != NSNotFound) { cmatch = YES; break; }
        if (!cmatch) continue;
        unsigned int mc;
        Method *methods = class_copyMethodList(c, &mc);
        for (unsigned int k = 0; k < mc; k++) {
            Method m = methods[k];
            NSString *sn = NSStringFromSelector(method_getName(m));
            BOOL mmatch = NO;
            for (int j = 0; kMethodPatterns[j]; j++)
                if ([sn rangeOfString:[NSString stringWithUTF8String:kMethodPatterns[j]]
                              options:NSCaseInsensitiveSearch].location != NSNotFound) { mmatch = YES; break; }
            if (!mmatch) continue;
            char rc = returnTypeOf(m);
            if (rc=='c'||rc=='B'||rc=='i'||rc=='I'||rc=='l'||rc=='L'||rc=='q'||rc=='Q') {
                method_setImplementation(m, (IMP)imp_one);
                LOG(@"swizzled %@ -%@", cn, sn);
                count++;
            }
        }
        free(methods);
    }
    free(cls);
    LOG(@"pattern swizzle done: %d", count);
}

#pragma mark - init

__attribute__((constructor))
static void tf3_bypass_init(void) {
    dlopen("/System/Library/Frameworks/StoreKit.framework/StoreKit", RTLD_NOW);
    hookStoreKit1();
    hookProductFetch();
    [NSURLProtocol registerClass:[TF3FakeReceiptProtocol class]];
    Method rm = class_getInstanceMethod([NSBundle class], @selector(appStoreReceiptURL));
    if (rm) method_setImplementation(rm, (IMP)imp_receiptURL);

    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidFinishLaunchingNotification
                    object:nil queue:nil
                usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            swizzlePatternedMethods();
        });
    }];

    LOG(@"loaded");
}
