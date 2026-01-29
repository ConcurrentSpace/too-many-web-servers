/*
 * Multiplexed Web Server - 基于 kqueue 的多路复用 HTTP 服务器
 *
 * 这是 Rust 版本 src/bin/multiplexed.rs 的 Objective-C 实现
 *
 * 核心特性：
 * - 使用 kqueue 进行 I/O 事件多路复用（macOS 的 epoll 等价物）
 * - 事件驱动：仅处理就绪的连接
 * - 单线程高效处理数千个并发连接
 * - 连接状态机：Read -> Write -> Flush
 *
 * 编译：
 *   clang -framework Foundation -fobjc-arc -o multiplexed_objc src/objc/multiplexed.m
 *
 * 运行：
 *   ./multiplexed_objc
 *
 * 测试：
 *   curl http://localhost:3000
 */

#import <Foundation/Foundation.h>
#include <sys/socket.h>
#include <sys/event.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <string.h>

#define PORT 3000
#define BUFFER_SIZE 1024
#define MAX_EVENTS 1024

typedef enum {
    ConnectionStateRead,
    ConnectionStateWrite,
    ConnectionStateFlush
} ConnectionState;

@interface Connection : NSObject
@property int fd;
@property ConnectionState state;
@property uint8_t *request;
@property size_t bytesRead;
@property const char *response;
@property size_t responseLen;
@property size_t bytesWritten;
@end

@implementation Connection

- (instancetype)initWithFD:(int)fd {
    if (self = [super init]) {
        _fd = fd;
        _state = ConnectionStateRead;
        _request = calloc(BUFFER_SIZE, 1);
        _bytesRead = 0;
        _response = "HTTP/1.1 200 OK\r\n"
                    "Content-Length: 12\r\n"
                    "Connection: close\r\n"
                    "\r\n"
                    "Hello world!";
        _responseLen = strlen(_response);
        _bytesWritten = 0;
    }
    return self;
}

- (void)dealloc {
    free(_request);
    close(_fd);
}

@end

int main(int argc, const char * argv[]) {
    @autoreleasepool {
        int server_fd = socket(AF_INET, SOCK_STREAM, 0);
        if (server_fd < 0) {
            NSLog(@"socket() 失败: %s", strerror(errno));
            return 1;
        }

        int optval = 1;
        setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR, &optval, sizeof(optval));
        fcntl(server_fd, F_SETFL, O_NONBLOCK);

        struct sockaddr_in server_addr;
        memset(&server_addr, 0, sizeof(server_addr));
        server_addr.sin_family = AF_INET;
        server_addr.sin_addr.s_addr = inet_addr("127.0.0.1");
        server_addr.sin_port = htons(PORT);

        if (bind(server_fd, (struct sockaddr *)&server_addr, sizeof(server_addr)) < 0) {
            NSLog(@"bind() 失败: %s", strerror(errno));
            close(server_fd);
            return 1;
        }

        if (listen(server_fd, 128) < 0) {
            NSLog(@"listen() 失败: %s", strerror(errno));
            close(server_fd);
            return 1;
        }

        // 创建 kqueue
        int kq = kqueue();
        if (kq < 0) {
            NSLog(@"kqueue() 失败: %s", strerror(errno));
            close(server_fd);
            return 1;
        }

        // 注册 server socket 到 kqueue
        struct kevent kev;
        EV_SET(&kev, server_fd, EVFILT_READ, EV_ADD, 0, 0, NULL);
        if (kevent(kq, &kev, 1, NULL, 0, NULL) < 0) {
            NSLog(@"kevent() 注册失败: %s", strerror(errno));
            close(kq);
            close(server_fd);
            return 1;
        }

        NSLog(@"kqueue 多路复用服务器监听在 http://localhost:%d", PORT);

        NSMutableDictionary *connections = [NSMutableDictionary dictionary];

        // 主循环：等待事件
        while (1) {
            struct kevent events[MAX_EVENTS];
            int nev = kevent(kq, NULL, 0, events, MAX_EVENTS, NULL);

            if (nev < 0) {
                NSLog(@"kevent() 等待失败: %s", strerror(errno));
                break;
            }

            for (int i = 0; i < nev; i++) {
                int fd = (int)events[i].ident;

                // 是 listener 就绪
                if (fd == server_fd) {
                    struct sockaddr_in client_addr;
                    socklen_t client_len = sizeof(client_addr);
                    int client_fd = accept(server_fd, (struct sockaddr *)&client_addr, &client_len);

                    if (client_fd >= 0) {
                        fcntl(client_fd, F_SETFL, O_NONBLOCK);

                        // 注册到 kqueue
                        struct kevent client_kev;
                        EV_SET(&client_kev, client_fd, EVFILT_READ | EVFILT_WRITE, EV_ADD, 0, 0, NULL);
                        kevent(kq, &client_kev, 1, NULL, 0, NULL);

                        Connection *conn = [[Connection alloc] initWithFD:client_fd];
                        connections[@(client_fd)] = conn;
                    }
                    continue;
                }

                // 处理客户端连接
                Connection *conn = connections[@(fd)];
                if (!conn) continue;

                BOOL shouldRemove = NO;

                if (conn.state == ConnectionStateRead) {
                    while (1) {
                        ssize_t n = read(conn.fd, conn.request + conn.bytesRead,
                                       BUFFER_SIZE - conn.bytesRead);

                        if (n < 0) {
                            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                            shouldRemove = YES;
                            break;
                        }
                        if (n == 0) {
                            shouldRemove = YES;
                            break;
                        }

                        conn.bytesRead += n;

                        if (conn.bytesRead >= 4 &&
                            memcmp(conn.request + conn.bytesRead - 4, "\r\n\r\n", 4) == 0) {
                            conn.state = ConnectionStateWrite;
                            break;
                        }
                    }
                }

                if (conn.state == ConnectionStateWrite && !shouldRemove) {
                    while (conn.bytesWritten < conn.responseLen) {
                        ssize_t n = write(conn.fd,
                                        conn.response + conn.bytesWritten,
                                        conn.responseLen - conn.bytesWritten);

                        if (n < 0) {
                            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                            shouldRemove = YES;
                            break;
                        }
                        if (n == 0) {
                            shouldRemove = YES;
                            break;
                        }

                        conn.bytesWritten += n;
                    }

                    if (conn.bytesWritten == conn.responseLen) {
                        conn.state = ConnectionStateFlush;
                        shouldRemove = YES;
                    }
                }

                if (shouldRemove) {
                    [connections removeObjectForKey:@(fd)];
                }
            }
        }

        close(kq);
        close(server_fd);
    }
    return 0;
}
