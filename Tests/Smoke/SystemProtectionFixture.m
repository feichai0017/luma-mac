// An anonymous connection exercises the real production listener, without registering a service or creating an ES client.
#import <EndpointSecurity/EndpointSecurity.h>
#define es_new_client(...) (abort(), ES_NEW_CLIENT_RESULT_ERR_INTERNAL)
#define main luma_fake_service_main
#import "../../SystemProtection/main.m"
#undef main

static NSXPCListener *fixtureListener;
static ExtensionListener *fixtureDelegate;
void *luma_fixture_endpoint(void) {
    (void)handleEvent; // The fixture never receives kernel events.
    administration = dispatch_queue_create("fixture.admin", DISPATCH_QUEUE_SERIAL);
    verification = dispatch_queue_create("fixture.verify", DISPATCH_QUEUE_SERIAL);
    availableVerifier = dispatch_semaphore_create(1);
    serviceState = 0; // match the wire format of a subscribed test policy
    client = (es_client_t *)1; // prevent trying to subscribe in the isolated fixture
    fixtureListener = [NSXPCListener anonymousListener];
    fixtureDelegate = [ExtensionListener new];
    fixtureListener.delegate = fixtureDelegate;
    [fixtureListener resume];
    return (void *)CFBridgingRetain(fixtureListener.endpoint);
}
int luma_fixture_matches(int fd, int kind) {
    struct stat target;
    if (fstat(fd, &target)) return -1;
    if (kind == 3) target.st_ctimespec.tv_nsec ^= 1;
    pthread_mutex_lock(&ruleLock);
    int hits = 0;
    for (size_t i = 0; i < LUMA_RULE_CAP; i++) {
        if (rules[i].occupied && luma_should_deny(&rules[i].snapshot, &target, kind == 1 ? getuid()+1 : getuid(), kind == 2, kind != 4)) hits++;
    }
    pthread_mutex_unlock(&ruleLock);
    return hits;
}
void luma_fixture_offer(int fd, int variant) {
    struct stat s;
    char path[MAXPATHLEN] = {0};
    if (fstat(fd,&s) || fcntl(fd,F_GETPATH,path)) abort();
    size_t n = strlen(path);
    offerCandidate(&s, variant == 1 ? getuid()+1 : getuid(), (es_string_token_t){.data=path,.length=n},
                   variant == 2, variant == 3 ? kSecCodeStatusValid : kSecCodeSignatureAdhoc);
}
void luma_fixture_expire(void) {
    pthread_mutex_lock(&inboxLock);
    for (size_t i = 0; i < LUMA_SUBSCRIBERS; i++) if (inboxes[i].user) inboxes[i].until = 1;
    pthread_mutex_unlock(&inboxLock);
}
