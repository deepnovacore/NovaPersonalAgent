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
@property ISHShellExecutorError error;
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
// Kept-job doubles: a command named "serve PORT [MS]" listens on loopback a
// moment (or MS) after launch, as a dev server does; "linger PORT" is one
// whose socket outlives its reported exit by a moment, as a killed guest
// server's can; "exit N" ends at once with status N; "dirty N" ends with N but
// leaves a descendant the sweep cannot confirm gone; "stuck" ignores kills,
// and its processes stay until it is released from `stuck`.
static NSMutableDictionary<NSNumber *, ISHShellCompletionCallback> *running;
static NSMutableDictionary<NSNumber *, NSNumber *> *sockets;
static NSMutableSet<NSNumber *> *lingering, *stuck;
static int nextPid = 100, kills;
static int listenOn(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0), on = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons(port)};
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    NSCAssert(bind(fd, (struct sockaddr *)&a, sizeof a) == 0 && listen(fd, 128) == 0, @"listen %d", port);
    return fd;
}
static void finishWith(int pid, int status, ISHShellExecutorError error) {
    ISHShellCompletionCallback done; NSNumber *fd;
    @synchronized(running) { done = running[@(pid)]; [running removeObjectForKey:@(pid)]; fd = sockets[@(pid)]; [sockets removeObjectForKey:@(pid)]; }
    BOOL late; @synchronized(running) { late = [lingering containsObject:@(pid)]; [lingering removeObject:@(pid)]; }
    if (fd && late) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600*NSEC_PER_MSEC), dispatch_get_global_queue(0,0), ^{ close(fd.intValue); });
    else if (fd) close(fd.intValue);
    if (!done) return;
    ISHShellExecutionResult *result = ISHShellExecutionResult.new;
    [result setValue:@(status) forKey:@"exitCode"];
    [result setValue:@(error) forKey:@"error"];
    done(result);
}
static void finish(int pid, int status) { finishWith(pid, status, ISHShellExecutorErrorNone); }
+ (int)executeExecutable:(NSString *)executable arguments:(NSArray *)arguments environment:(NSDictionary *)environment lineCallback:(ISHShellLineCallback)line completion:(ISHShellCompletionCallback)completion ownership:(uint64_t *)ownership {
    NSString *script = [arguments.lastObject componentsSeparatedByString:@"exec /bin/sh "].lastObject;
    script = [script substringWithRange:NSMakeRange(1, script.length - 2)];
    NSString *path = [currentWorkspace stringByAppendingPathComponent:[script substringFromIndex:11]];
    NSString *command = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    launches++;
    int pid = nextPid++; *ownership = pid;
    @synchronized(running) { running[@(pid)] = completion; }
    NSArray *words = [command componentsSeparatedByString:@" "];
    if ([words.firstObject isEqual:@"fail"]) {
        // Writes its reason to stderr and ends at once, before any port wait.
        [@"boom" writeToFile:[path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"stderr"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
        dispatch_async(dispatch_get_global_queue(0,0), ^{ finish(pid, [words[1] intValue] << 8); });
    } else if ([words.firstObject isEqual:@"exit"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100*NSEC_PER_MSEC), dispatch_get_global_queue(0,0), ^{ finish(pid, [words[1] intValue] << 8); });
    } else if ([words.firstObject isEqual:@"dirty"]) {
        @synchronized(running) { [stuck addObject:@(pid)]; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100*NSEC_PER_MSEC), dispatch_get_global_queue(0,0), ^{ finishWith(pid, [words[1] intValue] << 8, ISHShellExecutorErrorTimeout); });
    } else if ([words.firstObject isEqual:@"stuck"]) {
        @synchronized(running) { [stuck addObject:@(pid)]; }
    } else if ([words.firstObject isEqual:@"serve"] || [words.firstObject isEqual:@"linger"]) {
        if ([words.firstObject isEqual:@"linger"]) @synchronized(running) { [lingering addObject:@(pid)]; }
        int64_t delay = words.count > 2 ? [words[2] longLongValue] : 300;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay*NSEC_PER_MSEC), dispatch_get_global_queue(0,0), ^{
            @synchronized(running) { if (running[@(pid)]) sockets[@(pid)] = @(listenOn([words[1] intValue])); }
        });
    }
    return pid;
}
+ (void)killProcessGroup:(int)pid ownership:(uint64_t)ownership {
    kills++;
    BOOL ignores; @synchronized(running) { ignores = [stuck containsObject:@(ownership)]; }
    if (!ignores) finish((int)ownership, 9);
}
// As the executor does when a kill was not seen in time: report it ended,
// with cleanup unconfirmed.
+ (void)finalizeTimedOutPid:(int)pid ownership:(uint64_t)ownership { finishWith((int)ownership, -1, ISHShellExecutorErrorTimeout); }
+ (BOOL)killOwnedExecution:(uint64_t)ownership { @synchronized(running) { return ![stuck containsObject:@(ownership)]; } }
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
static void begin(NSString *requestID, NSString *command, NSInteger port, NSTimeInterval startup, void (^reply)(NSDictionary *)) {
    [NovaShellRuntime startJobWithRequestID:requestID command:command cwd:@"/workspace" environment:@{} port:port startup:startup completion:reply];
}
static NSDictionary *start(NSString *command, NSInteger port, NSTimeInterval startup) {
    return await(^(void (^reply)(NSDictionary *)) { begin(nil, command, port, startup, reply); });
}
static NSString *stopFor(NSString *jobID, NSString *requestID) {
    __block NSString *outcome;
    [NovaShellRuntime stopJobID:jobID requestID:requestID completion:^(NSString *value) { outcome = value; }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8];
    while (!outcome && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    NSCAssert(outcome, @"no stop reply");
    return outcome;
}
static BOOL stop(NSString *jobID) { return [stopFor(jobID, nil) isEqual:@"stopped"]; }
static NSDictionary *restart(void) {
    return await(^(void (^reply)(NSDictionary *)) { [NovaShellRuntime restartLastJobWithCompletion:reply]; });
}
static void spin(NSTimeInterval seconds) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }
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
    NSDictionary *again = restart();
    NSCAssert([again[@"status"] isEqual:@"running"] && [again[@"command"] isEqual:@"sleep"], @"restart: %@", again);
    NSDictionary *none = restart();
    NSCAssert([none[@"status"] isEqual:@"failed"], @"restarted twice");
    // A stopped server whose socket closes a moment after its exit is still
    // restarted, and replaced, on its own port.
    NSDictionary *slow = start(@"linger 18743", 18743, 5);
    NSCAssert([slow[@"status"] isEqual:@"running"], @"linger start: %@", slow);
    NSCAssert(stop(nil), @"linger stop");
    NSDictionary *back = restart();
    NSCAssert([back[@"status"] isEqual:@"running"] && [back[@"listening"] boolValue], @"restart refused its own port: %@", back);
    NSDictionary *swapped = start(@"linger 18743", 18743, 5);
    NSCAssert([swapped[@"status"] isEqual:@"running"] && [swapped[@"listening"] boolValue], @"replace refused its own port: %@", swapped);
    NSCAssert(stop(nil), @"swapped stop");

    // A restart that fails keeps what it restarts, so it can be tried again.
    spin(1); // the linger socket closes a moment after its exit
    int squatter = listenOn(18743);
    NSDictionary *refused = restart();
    NSCAssert([refused[@"status"] isEqual:@"failed"] && [refused[@"stderr"] containsString:@"in use"], @"restart onto a taken port: %@", refused);
    close(squatter);
    NSDictionary *retried = restart();
    NSCAssert([retried[@"status"] isEqual:@"running"], @"retry after a failed restart: %@", retried);
    NSCAssert(stop(nil), @"retried stop");

    // Waiting for a port never holds up a stop, the URL goes out only once it
    // answers, and the 30 minutes count from the launch.
    __block NSDictionary *slowReply;
    NSDate *launched = NSDate.date;
    begin(@"req-a", @"serve 18744 60000", 18744, 30, ^(NSDictionary *r) { slowReply = r; });
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:3];
    while (NovaShellRuntime.jobs.count == 0 && until.timeIntervalSinceNow > 0) spin(0.01);
    NSDictionary *pending = NovaShellRuntime.jobs.firstObject;
    NSCAssert(pending && !pending[@"url"] && [pending[@"starting"] boolValue], @"URL before the port answered: %@", pending);
    long long lifetime = [pending[@"expires_at_ms"] longLongValue] - (long long)(launched.timeIntervalSince1970*1000);
    NSCAssert(llabs(lifetime - (long long)(NovaShellJobLifetime*1000)) < 2000, @"expiry not counted from launch: %lld", lifetime);
    // A stop for some other request leaves it alone.
    NSCAssert([stopFor(nil, @"req-b") isEqual:@"no_matching_job"] && NovaShellRuntime.jobs.count == 1, @"another request's stop reached this job");
    NSDate *asked = NSDate.date;
    NSCAssert([stopFor(nil, @"req-a") isEqual:@"stopped"], @"own request's stop");
    NSCAssert(-asked.timeIntervalSinceNow < 2, @"stop held up behind the port wait: %.1fs", -asked.timeIntervalSinceNow);
    until = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!slowReply && until.timeIntervalSinceNow > 0) spin(0.01);
    NSCAssert([slowReply[@"status"] isEqual:@"cancelled"], @"stopped start reply: %@", slowReply);
    // A late answer is reported with its remaining lifetime from the launch.
    NSDate *lateLaunch = NSDate.date;
    NSDictionary *late = start(@"serve 18745 1500", 18745, 10);
    NSCAssert([late[@"status"] isEqual:@"running"] && [late[@"url"] isEqual:@"http://localhost:18745/"], @"late server: %@", late);
    NSCAssert([late[@"expires_in_seconds"] intValue] <= (int)NovaShellJobLifetime - 1 && -lateLaunch.timeIntervalSinceNow >= 1.4, @"lifetime restarted after the wait: %@", late);
    // A newer start is not held up by one still waiting, and ends it.
    __block NSDictionary *firstReply;
    begin(nil, @"serve 18746 60000", 18746, 30, ^(NSDictionary *r) { firstReply = r; });
    spin(0.2);
    NSDictionary *newer = start(@"sleep", 0, 1);
    NSCAssert([newer[@"status"] isEqual:@"running"], @"newer start: %@", newer);
    until = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!firstReply && until.timeIntervalSinceNow > 0) spin(0.01);
    NSCAssert([firstReply[@"status"] isEqual:@"cancelled"], @"replaced pending start: %@", firstReply);
    NSCAssert(stop(nil), @"newer stop");

    // Processes that cannot be confirmed gone are reported as such, and
    // nothing new starts beside them until they are.
    NSDictionary *dirty = start(@"dirty 0", 0, 1);
    NSCAssert([dirty[@"status"] isEqual:@"outcome_unknown"], @"unconfirmed exit reported clean: %@", dirty);
    [stuck removeAllObjects];
    NSDictionary *stubborn = start(@"stuck", 0, 1);
    NSCAssert([stubborn[@"status"] isEqual:@"running"], @"stuck start: %@", stubborn);
    NSCAssert([stopFor(nil, nil) isEqual:@"cleanup_unconfirmed"], @"unconfirmed stop reported as stopped");
    NSDictionary *second = start(@"serve 18749", 18749, 5);
    NSCAssert([second[@"status"] isEqual:@"failed"] && [second[@"stderr"] containsString:@"confirmed stopped"], @"started beside unconfirmed processes: %@", second);
    NSDictionary *early = restart();
    NSCAssert([early[@"status"] isEqual:@"failed"] && [early[@"stderr"] containsString:@"cleaned up"], @"restarted beside a live copy: %@", early);
    [stuck removeAllObjects];
    NSDictionary *cleared = restart();
    NSCAssert([cleared[@"status"] isEqual:@"running"], @"restart once cleared: %@", cleared);
    @synchronized(running) { [stuck addObject:@([cleared[@"pid"] intValue])]; }
    NSDictionary *blocked = start(@"serve 18747", 18747, 5);
    NSCAssert([blocked[@"status"] isEqual:@"failed"] && [blocked[@"stderr"] containsString:@"confirmed stopped"], @"replaced an unconfirmed job: %@", blocked);
    NSCAssert(NovaShellRuntime.jobs.count == 0, @"unconfirmed job still listed");
    [stuck removeAllObjects];

    // A command that fails at once still reports why.
    NSDictionary *failed = start(@"fail 2", 18752, 5);
    NSCAssert([failed[@"status"] isEqual:@"completed"] && [failed[@"exit_code"] intValue] == 2 && [failed[@"stderr"] isEqual:@"boom"], @"early exit lost its logs: %@", failed);

    // A server that answers after its reply still gets its URL.
    NSDictionary *tardy = start(@"serve 18751 1500", 18751, 0.5);
    NSCAssert([tardy[@"status"] isEqual:@"running"] && !tardy[@"url"], @"tardy reply: %@", tardy);
    until = [NSDate dateWithTimeIntervalSinceNow:4];
    while (!NovaShellRuntime.jobs.firstObject[@"url"] && until.timeIntervalSinceNow > 0) spin(0.05);
    NSCAssert([NovaShellRuntime.jobs.firstObject[@"url"] isEqual:@"http://localhost:18751/"], @"late port never got its URL: %@", NovaShellRuntime.jobs);
    NSCAssert(stop(nil), @"tardy stop");
    // Servers answering right at the deadline: whichever of the reply and the
    // late check sees the port first, ready is never cleared again.
    for (int i = 0; i < 12; i++) {
        NSDictionary *edge = start(@"serve 18753 400", 18753, 0.4);
        NSCAssert([edge[@"status"] isEqual:@"running"], @"edge start: %@", edge);
        until = [NSDate dateWithTimeIntervalSinceNow:3];
        while (!NovaShellRuntime.jobs.firstObject[@"url"] && until.timeIntervalSinceNow > 0) spin(0.05);
        NSCAssert(NovaShellRuntime.jobs.firstObject[@"url"], @"ready cleared at the deadline (run %d): %@", i, edge);
        NSCAssert(stop(nil), @"edge stop");
        spin(0.1);
    }

    // A Space change during a restart does not bring the restart back.
    // It answers 1.5 s after each launch, so the restart is still waiting.
    NSCAssert([start(@"serve 18750 1500", 18750, 5)[@"status"] isEqual:@"running"], @"restart subject");
    NSCAssert(stop(nil), @"restart subject stop");
    spin(0.8);
    __block NSDictionary *interrupted;
    [NovaShellRuntime restartLastJobWithCompletion:^(NSDictionary *r) { interrupted = r; }];
    spin(0.3);
    [NovaShellRuntime stopAllJobs];
    until = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!interrupted && until.timeIntervalSinceNow > 0) spin(0.05);
    NSCAssert([interrupted[@"status"] isEqual:@"cancelled"], @"interrupted restart: %@", interrupted);
    NSDictionary *revived = restart();
    NSCAssert([revived[@"status"] isEqual:@"failed"] && [revived[@"stderr"] containsString:@"Nothing to restart"], @"Space change revived a restart: %@", revived);

    begin(nil, @"serve 18748 60000", 18748, 30, ^(NSDictionary *r) {});
    spin(0.2);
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
    running = NSMutableDictionary.new; sockets = NSMutableDictionary.new; lingering = NSMutableSet.new; stuck = NSMutableSet.new;
    checkJobs();
    // The job checks made a real .nova; swap it for a link out of the
    // workspace, and count only launches from here on.
    NSString *nova = [workspace stringByAppendingPathComponent:@".nova"];
    NSCAssert([fm removeItemAtPath:nova error:&error] || ![fm fileExistsAtPath:nova], @"cannot clear .nova: %@", error);
    NSCAssert([fm createSymbolicLinkAtPath:nova withDestinationPath:outside error:&error], @"symlink not created: %@", error);
    launches = 0;
    __block BOOL done = NO; __block NSDictionary *reply;
    [NovaShellRuntime executeID:@"symlink" command:@"echo secret" cwd:@"/workspace" environment:@{} timeout:1 completion:^(NSDictionary *r) { reply = r; done = YES; }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!done && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    NSCAssert(done,@"wrapper did not return");
    NSCAssert(launches == 0,@"launched through symlinked metadata directory");
    NSCAssert([reply[@"status"] isEqual:@"outcome_unknown"] && [reply[@"stderr"] containsString:@"secure workspace execution logs"],@"symlink not refused: %@",reply);
    NSCAssert([fm contentsOfDirectoryAtPath:outside error:nil].count == 0,@"native output escaped workspace through symlink");
    puts("NovaShellRuntimeChecks passed");
} return 0; }
