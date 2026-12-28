// Host-only I/O fault injection. Never compiled into the Runner or app.
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int injected, pending_write = -1, sync_count;
static int target(int fd, const char *name) {
    const char *root = getenv("PEREGRINE_TRACE_FAULT_DIR");
    char path[PATH_MAX] = {0};
    int flags = fcntl(fd, F_GETFL);
    return root && flags >= 0 && (flags & O_ACCMODE) == O_WRONLY &&
        fcntl(fd, F_GETPATH, path) == 0 && strncmp(path, root, strlen(root)) == 0 &&
        strstr(path + strlen(root), name) != NULL;
}
static int mode(const char *name) {
    const char *value = getenv("PEREGRINE_TRACE_FAULT");
    return !injected && value && strcmp(value, name) == 0;
}
static void mark(void) {
    injected = 1;
    const char message[] = "PG_TRACE_STORAGE_FAULT_INJECTED\n";
    write(STDERR_FILENO, message, sizeof(message) - 1);
    errno = EIO;
}
static int faulty_close(int fd) {
    int hit = (mode("final_close") && target(fd, "/peregrine-observations-0002.jsonl")) ||
        (mode("rotate_close") && target(fd, "/peregrine-observations.jsonl")) ||
        (mode("manifest_close") && target(fd, "/peregrine-observations.manifest.json."));
    int result = close(fd);
    if(hit && result == 0) { mark(); return -1; }
    return result;
}
static int faulty_fsync(int fd) {
    int hit = mode("final_sync") && target(fd, "/peregrine-observations-0002.jsonl") && ++sync_count == 2;
    int result = fsync(fd);
    if(hit && result == 0) { mark(); return -1; }
    return result;
}
static ssize_t faulty_write(int fd, const void *bytes, size_t count) {
    if(pending_write == fd && mode("partial_write")) { pending_write = -1; mark(); return -1; }
    if(mode("partial_write") && target(fd, "/peregrine-observations-0002.jsonl") && count > 1) {
        ssize_t written = write(fd, bytes, count / 2);
        if(written > 0) pending_write = fd;
        return written;
    }
    return write(fd, bytes, count);
}
__attribute__((used)) static struct { const void *replacement; const void *original; }
interposition[] __attribute__((section("__DATA,__interpose"))) = {
    {(void *)faulty_close, (void *)close}, {(void *)faulty_fsync, (void *)fsync}, {(void *)faulty_write, (void *)write}
};
