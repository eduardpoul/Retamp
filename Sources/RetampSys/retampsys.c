#include "retampsys.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/attr.h>
#include <sys/stat.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <mach/mach.h>
#include <mach/task_info.h>
#include <sys/sysctl.h>
#include <ctype.h>

#ifndef PROC_PIDREGIONPATHINFO2
#define PROC_PIDREGIONPATHINFO2 22   // vnode-backed regions only (xnu)
#endif

struct __attribute__((packed)) clone_out {
    uint32_t len;
    attribute_set_t returned;
    off_t private_size;
    uint64_t clone_id;
    uint32_t refcnt;
};

int retamp_clone_info_path(const char *path, retamp_clone_info *out) {
    struct attrlist al;
    memset(&al, 0, sizeof al);
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_RETURNED_ATTRS;
    al.forkattr = ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT;
    char buf[128];
    memset(buf, 0, sizeof buf);
    if (getattrlist(path, &al, buf, sizeof buf, FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW) != 0) return -1;
    struct clone_out *o = (struct clone_out *)buf;
    out->clone_id = o->clone_id;
    out->refcnt = o->refcnt;
    out->private_size = (int64_t)o->private_size;
    return 0;
}

static int add_id(retamp_file_id **arr, size_t *cnt, size_t *cap, uint64_t dev, uint64_t ino) {
    if (ino == 0) return 0;
    if (*cnt == *cap) {
        size_t ncap = *cap ? *cap * 2 : 1024;
        retamp_file_id *n = realloc(*arr, ncap * sizeof **arr);
        if (!n) return -1;
        *arr = n;
        *cap = ncap;
    }
    (*arr)[*cnt].dev = dev;
    (*arr)[*cnt].ino = ino;
    (*cnt)++;
    return 0;
}

long retamp_open_files(retamp_file_id **out) {
    *out = NULL;
    int n = proc_listallpids(NULL, 0);
    if (n <= 0) return -1;
    pid_t *pids = malloc(sizeof(pid_t) * (size_t)(n + 64));
    if (!pids) return -1;
    n = proc_listallpids(pids, (int)(sizeof(pid_t) * (size_t)(n + 64)));
    pid_t self = getpid();
    uid_t me = getuid();
    retamp_file_id *arr = NULL;
    size_t cnt = 0, cap = 0;
    struct proc_fdinfo *fds = NULL;
    size_t fdcap = 0;
    for (int i = 0; i < n; i++) {
        pid_t pid = pids[i];
        if (pid == self || pid <= 0) continue;
        struct proc_bsdshortinfo bi;
        if (proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bi, sizeof bi) != sizeof bi) continue;
        if (bi.pbsi_uid != me) continue;
        int sz = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
        if (sz > 0) {
            if ((size_t)sz > fdcap) {
                struct proc_fdinfo *nf = realloc(fds, (size_t)sz);
                if (nf) { fds = nf; fdcap = (size_t)sz; }
            }
            if ((size_t)sz <= fdcap) {
                sz = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, sz);
                int nfd = sz / (int)sizeof(struct proc_fdinfo);
                for (int k = 0; k < nfd; k++) {
                    if (fds[k].proc_fdtype != PROX_FDTYPE_VNODE) continue;
                    struct vnode_fdinfowithpath vi;
                    if (proc_pidfdinfo(pid, fds[k].proc_fd, PROC_PIDFDVNODEPATHINFO, &vi, sizeof vi) == sizeof vi)
                        add_id(&arr, &cnt, &cap, (uint32_t)vi.pvip.vip_vi.vi_stat.vst_dev, vi.pvip.vip_vi.vi_stat.vst_ino);
                }
            }
        }
        // Mapped files (dylibs, memory-mapped data): truncating one under a running program would crash it.
        uint64_t addr = 0;
        struct proc_regionwithpathinfo rp;
        int flavor = PROC_PIDREGIONPATHINFO2;
        for (int guard = 0; guard < 200000; guard++) {
            memset(&rp, 0, sizeof rp);
            int r = proc_pidinfo(pid, flavor, addr, &rp, sizeof rp);
            if (r != sizeof rp) {
                if (flavor == PROC_PIDREGIONPATHINFO2 && addr == 0 && errno == EINVAL) { flavor = PROC_PIDREGIONPATHINFO; continue; }
                break;
            }
            if (rp.prp_vip.vip_path[0])
                add_id(&arr, &cnt, &cap, (uint32_t)rp.prp_vip.vip_vi.vi_stat.vst_dev, rp.prp_vip.vip_vi.vi_stat.vst_ino);
            uint64_t next = rp.prp_prinfo.pri_address + rp.prp_prinfo.pri_size;
            if (next <= addr) break;
            addr = next;
        }
    }
    free(fds);
    free(pids);
    *out = arr;
    return (long)cnt;
}

struct __attribute__((packed)) crtime_out {
    uint32_t len;
    struct timespec crtime;
};

int retamp_get_crtime(const char *path, struct timespec *out) {
    struct attrlist al;
    memset(&al, 0, sizeof al);
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_CRTIME;
    struct crtime_out buf;
    if (getattrlist(path, &al, &buf, sizeof buf, FSOPT_NOFOLLOW) != 0) return -1;
    *out = buf.crtime;
    return 0;
}

int retamp_set_crtime_fd(int fd, struct timespec crtime) {
    struct attrlist al;
    memset(&al, 0, sizeof al);
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_CRTIME;
    return fsetattrlist(fd, &al, &crtime, sizeof crtime, 0);
}

int retamp_set_crtime_path(const char *path, struct timespec crtime) {
    struct attrlist al;
    memset(&al, 0, sizeof al);
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_CRTIME;
    return setattrlist(path, &al, &crtime, sizeof crtime, FSOPT_NOFOLLOW);
}

int retamp_process_running(const char *needle) {
    int n = proc_listallpids(NULL, 0);
    if (n <= 0) return 0;
    pid_t *pids = malloc(sizeof(pid_t) * (size_t)(n + 64));
    if (!pids) return 0;
    n = proc_listallpids(pids, (int)(sizeof(pid_t) * (size_t)(n + 64)));
    uid_t me = getuid();
    int found = 0;
    char name[2 * MAXCOMLEN + 1];
    for (int i = 0; i < n && !found; i++) {
        struct proc_bsdshortinfo bi;
        if (proc_pidinfo(pids[i], PROC_PIDT_SHORTBSDINFO, 0, &bi, sizeof bi) != sizeof bi) continue;
        if (bi.pbsi_uid != me) continue;
        if (proc_name(pids[i], name, sizeof name) > 0 && strstr(name, needle)) found = 1;
    }
    free(pids);
    return found;
}

uint64_t retamp_footprint(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.phys_footprint;
}

char *retamp_windows_processes(void) {
    int n = proc_listallpids(NULL, 0);
    if (n <= 0) return NULL;
    pid_t *pids = malloc(sizeof(pid_t) * (size_t)(n + 64));
    if (!pids) return NULL;
    n = proc_listallpids(pids, (int)(sizeof(pid_t) * (size_t)(n + 64)));
    uid_t me = getuid();
    int argmax = 0; size_t sz = sizeof argmax;
    int mib0[2] = {CTL_KERN, KERN_ARGMAX};
    if (sysctl(mib0, 2, &argmax, &sz, NULL, 0) != 0 || argmax <= 0) argmax = 1 << 18;
    char *args = malloc((size_t)argmax);
    size_t cap = 4096, len = 0;
    char *out = calloc(cap, 1);
    for (int i = 0; i < n && args && out; i++) {
        struct proc_bsdshortinfo bi;
        if (proc_pidinfo(pids[i], PROC_PIDT_SHORTBSDINFO, 0, &bi, sizeof bi) != sizeof bi || bi.pbsi_uid != me) continue;
        int mib[3] = {CTL_KERN, KERN_PROCARGS2, pids[i]};
        size_t alen = (size_t)argmax;
        if (sysctl(mib, 3, args, &alen, NULL, 0) != 0 || alen <= sizeof(int)) continue;
        char *p = args + sizeof(int), *end = args + alen;
        while (p < end && *p) p++;          // путь к исполняемому файлу
        while (p < end && !*p) p++;         // нули до argv[0]
        if (p >= end) continue;
        size_t l = strnlen(p, (size_t)(end - p));
        if (l < 5 || strcasecmp(p + l - 4, ".exe") != 0) continue;
        const char *base = p;
        for (const char *c = p; c < p + l; c++) if (*c == '\\' || *c == '/') base = c + 1;
        size_t bl = (size_t)(p + l - base);
        if (len + bl + 2 > cap) { cap = (cap + bl + 2) * 2; char *no = realloc(out, cap); if (!no) break; out = no; }
        for (size_t k = 0; k < bl; k++) out[len++] = (char)tolower((unsigned char)base[k]);
        out[len++] = '\n';
        out[len] = 0;
    }
    free(args);
    free(pids);
    return out;
}
