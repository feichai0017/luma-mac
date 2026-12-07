#pragma once
#include <stdbool.h>
#include <sys/stat.h>
#include <unistd.h>

#define LUMA_RULE_CAP 256
#define LUMA_FILE_CAP (128LL * 1024 * 1024)
bool luma_candidate(const struct stat *file, uid_t user);
bool luma_same_evidence(const struct stat *first, const struct stat *second);
bool luma_should_deny(const struct stat *verified, const struct stat *target, uid_t executor, bool platform, bool timely);
bool luma_macho(const unsigned char header[4]);
