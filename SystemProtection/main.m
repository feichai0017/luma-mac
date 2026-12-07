#import <Foundation/Foundation.h>
#import <EndpointSecurity/EndpointSecurity.h>
#import <CommonCrypto/CommonDigest.h>
#import <bsm/libbsm.h>
#import <mach/mach_time.h>
#import <pthread.h>
#import <stdatomic.h>
#import "ProtectionPolicy.h"
#import "ExecQueue.h"

@protocol LumaProtectionIPC
- (void)statusWithReply:(void (^)(int32_t, uint64_t, uint64_t, uint64_t, uint64_t))reply;
- (void)addEvidence:(NSFileHandle *)file digest:(NSData *)digest reply:(void (^)(BOOL))reply;
- (void)armSelfTest:(NSFileHandle *)file digest:(NSData *)digest reply:(void (^)(BOOL))reply;
- (void)clearWithReply:(void (^)(BOOL))reply;
- (void)takeCandidateWhileEnabled:(BOOL)enabled reply:(void (^)(NSData *, uint64_t, BOOL))reply;
@end

struct Rule { bool occupied; struct stat snapshot; int pin; uint64_t testID; };
static struct Rule rules[LUMA_RULE_CAP];
static uint64_t testSequence; // Accessed under ruleLock.
static pthread_mutex_t ruleLock = PTHREAD_MUTEX_INITIALIZER;
static _Atomic uint64_t evaluated, blocked, misses;
static es_client_t *client;
static _Atomic int32_t serviceState = -1;
static uint64_t lastAttempt, deadlineMargin;
static dispatch_queue_t administration, verification;
static dispatch_semaphore_t availableVerifier;

static bool enoughTime(const es_message_t *msg) {
    const uint64_t now = mach_absolute_time();
    return msg->deadline > now && msg->deadline - now > deadlineMargin;
}

static void handleEvent(es_client_t *sender, const es_message_t *message) {
    if (message->event_type == ES_EVENT_TYPE_NOTIFY_EXEC) {
        const es_process_t *target = message->event.exec.target;
        if (!target->executable->path_truncated) offerCandidate(&target->executable->stat, audit_token_to_euid(target->audit_token),
            target->executable->path, target->is_platform_binary, target->codesigning_flags);
        return;
    }
    if (message->event_type != ES_EVENT_TYPE_AUTH_EXEC) return;
    bool deny = false;
    const es_process_t *target = message->event.exec.target;
    if (enoughTime(message) && !target->is_platform_binary && pthread_mutex_trylock(&ruleLock) == 0) {
        const uid_t user = audit_token_to_euid(target->audit_token);
        const struct stat *file = &target->executable->stat;
        for (size_t i = 0; i < LUMA_RULE_CAP; i++) {
            if (rules[i].occupied && luma_should_deny(&rules[i].snapshot, file, user, false, true)) {
                deny = true;
                break;
            }
        }
        pthread_mutex_unlock(&ruleLock);
    }
    deny = deny && enoughTime(message);
    es_respond_result_t result = es_respond_auth_result(sender, message, deny ? ES_AUTH_RESULT_DENY : ES_AUTH_RESULT_ALLOW, false);
    if (result == ES_RESPOND_RESULT_SUCCESS) {
        atomic_fetch_add(&evaluated, 1);
        if (deny) atomic_fetch_add(&blocked, 1);
    } else {
        atomic_fetch_add(&misses, 1);
    }
}

// All ES client lifecycle operations run on administration. A fresh status query can
// recover after the user grants FDA. Nothing is subscribed during early boot.
static void connectES(void) {
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (client || (lastAttempt && now - lastAttempt < 10ULL * NSEC_PER_SEC)) return;
    lastAttempt = now;
    es_client_t *pending = NULL;
    es_new_client_result_t state = es_new_client(&pending, ^(es_client_t *sender, const es_message_t *message) {
        handleEvent(sender, message);
    });
    if (state != ES_NEW_CLIENT_RESULT_SUCCESS) { serviceState = (int32_t)state; return; }
    const es_event_type_t events[] = {ES_EVENT_TYPE_AUTH_EXEC, ES_EVENT_TYPE_NOTIFY_EXEC};
    if (es_subscribe(pending, events, 2) != ES_RETURN_SUCCESS) {
        es_delete_client(pending);
        serviceState = -2;
        return;
    }
    client = pending;
    serviceState = 0;
}

static bool verifyBytes(int fd, NSData *expected, uid_t owner, struct stat *verified) {
    struct stat before, after;
    if (expected.length != CC_SHA256_DIGEST_LENGTH || fstat(fd, &before) || !luma_candidate(&before, owner)) return false;
    const int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || (flags & O_ACCMODE) != O_RDONLY) return false;
    unsigned char header[4];
    if (pread(fd, header, sizeof(header), 0) != sizeof(header) || !luma_macho(header)) return false;
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    uint8_t buffer[65536];
    for (off_t offset = 0; offset < before.st_size; ) {
        ssize_t count = pread(fd, buffer, (size_t)MIN((off_t)sizeof(buffer), before.st_size-offset), offset);
        if (count <= 0) return false;
        CC_SHA256_Update(&context, buffer, (CC_LONG)count);
        offset += count;
    }
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    if (memcmp(digest, expected.bytes, sizeof(digest)) != 0 || fstat(fd, &after) || !luma_same_evidence(&before, &after)) return false;
    *verified = after;
    return true;
}

@interface ClientSession : NSObject <LumaProtectionIPC>
@property uid_t owner;
@end

@implementation ClientSession
- (void)statusWithReply:(void (^)(int32_t, uint64_t, uint64_t, uint64_t, uint64_t))reply {
    dispatch_async(administration, ^{
        connectES();
        uint64_t count = 0;
        pthread_mutex_lock(&ruleLock);
        for (size_t i = 0; i < LUMA_RULE_CAP; i++) if (rules[i].occupied && rules[i].snapshot.st_uid == self.owner) count++;
        pthread_mutex_unlock(&ruleLock);
        reply(serviceState, atomic_load(&evaluated), atomic_load(&blocked), count, atomic_load(&misses));
    });
}
- (void)addEvidence:(NSFileHandle *)file digest:(NSData *)digest reply:(void (^)(BOOL))reply {
    [self addFile:file digest:digest temporary:NO reply:reply];
}
- (void)armSelfTest:(NSFileHandle *)file digest:(NSData *)digest reply:(void (^)(BOOL))reply {
    [self addFile:file digest:digest temporary:YES reply:reply];
}
- (void)addFile:(NSFileHandle *)file digest:(NSData *)digest temporary:(BOOL)temporary reply:(void (^)(BOOL))reply {
    if (atomic_load(&serviceState) != 0 || dispatch_semaphore_wait(availableVerifier, DISPATCH_TIME_NOW) != 0) { reply(NO); return; }
    dispatch_async(verification, ^{
        struct stat snapshot;
        BOOL added = NO;
        if (verifyBytes(file.fileDescriptor, digest, self.owner, &snapshot)) {
            pthread_mutex_lock(&ruleLock);
            size_t slot = LUMA_RULE_CAP;
            for (size_t i = 0; i < LUMA_RULE_CAP; i++) {
                if (rules[i].occupied && rules[i].snapshot.st_dev == snapshot.st_dev &&
                    rules[i].snapshot.st_ino == snapshot.st_ino && rules[i].snapshot.st_uid == self.owner) { slot = i; break; }
                if (!rules[i].occupied && slot == LUMA_RULE_CAP) slot = i;
            }
            if (slot < LUMA_RULE_CAP && !(temporary && rules[slot].occupied)) {
                // Retain a read descriptor so this inode cannot be recycled while its rule is live.
                int pin = fcntl(file.fileDescriptor, F_DUPFD_CLOEXEC, 0);
                if (pin >= 0) {
                    if (rules[slot].occupied) close(rules[slot].pin);
                    uint64_t testID = temporary ? ++testSequence : 0;
                    rules[slot] = (struct Rule){true, snapshot, pin, testID};
                    if (temporary) {
                        // Release the pin even when the testing application exits or loses its connection.
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), verification, ^{
                            pthread_mutex_lock(&ruleLock);
                            if (rules[slot].occupied && rules[slot].testID == testID) {
                                close(rules[slot].pin);
                                rules[slot].occupied = false;
                            }
                            pthread_mutex_unlock(&ruleLock);
                        });
                    }
                    added = YES;
                }
            }
            pthread_mutex_unlock(&ruleLock);
        }
        dispatch_semaphore_signal(availableVerifier);
        reply(added);
    });
}
- (void)takeCandidateWhileEnabled:(BOOL)enabled reply:(void (^)(NSData *, uint64_t, BOOL))reply {
    dispatch_async(administration, ^{
        uint64_t dropped; bool registered;
        NSData *data = takeCandidate(self.owner,enabled && atomic_load(&serviceState) == 0,&dropped,&registered);
        reply(data,dropped,registered);
    });
}
- (void)clearWithReply:(void (^)(BOOL))reply {
    dispatch_async(verification, ^{
        pthread_mutex_lock(&ruleLock);
        for (size_t i = 0; i < LUMA_RULE_CAP; i++) {
            if (rules[i].occupied && rules[i].snapshot.st_uid == self.owner) {
                close(rules[i].pin);
                rules[i].occupied = false;
            }
        }
        pthread_mutex_unlock(&ruleLock);
        reply(YES);
    });
}
@end

@interface ExtensionListener : NSObject <NSXPCListenerDelegate>
@end
@implementation ExtensionListener
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    if (connection.effectiveUserIdentifier == 0) return NO;
    ClientSession *session = [[ClientSession alloc] init];
    session.owner = connection.effectiveUserIdentifier;
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(LumaProtectionIPC)];
    connection.exportedObject = session;
    [connection resume];
    return YES;
}
@end

int main(void) {
    @autoreleasepool {
        NSString *team = [NSBundle.mainBundle objectForInfoDictionaryKey:@"LumaSigningTeam"];
        NSString *name = [NSBundle.mainBundle objectForInfoDictionaryKey:@"NSEndpointSecurityMachServiceName"];
        if (!team || team.length != 10 || [team rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"] invertedSet]].location != NSNotFound || !name.length) return 2;
        mach_timebase_info_data_t timebase;
        if (mach_timebase_info(&timebase) != KERN_SUCCESS || !timebase.numer) return 2;
        deadlineMargin = 5ULL * NSEC_PER_MSEC * timebase.denom / timebase.numer;
        administration = dispatch_queue_create("org.lumaworkbench.es.admin", DISPATCH_QUEUE_SERIAL);
        verification = dispatch_queue_create("org.lumaworkbench.es.verify", DISPATCH_QUEUE_SERIAL);
        availableVerifier = dispatch_semaphore_create(1);
        dispatch_async(administration, ^{ connectES(); });
        __attribute__((objc_precise_lifetime)) NSXPCListener *listener = [[NSXPCListener alloc] initWithMachServiceName:name];
        NSString *requirement = [NSString stringWithFormat:@"anchor apple generic and identifier \"org.lumaworkbench.DailyMac\" and certificate leaf[subject.OU] = \"%@\"", team];
        [listener setConnectionCodeSigningRequirement:requirement];
        __attribute__((objc_precise_lifetime)) ExtensionListener *delegate = [ExtensionListener new];
        listener.delegate = delegate;
        [listener resume];
        [[NSRunLoop currentRunLoop] run];
        (void)delegate; (void)listener;
    }
    return 0;
}
