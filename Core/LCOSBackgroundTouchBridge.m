#import "LCOSBackgroundTouchBridge.h"
#import "LCOSDataStore.h"
#import "LCOSLogManager.h"
#import <QuartzCore/QuartzCore.h>
#import <fcntl.h>
#import <math.h>
#include <stddef.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

// 布局：64B 头 + 64 槽 × 64B 记录 = 4160B，文件固定 8192B。
// 每个应用哈希独占一个槽，只覆盖写“最新一条”记录：位置本身是绝对坐标，宿主每帧取最终点即可；
// 起手/结束可能落在同一帧，宿主对“没有活动触摸的 ended 记录”按点击兜底。
static const uint32_t kLCOSBgBridgeMagic = 0x4C434254u; // 'LCBT'
static const uint32_t kLCOSBgBridgeVersion = 1u;
static const uint32_t kLCOSBgBridgeCapacity = 64u;
static const uint32_t kLCOSBgBridgeRecordStride = 64u;
static const uint32_t kLCOSBgBridgeHeaderSize = 64u;
static const off_t kLCOSBgBridgeFileSize = 8192;

typedef struct LCOSBgTouchHeader {
    uint32_t magic;
    uint32_t version;
    uint32_t session;
    uint32_t capacity;
    uint32_t recordStride;
    uint32_t reserved[11];
} LCOSBgTouchHeader;

typedef struct LCOSBgTouchRecord {
    uint32_t magic;
    uint32_t version;
    uint32_t session;
    uint32_t seqHead;
    uint32_t phase;
    uint32_t hash;
    float u;
    float v;
    double time;
    float windowWidth;
    float windowHeight;
    uint32_t seqTail;
    uint32_t reserved;
} LCOSBgTouchRecord;

static NSString *LCOSBgBridgePath(void) {
    return LCOSSharedStateFile(@"touchbridge.bin");
}

#pragma mark - 宿主

static int LCOSBgHostFD = -1;
static uint32_t LCOSBgHostSession = 0;
static BOOL LCOSBgHostActive = NO;
// 槽位按 hash%64 分配，极小概率两个应用同槽；按哈希记已见 seq，避免同槽互相吃掉对方记录。
typedef struct LCOSBgSeenEntry {
    uint32_t hash;
    uint32_t seq;
} LCOSBgSeenEntry;
static LCOSBgSeenEntry LCOSBgHostSeen[32];
static NSUInteger LCOSBgHostSeenCount = 0;

static uint32_t LCOSBgHostSeenSeqForHash(uint32_t hash) {
    for (NSUInteger i = 0; i < LCOSBgHostSeenCount; i++) {
        if (LCOSBgHostSeen[i].hash == hash) return LCOSBgHostSeen[i].seq;
    }
    return 0;
}

static void LCOSBgHostRememberSeq(uint32_t hash, uint32_t seq) {
    for (NSUInteger i = 0; i < LCOSBgHostSeenCount; i++) {
        if (LCOSBgHostSeen[i].hash == hash) {
            LCOSBgHostSeen[i].seq = seq;
            return;
        }
    }
    if (LCOSBgHostSeenCount >= 32) LCOSBgHostSeenCount = 0;
    LCOSBgHostSeen[LCOSBgHostSeenCount].hash = hash;
    LCOSBgHostSeen[LCOSBgHostSeenCount].seq = seq;
    LCOSBgHostSeenCount += 1;
}

void LCOSBackgroundTouchBridgeHostBegin(void) {
    NSString *path = LCOSBgBridgePath();
    if (!path.length) return;
    int fd = open(path.fileSystemRepresentation, O_RDWR | O_CREAT, 0644);
    if (fd < 0) return;
    struct stat info;
    if (fstat(fd, &info) != 0 || info.st_size < kLCOSBgBridgeFileSize) {
        if (ftruncate(fd, kLCOSBgBridgeFileSize) != 0) {
            close(fd);
            return;
        }
    }
    LCOSBgTouchHeader header;
    memset(&header, 0, sizeof(header));
    ssize_t got = pread(fd, &header, sizeof(header), 0);
    uint32_t nextSession = 1;
    if (got == (ssize_t)sizeof(header) && header.magic == kLCOSBgBridgeMagic &&
        header.version == kLCOSBgBridgeVersion && header.capacity == kLCOSBgBridgeCapacity &&
        header.recordStride == kLCOSBgBridgeRecordStride) {
        nextSession = header.session + 1;
        if (nextSession == 0) nextSession = 1;
    }
    size_t ringSize = (size_t)kLCOSBgBridgeCapacity * kLCOSBgBridgeRecordStride;
    uint8_t *zeros = calloc(1, ringSize);
    if (!zeros) {
        close(fd);
        return;
    }
    ssize_t zeroed = pwrite(fd, zeros, ringSize, (off_t)kLCOSBgBridgeHeaderSize);
    free(zeros);
    if (zeroed != (ssize_t)ringSize) {
        close(fd);
        return;
    }
    memset(&header, 0, sizeof(header));
    header.magic = kLCOSBgBridgeMagic;
    header.version = kLCOSBgBridgeVersion;
    header.session = nextSession;
    header.capacity = kLCOSBgBridgeCapacity;
    header.recordStride = kLCOSBgBridgeRecordStride;
    if (pwrite(fd, &header, sizeof(header), 0) != (ssize_t)sizeof(header)) {
        close(fd);
        return;
    }
    if (LCOSBgHostFD >= 0) close(LCOSBgHostFD);
    LCOSBgHostFD = fd;
    LCOSBgHostSession = nextSession;
    memset(LCOSBgHostSeen, 0, sizeof(LCOSBgHostSeen));
    LCOSBgHostSeenCount = 0;
    LCOSBgHostActive = YES;
}

void LCOSBackgroundTouchBridgeHostEnd(void) {
    // 不把 session 写 0：下一次 HostBegin 直接 session+1，旧会话尾巴记录因 session 不匹配被丢弃。
    if (LCOSBgHostFD >= 0) {
        close(LCOSBgHostFD);
        LCOSBgHostFD = -1;
    }
    LCOSBgHostActive = NO;
    LCOSBgHostSession = 0;
}

void LCOSBackgroundTouchBridgeHostDrain(void (^handler)(LCOSBackgroundTouchPhase, uint32_t, CGFloat, CGFloat, CFTimeInterval, CGSize)) {
    if (!LCOSBgHostActive || LCOSBgHostFD < 0 || !handler) return;
    uint8_t buffer[4096];
    const size_t ringSize = sizeof(buffer);
    memset(buffer, 0, ringSize);
    ssize_t got = pread(LCOSBgHostFD, buffer, ringSize, (off_t)kLCOSBgBridgeHeaderSize);
    if (got < (ssize_t)sizeof(LCOSBgTouchRecord)) return;
    LCOSBgTouchRecord found[64];
    NSUInteger foundCount = 0;
    static NSUInteger LCOSBgBadRecordLogs = 0;
    for (uint32_t slot = 0; slot < kLCOSBgBridgeCapacity; slot++) {
        LCOSBgTouchRecord record;
        memcpy(&record, buffer + (size_t)slot * kLCOSBgBridgeRecordStride, sizeof(record));
        if (record.magic != kLCOSBgBridgeMagic || record.version != kLCOSBgBridgeVersion ||
            record.session != LCOSBgHostSession) {
            continue;
        }
        if (record.seqHead == 0 || record.seqHead != record.seqTail) continue;
        if (record.hash == 0) continue;
        if (record.seqHead <= LCOSBgHostSeenSeqForHash(record.hash)) continue;
        BOOL phaseOK = record.phase <= (uint32_t)LCOSBackgroundTouchPhaseCancelled;
        BOOL valuesOK = isfinite(record.u) && isfinite(record.v) &&
            record.u >= -0.0001f && record.u <= 1.0001f &&
            record.v >= -0.0001f && record.v <= 1.0001f;
        LCOSBgHostRememberSeq(record.hash, record.seqHead);
        if (!phaseOK || !valuesOK) {
            if (LCOSBgBadRecordLogs < 12) {
                LCOSBgBadRecordLogs += 1;
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"BG bridge bad record slot=%u phase=%u u=%.3f v=%.3f t=%.3f",
                    slot, record.phase, record.u, record.v, CACurrentMediaTime()]];
            }
            continue;
        }
        found[foundCount++] = record;
    }
    if (foundCount == 0) return;
    // 一次只应有一根手指；多槽同帧有新记录时按客进程采样时刻排序，保持先后。
    for (NSUInteger i = 1; i < foundCount; i++) {
        LCOSBgTouchRecord item = found[i];
        NSUInteger j = i;
        while (j > 0 && (found[j - 1].time > item.time ||
                         (found[j - 1].time == item.time && found[j - 1].seqHead > item.seqHead))) {
            found[j] = found[j - 1];
            j -= 1;
        }
        found[j] = item;
    }
    for (NSUInteger i = 0; i < foundCount; i++) {
        LCOSBgTouchRecord record = found[i];
        handler((LCOSBackgroundTouchPhase)record.phase, record.hash,
                (CGFloat)record.u, (CGFloat)record.v, (CFTimeInterval)record.time,
                CGSizeMake((CGFloat)record.windowWidth, (CGFloat)record.windowHeight));
    }
}

#pragma mark - 客进程

static int LCOSBgGuestFD = -1;
static uint32_t LCOSBgGuestSession = 0;
static uint32_t LCOSBgGuestSeq = 0;

void LCOSBackgroundTouchBridgeGuestWrite(LCOSBackgroundTouchPhase phase, uint32_t hash,
                                         CGFloat u, CGFloat v, CFTimeInterval time,
                                         CGSize windowSize) {
    if (LCOSBgHostActive) return; // 宿主进程自己的盾不走桥，宿主触摸走 UIPan
    if (hash == 0 || !isfinite(u) || !isfinite(v)) return;
    NSString *path = LCOSBgBridgePath();
    if (!path.length) return;
    if (LCOSBgGuestFD < 0) {
        LCOSBgGuestFD = open(path.fileSystemRepresentation, O_RDWR);
    }
    if (LCOSBgGuestFD < 0) return;
    LCOSBgTouchHeader header;
    memset(&header, 0, sizeof(header));
    ssize_t got = pread(LCOSBgGuestFD, &header, sizeof(header), 0);
    if (got != (ssize_t)sizeof(header) || header.magic != kLCOSBgBridgeMagic ||
        header.version != kLCOSBgBridgeVersion || header.capacity != kLCOSBgBridgeCapacity ||
        header.recordStride != kLCOSBgBridgeRecordStride || header.session == 0) {
        return;
    }
    if (LCOSBgGuestSession != header.session) {
        BOOL hadSession = (LCOSBgGuestSession != 0);
        LCOSBgGuestSession = header.session;
        LCOSBgGuestSeq = 0;
        // 旧会话的尾巴（Moved/Ended/Cancelled）在新会话里直接丢弃，不能当新触摸落成幽灵点击。
        if (hadSession && phase != LCOSBackgroundTouchPhaseBegan) return;
    }
    CGFloat clampedU = MAX(0.0, MIN(1.0, u));
    CGFloat clampedV = MAX(0.0, MIN(1.0, v));
    CFTimeInterval stamp = time > 0 ? time : CACurrentMediaTime();
    uint32_t seq = ++LCOSBgGuestSeq;
    LCOSBgTouchRecord record;
    memset(&record, 0, sizeof(record));
    record.magic = kLCOSBgBridgeMagic;
    record.version = kLCOSBgBridgeVersion;
    record.session = header.session;
    record.seqHead = seq;
    record.phase = (uint32_t)phase;
    record.hash = hash;
    record.u = (float)clampedU;
    record.v = (float)clampedV;
    record.time = stamp;
    record.windowWidth = (float)windowSize.width;
    record.windowHeight = (float)windowSize.height;
    record.seqTail = seq;
    uint32_t slot = hash % kLCOSBgBridgeCapacity;
    off_t offset = (off_t)(kLCOSBgBridgeHeaderSize + slot * kLCOSBgBridgeRecordStride);
    (void)pwrite(LCOSBgGuestFD, &record, sizeof(record), offset);
}
