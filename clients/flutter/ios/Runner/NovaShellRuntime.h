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
/// `port` (when > 0) accepts connections on loopback, the command exits, or
/// `startup` runs out (at most 3 s without a port). Replies `running` with the
/// job, or `completed` if the command already ended, or `failed`.
+ (void)startJobWithCommand:(NSString *)command cwd:(NSString *)cwd environment:(NSDictionary<NSString *, NSString *> *)environment port:(NSInteger)port startup:(NSTimeInterval)startup completion:(void (^)(NSDictionary<NSString *, id> *))completion;
/// Stops the kept job (nil: whichever is running). Replies whether one matched.
+ (void)stopJobID:(nullable NSString *)jobID completion:(nullable void (^)(BOOL stopped))completion;
/// Starts again the job most recently stopped by stopJobID:.
+ (void)restartLastJobWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion;
+ (void)stopAllJobs;
+ (NSArray<NSDictionary<NSString *, id> *> *)jobs;
@end
NS_ASSUME_NONNULL_END
