#pragma once
#include <stdint.h>
#include <sys/types.h>
#include <time.h>

// Clone family of a file on APFS: id shared by all clones, how many files share it,
// and how many bytes belong to this file alone.
typedef struct {
    uint64_t clone_id;
    uint32_t refcnt;
    int64_t private_size;
} tamp_clone_info;

int tamp_clone_info_path(const char *path, tamp_clone_info *out);

typedef struct {
    uint64_t dev;
    uint64_t ino;
} tamp_file_id;

// Every file that this user's processes (except this one) hold open or have mapped into memory.
// Returns the count and a malloc'd array in *out (free it), or -1.
long tamp_open_files(tamp_file_id **out);

// Birth time through getattrlist / fsetattrlist.
int tamp_get_crtime(const char *path, struct timespec *out);
int tamp_set_crtime_fd(int fd, struct timespec crtime);
int tamp_set_crtime_path(const char *path, struct timespec crtime);

// 1 if a process of this user whose name contains `needle` is running.
int tamp_process_running(const char *needle);

// Names (lower case, without folders) of this user's Windows programs running under Wine,
// one per line; malloc'd, free it. Wine writes the Windows path into argv[0].
char *tamp_windows_processes(void);

// Physical memory footprint of this process in bytes (what Activity Monitor shows as Memory).
uint64_t tamp_footprint(void);
