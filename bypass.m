#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <StoreKit/StoreKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>

#define LOG(fmt, ...) NSLog(@"[TF3Bypass] " fmt, ##__VA_ARGS__)

static void showAlert(NSString *msg) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"TF3Bypass"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        UIViewController *vc = [UIApplication sharedApplication].keyWindow.rootViewController;
        [vc presentViewController:a animated:YES completion:nil];
    });
}

static void dumpClasses(void) {
    NSMutableString *out = [NSMutableString string];
    int n = objc_getClassList(NULL, 0);
    Class *cls = (Class *)malloc(sizeof(Class) * n);
    n = objc_getClassList(cls, n);
    NSArray *keys = @[@"StoreKit", @"Purchase", @"IAP", @"InApp", @"Product", @"Transaction", @"Receipt", @"PayWall", @"UnityStore", @"SK2"];
    for (int i = 0; i < n; i++) {
        const char *cn = class_getName(cls[i]);
        if (!cn) continue;
        NSString *s = [NSString stringWithUTF8String:cn];
        for (NSString *k in keys) {
            if ([s rangeOfString:k options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [out appendFormat:@"CLASS: %@\n", s];
                unsigned int mc;
                Method *ms = class_copyMethodList(cls[i], &mc);
                for (unsigned int j = 0; j < mc; j++) {
                    [out appendFormat:@"   - %@\n", NSStringFromSelector(method_getName(ms[j]))];
                }
                free(ms);
                break;
            }
        }
    }
    free(cls);
    NSString *path = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject
                      stringByAppendingPathComponent:@"tf3_classes.txt"];
    [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    LOG(@"classes dumped -> %@", path);
}

static void hookSK1(void) {
    Class q = NSClassFromString(@"SKPaymentQueue");
    if (q) {
        Method m = class_getInstanceMethod(q, @selector(addPayment:));
        if (m) {
            IMP orig = method_getImplementation(m);
            IMP newImp = imp_implementationWithBlock(^(id self, id payment) {
                LOG(@"addPayment: %@", payment);
                showAlert([NSString stringWithFormat:@"addPayment called: %@", [payment valueForKey:@"productIdentifier"]]);
                ((void(*)(id,SEL,id))orig)(self, @selector(addPayment:), payment);
            });
            method_setImplementation(m, newImp);
            LOG(@"SK1 addPayment hooked");
        }
        Method m2 = class_getInstanceMethod(q, @selector(restoreCompletedTransactions));
        if (m2) {
            IMP orig2 = method_getImplementation(m2);
            method_setImplementation(m2, imp_implementationWithBlock(^(id self) {
                LOG(@"restoreCompletedTransactions called");
                showAlert(@"restoreCompletedTransactions called");
                ((void(*)(id,SEL))orig2)(self, @selector(restoreCompletedTransactions));
            }));
        }
    }
    Class r = NSClassFromString(@"SKProductsRequest");
    if (r) {
        Method m = class_getInstanceMethod(r, @selector(start));
        if (m) {
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^(id self) {
                LOG(@"SKProductsRequest start");
                showAlert(@"SKProductsRequest start");
                ((void(*)(id,SEL))orig)(self, @selector(start));
            }));
        }
    }
}

__attribute__((constructor))
static void init_bypass(void) {
    LOG(@"TF3Bypass loaded");
    showAlert(@"TF3Bypass loaded OK");
    hookSK1();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        dumpClasses();
    });
}
