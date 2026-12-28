#include "CSysBridge.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/if_mib.h>
#include <net/if_media.h>
#include <net/route.h>
#include <pthread.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <IOKit/IOBSD.h>
#include <sys/resource.h>
#include <sys/sockio.h>
#include <time.h>
#include <sys/sysctl.h>
#include <unistd.h>

void si_free(void *p) { free(p); }

// 可変長の各一覧は要素の追加に成功した場合だけ件数を進める。
typedef struct { void *items; size_t count, capacity; } List;
static void *append(List *list, size_t width) {
    if (list->count == list->capacity) {
        size_t next = list->capacity ? list->capacity * 2 : 16;
        if (next <= list->capacity || next > SIZE_MAX / width) return NULL;
        void *p = realloc(list->items, next * width);
        if (!p) return NULL;
        list->items = p;
        list->capacity = next;
    }
    return memset((char *)list->items + list->count++ * width, 0, width);
}

static uint64_t nanoseconds(uint64_t ticks) {
    mach_timebase_info_data_t scale;
    if (mach_timebase_info(&scale) != KERN_SUCCESS || !scale.denom) return 0;
    return (uint64_t)((__uint128_t)ticks * scale.numer / scale.denom);
}

static void username(uid_t uid, char name[128]) {
    static struct { uid_t uid; char name[128]; } cache[256];
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    size_t i = uid % 256;
    pthread_mutex_lock(&lock);
    if (cache[i].uid == uid && cache[i].name[0]) {
        strlcpy(name, cache[i].name, 128);
        pthread_mutex_unlock(&lock);
        return;
    }
    pthread_mutex_unlock(&lock);
    struct passwd entry, *found = NULL;
    char scratch[8192];
    if (getpwuid_r(uid, &entry, scratch, sizeof(scratch), &found) == 0 && found)
        strlcpy(name, found->pw_name, 128);
    else
        snprintf(name, 128, "%u", uid);
    pthread_mutex_lock(&lock);
    cache[i].uid = uid;
    strlcpy(cache[i].name, name, 128);
    pthread_mutex_unlock(&lock);
}

bool si_process(int32_t pid, SIProcess *out) {
    if (pid <= 0 || !out) return false;
    struct proc_taskallinfo info = {0};
    struct proc_bsdinfo *bsd = &info.pbsd;
    if (proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, sizeof(info)) != sizeof(info) &&
        proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, bsd, sizeof(*bsd)) != sizeof(*bsd)) return false;
    if (bsd->pbi_pid != (uint32_t)pid) return false;
    *out = (SIProcess){
        .pid = pid, .parentPID = bsd->pbi_ppid, .uid = bsd->pbi_uid, .niceValue = bsd->pbi_nice,
        .startMicros = bsd->pbi_start_tvsec * 1000000 + bsd->pbi_start_tvusec,
        .threads = info.ptinfo.pti_threadnum, .resident = info.ptinfo.pti_resident_size,
        .virtualSize = info.ptinfo.pti_virtual_size,
        .cpuNs = nanoseconds(info.ptinfo.pti_total_user + info.ptinfo.pti_total_system)
    };
    if (bsd->pbi_name[0]) memcpy(out->name, bsd->pbi_name, sizeof(bsd->pbi_name));
    else memcpy(out->name, bsd->pbi_comm, sizeof(bsd->pbi_comm));
    proc_pidpath(pid, out->path, sizeof(out->path));
    out->path[sizeof(out->path)-1] = 0;
    struct rusage_info_v4 usage = {0};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&usage) == 0) {
        out->hasUsage = true;
        out->cpuNs = nanoseconds(usage.ri_user_time + usage.ri_system_time);
        out->footprint = usage.ri_phys_footprint;
        out->readBytes = usage.ri_diskio_bytesread;
        out->writtenBytes = usage.ri_diskio_byteswritten;
    }
    username(out->uid, out->username);
    return true;
}

SIProcess *si_processes(size_t *count) {
    *count = 0;
    int n = proc_listallpids(NULL, 0);
    if (n <= 0 || n > (1 << 20)) return NULL;
    int capacity = n + 128;
    pid_t *pids = calloc(capacity, sizeof(*pids));
    if (!pids) return NULL;
    n = proc_listallpids(pids, (int)(capacity * sizeof(*pids)));
    if (n > capacity) n = capacity;
    SIProcess *rows = n > 0 ? malloc((size_t)n * sizeof(*rows)) : NULL;
    if (rows) for (int i = 0; i < n; ++i)
        if (si_process(pids[i], &rows[*count])) ++*count;
    free(pids);
    return rows;
}

SIThread *si_threads(int32_t pid, size_t *count) {
    *count = 0;
    struct proc_taskinfo task = {0};
    if (pid <= 0 || proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, sizeof(task)) != sizeof(task)
        || task.pti_threadnum < 1 || task.pti_threadnum > 65536) return NULL;
    int size = (task.pti_threadnum + 32) * (int)sizeof(uint64_t);
    uint64_t *ids = malloc(size);
    if (!ids) return NULL;
    int bytes = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, ids, size);
    List list = {0};
    for (int i = 0; bytes <= size && i < bytes / (int)sizeof(*ids); ++i) {
        struct proc_threadinfo info = {0};
        if (proc_pidinfo(pid, PROC_PIDTHREADINFO, ids[i], &info, sizeof(info)) != sizeof(info)) continue;
        SIThread *row = append(&list, sizeof(*row));
        if (!row) break;
        row->id = ids[i];
        row->state = info.pth_run_state;
        row->priority = info.pth_curpri;
        memcpy(row->name, info.pth_name, sizeof(info.pth_name));
    }
    free(ids);
    *count = list.count;
    return list.items;
}

#define READ_SYSCTL(key, field) do { size_t size = sizeof(field); \
    sysctlbyname(key, &(field), &size, NULL, 0); } while (0)

SIHardware si_hardware(void) {
    SIHardware h = {0};
    READ_SYSCTL("hw.perflevel0.physicalcpu", h.performanceCores);
    READ_SYSCTL("hw.perflevel1.physicalcpu", h.efficiencyCores);
    if (!h.performanceCores) READ_SYSCTL("hw.physicalcpu", h.performanceCores);
    READ_SYSCTL("machdep.cpu.brand_string", h.brand);
    READ_SYSCTL("kern.bootsessionuuid", h.bootID);
    if (!h.bootID[0]) {
        struct timeval boot = {0};
        READ_SYSCTL("kern.boottime", boot);
        if (boot.tv_sec) snprintf(h.bootID, sizeof(h.bootID), "%lld", (long long)boot.tv_sec);
    }
    return h;
}

SITicks *si_cpu_ticks(size_t *count) {
    *count = 0;
    natural_t cores = 0;
    mach_msg_type_number_t words = 0;
    processor_info_array_t data = NULL;
    host_t host = mach_host_self();
    kern_return_t result = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &data, &words);
    mach_port_deallocate(mach_task_self(), host);
    if (result != KERN_SUCCESS || !data) return NULL;
    SITicks *rows = NULL;
    if (cores && cores <= words / CPU_STATE_MAX) rows = calloc(cores, sizeof(*rows));
    if (rows) {
        for (size_t i = 0; i < cores; ++i) {
            integer_t *p = data + i * CPU_STATE_MAX;
            rows[i] = (SITicks){p[CPU_STATE_USER], p[CPU_STATE_SYSTEM], p[CPU_STATE_IDLE], p[CPU_STATE_NICE]};
        }
        *count = cores;
    }
    vm_deallocate(mach_task_self(), (vm_address_t)data, (vm_size_t)words * sizeof(*data));
    return rows;
}

SIMemory si_memory(void) {
    SIMemory m = {0};
    READ_SYSCTL("hw.memsize", m.total);
    struct xsw_usage swap = {0};
    READ_SYSCTL("vm.swapusage", swap);
    m.swapTotal = swap.xsu_total;
    m.swapUsed = swap.xsu_used;
    vm_statistics64_data_t vm = {0};
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    host_t host = mach_host_self();
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count) == KERN_SUCCESS) {
        uint64_t page = vm_kernel_page_size;
        m.freeBytes = vm.free_count * page;
        m.active = vm.active_count * page;
        m.inactive = vm.inactive_count * page;
        m.wired = vm.wire_count * page;
        m.compressed = vm.compressor_page_count * page;
        m.speculative = vm.speculative_count * page;
        m.purgeable = vm.purgeable_count * page;
        m.pageIns = vm.pageins;
        m.pageOuts = vm.pageouts;
    }
    mach_port_deallocate(mach_task_self(), host);
    return m;
}

// 取得したプロパティは型を検査してから参照し、所有した側で解放する。
static CFTypeRef property(io_object_t obj, CFStringRef key) {
    return IORegistryEntryCreateCFProperty(obj, key, kCFAllocatorDefault, 0);
}
static CFTypeRef value(CFTypeRef dict, CFStringRef key) {
    return dict && CFGetTypeID(dict) == CFDictionaryGetTypeID() ? CFDictionaryGetValue(dict, key) : NULL;
}
static uint64_t number(CFTypeRef item) {
    int64_t n = 0;
    if (item && CFGetTypeID(item) == CFNumberGetTypeID()) CFNumberGetValue(item, kCFNumberSInt64Type, &n);
    return n < 0 ? 0 : (uint64_t)n;
}
static void copyText(CFTypeRef item, char *dst, size_t capacity) {
    if (!item || !capacity) return;
    if (CFGetTypeID(item) == CFStringGetTypeID()) {
        if (!CFStringGetCString(item, dst, (CFIndex)capacity, kCFStringEncodingUTF8)) dst[0] = 0;
    } else if (CFGetTypeID(item) == CFDataGetTypeID()) {
        size_t len = (size_t)CFDataGetLength(item);
        if (len >= capacity) len = capacity - 1;
        if (len) memcpy(dst, CFDataGetBytePtr(item), len);
        dst[len] = 0;
    }
}
static void textProperty(io_object_t obj, CFStringRef key, char *dst, size_t capacity) {
    CFTypeRef item = property(obj, key);
    copyText(item, dst, capacity);
    if (item) CFRelease(item);
}
static uint64_t numericProperty(io_object_t obj, CFStringRef key) {
    CFTypeRef item = property(obj, key);
    uint64_t n = number(item);
    if (item) CFRelease(item);
    return n;
}
static bool flag(io_object_t obj, CFStringRef key) {
    CFTypeRef item = property(obj, key);
    bool enabled = item == kCFBooleanTrue || number(item) != 0;
    if (item) CFRelease(item);
    return enabled;
}
static io_iterator_t matching(const char *name) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    CFMutableDictionaryRef query = IOServiceMatching(name);
    if (query) IOServiceGetMatchingServices(kIOMainPortDefault, query, &iterator);
    return iterator;
}

static void readSmartData(io_service_t device, SIDisk *disk) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(device, kIONVMeSMARTUserClientTypeID,
            kIOCFPlugInInterfaceID, &plugin, &score) != KERN_SUCCESS || !plugin) return;
    IONVMeSMARTInterface **smart = NULL;
    HRESULT status = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
                                              (LPVOID *)&smart);
    if (status == S_OK && smart) {
        NVMeSMARTData data = {0};
        if ((*smart)->SMARTReadData(smart, &data) == kIOReturnSuccess) {
            // 仕様上の一単位は 1000 × 512 バイト。上位または積が収まらなければ通常値を使う。
            if (!data.DATA_UNITS_WRITTEN[1] && data.DATA_UNITS_WRITTEN[0] <= UINT64_MAX / 512000) {
                disk->smartBytes = data.DATA_UNITS_WRITTEN[0] * 512000;
                disk->hasSmart = true;
            }
            if (data.TEMPERATURE > 200 && data.TEMPERATURE < 500) {
                disk->temperatureC = (int32_t)data.TEMPERATURE - 273;
                disk->hasTemperature = true;
            }
        }
        (*smart)->Release(smart);
    }
    IODestroyPlugInInterface(plugin);
}

// 起動ボリュームから親をたどり、APFS の論理番号と物理番号を区別する。
static bool isSystemDisk(io_registry_entry_t driver) {
    struct statfs root;
    if (statfs("/", &root) || strncmp(root.f_mntfromname, "/dev/", 5)) return false;
    char *name = root.f_mntfromname + 5;
    io_object_t volume = 0;
    while (!volume) {
        CFMutableDictionaryRef query = IOBSDNameMatching(kIOMainPortDefault, 0, name);
        if (query) volume = IOServiceGetMatchingService(kIOMainPortDefault, query);
        if (volume) break;
        char *part = strrchr(name, 's');
        if (!part || part <= name + 4) return false;
        *part = 0;
    }
    io_iterator_t parents = 0;
    IORegistryEntryCreateIterator(volume, kIOServicePlane,
        kIORegistryIterateParents | kIORegistryIterateRecursively, &parents);
    IOObjectRelease(volume);
    bool found = false;
    io_object_t parent;
    while (!found && parents && (parent = IOIteratorNext(parents))) {
        found = IOObjectIsEqualTo(parent, driver);
        IOObjectRelease(parent);
    }
    if (parents) IOObjectRelease(parents);
    return found;
}

static void diskDetails(io_registry_entry_t driver, SIDisk *disk, bool smart) {
    io_registry_entry_t parent = 0;
    if (IORegistryEntryGetParentEntry(driver, kIOServicePlane, &parent) != KERN_SUCCESS) return;
    CFTypeRef details = property(parent, CFSTR("Device Characteristics"));
    char medium[64] = {0};
    copyText(value(details, CFSTR("Medium Type")), medium, sizeof(medium));
    copyText(value(details, CFSTR("Product Name")), disk->model, sizeof(disk->model));
    copyText(value(details, CFSTR("Serial Number")), disk->serial, sizeof(disk->serial));
    if (details) CFRelease(details);
    disk->systemDisk = isSystemDisk(driver);
    disk->solidState = !strcmp(medium, "Solid State");
    for (int level = 0; level < 5 && parent; ++level) {
        bool controller = IOObjectConformsTo(parent, "IONVMeController");
        if (flag(parent, CFSTR(kIOPropertyNVMeSMARTCapableKey))) {
            disk->nvme = true;
            if (smart && !disk->hasSmart) readSmartData(parent, disk);
        }
        if (controller) {
            disk->nvme = true;
            textProperty(parent, CFSTR("Model"), disk->model, sizeof(disk->model));
            textProperty(parent, CFSTR("Serial Number"), disk->serial, sizeof(disk->serial));
            if (!disk->serial[0]) textProperty(parent, CFSTR("Serial"), disk->serial, sizeof(disk->serial));
            uint64_t t = numericProperty(parent, CFSTR("Temperature"));
            if (!disk->hasTemperature && t && t < 500) {
                disk->temperatureC = (int32_t)t - (t > 200 ? 273 : 0);
                disk->hasTemperature = true;
            }
        }
        io_registry_entry_t next = 0;
        if (!controller && level < 4) IORegistryEntryGetParentEntry(parent, kIOServicePlane, &next);
        IOObjectRelease(parent);
        parent = next;
    }
    disk->solidState |= disk->nvme;
}

// 機種と媒体種別はレジストリ ID ごとに短時間保持する。速度用カウンタは毎回取得する。
static void cachedDiskDetails(io_registry_entry_t driver, SIDisk *disk, bool smart) {
    static struct { SIDisk disk; uint64_t expires; } cache[64];
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    size_t index = disk->registryID % 64;
    pthread_mutex_lock(&lock);
    const SIDisk *prior = &cache[index].disk;
    bool hit = !smart && disk->registryID && disk->registryID == prior->registryID &&
               now < cache[index].expires && !strcmp(disk->bsd, prior->bsd);
    if (hit) {
        memcpy(disk->model, prior->model, sizeof(disk->model));
        memcpy(disk->serial, prior->serial, sizeof(disk->serial));
        disk->systemDisk = prior->systemDisk;
        disk->solidState = prior->solidState;
        disk->nvme = prior->nvme;
        disk->temperatureC = prior->temperatureC;
        disk->hasTemperature = prior->hasTemperature;
    }
    pthread_mutex_unlock(&lock);
    if (hit) return;
    diskDetails(driver, disk, smart);
    pthread_mutex_lock(&lock);
    cache[index].disk = *disk;
    cache[index].expires = now + 60ULL * NSEC_PER_SEC;
    pthread_mutex_unlock(&lock);
}

static SIDisk *disks(bool smart, const char *filter, size_t *count) {
    List list = {0};
    io_iterator_t drivers = matching("IOBlockStorageDriver");
    io_object_t driver, media;
    while (drivers && (driver = IOIteratorNext(drivers))) {
        io_iterator_t children = 0;
        IORegistryEntryGetChildIterator(driver, kIOServicePlane, &children);
        while (children && (media = IOIteratorNext(children))) {
            if (IOObjectConformsTo(media, "IOMedia") && flag(media, CFSTR("Whole"))) {
                char bsd[64] = {0};
                textProperty(media, CFSTR("BSD Name"), bsd, sizeof(bsd));
                CFTypeRef stats = property(driver, CFSTR("Statistics"));
                if (bsd[0] && (!filter || !strcmp(bsd, filter)) && value(stats, CFSTR("Bytes (Write)"))) {
                    SIDisk *row = append(&list, sizeof(*row));
                    if (row) {
                        strlcpy(row->bsd, bsd, sizeof(row->bsd));
                        IORegistryEntryGetRegistryEntryID(driver, &row->registryID);
                        row->size = numericProperty(media, CFSTR("Size"));
                        row->readBytes = number(value(stats, CFSTR("Bytes (Read)")));
                        row->writtenBytes = number(value(stats, CFSTR("Bytes (Write)")));
                        row->hasOperations = value(stats, CFSTR("Operations (Read)")) && value(stats, CFSTR("Operations (Write)"));
                        row->operations = number(value(stats, CFSTR("Operations (Read)"))) +
                                          number(value(stats, CFSTR("Operations (Write)")));
                        row->hasTime = value(stats, CFSTR("Total Time (Read)")) && value(stats, CFSTR("Total Time (Write)"));
                        row->busyNs = number(value(stats, CFSTR("Total Time (Read)"))) +
                                      number(value(stats, CFSTR("Total Time (Write)")));
                        cachedDiskDetails(driver, row, smart);
                    }
                }
                if (stats) CFRelease(stats);
            }
            IOObjectRelease(media);
        }
        if (children) IOObjectRelease(children);
        IOObjectRelease(driver);
    }
    if (drivers) IOObjectRelease(drivers);
    *count = list.count;
    return list.items;
}
SIDisk *si_disks(bool smart, size_t *count) { return disks(smart, NULL, count); }
bool si_smart_bytes(const char *bsd, uint64_t *bytes) {
    if (!bsd || !bytes) return false;
    size_t count = 0;
    SIDisk *rows = disks(true, bsd, &count);
    bool ok = count == 1 && rows[0].hasSmart;
    if (ok) *bytes = rows[0].smartBytes;
    free(rows);
    return ok;
}

static uint64_t interfaceSpeed(const char *name) {
    CFMutableDictionaryRef query = IOBSDNameMatching(kIOMainPortDefault, 0, name);
    io_service_t service = query ? IOServiceGetMatchingService(kIOMainPortDefault, query) : 0;
    if (!service) return 0;
    CFTypeRef item = IORegistryEntrySearchCFProperty(service, kIOServicePlane, CFSTR("IOLinkSpeed"),
        kCFAllocatorDefault, kIORegistryIterateRecursively | kIORegistryIterateParents);
    uint64_t speed = number(item);
    if (item) CFRelease(item);
    IOObjectRelease(service);
    return speed;
}

SIInterface *si_interfaces(size_t *count) {
    *count = 0;
    struct ifaddrs *head = NULL;
    if (getifaddrs(&head) != 0) return NULL;
    List list = {0};
    int control = socket(AF_INET, SOCK_DGRAM, 0);
    for (struct ifaddrs *a = head; a; a = a->ifa_next) {
        if (!a->ifa_addr || a->ifa_addr->sa_family != AF_LINK || !a->ifa_name) continue;
        struct sockaddr_dl *link = (struct sockaddr_dl *)a->ifa_addr;
        SIInterface *row = append(&list, sizeof(*row));
        if (!row) break;
        strlcpy(row->name, a->ifa_name, sizeof(row->name));
        row->up = (a->ifa_flags & IFF_UP) != 0;
        row->running = (a->ifa_flags & IFF_RUNNING) != 0;
        row->index = link->sdl_index;
        if (control >= 0 && link->sdl_alen) {
            struct ifmediareq media = {0};
            strlcpy(media.ifm_name, row->name, sizeof(media.ifm_name));
            if (ioctl(control, SIOCGIFMEDIA, &media) == 0 && (media.ifm_status & IFM_AVALID))
                row->running = (media.ifm_status & IFM_ACTIVE) != 0;
        }
        size_t offset = offsetof(struct sockaddr_dl, sdl_data) + link->sdl_nlen;
        if (link->sdl_alen == 6 && offset + 6 <= link->sdl_len) {
            const uint8_t *m = (const uint8_t *)link + offset;
            snprintf(row->mac, sizeof(row->mac), "%02x:%02x:%02x:%02x:%02x:%02x",
                     m[0], m[1], m[2], m[3], m[4], m[5]);
        }
        // getifaddrs のバイト数は 32 ビットのため、可能な場合は 64 ビット統計を優先する。
        int mib[] = {CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, link->sdl_index, IFDATA_GENERAL};
        struct ifmibdata stats = {0};
        size_t length = sizeof(stats);
        if (sysctl(mib, 6, &stats, &length, NULL, 0) == 0 && length == sizeof(stats)) {
            row->wideCounters = true;
            row->received = stats.ifmd_data.ifi_ibytes;
            row->sent = stats.ifmd_data.ifi_obytes;
            row->packetsIn = stats.ifmd_data.ifi_ipackets;
            row->packetsOut = stats.ifmd_data.ifi_opackets;
            row->bitsPerSecond = stats.ifmd_data.ifi_baudrate;
        } else if (a->ifa_data) {
            const struct if_data *stats32 = a->ifa_data;
            row->received = stats32->ifi_ibytes;
            row->sent = stats32->ifi_obytes;
            row->packetsIn = stats32->ifi_ipackets;
            row->packetsOut = stats32->ifi_opackets;
            row->bitsPerSecond = stats32->ifi_baudrate;
        }
        if (row->up && row->mac[0] && (!row->bitsPerSecond || !row->wideCounters)) {
            uint64_t speed = interfaceSpeed(row->name);
            if (speed) row->bitsPerSecond = speed;
        }
    }
    if (control >= 0) close(control);
    SIInterface *rows = list.items;
    for (struct ifaddrs *a = head; a; a = a->ifa_next) {
        if (!a->ifa_addr || !a->ifa_name) continue;
        int family = a->ifa_addr->sa_family;
        if (family != AF_INET && family != AF_INET6) continue;
        bool v4 = family == AF_INET;
        const void *addr = v4 ? (void *)&((struct sockaddr_in *)a->ifa_addr)->sin_addr
                              : (void *)&((struct sockaddr_in6 *)a->ifa_addr)->sin6_addr;
        char address[INET6_ADDRSTRLEN];
        if (!inet_ntop(family, addr, address, sizeof(address))) continue;
        for (size_t i = 0; i < list.count; ++i) {
            if (strcmp(rows[i].name, a->ifa_name)) continue;
            char *dest = v4 ? rows[i].ipv4 : rows[i].ipv6;
            size_t capacity = v4 ? sizeof(rows[i].ipv4) : sizeof(rows[i].ipv6);
            if (strlen(dest) + strlen(address) + 2 <= capacity) {
                if (*dest) strlcat(dest, ",", capacity);
                strlcat(dest, address, capacity);
            }
            break;
        }
    }
    freeifaddrs(head);
    *count = list.count;
    return rows;
}

static double percent(CFTypeRef stats, CFStringRef key) {
    CFTypeRef item = value(stats, key);
    double result = -1;
    if (item && CFGetTypeID(item) == CFNumberGetTypeID())
        CFNumberGetValue(item, kCFNumberDoubleType, &result);
    return result;
}

SIGpu *si_gpus(size_t *count) {
    List list = {0};
    const char *classes[] = {"AGXAccelerator", "IOAccelerator"};
    for (size_t i = 0; i < 2; i++) {
        io_iterator_t it = matching(classes[i]);
        io_object_t obj;
        while (it && (obj = IOIteratorNext(it))) {
            uint64_t identifier = 0;
            IORegistryEntryGetRegistryEntryID(obj, &identifier);
            bool duplicate = false;
            for (size_t j = 0; j < list.count; j++)
                if (((SIGpu *)list.items)[j].registryID == identifier) duplicate = true;
            CFTypeRef stats = duplicate ? NULL : property(obj, CFSTR("PerformanceStatistics"));
            if (stats) {
                SIGpu *gpu = append(&list, sizeof(*gpu));
                if (gpu) {
                    gpu->registryID = identifier;
                    io_name_t name = {0};
                    IORegistryEntryGetName(obj, name);
                    strlcpy(gpu->name, name, sizeof(gpu->name));
                    gpu->device = percent(stats, CFSTR("Device Utilization %"));
                    gpu->renderer = percent(stats, CFSTR("Renderer Utilization %"));
                    gpu->tiler = percent(stats, CFSTR("Tiler Utilization %"));
                    gpu->allocated = number(value(stats, CFSTR("Alloc system memory")));
                    gpu->inUse = number(value(stats, CFSTR("In use system memory")));
                }
                CFRelease(stats);
            }
            IOObjectRelease(obj);
        }
        if (it) IOObjectRelease(it);
    }
    *count = list.count;
    return list.items;
}

SIGpuClient *si_gpu_clients(size_t *count) {
    List list = {0};
    // クライアントは未登録のため、親アクセラレータの直下から列挙する。
    io_iterator_t accelerators = matching("AGXAccelerator");
    io_object_t accelerator, obj;
    while (accelerators && (accelerator = IOIteratorNext(accelerators))) {
        io_iterator_t it = 0;
        IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &it);
        while (it && (obj = IOIteratorNext(it))) {
            CFTypeRef apps = IOObjectConformsTo(obj, "AGXDeviceUserClient") ? property(obj, CFSTR("AppUsage")) : NULL;
            if (apps && CFGetTypeID(apps) == CFArrayGetTypeID() && CFArrayGetCount(apps)) {
                char creator[256] = {0};
                textProperty(obj, CFSTR("IOUserClientCreator"), creator, sizeof(creator));
                long pid = strncmp(creator, "pid ", 4) ? 0 : strtol(creator + 4, NULL, 10);
                if (pid > 0 && pid <= INT32_MAX) {
                    SIGpuClient *client = append(&list, sizeof(*client));
                    if (client) {
                        client->pid = (int32_t)pid;
                        // 統合メモリや GPU 実行時間を専用メモリとして計上しない。
                        CFTypeRef dedicated = property(obj, CFSTR("VRAM Used Bytes"));
                        if (dedicated) {
                            client->hasDedicatedBytes = CFGetTypeID(dedicated) == CFNumberGetTypeID();
                            client->dedicatedBytes = number(dedicated);
                            CFRelease(dedicated);
                        }
                        IORegistryEntryGetRegistryEntryID(obj, &client->clientID);
                        for (CFIndex i = 0; i < CFArrayGetCount(apps); ++i) {
                            CFTypeRef entry = CFArrayGetValueAtIndex(apps, i);
                            client->timeNs += number(value(entry, CFSTR("accumulatedGPUTime")));
                        }
                    }
                }
            }
            if (apps) CFRelease(apps);
            IOObjectRelease(obj);
        }
        if (it) IOObjectRelease(it);
        IOObjectRelease(accelerator);
    }
    if (accelerators) IOObjectRelease(accelerators);
    *count = list.count;
    return list.items;
}

static struct proc_fdinfo *descriptors(pid_t pid, size_t *count) {
    *count = 0;
    if (pid <= 0) return NULL;
    int n = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (n <= 0 || n > 64 * 1024 * 1024) return NULL;
    n += 32 * (int)sizeof(struct proc_fdinfo);
    struct proc_fdinfo *rows = malloc(n);
    if (!rows) return NULL;
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, rows, n);
    if (bytes > 0 && bytes <= n) *count = (size_t)bytes / sizeof(*rows);
    return rows;
}

SISocket *si_sockets(int32_t pid, size_t *count) {
    List list = {0};
    size_t n;
    struct proc_fdinfo *fds = descriptors(pid, &n);
    for (size_t i = 0; i < n; ++i) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo info = {0};
        int fd = fds[i].proc_fd;
        if (proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &info, sizeof(info)) != sizeof(info)) continue;
        const struct socket_info *so = &info.psi;
        bool tcp = so->soi_kind == SOCKINFO_TCP;
        if (!tcp && !(so->soi_kind == SOCKINFO_IN && so->soi_protocol == IPPROTO_UDP)) continue;
        if (so->soi_family != AF_INET && so->soi_family != AF_INET6) continue;
        const struct in_sockinfo *in = tcp ? &so->soi_proto.pri_tcp.tcpsi_ini : &so->soi_proto.pri_in;
        SISocket *row = append(&list, sizeof(*row));
        if (!row) break;
        row->pid = pid;
        row->fd = fd;
        row->tcp = tcp;
        row->state = tcp ? so->soi_proto.pri_tcp.tcpsi_state : -1;
        row->localPort = ntohs((uint16_t)in->insi_lport);
        row->remotePort = ntohs((uint16_t)in->insi_fport);
        if (so->soi_family == AF_INET || in->insi_vflag == INI_IPV4) {
            inet_ntop(AF_INET, &in->insi_laddr.ina_46.i46a_addr4, row->local, sizeof(row->local));
            inet_ntop(AF_INET, &in->insi_faddr.ina_46.i46a_addr4, row->remote, sizeof(row->remote));
        } else {
            inet_ntop(AF_INET6, &in->insi_laddr.ina_6, row->local, sizeof(row->local));
            inet_ntop(AF_INET6, &in->insi_faddr.ina_6, row->remote, sizeof(row->remote));
        }
    }
    free(fds);
    *count = list.count;
    return list.items;
}

SIFile *si_files(int32_t pid, size_t *count) {
    List list = {0};
    size_t n;
    struct proc_fdinfo *fds = descriptors(pid, &n);
    for (size_t i = 0; i < n; ++i) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        struct vnode_fdinfowithpath info = {0};
        int fd = fds[i].proc_fd;
        if (proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &info, sizeof(info)) != sizeof(info)) continue;
        SIFile *row = append(&list, sizeof(*row));
        if (!row) break;
        row->fd = fd;
        info.pvip.vip_path[sizeof(info.pvip.vip_path) - 1] = 0;
        strlcpy(row->path, info.pvip.vip_path, sizeof(row->path));
    }
    free(fds);
    *count = list.count;
    return list.items;
}

// XNU の pcblist_n の可変長レコードを検査し、ソケットの世代と通信量を組にする。
// 非公開の形式が一致しない場合やアクセス拒否時は、通信量を推測しない。
static bool trafficForProtocol(const char *key, int protocol, List *list) {
    size_t size = 0;
    if (sysctlbyname(key, NULL, &size, NULL, 0) || !size || size > 64 * 1024 * 1024) return false;
    size += 8192;
    uint8_t *data = malloc(size);
    if (!data) return false;
    if (sysctlbyname(key, data, &size, NULL, 0)) { free(data); return false; }
    int32_t pid = 0;
    uint64_t generation = 0;
    bool recognized = false;
    for (size_t offset = 0; offset + 8 <= size;) {
        const uint8_t *p = data + offset;
        uint32_t length, kind;
        memcpy(&length, p, 4);
        memcpy(&kind, p + 4, 4);
        if (length < 8 || length > size - offset) break;
        if (offset && kind == 1) {
            pid = 0;
            // xsocket_n の整列は 4 バイト。プロトコルとアドレス族も照合する。
            if (length >= 84) {
                int32_t proto, family;
                memcpy(&proto, p + 36, 4);
                memcpy(&family, p + 40, 4);
                if (proto == protocol && (family == AF_INET || family == AF_INET6)) {
                    recognized = true;
                    memcpy(&pid, p + 68, 4);
                    memcpy(&generation, p + 76, 8);
                }
            }
        } else if (kind == 8 && pid > 0 && generation && length >= 40 && (length-8) % 32 == 0) {
            SITraffic *row = append(list, sizeof(*row));
            if (!row) break;
            row->pid = pid;
            row->generation = generation;
            for (size_t i = 8; i + 32 <= length; i += 32) {
                uint64_t rx, tx;
                memcpy(&rx, p + i + 8, 8);
                memcpy(&tx, p + i + 24, 8);
                row->received += rx;
                row->sent += tx;
            }
            pid = 0;
        }
        offset += (length + 7u) & ~7u;
    }
    free(data);
    return recognized;
}
SITraffic *si_traffic(bool *available, size_t *count) {
    List list = {0};
    bool tcp = trafficForProtocol("net.inet.tcp.pcblist_n", IPPROTO_TCP, &list);
    bool udp = trafficForProtocol("net.inet.udp.pcblist_n", IPPROTO_UDP, &list);
    if (available) *available = tcp || udp;
    *count = list.count;
    return list.items;
}

SIDevice *si_devices(size_t *count) {
    List list = {0};
    const char *classes[] = {"IOPCIDevice", "IOUSBHostDevice", "IOBlockStorageDevice",
                             "IONetworkInterface", "IODisplay", "IOFramebuffer"};
    const char *categories[] = {"PCI", "USB", "Storage", "Network", "Display", "Display"};
    for (size_t i = 0; i < sizeof(classes) / sizeof(*classes); ++i) {
        io_iterator_t it = matching(classes[i]);
        io_object_t obj;
        while (it && (obj = IOIteratorNext(it))) {
            SIDevice *row = append(&list, sizeof(*row));
            if (row) {
                io_name_t name = {0}, driver = {0};
                io_string_t path = {0};
                IORegistryEntryGetRegistryEntryID(obj, &row->registryID);
                IORegistryEntryGetName(obj, name);
                IOObjectGetClass(obj, driver);
                IORegistryEntryGetPath(obj, kIOServicePlane, path);
                strlcpy(row->category, categories[i], sizeof(row->category));
                strlcpy(row->name, name, sizeof(row->name));
                strlcpy(row->driver, driver, sizeof(row->driver));
                strlcpy(row->path, path, sizeof(row->path));
            }
            IOObjectRelease(obj);
        }
        if (it) IOObjectRelease(it);
    }
    *count = list.count;
    return list.items;
}
