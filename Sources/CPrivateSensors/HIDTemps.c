// IOHIDEventSystemClient temperature services, resolved at runtime.
//
// These symbols live in IOKit but are not public API. Resolving them with
// dlopen/dlsym means a future macOS that removes them can never stop the app
// from launching; the provider simply reports itself unavailable.

#include "CPrivateSensors.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <math.h>
#include <string.h>

typedef const void *(*eop_hid_create_client_fn)(CFAllocatorRef);
typedef void (*eop_hid_set_matching_fn)(const void *, CFDictionaryRef);
typedef CFArrayRef (*eop_hid_copy_services_fn)(const void *);
typedef CFTypeRef (*eop_hid_copy_property_fn)(const void *, CFStringRef);
typedef const void *(*eop_hid_copy_event_fn)(const void *, int64_t, int32_t, int64_t);
typedef double (*eop_hid_get_float_fn)(const void *, uint32_t);

typedef struct {
    int loaded;
    eop_hid_create_client_fn create_client;
    eop_hid_set_matching_fn set_matching;
    eop_hid_copy_services_fn copy_services;
    eop_hid_copy_property_fn copy_property;
    eop_hid_copy_event_fn copy_event;
    eop_hid_get_float_fn get_float_value;
} eop_hid_symbols_t;

static eop_hid_symbols_t g_hid = {0};

static int eop_hid_load_symbols(void) {
    if (g_hid.loaded) return g_hid.create_client != NULL;
    g_hid.loaded = 1;

    void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL);
    if (!iokit) return 0;

    g_hid.create_client = (eop_hid_create_client_fn)dlsym(iokit, "IOHIDEventSystemClientCreate");
    g_hid.set_matching = (eop_hid_set_matching_fn)dlsym(iokit, "IOHIDEventSystemClientSetMatching");
    g_hid.copy_services = (eop_hid_copy_services_fn)dlsym(iokit, "IOHIDEventSystemClientCopyServices");
    g_hid.copy_property = (eop_hid_copy_property_fn)dlsym(iokit, "IOHIDServiceClientCopyProperty");
    g_hid.copy_event = (eop_hid_copy_event_fn)dlsym(iokit, "IOHIDServiceClientCopyEvent");
    g_hid.get_float_value = (eop_hid_get_float_fn)dlsym(iokit, "IOHIDEventGetFloatValue");

    return g_hid.create_client && g_hid.set_matching && g_hid.copy_services && g_hid.copy_property &&
           g_hid.copy_event && g_hid.get_float_value;
}

int eop_hid_read_temperatures(eop_hid_temp_t *out, int max_count) {
    if (!out || max_count <= 0) return -1;
    if (!eop_hid_load_symbols()) return -1;

    const void *client = g_hid.create_client(kCFAllocatorDefault);
    if (!client) return -1;

    CFNumberRef page = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &(int){0xFF00});
    CFNumberRef usage = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &(int){5});
    const void *keys[2] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")};
    const void *values[2] = {page, usage};
    CFDictionaryRef matching = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 2,
                                                  &kCFTypeDictionaryKeyCallBacks,
                                                  &kCFTypeDictionaryValueCallBacks);
    if (page) CFRelease(page);
    if (usage) CFRelease(usage);
    if (!matching) {
        CFRelease(client);
        return -1;
    }

    g_hid.set_matching(client, matching);
    CFRelease(matching);

    CFArrayRef services = g_hid.copy_services(client);
    if (!services) {
        CFRelease(client);
        return -1;
    }

    int written = 0;
    CFIndex count = CFArrayGetCount(services);
    for (CFIndex i = 0; i < count && written < max_count; i++) {
        const void *service = CFArrayGetValueAtIndex(services, i);
        if (!service) continue;

        CFTypeRef product = g_hid.copy_property(service, CFSTR("Product"));
        if (!product) continue;
        char name[64] = {0};
        if (CFGetTypeID(product) == CFStringGetTypeID()) {
            CFStringGetCString((CFStringRef)product, name, sizeof(name), kCFStringEncodingUTF8);
        }
        CFRelease(product);

        const void *event = g_hid.copy_event(service, 15 /* temperature */, 0, 0);
        if (!event) continue;
        double celsius = g_hid.get_float_value(event, (uint32_t)(15u << 16));
        CFRelease(event);

        if (!isfinite(celsius) || celsius <= 0.0 || celsius >= 150.0) continue;
        if (name[0] == '\0') continue;

        eop_hid_temp_t *slot = &out[written];
        memset(slot, 0, sizeof(*slot));
        strncpy(slot->name, name, sizeof(slot->name) - 1);
        slot->celsius = celsius;
        written++;
    }

    CFRelease(services);
    CFRelease(client);
    return written;
}
