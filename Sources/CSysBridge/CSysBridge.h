#ifndef CSysBridge_h
#define CSysBridge_h
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

// 配列の所有権は呼び出し側に移る。要素数がゼロでも必ず si_free で一度だけ解放する。
void si_free(void *buffer);

typedef struct {
    int32_t pid, parentPID, niceValue, threads;
    uint32_t uid;
    uint64_t startMicros, cpuNs, resident, virtualSize, footprint, readBytes, writtenBytes;
    bool hasUsage;
    char name[64], username[128], path[4096];
} SIProcess;
bool si_process(int32_t pid, SIProcess *out);
SIProcess *si_processes(size_t *count);
typedef struct { uint64_t id; int32_t state, priority; char name[128]; } SIThread;
SIThread *si_threads(int32_t pid, size_t *count);

typedef struct { uint32_t user, system, idle, nice; } SITicks;
typedef struct {
    uint32_t performanceCores, efficiencyCores;
    char brand[256], bootID[64];
} SIHardware;
SIHardware si_hardware(void);
SITicks *si_cpu_ticks(size_t *count);

typedef struct {
    uint64_t total, freeBytes, active, inactive, wired, compressed, speculative, purgeable;
    uint64_t swapTotal, swapUsed, pageIns, pageOuts;
} SIMemory;
SIMemory si_memory(void);

typedef struct {
    char bsd[64], model[128], serial[128];
    uint64_t registryID, size, readBytes, writtenBytes, smartBytes;
    uint64_t operations, busyNs;
    bool hasOperations, hasTime, systemDisk;
    int32_t temperatureC;
    bool solidState, nvme, hasSmart, hasTemperature;
} SIDisk;
// 通常の速度計測時は SMART を読まない。
SIDisk *si_disks(bool readSmart, size_t *count);
bool si_smart_bytes(const char *bsd, uint64_t *bytes);

typedef struct {
    char name[64], mac[64], ipv4[256], ipv6[1024];
    uint64_t received, sent, packetsIn, packetsOut, bitsPerSecond;
    uint32_t index;
    bool up, running, wideCounters;
} SIInterface;
SIInterface *si_interfaces(size_t *count);

typedef struct {
    char name[128];
    uint64_t registryID, allocated, inUse;
    double device, renderer, tiler;
} SIGpu;
typedef struct { int32_t pid; uint64_t clientID, timeNs, dedicatedBytes; bool hasDedicatedBytes; } SIGpuClient;
SIGpu *si_gpus(size_t *count);
SIGpuClient *si_gpu_clients(size_t *count);

typedef struct {
    int32_t pid, fd, state;
    char local[64], remote[64];
    uint16_t localPort, remotePort;
    bool tcp;
} SISocket;
typedef struct { int32_t fd; char path[1024]; } SIFile;
typedef struct { int32_t pid; uint64_t generation, received, sent; } SITraffic;
SISocket *si_sockets(int32_t pid, size_t *count);
SIFile *si_files(int32_t pid, size_t *count);
SITraffic *si_traffic(bool *available, size_t *count);

typedef struct {
    uint64_t registryID;
    char category[32], name[256], driver[128], path[512];
} SIDevice;
SIDevice *si_devices(size_t *count);
#endif
