#import "NovaShellRuntime.h"
#import "ISHKernel.h"
#import "ISHShellExecutor.h"
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <errno.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <poll.h>
#include <sys/socket.h>
#include <ifaddrs.h>
#include <net/if.h>

@interface NovaShellRun : NSObject
@property int pid;
@property uint64_t ownership;
@property BOOL cancelled;
@property BOOL timedOut;
@property BOOL observedExit;
@property ISHShellExecutionResult *result;
@property dispatch_semaphore_t done;
@property dispatch_semaphore_t wake;
@end
@implementation NovaShellRun
@end


// One command kept running past the end of its tool call (a dev server Nova
// opens in its browser). It is its own execution, so the end-of-command sweep
// of other runs never reaches it, and its own exit still retires everything it
// started. At most one exists; a new one replaces it.
@interface NovaShellJob : NSObject
@property (copy) NSString *jobID, *command, *cwd, *logPath;
@property (copy, nullable) NSString *requestID; // the start_job request that made it
@property (copy) NSDictionary<NSString *, NSString *> *environment;
@property NSInteger port;
@property int pid;
@property uint64_t ownership;
@property int directory;
@property NSDate *startedAt;
@property BOOL exited;   // its completion fired
@property BOOL cleared;  // every process it started is confirmed gone
@property BOOL stopping; // a stop, replacement or expiry ended it
@property BOOL ready;    // its port answered (or it settled without one)
@property BOOL settled;  // its start has replied; until then the reply owns its logs
@property BOOL networkReachable; // its port also answers on a network address
@property int exitCode;
@property dispatch_semaphore_t done;
@end
@implementation NovaShellJob
@end
NSNotificationName const NovaShellJobsChangedNotification = @"NovaShellJobsChanged";
NSTimeInterval const NovaShellJobLifetime = 30 * 60;
static NovaShellJob *currentJob; // jobQueue only
static NovaShellJob *lastStopped; // jobQueue only; what a restart repeats
// jobQueue only. A job that ended without every process confirmed gone;
// nothing new starts until a sweep finds it empty.
static NovaShellJob *uncleared;
static dispatch_queue_t jobQueue;
static NSMutableDictionary<NSString *, NovaShellRun *> *runs;
static NSString *mountedWorkspace;
static NSString *runtimeRoot;
static NSString *quote(NSString *s) { return [NSString stringWithFormat:@"'%@'", [s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]]; }
static NSError *failure(NSString *message) { return [NSError errorWithDomain:@"NovaRuntime" code:1 userInfo:@{NSLocalizedDescriptionKey:message}]; }

// Each host operation remains anchored to an opened directory, even if a guest
// replaces a path component concurrently. Never follow guest-created symlinks.
static int openDirectory(int parent, const char *name) {
    if (mkdirat(parent, name, 0700) < 0 && errno != EEXIST) return -1;
    return openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
}
static NSString *decodeUTF8(NSData *data) {
    // Decode valid sequences independently; replace invalid/incomplete bytes.
    // A truncated final sequence must not corrupt all preceding Chinese text.
    const unsigned char *bytes = data.bytes;
    NSMutableString *text = NSMutableString.new;
    for (NSUInteger i = 0; i < data.length;) {
        unsigned char b = bytes[i];
        NSUInteger n = b < 0x80 ? 1 : (b >= 0xc2 && b <= 0xdf ? 2 : (b >= 0xe0 && b <= 0xef ? 3 : (b >= 0xf0 && b <= 0xf4 ? 4 : 0)));
        NSString *part = n && i + n <= data.length ? [[NSString alloc] initWithBytes:bytes+i length:n encoding:NSUTF8StringEncoding] : nil;
        [text appendString:part ?: @"\uFFFD"];
        i += part ? n : 1;
    }
    return text;
}


// A fresh log directory under /workspace/.nova/logs with command.sh, stdout
// and stderr, opened without following guest-created symlinks. Returns the
// directory fd, or -1.
static int prepareLogs(NSString *token, NSString *command) {
    if (!mountedWorkspace) return -1;
    int rootFD = open(mountedWorkspace.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    int novaFD = rootFD >= 0 ? openDirectory(rootFD,".nova") : -1;
    int logsFD = novaFD >= 0 ? openDirectory(novaFD,"logs") : -1;
    int directory = logsFD >= 0 ? openDirectory(logsFD,token.UTF8String) : -1;
    if (rootFD >= 0) close(rootFD);
    if (novaFD >= 0) close(novaFD);
    if (logsFD >= 0) close(logsFD);
    BOOL prepared = directory >= 0;
    for (NSString *name in @[@"command.sh",@"stdout",@"stderr"]) {
        if (!prepared) break;
        int fd = openat(directory,name.UTF8String,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
        if (fd < 0) { prepared = NO; break; }
        if ([name isEqualToString:@"command.sh"]) {
            NSData *data = [command dataUsingEncoding:NSUTF8StringEncoding];
            NSUInteger offset = 0;
            while (offset < data.length) {
                ssize_t n = write(fd,(const char *)data.bytes+offset,data.length-offset);
                if (n < 0 && errno == EINTR) continue;
                if (n <= 0) { prepared = NO; break; }
                offset += n;
            }
        }
        close(fd);
    }
    if (!prepared && directory >= 0) { close(directory); directory = -1; }
    return directory;
}
// Reads up to 128 KiB of stdout and stderr into response; YES when cut.
static BOOL readLogs(int directory, NSMutableDictionary *response) {
    BOOL truncated = NO;
    for (NSString *name in @[@"stdout",@"stderr"]) {
        int fd = directory >= 0 ? openat(directory,name.UTF8String,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC) : -1;
        if (fd < 0) continue;
        struct stat st;
        if (fstat(fd,&st) || !S_ISREG(st.st_mode)) { close(fd); continue; }
        NSMutableData *data = [NSMutableData dataWithLength:128*1024+1]; ssize_t n = read(fd,data.mutableBytes,data.length); close(fd);
        if (n < 0) continue;
        if (n > 128*1024) truncated = YES;
        data.length = MIN(n,128*1024);
        response[name] = decodeUTF8(data);
    }
    return truncated;
}
static NSString *wrapperFor(NSString *guest, NSString *cwd) {
    return [NSString stringWithFormat:@"exec >%@ 2>%@; export PATH=/workspace/.nova/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin; cd %@ || exit 125; exec /bin/sh %@",quote([guest stringByAppendingPathComponent:@"stdout"]),quote([guest stringByAppendingPathComponent:@"stderr"]),quote(cwd),quote([guest stringByAppendingPathComponent:@"command.sh"])];
}
static NSNumber *exitStatus(int waitStatus) { return @((waitStatus & 0x7f) == 0 ? (waitStatus >> 8) & 0xff : 128 + (waitStatus & 0x7f)); }

// Whether something accepts connections at [addr]; 200 ms at most.
static BOOL accepts(const struct sockaddr *addr, socklen_t size) {
    int fd = socket(addr->sa_family, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    int on = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    BOOL open = NO;
    if (connect(fd, addr, size) == 0) open = YES;
    else if (errno == EINPROGRESS) {
        struct pollfd p = {.fd = fd, .events = POLLOUT};
        int error = 0; socklen_t length = sizeof error;
        open = poll(&p, 1, 200) == 1 && getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0;
    }
    close(fd);
    return open;
}
// Whether something accepts connections on the host loopback port, IPv4 or
// IPv6 (a server bound to "localhost" may take ::1 only). A guest listen in
// iSH is a real socket of this process, so this sees it.
static BOOL loopbackListening(NSInteger port) {
    struct sockaddr_in v4 = {.sin_len = sizeof v4, .sin_family = AF_INET, .sin_port = htons((uint16_t)port)};
    v4.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (accepts((struct sockaddr *)&v4, sizeof v4)) return YES;
    struct sockaddr_in6 v6 = {.sin6_len = sizeof v6, .sin6_family = AF_INET6, .sin6_port = htons((uint16_t)port), .sin6_addr = in6addr_loopback};
    return accepts((struct sockaddr *)&v6, sizeof v6);
}
// Whether the port also answers on one of this phone's network addresses: the
// server listens on all interfaces (0.0.0.0), so others on the same Wi-Fi can
// reach it. Only said, never refused.
static BOOL networkListening(NSInteger port) {
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return NO;
    BOOL open = NO;
    for (struct ifaddrs *i = list; i && !open; i = i->ifa_next) {
        if (!i->ifa_addr || !(i->ifa_flags & IFF_UP) || (i->ifa_flags & IFF_LOOPBACK)) continue;
        if (i->ifa_addr->sa_family == AF_INET) {
            struct sockaddr_in v4 = *(struct sockaddr_in *)i->ifa_addr;
            v4.sin_len = sizeof v4; v4.sin_port = htons((uint16_t)port);
            open = accepts((struct sockaddr *)&v4, sizeof v4);
        } else if (i->ifa_addr->sa_family == AF_INET6) {
            struct sockaddr_in6 v6 = *(struct sockaddr_in6 *)i->ifa_addr;
            if (IN6_IS_ADDR_LINKLOCAL(&v6.sin6_addr)) continue;
            v6.sin6_len = sizeof v6; v6.sin6_port = htons((uint16_t)port);
            open = accepts((struct sockaddr *)&v6, sizeof v6);
        }
    }
    freeifaddrs(list);
    return open;
}
// Whether [port] stops answering within [limit]. A killed server's own exit
// is reported once its shell is reaped, which can come before the guest
// closes its listening socket.
static BOOL portFrees(NSInteger port, NSTimeInterval limit) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:limit];
    while (loopbackListening(port)) {
        if (deadline.timeIntervalSinceNow <= 0) return NO;
        usleep(100000);
    }
    return YES;
}
// The URL goes out only once the port answers, so nothing opens a page the
// server is not serving yet.
static NSDictionary *describeJob(NovaShellJob *job) {
    NSMutableDictionary *d = [@{@"job_id":job.jobID,@"command":job.command,@"cwd":job.cwd,@"pid":@(job.pid),@"log_path":job.logPath,
        @"started_at_ms":@((long long)(job.startedAt.timeIntervalSince1970*1000)),
        @"expires_at_ms":@((long long)((job.startedAt.timeIntervalSince1970+NovaShellJobLifetime)*1000))} mutableCopy];
    if (job.port > 0) d[@"port"] = @(job.port);
    if (job.port > 0 && job.ready) d[@"url"] = [NSString stringWithFormat:@"http://localhost:%ld/",(long)job.port];
    if (!job.ready) d[@"starting"] = @YES;
    if (job.networkReachable) {
        d[@"network_reachable"] = @YES;
        d[@"warning"] = @"This server listens on all interfaces, so anyone on the same Wi-Fi can open it and the files it serves. Tell the user; restart it bound to 127.0.0.1 (for example --bind 127.0.0.1) unless they want it shared.";
    }
    return d;
}
static NSArray *jobList(void) { return currentJob ? @[describeJob(currentJob)] : @[]; }
// What +jobs answers without waiting on jobQueue.
static NSArray *jobSnapshot;
static void announceJobs(void) {
    NSArray *jobs = jobList();
    @synchronized(NovaShellJob.class) { jobSnapshot = jobs; }
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:NovaShellJobsChangedNotification object:nil userInfo:@{@"jobs":jobs}];
    });
}
// Whether every process the job started is gone. Its own exit may not have
// confirmed it (a descendant outlived the sweep); sweep again before saying so.
static BOOL jobCleared(NovaShellJob *job) {
    if (!job.cleared && [ISHShellExecutor killOwnedExecution:job.ownership]) job.cleared = YES;
    if (!job.cleared) uncleared = job;
    return job.cleared;
}
// jobQueue only. Whether a new job may start: nothing earlier remains.
static BOOL earlierCleared(void) {
    if (uncleared && jobCleared(uncleared)) uncleared = nil;
    return uncleared == nil;
}
// jobQueue only. Kills the job's whole execution, waits briefly for it and
// says whether it is confirmed gone.
static BOOL killJob(NovaShellJob *job) {
    if (!job) return YES;
    job.stopping = YES;
    if (currentJob == job) currentJob = nil;
    if (!job.exited) {
        [ISHShellExecutor killProcessGroup:job.pid ownership:job.ownership];
        if (dispatch_semaphore_wait(job.done, dispatch_time(DISPATCH_TIME_NOW, 3*NSEC_PER_SEC))) [ISHShellExecutor finalizeTimedOutPid:job.pid ownership:job.ownership];
    }
    return jobCleared(job);
}
// jobQueue only. Its own exit, or after killJob: release the log directory.
static void retireJob(NovaShellJob *job) {
    if (currentJob == job) currentJob = nil;
    if (job.directory >= 0) { unlinkat(job.directory,"command.sh",0); close(job.directory); job.directory = -1; }
}
static NSMutableDictionary *jobFailure(NSString *message) {
    return [@{@"status":@"failed",@"stdout":@"",@"stderr":message,@"exit_code":NSNull.null,@"truncated":@NO} mutableCopy];
}

@implementation NovaShellRuntime
+ (void)initialize { if (self == NovaShellRuntime.class) { runs = NSMutableDictionary.new; jobQueue = dispatch_queue_create("nova.shell.jobs", DISPATCH_QUEUE_SERIAL); } }
+ (BOOL)prepareArchive:(NSString *)archive root:(NSString *)root workspace:(NSString *)workspace error:(NSError **)error {
    @synchronized(self) {
        if (mountedWorkspace) {
            if ([mountedWorkspace isEqualToString:workspace] && [runtimeRoot isEqualToString:root]) return YES;
            if (error) *error = failure(@"space_runtime_restart_required"); return NO;
        }
        NSFileManager *fm = NSFileManager.defaultManager;
        if (![fm fileExistsAtPath:[root stringByAppendingPathComponent:@"meta.db"]]) {
            if ([fm fileExistsAtPath:root]) { if (error) *error = failure(@"Existing Linux filesystem requires recovery; no data was overwritten."); return NO; }
            if (![fm createDirectoryAtPath:root.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:error]) return NO;
            NSString *staging = [root.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".install-" stringByAppendingString:NSUUID.UUID.UUIDString]];
            if (![fm copyItemAtPath:archive toPath:staging error:error]) { [fm removeItemAtPath:staging error:nil]; return NO; }
            if (![fm moveItemAtPath:staging toPath:root error:error]) { [fm removeItemAtPath:staging error:nil]; return NO; }
        }
        if (![fm createDirectoryAtPath:workspace withIntermediateDirectories:YES attributes:nil error:error]) return NO;
        int code = [ISHKernel.shared bootWithRootPath:root];
        if (!code) code = [ISHKernel.shared bindMountPath:@"/workspace" toHostPath:workspace];
        if (code) { if (error) *error = failure([NSString stringWithFormat:@"Linux initialization failed (%d).", code]); return NO; }
        mountedWorkspace = [workspace copy]; runtimeRoot = [root copy]; return YES;
    }
}
+ (void)executeID:(NSString *)identifier command:(NSString *)command cwd:(NSString *)cwd environment:(NSDictionary<NSString *,NSString *> *)environment timeout:(NSTimeInterval)timeout completion:(void (^)(NSDictionary<NSString *,id> *))completion {
    NovaShellRun *run = NovaShellRun.new; run.done = dispatch_semaphore_create(0); run.wake = dispatch_semaphore_create(0);
    @synchronized(self) {
        if (!mountedWorkspace || runs[identifier]) { completion(@{@"status":@"outcome_unknown",@"stdout":@"",@"stderr":@"Runtime unavailable or duplicate request ID.",@"exit_code":NSNull.null,@"truncated":@NO}); return; }
        runs[identifier] = run;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSString *token = NSUUID.UUID.UUIDString;
        NSString *guest = [@"/workspace/.nova/logs/" stringByAppendingString:token];
        NSError *error = nil;
        int directory = prepareLogs(token, command);
        BOOL prepared = directory >= 0;
        if (!prepared) error = failure(@"Cannot create secure workspace execution logs.");
        NSString *wrapper = wrapperFor(guest, cwd);
        if (prepared) {
            @synchronized(run) {
                if (!run.cancelled) {
                    uint64_t ownership = 0;
                    run.pid = [ISHShellExecutor executeExecutable:@"/bin/sh" arguments:@[@"-c",wrapper] environment:environment lineCallback:nil completion:^(ISHShellExecutionResult *value) {
                        @synchronized(run) { run.result = value; run.observedExit = value.error == ISHShellExecutorErrorNone; }
                        dispatch_semaphore_signal(run.done);
                        dispatch_semaphore_signal(run.wake);
                    } ownership:&ownership];
                    run.ownership = ownership;
                }
            }
            if (run.pid > 0) {
                long expired = dispatch_semaphore_wait(run.wake,dispatch_time(DISPATCH_TIME_NOW,(int64_t)(timeout*NSEC_PER_SEC)));
                BOOL stop;
                @synchronized(run) { run.timedOut = expired && !run.cancelled && !run.observedExit; stop = run.cancelled || run.timedOut; }
                if (stop) {
                    [ISHShellExecutor killProcessGroup:run.pid ownership:run.ownership];
                    if (dispatch_semaphore_wait(run.done,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))) [ISHShellExecutor finalizeTimedOutPid:run.pid ownership:run.ownership];
                }
            }
        }

        NSMutableDictionary *response = [@{@"status":@"outcome_unknown",@"stdout":@"",@"stderr":error.localizedDescription ?: @"",@"exit_code":NSNull.null,@"truncated":@NO} mutableCopy];
        @synchronized(run) {
            if (run.observedExit) { response[@"status"] = run.timedOut ? @"timed_out" : (run.cancelled ? @"cancelled" : @"completed"); response[@"exit_code"] = exitStatus(run.result.exitCode); }
            else if (run.cancelled && run.pid == 0) response[@"status"] = @"cancelled";
        }
        BOOL truncated = readLogs(directory, response);
        response[@"truncated"] = @(truncated);
        if (truncated) response[@"log_path"] = guest;
        if (directory >= 0) { unlinkat(directory,"command.sh",0); close(directory); }
        @synchronized(self) { [runs removeObjectForKey:identifier]; }
        completion(response);
    });
}
+ (BOOL)cancelID:(NSString *)identifier {
    NovaShellRun *run; @synchronized(self) { run = runs[identifier]; }
    if (!run) return NO;
    @synchronized(run) { if (run.observedExit) return NO; run.cancelled = YES; dispatch_semaphore_signal(run.wake); }
    return YES;
}
+ (void)startJobWithRequestID:(NSString *)requestID command:(NSString *)command cwd:(NSString *)cwd environment:(NSDictionary<NSString *,NSString *> *)environment port:(NSInteger)port startup:(NSTimeInterval)startup completion:(void (^)(NSDictionary<NSString *,id> *))completion {
    dispatch_async(jobQueue, ^{ [self launchJobCommand:command cwd:cwd environment:environment port:port startup:startup released:0 requestID:requestID completion:completion]; });
}
// jobQueue only. Replies through [completion] on jobQueue. Waiting for the
// port runs off jobQueue, so a stop, a Space change or a newer start is never
// held up behind it. [released] is a port a job stopped just before this
// launch was serving.
+ (void)launchJobCommand:(NSString *)command cwd:(NSString *)cwd environment:(NSDictionary *)environment port:(NSInteger)port startup:(NSTimeInterval)startup released:(NSInteger)released requestID:(NSString *)requestID completion:(void (^)(NSDictionary *))completion {
    BOOL mounted; @synchronized(self) { mounted = mountedWorkspace != nil; }
    if (!mounted) { completion(jobFailure(@"Runtime unavailable.")); return; }
    NSString *replacedID = nil;
    NovaShellJob *replaced = currentJob;
    if (replaced) {
        killJob(replaced); retireJob(replaced); announceJobs();
        replacedID = replaced.jobID; released = replaced.port;
    }
    // Never a second copy beside processes that may still be running.
    if (!earlierCleared()) {
        NSMutableDictionary *response = jobFailure(@"The previous command could not be confirmed stopped and is still being cleaned up; nothing new was started. Try again in a moment.");
        if (replacedID) response[@"replaced_job_id"] = replacedID;
        completion(response); return;
    }
    // The job just stopped may still hold its own port for a moment; anything
    // else on it is refused at once.
    if (port > 0 && loopbackListening(port) && !(port == released && portFrees(port, 3))) {
        // Something else already answers there; a second server would fail to
        // bind and the URL would show the wrong page.
        NSMutableDictionary *response = jobFailure([NSString stringWithFormat:@"Port %ld is already in use.",(long)port]);
        if (replacedID) response[@"replaced_job_id"] = replacedID;
        completion(response); return;
    }
    NovaShellJob *job = NovaShellJob.new;
    NSString *token = NSUUID.UUID.UUIDString;
    job.jobID = [@"job-" stringByAppendingString:[token substringToIndex:8].lowercaseString];
    job.requestID = requestID;
    job.command = command; job.cwd = cwd; job.environment = environment; job.port = port;
    job.logPath = [@"/workspace/.nova/logs/" stringByAppendingString:token];
    job.done = dispatch_semaphore_create(0);
    job.directory = prepareLogs(token, command);
    if (job.directory < 0) { completion(jobFailure(@"Cannot create secure workspace execution logs.")); return; }
    uint64_t ownership = 0;
    __weak NovaShellJob *weakJob = job;
    job.pid = [ISHShellExecutor executeExecutable:@"/bin/sh" arguments:@[@"-c",wrapperFor(job.logPath, cwd)] environment:environment lineCallback:nil completion:^(ISHShellExecutionResult *value) {
        NovaShellJob *ended = weakJob;
        if (!ended) return;
        ended.exitCode = value.exitCode;
        // An exit whose descendants were not all confirmed gone is not clean.
        ended.cleared = value.error == ISHShellExecutorErrorNone;
        ended.exited = YES;
        dispatch_semaphore_signal(ended.done);
        dispatch_async(jobQueue, ^{
            // Until its start replies, that reply reads the logs and retires it.
            if (!ended.settled) return;
            BOOL wasCurrent = currentJob == ended;
            jobCleared(ended);
            retireJob(ended);
            if (wasCurrent) announceJobs();
        });
    } ownership:&ownership];
    job.ownership = ownership;
    if (job.pid <= 0) { retireJob(job); completion(jobFailure(@"Cannot start the command.")); return; }
    job.startedAt = NSDate.date;
    currentJob = job;
    announceJobs();
    // Its 30 minutes count from now, however long it takes to answer, in
    // wall time: the phone's sleep counts, as the shown expiry says.
    dispatch_after(dispatch_walltime(NULL, (int64_t)(NovaShellJobLifetime*NSEC_PER_SEC)), jobQueue, ^{
        NovaShellJob *expiring = weakJob;
        if (expiring && currentJob == expiring) { killJob(expiring); retireJob(expiring); announceJobs(); }
    });
    // Until the port answers (or a short settle without one), the process
    // exits, something stops it, or startup runs out.
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:port > 0 ? startup : MIN(startup, 3)];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL listening = NO;
        while (!job.exited && !job.stopping && deadline.timeIntervalSinceNow > 0) {
            if (port > 0 && (listening = loopbackListening(port))) break;
            usleep(100000);
        }
        // Probed here, off jobQueue, so a stop or a Space change never waits on it.
        BOOL exposed = listening && networkListening(port);
        dispatch_async(jobQueue, ^{
            job.settled = YES;
            NSMutableDictionary *response = [@{@"status":@"failed",@"stdout":@"",@"stderr":@"",@"exit_code":NSNull.null,@"truncated":@NO} mutableCopy];
            if (replacedID) response[@"replaced_job_id"] = replacedID;
            if (job.stopping) {
                // Stopped or replaced before it was ready.
                response[@"status"] = @"cancelled"; response[@"job_id"] = job.jobID;
            } else if (job.exited) {
                // It ended on its own: an ordinary result, nothing kept, unless
                // what it started could not be confirmed gone.
                response[@"truncated"] = @(readLogs(job.directory, response));
                response[@"status"] = jobCleared(job) ? @"completed" : @"outcome_unknown";
                response[@"exit_code"] = exitStatus(job.exitCode);
                retireJob(job);
                announceJobs();
            } else {
                job.ready = job.ready || port == 0 || listening;
                job.networkReachable = exposed;
                response[@"truncated"] = @(readLogs(job.directory, response));
                [response addEntriesFromDictionary:describeJob(job)];
                response[@"status"] = @"running";
                if (port > 0) response[@"listening"] = @(job.ready);
                if (port > 0) {
                    // A server that answers after this reply still gets its
                    // URL, and one reachable from the network later (slow to
                    // bind, or Wi-Fi joined afterwards) is still reported.
                    // Started only now, so it never races the reply; probes
                    // run here, never on jobQueue.
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                        BOOL ready = job.ready, reachable = job.networkReachable;
                        while (!job.exited && !job.stopping) {
                            if (!ready && loopbackListening(port)) {
                                ready = YES;
                                dispatch_async(jobQueue, ^{ if (currentJob == job && !job.ready) { job.ready = YES; announceJobs(); } });
                            }
                            if (ready) {
                                BOOL now = networkListening(port);
                                if (now != reachable) {
                                    reachable = now;
                                    dispatch_async(jobQueue, ^{ if (currentJob == job) { job.networkReachable = now; announceJobs(); } });
                                }
                            }
                            usleep(ready ? 5000000 : 500000);
                        }
                    });
                }
                response[@"expires_in_seconds"] = @((int)MAX(0, NovaShellJobLifetime + job.startedAt.timeIntervalSinceNow));
                announceJobs();
            }
            completion(response);
        });
    });
}
+ (void)stopJobID:(NSString *)jobID requestID:(NSString *)requestID completion:(void (^)(NSString *))completion {
    dispatch_async(jobQueue, ^{
        NovaShellJob *job = currentJob;
        BOOL match = job && (jobID == nil || [job.jobID isEqualToString:jobID]) && (requestID == nil || [job.requestID isEqualToString:requestID]);
        NSString *outcome = @"no_matching_job";
        if (match) {
            // Only a stop the person asked for offers the same command again.
            if (requestID == nil) lastStopped = job;
            BOOL cleared = killJob(job); retireJob(job); announceJobs();
            outcome = cleared ? @"stopped" : @"cleanup_unconfirmed";
        }
        if (completion) completion(outcome);
    });
}
+ (void)restartLastJobWithCompletion:(void (^)(NSDictionary<NSString *,id> *))completion {
    dispatch_async(jobQueue, ^{
        NovaShellJob *last = lastStopped;
        if (!last) { completion(jobFailure(@"Nothing to restart.")); return; }
        lastStopped = nil;
        // The browser inspect server of the call that started it closed with that
        // call; its address and token would point at nothing, or at another server.
        NSMutableDictionary *environment = [last.environment mutableCopy];
        for (NSString *key in last.environment) if ([key hasPrefix:@"NOVA_BROWSER_"]) [environment removeObjectForKey:key];
        [self launchJobCommand:last.command cwd:last.cwd environment:environment port:last.port startup:60 released:last.port requestID:nil completion:^(NSDictionary *response) {
            // A restart that did not come back can be tried again; one that
            // was stopped (a Space change, a newer start) cannot.
            NSString *status = response[@"status"];
            if (![status isEqual:@"running"] && ![status isEqual:@"cancelled"] && !lastStopped) lastStopped = last;
            completion(response);
        }];
    });
}
+ (void)stopAllJobs {
    dispatch_async(jobQueue, ^{
        NovaShellJob *job = currentJob;
        lastStopped = nil;
        if (job) { killJob(job); retireJob(job); announceJobs(); }
    });
}
+ (NSArray<NSDictionary<NSString *,id> *> *)jobs {
    @synchronized(NovaShellJob.class) { return jobSnapshot ?: @[]; }
}
@end
