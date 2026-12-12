// force-edid: Apply a custom EDID to an external display on Apple Silicon
// Uses private IOAVService API (IOAVServiceSetVirtualEDIDMode)

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>

// Private API declarations
typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);
extern IOReturn IOAVServiceCopyEDID(IOAVServiceRef service, CFDataRef *edidData);
extern IOReturn IOAVServiceSetVirtualEDIDMode(IOAVServiceRef service, uint32_t mode, CFDataRef edidData);

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "Usage: force-edid <edid-file.bin> [--reset]\n");
            fprintf(stderr, "  <edid-file.bin>  Path to raw EDID binary file\n");
            fprintf(stderr, "  --reset          Reset to original EDID (pass 0 as mode)\n");
            return 1;
        }

        BOOL reset = NO;
        NSString *edidPath = nil;

        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--reset") == 0) {
                reset = YES;
            } else {
                edidPath = [NSString stringWithUTF8String:argv[i]];
            }
        }

        // Load EDID file
        NSData *edidData = nil;
        if (!reset) {
            if (!edidPath) {
                fprintf(stderr, "Error: No EDID file specified\n");
                return 1;
            }
            edidData = [NSData dataWithContentsOfFile:edidPath];
            if (!edidData) {
                fprintf(stderr, "Error: Cannot read EDID file: %s\n", [edidPath UTF8String]);
                return 1;
            }
            printf("Loaded EDID: %lu bytes from %s\n", (unsigned long)[edidData length], [edidPath UTF8String]);
        }

        // Find external display services
        io_iterator_t iterator;
        kern_return_t kr = IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("DCPAVServiceProxy"),
            &iterator
        );

        if (kr != KERN_SUCCESS) {
            fprintf(stderr, "Error: Cannot find DCPAVServiceProxy services (kr=%d)\n", kr);
            return 1;
        }

        io_service_t service;
        int displayCount = 0;
        BOOL applied = NO;

        while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
            CFStringRef location = IORegistryEntrySearchCFProperty(
                service, kIOServicePlane, CFSTR("Location"),
                kCFAllocatorDefault, kIORegistryIterateRecursively
            );

            NSString *loc = (__bridge_transfer NSString *)location;
            printf("Found display service: Location=%s\n", loc ? [loc UTF8String] : "(null)");

            // Skip internal display
            if (loc && [loc isEqualToString:@"Embedded"]) {
                printf("  Skipping (built-in display)\n");
                IOObjectRelease(service);
                continue;
            }

            displayCount++;

            IOAVServiceRef avService = IOAVServiceCreateWithService(kCFAllocatorDefault, service);
            if (!avService) {
                fprintf(stderr, "  Error: Cannot create IOAVService\n");
                IOObjectRelease(service);
                continue;
            }

            // Read current EDID
            CFDataRef currentEDID = NULL;
            IOReturn result = IOAVServiceCopyEDID(avService, &currentEDID);
            if (result == kIOReturnSuccess && currentEDID) {
                printf("  Current EDID: %ld bytes\n", CFDataGetLength(currentEDID));
                CFRelease(currentEDID);
            }

            if (reset) {
                printf("  Resetting to original EDID...\n");
                result = IOAVServiceSetVirtualEDIDMode(avService, 0, NULL);
            } else {
                printf("  Applying custom EDID (%lu bytes)...\n", (unsigned long)[edidData length]);
                // mode=1 to set virtual EDID, mode=0 to reset
                result = IOAVServiceSetVirtualEDIDMode(avService, 1, (__bridge CFDataRef)edidData);
            }

            if (result == kIOReturnSuccess) {
                printf("  Success! EDID applied.\n");
                applied = YES;
            } else {
                fprintf(stderr, "  Failed with IOReturn: 0x%x\n", result);
            }

            CFRelease(avService);
            IOObjectRelease(service);
        }

        IOObjectRelease(iterator);

        if (displayCount == 0) {
            fprintf(stderr, "No external displays found.\n");
            return 1;
        }

        if (!applied) {
            fprintf(stderr, "Failed to apply EDID to any display.\n");
            return 1;
        }

        printf("\nDone. The display may flicker as it re-negotiates.\n");
        return 0;
    }
}
