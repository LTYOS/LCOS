//
//  LCOSLogManager.m
//  LCOS.dylib
//  Ultra-minimal logging - paths resolved lazily on first write
//

#import "LCOSLogManager.h"
#import "LCOSDataStore.h"
#import <sys/file.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>

static const NSUInteger kLogLimit = 262144; // 256KB

@interface LCOSLogManager ()
@property (nonatomic, strong) NSString *runtimeLogPath;
@property (nonatomic, strong) NSString *runtimeOldPath;
@property (nonatomic, assign) BOOL pathsResolved;
@property (nonatomic, copy) NSString *lastFailure;
@end

@implementation LCOSLogManager

static LCOSLogManager *_sharedInstance = nil;

+ (instancetype)sharedManager {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        _sharedInstance = [[LCOSLogManager alloc] init];
    });
    return _sharedInstance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        // DO NOTHING in init - paths resolved lazily
        _pathsResolved = NO;
    }
    return self;
}

- (void)resolvePathsIfNeeded {
    if (_pathsResolved) return;
    
    @synchronized(self) {
        if (_pathsResolved) return;
        
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *rootPath = LCOSSharedStateRootDirectory();
        
        _runtimeLogPath = [rootPath stringByAppendingPathComponent:@"logs/runtime.json"];
        _runtimeOldPath = [_runtimeLogPath.stringByDeletingPathExtension stringByAppendingString:@".old.json"];
        
        // Create directory synchronously but with error handling
        NSError *error = nil;
        BOOL created = rootPath.length && [fm createDirectoryAtPath:[_runtimeLogPath stringByDeletingLastPathComponent]
              withIntermediateDirectories:YES
                               attributes:nil
                                 error:&error];
        if (!created) self.lastFailure = [NSString stringWithFormat:@"日志目录创建失败：%@", error.localizedDescription ?: LCOSDataRootErrorDescription() ?: @"路径不可用"];
        _pathsResolved = YES;
    }
}

- (void)recordFailure:(NSString *)format, ... {
    va_list arguments;
    va_start(arguments, format);
    self.lastFailure = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
}

- (NSString *)diagnosticDescription {
    @synchronized(self) {
        [self resolvePathsIfNeeded];
        NSMutableString *text = [NSMutableString stringWithFormat:@"用户数据目录：%@\n共享状态目录：%@\n日志文件：%@", LCOSDataRootDirectory() ?: @"不可用", LCOSSharedStateRootDirectory() ?: @"不可用", self.runtimeLogPath ?: @"不可用"];
        NSString *rootError = LCOSDataRootErrorDescription();
        if (rootError.length || self.lastFailure.length) {
            [text appendFormat:@"\n诊断：%@", self.lastFailure.length ? self.lastFailure : rootError];
        } else if (![NSFileManager.defaultManager fileExistsAtPath:self.runtimeLogPath]) {
            [text appendString:@"\n诊断：日志尚未生成。"];
        }
        return text;
    }
}

- (NSURL *)moveLogsToVisibleDirectory:(NSError **)error {
    @synchronized(self) {
        [self resolvePathsIfNeeded];
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *lockPath = [self.runtimeLogPath stringByAppendingString:@".lock"];
        int descriptor = open(lockPath.fileSystemRepresentation, O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
        if (descriptor < 0) {
            if (error) *error = [NSError errorWithDomain:@"LCOSLogManager" code:20 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"日志锁文件创建失败：%s", strerror(errno)]}];
            return nil;
        }
        if (flock(descriptor, LOCK_EX) != 0) {
            close(descriptor);
            if (error) *error = [NSError errorWithDomain:@"LCOSLogManager" code:21 userInfo:@{NSLocalizedDescriptionKey: @"日志文件加锁失败，请稍后重试。"}];
            return nil;
        }
        NSURL *result = nil;
        NSError *moveError = nil;
        @try {
            NSString *destinationDirectory = LCOSDataFile(@"logs/.keep").stringByDeletingLastPathComponent;
            if (!destinationDirectory.length) {
                moveError = [NSError errorWithDomain:@"LCOSLogManager" code:22 userInfo:@{NSLocalizedDescriptionKey: LCOSDataRootErrorDescription() ?: @"无法创建 Documents/LCOS/logs"}];
            } else {
                NSMutableArray<NSURL *> *moved = [NSMutableArray array];
                NSMutableArray<NSDictionary *> *completed = [NSMutableArray array];
                NSString *stamp = [NSString stringWithFormat:@"%.0f", NSDate.date.timeIntervalSince1970];
                for (NSString *name in @[@"runtime.json", @"runtime.old.json"]) {
                    NSString *source = [self.runtimeLogPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:name];
                    if (![fm fileExistsAtPath:source]) continue;
                    NSString *target = [destinationDirectory stringByAppendingPathComponent:name];
                    if ([fm fileExistsAtPath:target]) {
                        NSString *uniqueName = [NSString stringWithFormat:@"%@-%@", stamp, name];
                        target = [destinationDirectory stringByAppendingPathComponent:uniqueName];
                    }
                    NSError *itemError = nil;
                    if (![fm moveItemAtPath:source toPath:target error:&itemError]) {
                        moveError = itemError;
                        for (NSDictionary *entry in completed.reverseObjectEnumerator) {
                            [fm moveItemAtPath:entry[@"target"] toPath:entry[@"source"] error:nil];
                        }
                        break;
                    }
                    [completed addObject:@{@"source": source, @"target": target}];
                    if (![name hasSuffix:@".lock"]) [moved addObject:[NSURL fileURLWithPath:target]];
                }
                if (!moveError) {
                    if (moved.count == 0) {
                        moveError = [NSError errorWithDomain:@"LCOSLogManager" code:23 userInfo:@{NSLocalizedDescriptionKey: @"当前没有可导出的日志文件。"}];
                    } else {
                        result = destinationDirectory.length ? [NSURL fileURLWithPath:destinationDirectory isDirectory:YES] : nil;
                    }
                }
            }
        } @catch (NSException *exception) {
            moveError = [NSError errorWithDomain:@"LCOSLogManager" code:24 userInfo:@{NSLocalizedDescriptionKey: exception.reason ?: @"日志导出异常"}];
        } @finally {
            flock(descriptor, LOCK_UN);
            close(descriptor);
        }
        if (!result && error) *error = moveError;
        return result;
    }
}

- (NSString *)siblingTweaksDirectory {
    @synchronized(self) {
        [self resolvePathsIfNeeded];
        // runtime.json -> logs -> LCOS -> host root; Tweaks is next to LCOS.
        NSString *root = self.runtimeLogPath.stringByDeletingLastPathComponent
            .stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        if (!root.isAbsolutePath || ![self.runtimeLogPath.lastPathComponent isEqualToString:@"runtime.json"]) return nil;
        return [root stringByAppendingPathComponent:@"Tweaks"].stringByStandardizingPath;
    }
}

- (NSMutableArray *)readEventsFromPath:(NSString *)path {
    if (!path) return [NSMutableArray array];
    
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) return [NSMutableArray array];
    
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
    if (attrs && [attrs fileSize] > 262144) return [NSMutableArray array];
    
    NSData *bytes = [NSData dataWithContentsOfFile:path];
    if (!bytes) return [NSMutableArray array];
    
    NSDictionary *document = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
    if (![document isKindOfClass:[NSDictionary class]]) return [NSMutableArray array];
    if (![document[@"schemaVersion"] isEqual:@1]) return [NSMutableArray array];
    if (![document[@"events"] isKindOfClass:[NSArray class]]) return [NSMutableArray array];
    
    for (id event in document[@"events"]) {
        if (![event isKindOfClass:[NSDictionary class]]) return [NSMutableArray array];
        if (![event[@"event"] isKindOfClass:[NSString class]]) return [NSMutableArray array];
    }
    
    return [document[@"events"] mutableCopy];
}

- (NSData *)encodeEvents:(NSArray *)events {
    return [NSJSONSerialization dataWithJSONObject:@{@"schemaVersion": @1, @"events": events}
                                       options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                         error:nil];
}

- (NSString *)oldPathForPath:(NSString *)path {
    return [path.stringByDeletingPathExtension stringByAppendingString:@".old.json"];
}

- (NSDictionary *)createEvent:(NSString *)event details:(id)details {
    NSISO8601DateFormatter *format = [[NSISO8601DateFormatter alloc] init];
    NSString *guestID = @"LCOS-Guest";
    
    NSMutableDictionary *record = [@{
        @"timestamp": [format stringFromDate:[NSDate date]],
        @"guestID": guestID,
        @"context": @"guest",
        @"pid": @(getpid()),
        @"event": [event isKindOfClass:[NSString class]] ? event : @"unknown"
    } mutableCopy];
    
    if (details) {
        record[@"details"] = details;
    }
    
    if (![NSJSONSerialization isValidJSONObject:record]) {
        record[@"details"] = [details description] ?: @"";
    }
    
    return record;
}

// Instance method for forceLog
- (void)forceLog:(NSString *)message {
    [self writeLogInternal:@"force" details:@{@"message": message}];
}

- (void)writeLogInternal:(NSString *)event details:(id)details {
    @try {
        @synchronized(self) {
            [self resolvePathsIfNeeded];
            
            int descriptor = open([_runtimeLogPath stringByAppendingString:@".lock"].fileSystemRepresentation, O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
            if (descriptor < 0) {
                [self recordFailure:@"日志锁文件创建失败：%s", strerror(errno)];
                return;
            }
            if (flock(descriptor, LOCK_EX) != 0) {
                [self recordFailure:@"日志文件加锁失败：%s", strerror(errno)];
                close(descriptor);
                return;
            }
            
            @try {
                NSMutableArray *events = [self readEventsFromPath:_runtimeLogPath];
                if (!events) events = [NSMutableArray array];
                
                NSDictionary *record = [self createEvent:event details:details];
                [events addObject:record];
                
                NSData *bytes = [self encodeEvents:events];
                if (bytes.length > 262144) {
                    // Rotate: keep only last event, move rest to .old.json
                    NSArray *previous = [events subarrayWithRange:NSMakeRange(0, events.count - 1)];
                    NSData *oldData = [self encodeEvents:previous];
                    if (oldData.length <= 262144) {
                        [oldData writeToFile:[_runtimeLogPath.stringByDeletingPathExtension stringByAppendingString:@".old.json"] atomically:YES];
                    }
                    bytes = [self encodeEvents:@[events.lastObject]];
                }
                
                if (bytes.length <= 262144) {
                    NSError *error = nil;
                    if (![bytes writeToFile:_runtimeLogPath options:NSDataWritingAtomic error:&error]) {
                        [self recordFailure:@"日志写入失败：%@", error.localizedDescription ?: @"未知错误"];
                    }
                }
            } @finally {
                flock(descriptor, LOCK_UN);
                close(descriptor);
            }
        }
    } @catch (NSException *exception) {
        self.lastFailure = [NSString stringWithFormat:@"日志异常：%@", exception.reason ?: @"未知异常"];
    }
}

- (void)logError:(NSError *)error {
    [self writeLogInternal:@"error" details:@{@"domain": error.domain, @"code": @(error.code), @"description": error.localizedDescription}];
}

- (void)logMessage:(NSString *)message level:(NSString *)level {
    [self writeLogInternal:level details:@{@"message": message}];
}

// Class method for forceLog (convenience)
+ (void)forceLog:(NSString *)message {
    LCOSLogManager *manager = [LCOSLogManager sharedManager];
    [manager writeLogInternal:@"force" details:@{@"message": message}];
}

+ (void)clearLogs {
    LCOSLogManager *manager = [LCOSLogManager sharedManager];
    @try {
        @synchronized(manager) {
            [manager resolvePathsIfNeeded];
            int descriptor = open([manager->_runtimeLogPath stringByAppendingString:@".lock"].fileSystemRepresentation, O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
            if (descriptor < 0) return;
            if (flock(descriptor, LOCK_EX) != 0) { close(descriptor); return; }
            
            @try {
                NSData *emptyData = [manager encodeEvents:@[]];
                [emptyData writeToFile:manager->_runtimeLogPath atomically:YES];
            } @finally {
                flock(descriptor, LOCK_UN);
                close(descriptor);
            }
        }
    } @catch (NSException *exception) {
    }
}

+ (NSData *)exportLogsAsJSON {
    LCOSLogManager *manager = [LCOSLogManager sharedManager];
    @try {
        @synchronized(manager) {
            [manager resolvePathsIfNeeded];
            int descriptor = open([manager->_runtimeLogPath stringByAppendingString:@".lock"].fileSystemRepresentation, O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
            if (descriptor < 0) return [manager encodeEvents:@[]];
            if (flock(descriptor, LOCK_EX) != 0) { close(descriptor); return [manager encodeEvents:@[]]; }
            
            @try {
                NSMutableArray *allEvents = [NSMutableArray array];
                
                NSString *oldPath = [manager->_runtimeLogPath.stringByDeletingPathExtension stringByAppendingString:@".old.json"];
                NSArray *oldEvents = [manager readEventsFromPath:oldPath];
                if (oldEvents) [allEvents addObjectsFromArray:oldEvents];
                
                NSArray *currentEvents = [manager readEventsFromPath:manager->_runtimeLogPath];
                if (currentEvents) [allEvents addObjectsFromArray:currentEvents];
                
                return [manager encodeEvents:allEvents];
            } @finally {
                flock(descriptor, LOCK_UN);
                close(descriptor);
            }
        }
    } @catch (NSException *exception) {
        return [manager encodeEvents:@[]];
    }
}

@end