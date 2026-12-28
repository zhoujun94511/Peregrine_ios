#import "PGStubServer.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdatomic.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

static const NSUInteger PGStubServerDefaultMaxBodyBytes = 1024 * 1024;
static const NSUInteger PGStubServerDefaultMaxConcurrentClients = 16;
static const NSUInteger PGStubServerMaxHeaderBytes = 16 * 1024;
static const int PGStubServerSocketTimeoutSeconds = 5;
static const NSUInteger PGStubServerMaxKeepAliveRequests = 64;
static char PGStubServerQueueKey;

static NSString *PGStubHTTPStatusText(NSInteger statusCode)
{
    switch(statusCode)
    {
        case 200: return @"OK";
        case 400: return @"Bad Request";
        case 404: return @"Not Found";
        case 405: return @"Method Not Allowed";
        case 413: return @"Payload Too Large";
        case 503: return @"Service Unavailable";
        case 504: return @"Gateway Timeout";
        default: return @"Internal Server Error";
    }
}

static BOOL PGStubWriteAll(int fd, const void *bytes, size_t length)
{
    const uint8_t *cursor = (const uint8_t *)bytes;
    size_t remaining = length;
    while(remaining > 0)
    {
        ssize_t written = send(fd, cursor, remaining, 0);
        if(written < 0)
        {
            if(errno == EINTR) continue;
            return NO;
        }
        if(written == 0) return NO;
        cursor += (size_t)written;
        remaining -= (size_t)written;
    }
    return YES;
}

@implementation PGStubServer
{
    dispatch_queue_t _serverQueue;
    dispatch_queue_t _clientQueue;
    dispatch_source_t _acceptSource;
    dispatch_semaphore_t _acceptCloseSem;
    int _listenFD;
    uint16_t _boundPort;
    BOOL _running;
    PGStubServerRequestHandler _handler;
    _Atomic NSInteger _activeClients;
    _Atomic NSInteger _generation;
}

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _serverQueue = dispatch_queue_create("peregrine.stub.server", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(_serverQueue, &PGStubServerQueueKey, (__bridge void *)self, NULL);
        _clientQueue = dispatch_queue_create("peregrine.stub.clients", DISPATCH_QUEUE_CONCURRENT);
        _listenFD = -1;
        _maxBodyBytes = PGStubServerDefaultMaxBodyBytes;
        _maxConcurrentClients = PGStubServerDefaultMaxConcurrentClients;
        atomic_init(&_activeClients, 0);
        atomic_init(&_generation, 0);
    }
    return self;
}

- (void)runOnServerQueueSync:(dispatch_block_t)block
{
    if(dispatch_get_specific(&PGStubServerQueueKey) == (__bridge void *)self)
    {
        block();
    }
    else
    {
        dispatch_sync(_serverQueue, block);
    }
}

- (void)dealloc
{
    [self stop];
}

- (BOOL)isRunning
{
    __block BOOL active = NO;
    [self runOnServerQueueSync:^{
        active = self->_running;
    }];
    return active;
}

- (uint16_t)boundPort
{
    __block uint16_t port = 0;
    [self runOnServerQueueSync:^{
        port = self->_boundPort;
    }];
    return port;
}

- (void)setRequestHandler:(nullable PGStubServerRequestHandler)handler
{
    [self runOnServerQueueSync:^{
        self->_handler = [handler copy];
    }];
}

- (BOOL)startOnPort:(NSInteger)port error:(NSError * _Nullable * _Nullable)error
{
    if(port < 0 || port > 65535)
    {
        if(error != NULL)
        {
            *error = [NSError errorWithDomain:@"PGStubServer" code:EINVAL userInfo:@{NSLocalizedDescriptionKey: @"invalid port"}];
        }
        return NO;
    }
    __block dispatch_semaphore_t prevCloseSem = nil;
    if(dispatch_get_specific(&PGStubServerQueueKey) != (__bridge void *)self)
    {
        [self runOnServerQueueSync:^{
            prevCloseSem = self->_acceptCloseSem;
            self->_acceptCloseSem = nil;
            [self stopLocked];
        }];
        if(prevCloseSem != nil)
        {
            dispatch_semaphore_wait(prevCloseSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)));
        }
    }
    __block BOOL started = NO;
    __block NSError *startError = nil;
    [self runOnServerQueueSync:^{
        [self stopLocked];
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if(fd < 0)
        {
            startError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:@{NSLocalizedDescriptionKey: @(strerror(errno))}];
            return;
        }
        int yes = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
        int flags = fcntl(fd, F_GETFL, 0);
        if(flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);

        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_len = sizeof(addr);
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        addr.sin_port = htons((uint16_t)port);

        if(bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(fd, 16) != 0)
        {
            int err = errno;
            close(fd);
            startError = [NSError errorWithDomain:NSPOSIXErrorDomain code:err userInfo:@{NSLocalizedDescriptionKey: @(strerror(err))}];
            return;
        }
        socklen_t len = sizeof(addr);
        if(getsockname(fd, (struct sockaddr *)&addr, &len) == 0)
        {
            self->_boundPort = ntohs(addr.sin_port);
        }
        self->_listenFD = fd;
        self->_running = YES;

        dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, self->_serverQueue);
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(source, ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if(strongSelf == nil) return;
            [strongSelf acceptPendingLocked];
        });
        dispatch_semaphore_t closeSem = dispatch_semaphore_create(0);
        dispatch_source_set_cancel_handler(source, ^{
            close(fd);
            dispatch_semaphore_signal(closeSem);
        });
        self->_acceptCloseSem = closeSem;
        self->_acceptSource = source;
        dispatch_resume(source);
        started = YES;
    }];
    if(!started && error != NULL) *error = startError;
    return started;
}

- (void)stop
{
    __block dispatch_semaphore_t prevCloseSem = nil;
    [self runOnServerQueueSync:^{
        prevCloseSem = self->_acceptCloseSem;
        self->_acceptCloseSem = nil;
        [self stopLocked];
    }];
    if(prevCloseSem != nil && dispatch_get_specific(&PGStubServerQueueKey) == NULL)
    {
        dispatch_semaphore_wait(prevCloseSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)));
    }
}

- (void)stopLocked
{
    atomic_fetch_add(&_generation, 1);
    _running = NO;
    _boundPort = 0;
    if(_acceptSource != nil)
    {
        dispatch_source_cancel(_acceptSource);
        _acceptSource = nil;
        _listenFD = -1;
    }
    else if(_listenFD >= 0)
    {
        close(_listenFD);
        _listenFD = -1;
    }
}

- (void)acceptPendingLocked
{
    if(_listenFD < 0 || !_running) return;
    PGStubServerRequestHandler handler = _handler;
    NSUInteger maxBody = self.maxBodyBytes > 0 ? self.maxBodyBytes : PGStubServerDefaultMaxBodyBytes;
    NSInteger maxClients = (NSInteger)(self.maxConcurrentClients > 0 ? self.maxConcurrentClients : PGStubServerDefaultMaxConcurrentClients);
    while(YES)
    {
        struct sockaddr_in peer;
        socklen_t peerLen = sizeof(peer);
        int clientFD = accept(_listenFD, (struct sockaddr *)&peer, &peerLen);
        if(clientFD < 0)
        {
            if(errno == EINTR) continue;
            if(errno == EMFILE || errno == ENFILE) usleep(50000);
            break;
        }
        int cflags = fcntl(clientFD, F_GETFL, 0);
        if(cflags >= 0) fcntl(clientFD, F_SETFL, cflags & ~O_NONBLOCK);
        int yes = 1;
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
        struct timeval tv = {PGStubServerSocketTimeoutSeconds, 0};
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

        NSInteger current = atomic_fetch_add(&_activeClients, 1) + 1;
        if(current > maxClients)
        {
            atomic_fetch_sub(&_activeClients, 1);
            __weak typeof(self) weakSelf = self;
            dispatch_async(_clientQueue, ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if(strongSelf != nil)
                {
                    struct timeval fast = {1, 0};
                    setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &fast, sizeof(fast));
                    [strongSelf sendStatus:503 jsonObject:@{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32000), @"message": @"too many concurrent clients"}} keepAlive:NO onFD:clientFD];
                }
                close(clientFD);
            });
            continue;
        }

        NSInteger generation = atomic_load(&_generation);
        __weak typeof(self) weakSelf = self;
        dispatch_async(_clientQueue, ^{
            @autoreleasepool
            {
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if(strongSelf == nil)
                {
                    close(clientFD);
                    return;
                }
                @try
                {
                    [strongSelf handleClientFD:clientFD handler:handler maxBodyBytes:maxBody generation:generation];
                }
                @catch (NSException *exception)
                {
                    NSLog(@"stub server client exception: %@", exception.reason ?: exception.name);
                    close(clientFD);
                }
                @finally
                {
                    atomic_fetch_sub(&strongSelf->_activeClients, 1);
                }
            }
        });
    }
}

- (BOOL)sendStatus:(NSInteger)statusCode jsonObject:(NSDictionary *)jsonObject keepAlive:(BOOL)keepAlive onFD:(int)fd
{
    NSData *payload = nil;
    if(jsonObject != nil && [NSJSONSerialization isValidJSONObject:jsonObject])
    {
        payload = [NSJSONSerialization dataWithJSONObject:jsonObject options:0 error:nil];
    }
    if(payload == nil)
    {
        payload = [@"{\"jsonrpc\":\"2.0\",\"id\":0,\"error\":{\"code\":-32603,\"message\":\"internal error\"}}" dataUsingEncoding:NSUTF8StringEncoding];
    }
    NSString *header = [NSString stringWithFormat:
        @"HTTP/1.1 %ld %@\r\n"
        @"Content-Type: application/json; charset=utf-8\r\n"
        @"Content-Length: %lu\r\n"
        @"Connection: %@\r\n"
        @"%@\r\n",
        (long)statusCode,
        PGStubHTTPStatusText(statusCode),
        (unsigned long)payload.length,
        keepAlive ? @"keep-alive" : @"close",
        keepAlive ? @"Keep-Alive: timeout=4, max=32\r\n" : @""];
    NSData *headerData = [header dataUsingEncoding:NSUTF8StringEncoding];
    if(!PGStubWriteAll(fd, headerData.bytes, headerData.length))
    {
        return NO;
    }
    return PGStubWriteAll(fd, payload.bytes, payload.length);
}

static BOOL PGStubPollReadable(int fd, _Atomic(NSInteger) *generationPtr, NSInteger expectedGeneration, int timeoutSeconds)
{
    int remainingMs = timeoutSeconds * 1000;
    while(remainingMs > 0)
    {
        if(atomic_load(generationPtr) != expectedGeneration) return NO;
        int slice = remainingMs < 250 ? remainingMs : 250;
        struct pollfd pfd;
        pfd.fd = fd;
        pfd.events = POLLIN;
        pfd.revents = 0;
        int rc = poll(&pfd, 1, slice);
        if(rc > 0) return YES;
        if(rc < 0 && errno != EINTR) return NO;
        remainingMs -= slice;
    }
    return NO;
}

- (void)handleClientFD:(int)fd handler:(nullable PGStubServerRequestHandler)handler maxBodyBytes:(NSUInteger)maxBodyBytes generation:(NSInteger)generation
{
    NSMutableData *buffer = [NSMutableData dataWithCapacity:4096];
    uint8_t chunk[4096];
    NSData *headerSeparator = [NSData dataWithBytes:"\r\n\r\n" length:4];

    for(NSUInteger handled = 0; handled < PGStubServerMaxKeepAliveRequests; handled++)
    {
        if(atomic_load(&_generation) != generation)
        {
            break;
        }
        CFAbsoluteTime reqDeadline = CFAbsoluteTimeGetCurrent() + (double)((handled > 0 && buffer.length == 0) ? PGStubServerSocketTimeoutSeconds : PGStubServerSocketTimeoutSeconds);
        NSRange sepRange = [buffer rangeOfData:headerSeparator options:0 range:NSMakeRange(0, buffer.length)];
        while(sepRange.location == NSNotFound)
        {
            if(buffer.length >= PGStubServerMaxHeaderBytes)
            {
                [self sendStatus:400 jsonObject:@{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32600), @"message": @"header too large"}} keepAlive:NO onFD:fd];
                close(fd);
                return;
            }
            int remaining = (int)ceil(reqDeadline - CFAbsoluteTimeGetCurrent());
            if(remaining <= 0 || !PGStubPollReadable(fd, &_generation, generation, remaining))
            {
                close(fd);
                return;
            }
            ssize_t n = recv(fd, chunk, sizeof(chunk), 0);
            if(n < 0)
            {
                if(errno == EINTR) continue;
                close(fd);
                return;
            }
            if(n == 0)
            {
                close(fd);
                return;
            }
            if(buffer.length == 0 && handled > 0)
            {
                // First byte of a keep-alive request arrived: grant full request deadline for the body.
                reqDeadline = CFAbsoluteTimeGetCurrent() + (double)PGStubServerSocketTimeoutSeconds;
            }
            [buffer appendBytes:chunk length:(NSUInteger)n];
            sepRange = [buffer rangeOfData:headerSeparator options:0 range:NSMakeRange(0, buffer.length)];
        }

        NSData *headerBytes = [buffer subdataWithRange:NSMakeRange(0, sepRange.location)];
        NSString *headerText = [[NSString alloc] initWithData:headerBytes encoding:NSISOLatin1StringEncoding];
        NSArray<NSString *> *lines = [headerText componentsSeparatedByString:@"\r\n"];
        NSArray<NSString *> *requestLine = lines.count > 0 ? [lines.firstObject componentsSeparatedByString:@" "] : @[];
        if(requestLine.count < 2)
        {
            [self sendStatus:400 jsonObject:@{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32600), @"message": @"invalid request line"}} keepAlive:NO onFD:fd];
            close(fd);
            return;
        }
        NSString *method = [requestLine[0] uppercaseString];
        NSString *rawPath = requestLine[1];
        NSString *path = [rawPath componentsSeparatedByString:@"?"].firstObject ?: @"/";
        NSString *version = requestLine.count >= 3 ? [requestLine[2] uppercaseString] : @"HTTP/1.1";

        NSInteger contentLength = 0;
        BOOL invalidContentLength = NO;
        BOOL unsupportedChunked = NO;
        BOOL hasOriginHeader = NO;
        BOOL invalidHostHeader = NO;
        BOOL keepAlive = [version isEqualToString:@"HTTP/1.1"];
        for(NSUInteger idx = 1; idx < lines.count; idx++)
        {
            NSString *line = lines[idx];
            NSRange colon = [line rangeOfString:@":"];
            if(colon.location == NSNotFound) continue;
            NSString *name = [[[line substringToIndex:colon.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] lowercaseString];
            NSString *val = [[[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] lowercaseString];
            if([name isEqualToString:@"content-length"])
            {
                NSScanner *scanner = [NSScanner scannerWithString:val];
                long long parsed = -1;
                if(![scanner scanLongLong:&parsed] || !scanner.isAtEnd || parsed < 0)
                {
                    invalidContentLength = YES;
                }
                else
                {
                    contentLength = (NSInteger)parsed;
                }
            }
            else if([name isEqualToString:@"transfer-encoding"] && [val containsString:@"chunked"])
            {
                unsupportedChunked = YES;
            }
            else if([name isEqualToString:@"origin"] && val.length > 0)
            {
                hasOriginHeader = YES;
            }
            else if([name isEqualToString:@"host"] && val.length > 0)
            {
                BOOL isLoopbackHost = [val isEqualToString:@"127.0.0.1"] ||
                                      [val hasPrefix:@"127.0.0.1:"] ||
                                      [val isEqualToString:@"localhost"] ||
                                      [val hasPrefix:@"localhost:"] ||
                                      [val isEqualToString:@"[::1]"] ||
                                      [val hasPrefix:@"[::1]:"];
                if(!isLoopbackHost) invalidHostHeader = YES;
            }
            else if([name isEqualToString:@"connection"])
            {
                if([val containsString:@"close"]) keepAlive = NO;
                else if([val containsString:@"keep-alive"]) keepAlive = YES;
            }
        }

        if(hasOriginHeader || invalidHostHeader)
        {
            [self sendStatus:403 jsonObject:@{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32600), @"message": @"forbidden origin or host"}} keepAlive:NO onFD:fd];
            close(fd);
            return;
        }

        if(unsupportedChunked)
        {
            [self sendStatus:400 jsonObject:@{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32600), @"message": @"chunked transfer-encoding not supported"}} keepAlive:NO onFD:fd];
            close(fd);
            return;
        }
        if(invalidContentLength)
        {
            [self sendStatus:400 jsonObject:@{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32600), @"message": @"invalid content-length"}} keepAlive:NO onFD:fd];
            close(fd);
            return;
        }
        if((NSUInteger)contentLength > maxBodyBytes)
        {
            [self sendStatus:413 jsonObject:@{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32600), @"message": @"request too large"}} keepAlive:NO onFD:fd];
            close(fd);
            return;
        }

        NSUInteger bodyOffset = sepRange.location + sepRange.length;
        NSUInteger needed = bodyOffset + (NSUInteger)contentLength;
        while(buffer.length < needed)
        {
            int remaining = (int)ceil(reqDeadline - CFAbsoluteTimeGetCurrent());
            if(remaining <= 0 || !PGStubPollReadable(fd, &_generation, generation, remaining))
            {
                close(fd);
                return;
            }
            ssize_t n = recv(fd, chunk, sizeof(chunk), 0);
            if(n < 0)
            {
                if(errno == EINTR) continue;
                close(fd);
                return;
            }
            if(n == 0)
            {
                close(fd);
                return;
            }
            [buffer appendBytes:chunk length:(NSUInteger)n];
        }

        NSData *body = contentLength > 0
            ? [buffer subdataWithRange:NSMakeRange(bodyOffset, (NSUInteger)contentLength)]
            : [NSData data];
        [buffer replaceBytesInRange:NSMakeRange(0, needed) withBytes:NULL length:0];

        if(![method isEqualToString:@"POST"])
        {
            BOOL sent = [self sendStatus:405 jsonObject:@{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32600), @"message": @"method not allowed"}} keepAlive:NO onFD:fd];
            (void)sent;
            close(fd);
            return;
        }
        if(![path isEqualToString:@"/"] && ![path isEqualToString:@"/view"])
        {
            BOOL sent = [self sendStatus:404 jsonObject:@{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32601), @"message": @"not found"}} keepAlive:keepAlive onFD:fd];
            if(!sent || !keepAlive) break;
            continue;
        }
        if(handler == nil)
        {
            [self sendStatus:503 jsonObject:@{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32000), @"message": @"stub unavailable"}} keepAlive:NO onFD:fd];
            close(fd);
            return;
        }

        dispatch_semaphore_t replyGate = dispatch_semaphore_create(0);
        __block NSInteger replyStatus = 200;
        __block NSDictionary *replyJSON = nil;
        __block BOOL replied = NO;
        NSLock *replyLock = [[NSLock alloc] init];
        handler(path, body, ^(NSInteger statusCode, NSDictionary *jsonObject) {
            [replyLock lock];
            if(!replied)
            {
                replied = YES;
                replyStatus = statusCode;
                replyJSON = jsonObject;
                dispatch_semaphore_signal(replyGate);
            }
            [replyLock unlock];
        });

        long waited = dispatch_semaphore_wait(replyGate, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PGStubServerSocketTimeoutSeconds * NSEC_PER_SEC)));
        if(waited != 0)
        {
            [replyLock lock];
            replied = YES;
            [replyLock unlock];
            id rpcID = @0;
            if(body.length > 0)
            {
                id parsed = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
                if([parsed isKindOfClass:[NSDictionary class]] && parsed[@"id"] != nil)
                {
                    rpcID = parsed[@"id"];
                }
            }
            [self sendStatus:504 jsonObject:@{@"jsonrpc": @"2.0", @"id": rpcID, @"error": @{@"code": @(-32001), @"message": @"request timeout"}} keepAlive:NO onFD:fd];
            close(fd);
            return;
        }

        BOOL sent = [self sendStatus:replyStatus jsonObject:replyJSON keepAlive:keepAlive onFD:fd];
        if(!sent || !keepAlive) break;
    }
    close(fd);
}

@end
