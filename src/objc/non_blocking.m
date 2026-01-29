/*
 * Non-Blocking Web Server - 非阻塞轮询 HTTP 服务器
 *
 * 这是 Rust 版本 src/bin/non_blocking.rs 的 Objective-C 实现
 *
 * 核心特性：
 * - 使用非阻塞 I/O（fcntl 设置 O_NONBLOCK）
 * - 单线程主动轮询所有连接
 * - 连接状态机：Read -> Write -> Flush
 * - 处理 EAGAIN/EWOULDBLOCK 错误
 *
 * 编译：
 *   clang -framework Foundation -fobjc-arc -o non_blocking_objc src/objc/non_blocking.m
 *
 * 运行：
 *   ./non_blocking_objc
 *
 * 测试：
 *   curl http://localhost:3000
 */

#import <Foundation/Foundation.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <string.h>

#define PORT 3000
#define BUFFER_SIZE 1024

// 连接状态枚举
typedef enum {
    ConnectionStateRead,
    ConnectionStateWrite,
    ConnectionStateFlush
} ConnectionState;

// 连接对象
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

        // 设置 server socket 为非阻塞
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

        NSLog(@"非阻塞服务器监听在 http://localhost:%d", PORT);

        NSMutableArray *connections = [NSMutableArray array];

        // 主循环：轮询所有连接
        while (1) {
            // 尝试接受新连接（非阻塞）
            struct sockaddr_in client_addr;
            socklen_t client_len = sizeof(client_addr);
            int client_fd = accept(server_fd, (struct sockaddr *)&client_addr, &client_len);

            if (client_fd >= 0) {
                // 设置为非阻塞
                fcntl(client_fd, F_SETFL, O_NONBLOCK);
                Connection *conn = [[Connection alloc] initWithFD:client_fd];
                [connections addObject:conn];
            } else if (errno != EAGAIN && errno != EWOULDBLOCK) {
                NSLog(@"accept() 失败: %s", strerror(errno));
            }

            // 轮询所有连接
            NSMutableArray *toRemove = [NSMutableArray array];

            for (Connection *conn in connections) {
                BOOL shouldRemove = NO;

                if (conn.state == ConnectionStateRead) {
                    // 非阻塞读取
                    while (1) {
                        ssize_t n = read(conn.fd, conn.request + conn.bytesRead,
                                       BUFFER_SIZE - conn.bytesRead);

                        if (n < 0) {
                            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                                break;  // 数据还未就绪，继续处理下一个连接
                            }
                            NSLog(@"read() 失败: %s", strerror(errno));
                            shouldRemove = YES;
                            break;
                        }

                        if (n == 0) {
                            NSLog(@"客户端断开");
                            shouldRemove = YES;
                            break;
                        }

                        conn.bytesRead += n;

                        // 检查是否读取完整
                        if (conn.bytesRead >= 4 &&
                            memcmp(conn.request + conn.bytesRead - 4, "\r\n\r\n", 4) == 0) {
                            // 转移到写状态
                            conn.state = ConnectionStateWrite;
                            break;
                        }

                        if (conn.bytesRead >= BUFFER_SIZE) {
                            NSLog(@"请求过大");
                            shouldRemove = YES;
                            break;
                        }
                    }
                }

                if (conn.state == ConnectionStateWrite && !shouldRemove) {
                    // 非阻塞写入
                    while (conn.bytesWritten < conn.responseLen) {
                        ssize_t n = write(conn.fd,
                                        conn.response + conn.bytesWritten,
                                        conn.responseLen - conn.bytesWritten);

                        if (n < 0) {
                            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                                break;
                            }
                            NSLog(@"write() 失败: %s", strerror(errno));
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
                    }
                }

                if (conn.state == ConnectionStateFlush && !shouldRemove) {
                    // Flush 完成，标记为移除
                    shouldRemove = YES;
                }

                if (shouldRemove) {
                    [toRemove addObject:conn];
                }
            }

            // 移除已完成的连接
            [connections removeObjectsInArray:toRemove];
        }

        close(server_fd);
    }
    return 0;
}
