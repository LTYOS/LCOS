#import "LCOSBackgroundTouchBridge.h"
#import "LCOSDataStore.h"
#import "LCOSLogManager.h"
#import <QuartzCore/QuartzCore.h>
#import <fcntl.h>
#import <math.h>
#include <stdarg.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

// 布局（v1.0.214）：
//   0            : 64B 全局头（magic/version/session/slotCount/ringSize/recordStride）
//   64           : 64 个槽头 × 64B（magic/version/session/hash/latestSeq）＝4096B
//   4160         : 64 个槽 × 16 条 × 64B 环形记录＝65536B
// 槽按应用哈希线性探测分配（一应用一槽，避免 hash%64 碰撞）；同一次触摸的事件按 seq 写进环，
// 宿主按 seq 升序全部消费，不再每应用只留最新一条。
static const uint32_t kLCOSBgBridgeMagic = 0x4C434254u; // 'LCBT'
static const uint32_t kLCOSBgBridgeVersion = 2u;
static const uint32_t kLCOSBgBridgeSlotCount = 64u;
static const uint32_t kLCOSBgBridgeRingSize = 16u;
static const uint32_t kLCOSBgBridgeRecordStride = 64u;
static const uint32_t kLCOSBgBridgeHeaderSize = 64u;
static const uint32_t kLCOSBgBridgeSlotHeaderSize = 64u;
static const size_t kLCOSBgBridgeSlotHeadersOffset = kLCOSBgBridgeHeaderSize;
static const size_t kLCOSBgBridgeRingsOffset = kLCOSBgBridgeHeaderSize + kLCOSBgBridgeSlotCount * kLCOSBgBridgeSlotHeaderSize;
static const off_t kLCOSBgBridgeFileSize = (off_t)(kLCOSBgBridgeHeaderSize +
    kLCOSBgBridgeSlotCount * (kLCOSBgBridgeSlotHeaderSize + kLCOSBgBridgeRingSize * kLCOSBgBridgeRecordStride));

typedef struct LCOSBgTouchHeader {
    uint32_t magic;
    uint32_t version;
    uint32_t session;
    uint32_t slotCount;
    uint32_t ringSize;
    uint32_t recordStride;
    uint32_t reserved[10];
} LCOSBgTouchHeader; // 64B

typedef struct LCOSBgSlotHeader {
    uint32_t magic;
    uint32_t version;
    uint32_t session;
    uint32_t hash;
    uint32_t latestSeq;
    uint32_t reserved[11];
} LCOSBgSlotHeader; // 64B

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
} LCOSBgTouchRecord; // 56B（按 64B 槽存放）

static NSString *LCOSBgBridgePath(void) {
    return LCOSSharedStateFile(@"touchbridge.bin");
}

#pragma mark - 宿主

static int LCOSBgHostFD = -1;
static uint32_t LCOSBgHostSession = 0;
static BOOL LCOSBgHostActive = NO;
static uint32_t LCOSBgHostSeenSeq[64];
static uint32_t LCOSBgHostSeenHash[64];

void LCOSBackgroundTouchBridgeHostBegin(void) {
    NSString *path = LCOSBgBridgePath();
    if (!path.length) return;
    int fd = open(path.fileSystemRepresentation, O_RDWR | O_CREAT, 0644);
    if (fd < 0) return;
    LCOSBgTouchHeader oldHeader;
    memset(&oldHeader, 0, sizeof(oldHeader));
    ssize_t got = pread(fd, &oldHeader, sizeof(oldHeader), 0);
    uint32_t nextSession = 1;
    if (got == (ssize_t)sizeof(oldHeader) && oldHeader.magic == kLCOSBgBridgeMagic &&
        oldHeader.version == kLCOSBgBridgeVersion && oldHeader.slotCount == kLCOSBgBridgeSlotCount &&
        oldHeader.ringSize == kLCOSBgBridgeRingSize && oldHeader.recordStride == kLCOSBgBridgeRecordStride) {
        nextSession = oldHeader.session + 1;
        if (nextSession == 0) nextSession = 1;
    }
    // 清空整份文件（截断再拉回固定大小，读零）后写新会话头；旧会话记录与槽全部失效。
    if (ftruncate(fd, 0) != 0 || ftruncate(fd, kLCOSBgBridgeFileSize) != 0) {
        close(fd);
        return;
    }
    LCOSBgTouchHeader header;
    memset(&header, 0, sizeof(header));
    header.magic = kLCOSBgBridgeMagic;
    header.version = kLCOSBgBridgeVersion;
    header.session = nextSession;
    header.slotCount = kLCOSBgBridgeSlotCount;
    header.ringSize = kLCOSBgBridgeRingSize;
    header.recordStride = kLCOSBgBridgeRecordStride;
    if (pwrite(fd, &header, sizeof(header), 0) != (ssize_t)sizeof(header)) {
        close(fd);
        return;
    }
    if (LCOSBgHostFD >= 0) close(LCOSBgHostFD);
    LCOSBgHostFD = fd;
    LCOSBgHostSession = nextSession;
    LCOSBgHostActive = YES;
    memset(LCOSBgHostSeenSeq, 0, sizeof(LCOSBgHostSeenSeq));
    memset(LCOSBgHostSeenHash, 0, sizeof(LCOSBgHostSeenHash));
}

void LCOSBackgroundTouchBridgeHostEnd(void) {
    if (LCOSBgHostFD >= 0) {
        close(LCOSBgHostFD);
        LCOSBgHostFD = -1;
    }
    LCOSBgHostActive = NO;
    LCOSBgHostSession = 0;
}

static void LCOSBgLogBridgeProblem(NSString *format, ...) {
    static NSUInteger logs = 0;
    if (logs >= 16) return;
    logs += 1;
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    [[LCOSLogManager sharedManager] forceLog:text];
}

void LCOSBackgroundTouchBridgeHostDrain(void (^handler)(LCOSBackgroundTouchPhase, uint32_t, CGFloat, CGFloat, CFTimeInterval, CGSize)) {
    if (!LCOSBgHostActive || LCOSBgHostFD < 0 || !handler) return;
    LCOSBgSlotHeader slotHeaders[64];
    memset(slotHeaders, 0, sizeof(slotHeaders));
    ssize_t slotGot = pread(LCOSBgHostFD, slotHeaders, sizeof(slotHeaders), (off_t)kLCOSBgBridgeSlotHeadersOffset);
    if (slotGot < (ssize_t)sizeof(LCOSBgSlotHeader)) return;
    // 单根手指同一时刻只会有一个应用在写；按时间排序后逐条交给宿主页，最多收 256 条/帧。
    LCOSBgTouchRecord found[256];
    NSUInteger foundCount = 0;
    for (uint32_t slot = 0; slot < kLCOSBgBridgeSlotCount; slot++) {
        LCOSBgSlotHeader slotHeader = slotHeaders[slot];
        if (slotHeader.magic != kLCOSBgBridgeMagic || slotHeader.version != kLCOSBgBridgeVersion ||
            slotHeader.session != LCOSBgHostSession || slotHeader.hash == 0) {
            continue;
        }
        if (slotHeader.latestSeq == 0) continue;
        if (LCOSBgHostSeenHash[slot] != slotHeader.hash) {
            // 同槽换了应用（线性探测回收/新会话）：从该应用第一条开始读。
            LCOSBgHostSeenHash[slot] = slotHeader.hash;
            LCOSBgHostSeenSeq[slot] = 0;
        }
        uint32_t seen = LCOSBgHostSeenSeq[slot];
        uint32_t latest = slotHeader.latestSeq;
        if (latest <= seen) continue;
        if (latest - seen > kLCOSBgBridgeRingSize) {
            LCOSBgLogBridgeProblem(@"BG bridge gap slot=%u hash=%u seen=%u latest=%u t=%.3f",
                                   slot, slotHeader.hash, seen, latest, CACurrentMediaTime());
            seen = latest - kLCOSBgBridgeRingSize;
        }
        uint8_t ringBuffer[(size_t)16u * (size_t)64u];
        memset(ringBuffer, 0, sizeof(ringBuffer));
        off_t ringOffset = (off_t)(kLCOSBgBridgeRingsOffset +
            (size_t)slot * kLCOSBgBridgeRingSize * kLCOSBgBridgeRecordStride);
        ssize_t ringGot = pread(LCOSBgHostFD, ringBuffer, sizeof(ringBuffer), ringOffset);
        if (ringGot < (ssize_t)sizeof(LCOSBgTouchRecord)) continue;
        for (uint32_t seq = seen + 1; seq <= latest; seq++) {
            uint32_t ringIndex = seq % kLCOSBgBridgeRingSize;
            LCOSBgTouchRecord record;
            memcpy(&record, ringBuffer + (size_t)ringIndex * kLCOSBgBridgeRecordStride, sizeof(record));
            BOOL valid = record.magic == kLCOSBgBridgeMagic && record.version == kLCOSBgBridgeVersion &&
                record.session == LCOSBgHostSession && record.hash == slotHeader.hash &&
                record.seqHead == seq && record.seqTail == seq &&
                record.phase <= (uint32_t)LCOSBackgroundTouchPhaseCancelled &&
                isfinite(record.u) && isfinite(record.v) &&
                record.u >= -0.0001f && record.u <= 1.0001f &&
                record.v >= -0.0001f && record.v <= 1.0001f &&
                isfinite(record.time);
            if (!valid) {
                LCOSBgLogBridgeProblem(@"BG bridge bad record slot=%u seq=%u phase=%u u=%.3f v=%.3f t=%.3f",
                                       slot, seq, record.phase, record.u, record.v, CACurrentMediaTime());
                continue;
            }
            if (foundCount < 256) found[foundCount++] = record;
        }
        LCOSBgHostSeenSeq[slot] = latest;
    }
    if (foundCount == 0) return;
    // 同一槽内 seq 已按时间递增；跨槽（极少数多指/异常）按客进程采样时刻排序。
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
static int LCOSBgGuestSlot = -1;
static uint32_t LCOSBgGuestSlotHash = 0;
static uint32_t LCOSBgGuestSlotSession = 0;

// 给本应用的 hash 找一个专属槽：优先已有 (session,hash)，其次第一个空/旧会话槽（线性探测）；失败 -1。
static int LCOSBgGuestClaimSlot(int fd, uint32_t session, uint32_t hash, BOOL *outExisting, uint32_t *outExistingSeq) {
    LCOSBgSlotHeader slots[64];
    memset(slots, 0, sizeof(slots));
    if (pread(fd, slots, sizeof(slots), (off_t)kLCOSBgBridgeSlotHeadersOffset) < (ssize_t)sizeof(LCOSBgSlotHeader)) {
        return -1;
    }
    NSInteger freeIndex = -1;
    for (uint32_t i = 0; i < kLCOSBgBridgeSlotCount; i++) {
        LCOSBgSlotHeader header = slots[i];
        if (header.magic == kLCOSBgBridgeMagic && header.version == kLCOSBgBridgeVersion &&
            header.session == session && header.hash == hash) {
            if (outExisting) *outExisting = YES;
            if (outExistingSeq) *outExistingSeq = header.latestSeq;
            return (int)i;
        }
        if (freeIndex < 0 && (header.magic != kLCOSBgBridgeMagic ||
                              header.version != kLCOSBgBridgeVersion ||
                              header.session != session || header.hash == 0)) {
            freeIndex = (NSInteger)i;
        }
    }
    if (freeIndex < 0) return -1;
    LCOSBgSlotHeader claimed;
    memset(&claimed, 0, sizeof(claimed));
    claimed.magic = kLCOSBgBridgeMagic;
    claimed.version = kLCOSBgBridgeVersion;
    claimed.session = session;
    claimed.hash = hash;
    claimed.latestSeq = 0;
    off_t offset = (off_t)(kLCOSBgBridgeSlotHeadersOffset +
        (size_t)freeIndex * kLCOSBgBridgeSlotHeaderSize);
    if (pwrite(fd, &claimed, sizeof(claimed), offset) != (ssize_t)sizeof(claimed)) return -1;
    if (outExisting) *outExisting = NO;
    if (outExistingSeq) *outExistingSeq = 0;
    return (int)freeIndex;
}

void LCOSBackgroundTouchBridgeGuestWrite(LCOSBackgroundTouchPhase phase, uint32_t hash,
                                         CGFloat u, CGFloat v, CFTimeInterval time,
                                         CGSize windowSize) {
    if (LCOSBgHostActive) return; // 宿主进程自己的盾不走桥，宿主触摸走裸 touches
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
        header.version != kLCOSBgBridgeVersion || header.slotCount != kLCOSBgBridgeSlotCount ||
        header.ringSize != kLCOSBgBridgeRingSize || header.recordStride != kLCOSBgBridgeRecordStride ||
        header.session == 0) {
        return;
    }
    if (LCOSBgGuestSession != header.session) {
        BOOL hadSession = (LCOSBgGuestSession != 0);
        LCOSBgGuestSession = header.session;
        LCOSBgGuestSeq = 0;
        LCOSBgGuestSlot = -1;
        LCOSBgGuestSlotHash = 0;
        LCOSBgGuestSlotSession = 0;
        // 旧会话的尾巴（Moved/Ended/Cancelled）在新会话里直接丢弃，不能当新触摸落成幽灵点击。
        if (hadSession && phase != LCOSBackgroundTouchPhaseBegan) return;
    }
    if (LCOSBgGuestSlot < 0 || LCOSBgGuestSlotHash != hash || LCOSBgGuestSlotSession != header.session) {
        BOOL existing = NO;
        uint32_t existingSeq = 0;
        int slot = LCOSBgGuestClaimSlot(LCOSBgGuestFD, header.session, hash, &existing, &existingSeq);
        if (slot < 0) return;
        LCOSBgGuestSlot = slot;
        LCOSBgGuestSlotHash = hash;
        LCOSBgGuestSlotSession = header.session;
        if (existing) {
            LCOSBgGuestSeq = existingSeq;
        } else {
            LCOSBgGuestSeq = 0;
        }
    }
    CGFloat clampedU = MAX(0.0, MIN(1.0, u));
    CGFloat clampedV = MAX(0.0, MIN(1.0, v));
    CFTimeInterval stamp = time > 0 ? time : CACurrentMediaTime();
    uint32_t seq = ++LCOSBgGuestSeq;
    uint32_t ringIndex = seq % kLCOSBgBridgeRingSize;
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
    off_t ringOffset = (off_t)(kLCOSBgBridgeRingsOffset +
        (size_t)LCOSBgGuestSlot * kLCOSBgBridgeRingSize * kLCOSBgBridgeRecordStride +
        (size_t)ringIndex * kLCOSBgBridgeRecordStride);
    if (pwrite(LCOSBgGuestFD, &record, sizeof(record), ringOffset) != (ssize_t)sizeof(record)) return;
    LCOSBgSlotHeader slotHeader;
    memset(&slotHeader, 0, sizeof(slotHeader));
    slotHeader.magic = kLCOSBgBridgeMagic;
    slotHeader.version = kLCOSBgBridgeVersion;
    slotHeader.session = header.session;
    slotHeader.hash = hash;
    slotHeader.latestSeq = seq;
    off_t slotOffset = (off_t)(kLCOSBgBridgeSlotHeadersOffset +
        (size_t)LCOSBgGuestSlot * kLCOSBgBridgeSlotHeaderSize);
    (void)pwrite(LCOSBgGuestFD, &slotHeader, sizeof(slotHeader), slotOffset);
}
