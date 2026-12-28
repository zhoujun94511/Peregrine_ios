#import "PGCommandServer.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

static const NSUInteger PGCommandRequestLimit = 65536;
static const NSUInteger PGCommandQueueLimit = 64;

@interface PGCommandServer ()
@property (nonatomic, assign) NSInteger port;
@property (atomic, assign) int listenSocket;
@property (nonatomic, assign) int wakeReadFD;
@property (nonatomic, assign) int wakeWriteFD;
@property (nonatomic, strong) NSThread *thread;
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *pending;
@property (atomic, assign) BOOL running;
@property (nonatomic, assign) BOOL loopActive;
@property (nonatomic, assign) NSUInteger generation;
@property (nonatomic, strong) dispatch_semaphore_t loopDoneSem;
@end

@implementation PGCommandServer

- (instancetype)initWithPort:(NSInteger)port
{
    self = [super init];
    if(self != nil)
    {
        _port = port;
        _listenSocket = -1;
        _wakeReadFD = -1;
        _wakeWriteFD = -1;
        _lock = [[NSLock alloc] init];
        _pending = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc
{
    [self stop];
}

- (BOOL)start
{
    if(self.port <= 0)
    {
        return NO;
    }
    if(self.port > 65535)
    {
        NSLog(@"command port %ld out of range, not listening", (long)self.port);
        return NO;
    }
    [self.lock lock];
    if(self.running || self.loopActive)
    {
        [self.lock unlock];
        return NO;
    }
    [self.lock unlock];
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if(fd < 0)
    {
        return NO;
    }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_port = htons((uint16_t)self.port);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if(bind(fd, (struct sockaddr *)&address, sizeof(address)) != 0 || listen(fd, 4) != 0)
    {
        NSLog(@"command port %ld not listening: %s", (long)self.port, strerror(errno));
        close(fd);
        return NO;
    }
    int wake[2] = {-1, -1};
    if(pipe(wake) != 0)
    {
        close(fd);
        return NO;
    }
    fcntl(wake[0], F_SETFL, O_NONBLOCK);
    fcntl(wake[1], F_SETFL, O_NONBLOCK);
    NSUInteger gen = 0;
    [self.lock lock];
    if(self.running || self.loopActive)
    {
        [self.lock unlock];
        close(fd);
        close(wake[0]);
        close(wake[1]);
        return NO;
    }
    self.generation += 1;
    gen = self.generation;
    self.listenSocket = fd;
    self.wakeReadFD = wake[0];
    self.wakeWriteFD = wake[1];
    self.running = YES;
    self.loopActive = YES;
    self.loopDoneSem = dispatch_semaphore_create(0);
    __weak typeof(self) weakSelf = self;
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        [weakSelf acceptLoopForGeneration:@(gen)];
    }];
    self.thread = thread;
    [self.lock unlock];
    [thread start];
    return YES;
}

- (NSDictionary *)takeCommand
{
    [self.lock lock];
    NSDictionary *command = self.pending.firstObject;
    if(command != nil)
    {
        [self.pending removeObjectAtIndex:0];
    }
    [self.lock unlock];
    return command;
}

- (NSDictionary *)takeCommandWithActs:(NSArray<NSString *> *)acts
{
    NSMutableSet<NSString *> *wanted = [NSMutableSet set];
    for(NSString *act in acts) [wanted addObject:act.uppercaseString];
    [self.lock lock];
    NSDictionary *found = nil;
    for(NSDictionary *command in self.pending)
    {
        id act = command[@"act"];
        if([act isKindOfClass:[NSString class]] && [wanted containsObject:[(NSString *)act uppercaseString]])
        {
            found = command;
            break;
        }
    }
    if(found != nil) [self.pending removeObject:found];
    [self.lock unlock];
    return found;
}

- (void)stop
{
    int fdToClose = -1;
    int wakeReadToClose = -1;
    int wakeWriteToClose = -1;
    dispatch_semaphore_t waitSem = nil;
    NSThread *loopThread = nil;
    [self.lock lock];
    self.running = NO;
    if(self.loopActive)
    {
        // Wake poll() via the non-blocking self-pipe while holding self.lock so acceptLoop
        // cannot close wakeWriteFD or listenSocket concurrently (avoids FD reuse races).
        if(self.wakeWriteFD >= 0)
        {
            uint8_t byte = 1;
            (void)write(self.wakeWriteFD, &byte, 1);
        }
        if(self.listenSocket >= 0)
        {
            shutdown(self.listenSocket, SHUT_RDWR);
        }
        waitSem = self.loopDoneSem;
        loopThread = self.thread;
    }
    else
    {
        if(self.listenSocket >= 0)
        {
            fdToClose = self.listenSocket;
            self.listenSocket = -1;
        }
        if(self.wakeReadFD >= 0)
        {
            wakeReadToClose = self.wakeReadFD;
            self.wakeReadFD = -1;
        }
        if(self.wakeWriteFD >= 0)
        {
            wakeWriteToClose = self.wakeWriteFD;
            self.wakeWriteFD = -1;
        }
    }
    [self.lock unlock];
    if(fdToClose >= 0)
    {
        shutdown(fdToClose, SHUT_RDWR);
        close(fdToClose);
    }
    if(wakeReadToClose >= 0) close(wakeReadToClose);
    if(wakeWriteToClose >= 0) close(wakeWriteToClose);
    if(waitSem != nil && loopThread != nil && ![NSThread.currentThread isEqual:loopThread])
    {
        dispatch_semaphore_wait(waitSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)));
    }
}

- (void)acceptLoopForGeneration:(NSNumber *)generationNumber
{
    NSUInteger myGeneration = generationNumber.unsignedIntegerValue;
    int fd = -1;
    int wakeRead = -1;
    [self.lock lock];
    if(self.generation == myGeneration)
    {
        fd = self.listenSocket;
        wakeRead = self.wakeReadFD;
    }
    [self.lock unlock];
    while(self.running && fd >= 0)
    {
        struct pollfd fds[2];
        fds[0].fd = fd;
        fds[0].events = POLLIN;
        fds[0].revents = 0;
        nfds_t count = 1;
        if(wakeRead >= 0)
        {
            fds[1].fd = wakeRead;
            fds[1].events = POLLIN;
            fds[1].revents = 0;
            count = 2;
        }
        int ready = poll(fds, count, 1000);
        if(!self.running)
        {
            break;
        }
        if(ready <= 0)
        {
            if(ready < 0 && errno != EINTR)
            {
                usleep(100 * 1000);
            }
            continue;
        }
        if(count == 2 && (fds[1].revents & (POLLIN | POLLHUP | POLLERR)))
        {
            break;
        }
        if(fds[0].revents & (POLLERR | POLLHUP | POLLNVAL))
        {
            break;
        }
        if(!(fds[0].revents & POLLIN))
        {
            continue;
        }
        int client = accept(fd, NULL, NULL);
        if(client < 0)
        {
            if(!self.running)
            {
                break;
            }
            // Errors such as EMFILE repeat at once; without a pause this loop takes a whole core.
            if(errno != EINTR && errno != ECONNABORTED)
            {
                usleep(100 * 1000);
            }
            continue;
        }
        @autoreleasepool
        {
            // A client that hangs up before the reply would otherwise raise SIGPIPE and end the test run.
            int noSignal = 1;
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, sizeof(noSignal));
            @try {
                [self readClient:client];
            } @catch (NSException *exception) {
                NSLog(@"command request dropped %@", exception.reason ?: exception.name);
            }
            close(client);
        }
    }
    int fdToClose = -1;
    int wakeReadToClose = -1;
    int wakeWriteToClose = -1;
    dispatch_semaphore_t doneSem = nil;
    [self.lock lock];
    if(self.generation == myGeneration)
    {
        self.loopActive = NO;
        self.thread = nil;
        doneSem = self.loopDoneSem;
        self.loopDoneSem = nil;
        if(self.listenSocket >= 0)
        {
            fdToClose = self.listenSocket;
            self.listenSocket = -1;
        }
        if(self.wakeReadFD >= 0)
        {
            wakeReadToClose = self.wakeReadFD;
            self.wakeReadFD = -1;
        }
        if(self.wakeWriteFD >= 0)
        {
            wakeWriteToClose = self.wakeWriteFD;
            self.wakeWriteFD = -1;
        }
    }
    [self.lock unlock];
    if(fdToClose >= 0) close(fdToClose);
    if(wakeReadToClose >= 0) close(wakeReadToClose);
    if(wakeWriteToClose >= 0) close(wakeWriteToClose);
    if(doneSem != nil) dispatch_semaphore_signal(doneSem);
}

- (void)readClient:(int)client
{
    struct timeval wait = {2, 0};
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait));
    setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof(wait));
    NSData *separator = [@"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *data = [NSMutableData data];
    uint8_t buffer[1024];
    while(data.length < PGCommandRequestLimit)
    {
        ssize_t count = read(client, buffer, sizeof(buffer));
        if(count < 0 && errno == EINTR)
        {
            continue;
        }
        if(count <= 0)
        {
            return;
        }
        [data appendBytes:buffer length:(NSUInteger)count];
        NSRange split = [data rangeOfData:separator options:0 range:NSMakeRange(0, data.length)];
        if(split.location == NSNotFound)
        {
            continue;
        }
        NSString *header = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, split.location)] encoding:NSUTF8StringEncoding];
        NSInteger length = 0;
        for(NSString *line in [header componentsSeparatedByString:@"\r\n"])
        {
            if([line.lowercaseString hasPrefix:@"content-length:"])
            {
                length = [[line substringFromIndex:@"content-length:".length] integerValue];
            }
        }
        NSUInteger bodyStart = split.location + split.length;
        if(length < 0 || bodyStart + (NSUInteger)length > PGCommandRequestLimit)
        {
            [self reply:client status:@"400 Bad Request" body:@"{\"result\":false}\n"];
            return;
        }
        if(data.length < bodyStart + (NSUInteger)length)
        {
            continue;
        }
        NSData *body = [data subdataWithRange:NSMakeRange(bodyStart, (NSUInteger)length)];
        id json = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
        BOOL queued = NO;
        if([json isKindOfClass:[NSDictionary class]])
        {
            [self.lock lock];
            if(self.pending.count < PGCommandQueueLimit)
            {
                [self.pending addObject:json];
                queued = YES;
            }
            [self.lock unlock];
        }
        [self reply:client status:queued ? @"200 OK" : @"400 Bad Request" body:queued ? @"{\"result\":true}\n" : @"{\"result\":false}\n"];
        return;
    }
    [self reply:client status:@"400 Bad Request" body:@"{\"result\":false}\n"];
}

- (void)reply:(int)client status:(NSString *)status body:(NSString *)body
{
    NSData *payload = [body dataUsingEncoding:NSUTF8StringEncoding];
    NSString *head = [NSString stringWithFormat:@"HTTP/1.1 %@\r\nContent-Type: application/json\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n", status, (unsigned long)payload.length];
    NSMutableData *bytes = [[head dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [bytes appendData:payload];
    send(client, bytes.bytes, bytes.length, 0);
}

@end
