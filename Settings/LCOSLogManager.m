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
        NSString *rootPath = LCOSDataRootDirectory();
        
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
        NSMutableString *text = [NSMutableString stringWithFormat:@"数据目录：%@\n日志文件：%@", LCOSDataRootDirectory() ?: @"不可用", self.runtimeLogPath ?: @"不可用"];
        NSString *rootError = LCOSDataRootErrorDescription();
        if (rootError.length || self.lastFailure.length) {
            [text appendFormat:@"\n诊断：%@", self.lastFailure.length ? self.lastFailure : rootError];
        } else if (![NSFileManager.defaultManager fileExistsAtPath:self.runtimeLogPath]) {
            [text appendString:@"\n诊断：日志尚未生成。"];
        }
        return text;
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