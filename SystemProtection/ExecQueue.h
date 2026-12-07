// The notification stream is consumed only by an explicitly opted-in local user.
// Keep a fixed-size in-memory queue with short renewable leases.
#import <Foundation/Foundation.h>
#import <EndpointSecurity/EndpointSecurity.h>
#import <pthread.h>
#import <Security/CSCommon.h>
#import <sys/param.h>
#import "ProtectionPolicy.h"

#define LUMA_SUBSCRIBERS 16
#define LUMA_PENDING 8
#define LUMA_SEEN 32
#define LUMA_LEASE (65ULL * NSEC_PER_SEC)

struct ExecSample { char path[MAXPATHLEN]; struct stat stamp; };
struct Inbox {
    uid_t user;
    uint64_t until, dropped;
    struct ExecSample queue[LUMA_PENDING];
    size_t head, count, nextSeen;
    struct stat seen[LUMA_SEEN];
};
static pthread_mutex_t inboxLock = PTHREAD_MUTEX_INITIALIZER;
static struct Inbox inboxes[LUMA_SUBSCRIBERS];

static struct Inbox *inboxFor(uid_t user, uint64_t now, bool create) {
    struct Inbox *empty = NULL;
    for (size_t i = 0; i < LUMA_SUBSCRIBERS; i++) {
        struct Inbox *box = &inboxes[i];
        if (box->user && box->until <= now) memset(box, 0, sizeof(*box));
        if (box->user == user) return box;
        if (!box->user && !empty) empty = box;
    }
    if (empty && create) { empty->user = user; return empty; }
    return NULL;
}

static void offerCandidate(const struct stat *st, uid_t user, es_string_token_t path, bool platform, uint32_t signingFlags) {
    if (platform || ((signingFlags & kSecCodeStatusValid) && !(signingFlags & kSecCodeSignatureAdhoc)) || !luma_candidate(st,user)
        || !path.data || path.length == 0 || path.length >= MAXPATHLEN || path.data[0] != '/' || memchr(path.data,0,path.length)) return;
    if (pthread_mutex_trylock(&inboxLock) != 0) return;
    struct Inbox *box = inboxFor(user,clock_gettime_nsec_np(CLOCK_UPTIME_RAW),false);
    if (box) {
        for (size_t i = 0; i < LUMA_SEEN; i++) if (luma_same_evidence(st,&box->seen[i])) { pthread_mutex_unlock(&inboxLock); return; }
        if (box->count == LUMA_PENDING) {
            box->head = (box->head + 1) % LUMA_PENDING; box->count--; box->dropped++;
        }
        struct ExecSample *sample = &box->queue[(box->head + box->count++) % LUMA_PENDING];
        memcpy(sample->path,path.data,path.length); sample->path[path.length] = 0; sample->stamp = *st;
        box->seen[box->nextSeen++ % LUMA_SEEN] = *st;
    }
    pthread_mutex_unlock(&inboxLock);
}

static NSData *takeCandidate(uid_t user, bool enabled, uint64_t *dropped, bool *registered) {
    struct ExecSample sample = {0};
    pthread_mutex_lock(&inboxLock);
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    struct Inbox *box = inboxFor(user,now,enabled);
    *registered = box != NULL && enabled;
    *dropped = 0;
    if (box && !enabled) { memset(box,0,sizeof(*box)); }
    else if (box) {
        box->until = now + LUMA_LEASE;
        *dropped = box->dropped;
        if (box->count) {
            sample = box->queue[box->head];
            memset(&box->queue[box->head],0,sizeof(sample));
            box->head = (box->head + 1) % LUMA_PENDING; box->count--;
        }
    }
    pthread_mutex_unlock(&inboxLock);
    if (!sample.path[0]) return [NSData data];
    NSString *path = [NSString stringWithUTF8String:sample.path];
    if (path == nil) return [NSData data];
    struct stat s = sample.stamp;
    NSDictionary *data = @{@"path":path, @"device":@(s.st_dev), @"inode":@(s.st_ino), @"size":@(s.st_size),
                           @"mtime":@(s.st_mtimespec.tv_sec), @"mtimeNanos":@(s.st_mtimespec.tv_nsec),
                           @"ctime":@(s.st_ctimespec.tv_sec), @"ctimeNanos":@(s.st_ctimespec.tv_nsec)};
    return [NSJSONSerialization dataWithJSONObject:data options:0 error:NULL] ?: [NSData data];
}
