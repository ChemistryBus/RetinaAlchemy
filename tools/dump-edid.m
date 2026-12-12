// dump-edid: Dump the current EDID of external display(s) to binary files
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>

typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);
extern IOReturn IOAVServiceCopyEDID(IOAVServiceRef service, CFDataRef *edidData);

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *outPath = argc > 1 ? [NSString stringWithUTF8String:argv[1]] : @"edid-dump.bin";

        io_iterator_t iterator;
        kern_return_t kr = IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator);
        if (kr != KERN_SUCCESS) { fprintf(stderr, "Cannot find DCPAVServiceProxy (kr=%d)\n", kr); return 1; }

        io_service_t service;
        BOOL dumped = NO;
        while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
            CFStringRef location = IORegistryEntrySearchCFProperty(
                service, kIOServicePlane, CFSTR("Location"), kCFAllocatorDefault, kIORegistryIterateRecursively);
            NSString *loc = (__bridge NSString *)location;
            if (loc && [loc isEqualToString:@"Embedded"]) { IOObjectRelease(service); continue; }

            IOAVServiceRef avService = IOAVServiceCreateWithService(kCFAllocatorDefault, service);
            if (!avService) { IOObjectRelease(service); continue; }

            CFDataRef edid = NULL;
            IOReturn r = IOAVServiceCopyEDID(avService, &edid);
            if (r == kIOReturnSuccess && edid) {
                NSData *data = (__bridge NSData *)edid;
                if ([data writeToFile:outPath atomically:YES]) {
                    printf("Dumped %lu bytes (Location=%s) -> %s\n",
                           (unsigned long)[data length], [loc UTF8String], [outPath UTF8String]);
                    dumped = YES;
                }
                CFRelease(edid);
            } else {
                fprintf(stderr, "IOAVServiceCopyEDID failed: 0x%x\n", r);
            }
            CFRelease(avService);
            IOObjectRelease(service);
        }
        IOObjectRelease(iterator);
        return dumped ? 0 : 1;
    }
}
