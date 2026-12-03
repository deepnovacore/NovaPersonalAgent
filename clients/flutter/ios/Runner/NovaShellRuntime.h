#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
/// Posted on the main queue whenever the kept job starts, stops or exits;
/// userInfo[@"jobs"] is the current list (zero or one entries).
extern NSNotificationName const NovaShellJobsChangedNotification;
/// A kept job is stopped this long after it started.
extern NSTimeInterval const NovaShellJobLifetime;
@interface NovaShellRuntime : NSObject
+ (BOOL)prepareArchive:(NSString *)archive root:(NSString *)root workspace:(NSString *)workspace error:(NSError **)error;
+ (void)executeID:(NSString *)identifier command:(NSString *)command cwd:(NSString *)cwd environment:(NSDictionary<NSString *, NSString *> *)environment timeout:(NSTimeInterval)timeout completion:(void (^)(NSDictionary<NSString *, id> *))completion;
+ (BOOL)cancelID:(NSString *)identifier;

/// Runs command as the one kept job, replacing any current one. Waits until
/// `port` (when > 0) accepts connections on loopback, the command exits, the
/// job is stopped, or `startup` runs out (at most 3 s without a port), without
/// holding up stops meanwhile. Replies `running` with the job (its `url` only
/// once the port answered), `completed` if the command already ended,
/// `cancelled` if it was stopped first, `outcome_unknown` if it ended but its
/// processes could not be confirmed gone, or `failed`. `requestID` names the
/// request so that a stop for it never reaches a later job.
+ (void)startJobWithRequestID:(nullable NSString *)requestID command:(NSString *)command cwd:(NSString *)cwd environment:(NSDictionary<NSString *, NSString *> *)environment port:(NSInteger)port startup:(NSTimeInterval)startup completion:(void (^)(NSDictionary<NSString *, id> *))completion;
/// Stops the kept job when it matches `jobID` and `requestID` (nil matches
/// any). Replies `stopped`, `no_matching_job`, or `cleanup_unconfirmed` when
/// its processes could not be confirmed gone.
+ (void)stopJobID:(nullable NSString *)jobID requestID:(nullable NSString *)requestID completion:(nullable void (^)(NSString *outcome))completion;
/// Starts again the job most recently stopped by the person (stopJobID with
/// no requestID). A restart that fails can be tried again.
+ (void)restartLastJobWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion;
+ (void)stopAllJobs;
+ (NSArray<NSDictionary<NSString *, id> *> *)jobs;
@end
NS_ASSUME_NONNULL_END
