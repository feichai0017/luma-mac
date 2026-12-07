#include "ProtectionPolicy.h"
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <string.h>

bool luma_candidate(const struct stat *file, uid_t user) {
    return file && user != 0 && file->st_uid == user && S_ISREG(file->st_mode)
        && (file->st_mode & 0111) != 0 && (file->st_mode & (S_ISUID | S_ISGID)) == 0
        && file->st_nlink == 1 && file->st_size >= 4 && file->st_size <= LUMA_FILE_CAP
        && (file->st_flags & SF_DATALESS) == 0;
}

bool luma_macho(const unsigned char header[4]) {
    uint32_t magic;
    memcpy(&magic, header, sizeof(magic));
    return magic == MH_MAGIC || magic == MH_CIGAM || magic == MH_MAGIC_64 || magic == MH_CIGAM_64
        || magic == FAT_MAGIC || magic == FAT_CIGAM || magic == FAT_MAGIC_64 || magic == FAT_CIGAM_64;
}

static bool same_time(struct timespec a, struct timespec b) {
    return a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec;
}

bool luma_same_evidence(const struct stat *a, const struct stat *b) {
    return a && b && a->st_dev == b->st_dev && a->st_ino == b->st_ino
        && a->st_uid == b->st_uid && a->st_gid == b->st_gid && a->st_mode == b->st_mode
        && a->st_nlink == b->st_nlink && a->st_size == b->st_size && a->st_flags == b->st_flags
        && same_time(a->st_birthtimespec, b->st_birthtimespec) && same_time(a->st_mtimespec, b->st_mtimespec)
        && same_time(a->st_ctimespec, b->st_ctimespec);
}

bool luma_should_deny(const struct stat *rule, const struct stat *target, uid_t executor, bool platform, bool timely) {
    return timely && !platform && luma_candidate(target, executor) && luma_same_evidence(rule, target);
}
