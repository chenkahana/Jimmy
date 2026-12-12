#import "CK244Touch.h"
#import <objc/message.h>

NSString *CK244RapidPairError(CGPoint first, CGPoint second) {
    Class pathClass = NSClassFromString(@"XCPointerEventPath");
    Class recordClass = NSClassFromString(@"XCSynthesizedEventRecord");
    SEL start = NSSelectorFromString(@"initForTouchAtPoint:offset:");
    SEL lift = NSSelectorFromString(@"liftUpAtOffset:");
    SEL make = NSSelectorFromString(@"initWithName:interfaceOrientation:");
    SEL add = NSSelectorFromString(@"addPointerEventPath:");
    SEL send = NSSelectorFromString(@"synthesizeWithError:");
    if (!pathClass || !recordClass || ![pathClass instancesRespondToSelector:start]
        || ![pathClass instancesRespondToSelector:lift] || ![recordClass instancesRespondToSelector:make]
        || ![recordClass instancesRespondToSelector:add] || ![recordClass instancesRespondToSelector:send]) {
        return @"Hosted XCTest does not expose the required two-touch event API";
    }
    id record = ((id(*)(id,SEL,NSString *,NSInteger))objc_msgSend)([recordClass alloc],make,@"CK244 distinct rapid Queue taps",1);
    if (!record) { return @"Hosted XCTest could not create the two-touch record"; }
    CGPoint points[] = { first, second };
    for (NSUInteger i = 0; i < 2; i++) {
        double offset = 0.092 * i;
        id path = ((id(*)(id,SEL,CGPoint,double))objc_msgSend)([pathClass alloc],start,points[i],offset);
        if (!path) { return @"Hosted XCTest could not create a touch path"; }
        ((void(*)(id,SEL,double))objc_msgSend)(path,lift,offset + 0.040);
        ((void(*)(id,SEL,id))objc_msgSend)(record,add,path);
    }
    NSError *__autoreleasing error = nil;
    BOOL sent = ((BOOL(*)(id,SEL,NSError *__autoreleasing *))objc_msgSend)(record,send,&error);
    return sent ? nil : (error.localizedDescription ?: @"Hosted XCTest rejected the two-touch record");
}
