#import <Foundation/Foundation.h>
#import "NovaShellRuntime.h"
#import "ISHKernel.h"
#import "ISHShellExecutor.h"
#include <unistd.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <sys/socket.h>

// The lifecycle checks isolate the host wrapper; GuestChecks runs the real emulator.
static int launches;
static NSString *currentWorkspace;
@interface ISHShellExecutionResult ()
@property int exitCode;
@end
@implementation ISHKernel
+ (ISHKernel *)shared { static ISHKernel *k; if (!k) k = ISHKernel.new; return k; }
- (BOOL)isBooted { return YES; }
- (int)bootWithRootPath:(NSString *)path { return 0; }
- (int)bindMountPath:(NSString *)path toHostPath:(NSString *)host { return 0; }
@end
@implementation ISHShellExecutor
+ (int)executeExecutable:(NSString *)executable arguments:(NSArray *)arguments environment:(NSDictionary *)environment lineCallback:(ISHShellLineCallback)line completion:(ISHShellCompletionCallback)completion { launches++; return -1; }
+ (void)killProcessGroup:(int)pid {}
+ (void)finalizeTimedOutPid:(int)pid {}
// Kept-job doubles: a command named "serve PORT" listens on loopback a moment
// after launch, as a dev server does; "linger PORT" is one whose socket
// outlives its reported exit by a moment, as a killed guest server's can;
// "exit N" ends at once with status N.
static NSMutableDictionary<NSNumber *, ISHShellCompletionCallback> *running;
static NSMutableDictionary<NSNumber *, NSNumber *> *sockets;
static NSMutableSet<NSNumber *> *lingering;
static int nextPid = 100, kills;
static int listenOn(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0), on = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons(port)};
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    NSCAssert(bind(fd, (struct sockaddr *)&a, sizeof a) == 0 && listen(fd, 4) == 0, @"listen %d", port);
    return fd;
}
static void finish(int pid, int status) {
    ISHShellCompletionCallback done; NSNumber *fd;
    @synchronized(running) { done = running[@(pid)]; [running removeObjectForKey:@(pid)]; fd = sockets[@(pid)]; [sockets removeObjectForKey:@(pid)]; }
    BOOL late; @synchronized(running) { late = [lingering containsObject:@(pid)]; [lingering removeObject:@(pid)]; }
    if (fd && late) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600*NSEC_PER_MSEC), dispatch_get_global_queue(0,0), ^{ close(fd.intValue); });
    else if (fd) close(fd.intValue);
    if (!done) return;
    ISHShellExecutionResult *result = ISHShellExecutionResult.new;
    [result setValue:@(status) forKey:@"exitCode"];
    done(result);
}
+ (int)executeExecutable:(NSString *)executable arguments:(NSArray *)arguments environment:(NSDictionary *)environment lineCallback:(ISHShellLineCallback)line completion:(ISHShellCompletionCallback)completion ownership:(uint64_t *)ownership {
    NSString *script = [arguments.lastObject componentsSeparatedByString:@"exec /bin/sh "].lastObject;
    script = [script substringWithRange:NSMakeRange(1, script.length - 2)];
    NSString *path = [currentWorkspace stringByAppendingPathComponent:[script substringFromIndex:11]];
    NSString *command = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    int pid = nextPid++; *ownership = pid;
    @synchronized(running) { running[@(pid)] = completion; }
    NSArray *words = [command componentsSeparatedByString:@" "];
    if ([words.firstObject isEqual:@"exit"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100*NSEC_PER_MSEC), dispatch_get_global_queue(0,0), ^{ finish(pid, [words[1] intValue] << 8); });
    } else if ([words.firstObject isEqual:@"serve"] || [words.firstObject isEqual:@"linger"]) {
        if ([words.firstObject isEqual:@"linger"]) @synchronized(running) { [lingering addObject:@(pid)]; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300*NSEC_PER_MSEC), dispatch_get_global_queue(0,0), ^{
            @synchronized(running) { if (running[@(pid)]) sockets[@(pid)] = @(listenOn([words[1] intValue])); }
        });
    }
    return pid;
}
+ (void)killProcessGroup:(int)pid ownership:(uint64_t)ownership { kills++; finish((int)ownership, 9); }
+ (void)finalizeTimedOutPid:(int)pid ownership:(uint64_t)ownership {}
@end
@implementation ISHShellExecutionResult
@end
static NSDictionary *await(void (^start)(void (^)(NSDictionary *))) {
    __block NSDictionary *result;
    start(^(NSDictionary *r) { result = r; });
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8];
    while (!result && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    NSCAssert(result, @"no job reply");
    return result;
}
static NSDictionary *start(NSString *command, NSInteger port, NSTimeInterval startup) {
    return await(^(void (^reply)(NSDictionary *)) {
        [NovaShellRuntime startJobWithCommand:command cwd:@"/workspace" environment:@{} port:port startup:startup completion:reply];
    });
}
static BOOL stop(NSString *jobID) {
    __block NSNumber *stopped;
    [NovaShellRuntime stopJobID:jobID completion:^(BOOL value) { stopped = @(value); }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8];
    while (!stopped && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    return stopped.boolValue;
}
static void checkJobs(void) {
    __block NSUInteger announced = 0; __block NSArray *lastJobs;
    [NSNotificationCenter.defaultCenter addObserverForName:@"NovaShellJobsChanged" object:nil queue:nil usingBlock:^(NSNotification *n) { announced++; lastJobs = n.userInfo[@"jobs"]; }];
    NSDictionary *first = start(@"serve 18741", 18741, 5);
    NSCAssert([first[@"status"] isEqual:@"running"] && [first[@"listening"] boolValue], @"server not running: %@", first);
    NSCAssert([first[@"url"] isEqual:@"http://localhost:18741/"] && [first[@"log_path"] hasPrefix:@"/workspace/.nova/logs/"], @"bad job: %@", first);
    NSCAssert(NovaShellRuntime.jobs.count == 1, @"job not listed");
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    NSCAssert(announced > 0 && lastJobs.count == 1, @"start not announced");
    // Starting another replaces it, and the old one's port is free again.
    NSDictionary *replacement = start(@"serve 18741", 18741, 5);
    NSCAssert([replacement[@"status"] isEqual:@"running"] && [replacement[@"replaced_job_id"] isEqual:first[@"job_id"]], @"not replaced: %@", replacement);
    NSCAssert(NovaShellRuntime.jobs.count == 1 && [NovaShellRuntime.jobs.firstObject[@"job_id"] isEqual:replacement[@"job_id"]], @"one job after replace");
    // A port something else holds is refused rather than shown as the server.
    int other = listenOn(18742);
    NSDictionary *taken = start(@"serve 18742", 18742, 1);
    close(other);
    NSCAssert([taken[@"status"] isEqual:@"failed"] && [taken[@"stderr"] containsString:@"in use"], @"busy port accepted: %@", taken);
    NSCAssert(NovaShellRuntime.jobs.count == 0, @"replaced job still listed after a refused start");
    NSDictionary *ended = start(@"exit 3", 0, 5);
    NSCAssert([ended[@"status"] isEqual:@"completed"] && [ended[@"exit_code"] intValue] == 3, @"early exit: %@", ended);
    NSCAssert(NovaShellRuntime.jobs.count == 0, @"exited job kept");
    NSDictionary *quiet = start(@"sleep", 0, 30);
    NSCAssert([quiet[@"status"] isEqual:@"running"] && !quiet[@"url"] && !quiet[@"listening"], @"portless job: %@", quiet);
    NSCAssert(!stop(@"job-nothere"), @"stopped an unknown job");
    NSCAssert(stop(nil) && NovaShellRuntime.jobs.count == 0, @"stop failed");
    NSDictionary *again = await(^(void (^reply)(NSDictionary *)) { [NovaShellRuntime restartLastJobWithCompletion:reply]; });
    NSCAssert([again[@"status"] isEqual:@"running"] && [again[@"command"] isEqual:@"sleep"], @"restart: %@", again);
    NSDictionary *none = await(^(void (^reply)(NSDictionary *)) { [NovaShellRuntime restartLastJobWithCompletion:reply]; });
    NSCAssert([none[@"status"] isEqual:@"failed"], @"restarted twice");
    // A stopped server whose socket closes a moment after its exit is still
    // restarted, and replaced, on its own port.
    NSDictionary *slow = start(@"linger 18743", 18743, 5);
    NSCAssert([slow[@"status"] isEqual:@"running"], @"linger start: %@", slow);
    NSCAssert(stop(nil), @"linger stop");
    NSDictionary *back = await(^(void (^reply)(NSDictionary *)) { [NovaShellRuntime restartLastJobWithCompletion:reply]; });
    NSCAssert([back[@"status"] isEqual:@"running"] && [back[@"listening"] boolValue], @"restart refused its own port: %@", back);
    NSDictionary *swapped = start(@"linger 18743", 18743, 5);
    NSCAssert([swapped[@"status"] isEqual:@"running"] && [swapped[@"listening"] boolValue], @"replace refused its own port: %@", swapped);
    [NovaShellRuntime stopAllJobs];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (NovaShellRuntime.jobs.count && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    NSCAssert(NovaShellRuntime.jobs.count == 0 && running.count == 0, @"stopAll left processes");
    puts("kept job checks passed");
}
int main(int argc, const char **argv) { @autoreleasepool {
    NSCAssert(argc == 2,@"Expected external test root");
    NSString *base = [NSString stringWithUTF8String:argv[1]];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *workspace = [base stringByAppendingPathComponent:@"workspace"], *outside = [base stringByAppendingPathComponent:@"outside"];
    NSString *root = [base stringByAppendingPathComponent:@"root"];
    for (NSString *p in @[workspace,outside,root]) [fm createDirectoryAtPath:p withIntermediateDirectories:YES attributes:nil error:nil];
    [@"test" writeToFile:[root stringByAppendingPathComponent:@"meta.db"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSError *error;
    NSCAssert([NovaShellRuntime prepareArchive:@"unused" root:root workspace:workspace error:&error],@"prepare failed");
    NSCAssert(![NovaShellRuntime prepareArchive:@"unused" root:root workspace:outside error:&error],@"changed root accepted");
    NSCAssert(![NovaShellRuntime cancelID:@"unknown"],@"unknown cancellation accepted");
    currentWorkspace = workspace;
    running = NSMutableDictionary.new; sockets = NSMutableDictionary.new; lingering = NSMutableSet.new;
    checkJobs();
    [fm createSymbolicLinkAtPath:[workspace stringByAppendingPathComponent:@".nova"] withDestinationPath:outside error:nil];
    __block BOOL done = NO;
    [NovaShellRuntime executeID:@"symlink" command:@"echo secret" cwd:@"/workspace" environment:@{} timeout:1 completion:^(NSDictionary *r) { done = YES; }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!done && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    NSCAssert(done,@"wrapper did not return");
    NSCAssert(launches == 0,@"launched through symlinked metadata directory");
    NSCAssert([fm contentsOfDirectoryAtPath:outside error:nil].count == 0,@"native output escaped workspace through symlink");
    puts("NovaShellRuntimeChecks passed");
} return 0; }
