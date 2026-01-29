/*
 * GCD Web Server - 基于 Grand Central Dispatch 的异步 HTTP 服务器
 *
 * 这是现代 Objective-C 的异步服务器实现，使用 macOS/iOS 原生的 GCD 框架
 * 对应 Rust 版本的 tokio.rs
 *
 * 核心特性：
 * - 使用 dispatch_source 处理 socket 事件（类似 kqueue，但更高层）
 * - 异步非阻塞 I/O
 * - 使用 GCD 队列管理并发
 * - 支持优雅关闭（SIGINT 处理）
 *
 * 编译：
 *   clang -framework Foundation -fobjc-arc -o gcd_objc src/objc/gcd.m
 *
 * 运行：
 *   ./gcd_objc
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
#include <signal.h>
#include <stdatomic.h>

#define PORT 3000
#define BUFFER_SIZE 1024

// 全局连接计数器（用于优雅关闭）
static _Atomic int activeConnections = 0;

// 处理单个客户端连接
void handle_client(int client_fd, dispatch_queue_t queue) {
    atomic_fetch_add(&activeConnections, 1);

    // 设置为非阻塞
    fcntl(client_fd, F_SETFL, O_NONBLOCK);

    __block uint8_t *request = calloc(BUFFER_SIZE, 1);
    __block size_t bytesRead = 0;

    // 创建读取 dispatch source
    dispatch_source_t readSource = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_READ, client_fd, 0, queue);

    dispatch_source_set_event_handler(readSource, ^{
        while (1) {
            ssize_t n = read(client_fd, request + bytesRead, BUFFER_SIZE - bytesRead);

            if (n < 0) {
                if (errno == EAGAIN || errno == EWOULDBLOCK) {
                    return;  // 等待更多数据
                }
                NSLog(@"read() 失败: %s", strerror(errno));
                dispatch_source_cancel(readSource);
                return;
            }

            if (n == 0) {
                // 客户端断开
                dispatch_source_cancel(readSource);
                return;
            }

            bytesRead += n;

            // 检查是否接收完整请求
            if (bytesRead >= 4 && memcmp(request + bytesRead - 4, "\r\n\r\n", 4) == 0) {
                // 取消读取，开始写入响应
                dispatch_source_cancel(readSource);

                const char *response =
                    "HTTP/1.1 200 OK\r\n"
                    "Content-Length: 12\r\n"
                    "Connection: close\r\n"
                    "\r\n"
                    "Hello world!";

                size_t responseLen = strlen(response);
                __block size_t bytesWritten = 0;

                // 创建写入 dispatch source
                dispatch_source_t writeSource = dispatch_source_create(
                    DISPATCH_SOURCE_TYPE_WRITE, client_fd, 0, queue);

                dispatch_source_set_event_handler(writeSource, ^{
                    while (bytesWritten < responseLen) {
                        ssize_t n = write(client_fd, response + bytesWritten,
                                        responseLen - bytesWritten);

                        if (n < 0) {
                            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                                return;
                            }
                            dispatch_source_cancel(writeSource);
                            return;
                        }

                        if (n == 0) {
                            dispatch_source_cancel(writeSource);
                            return;
                        }

                        bytesWritten += n;
                    }

                    // 写入完成
                    dispatch_source_cancel(writeSource);
                });

                dispatch_source_set_cancel_handler(writeSource, ^{
                    close(client_fd);
                    free(request);
                    atomic_fetch_sub(&activeConnections, 1);
                });

                dispatch_resume(writeSource);
                return;
            }

            if (bytesRead >= BUFFER_SIZE) {
                NSLog(@"请求过大");
                dispatch_source_cancel(readSource);
                return;
            }
        }
    });

    dispatch_source_set_cancel_handler(readSource, ^{
        // 如果在读取阶段取消，释放资源
        close(client_fd);
        free(request);
        atomic_fetch_sub(&activeConnections, 1);
    });

    dispatch_resume(readSource);
}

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

        NSLog(@"GCD 异步服务器监听在 http://localhost:%d", PORT);

        dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);

        // 创建 accept dispatch source
        dispatch_source_t acceptSource = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_READ, server_fd, 0, queue);

        dispatch_source_set_event_handler(acceptSource, ^{
            while (1) {
                struct sockaddr_in client_addr;
                socklen_t client_len = sizeof(client_addr);
                int client_fd = accept(server_fd, (struct sockaddr *)&client_addr, &client_len);

                if (client_fd < 0) {
                    if (errno == EAGAIN || errno == EWOULDBLOCK) {
                        break;
                    }
                    NSLog(@"accept() 失败: %s", strerror(errno));
                    break;
                }

                // 异步处理新连接
                handle_client(client_fd, queue);
            }
        });

        dispatch_resume(acceptSource);

        // 处理 SIGINT（Ctrl+C）实现优雅关闭
        dispatch_source_t sigintSource = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, queue);

        dispatch_source_set_event_handler(sigintSource, ^{
            NSLog(@"\n收到 SIGINT，开始优雅关闭...");
            NSLog(@"当前活跃连接数: %d", atomic_load(&activeConnections));

            // 停止接受新连接
            dispatch_source_cancel(acceptSource);

            // 等待最多 30 秒让现有连接完成
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), queue, ^{
                NSLog(@"超时，强制退出。剩余连接: %d", atomic_load(&activeConnections));
                exit(0);
            });

            // 轮询检查所有连接是否完成
            dispatch_async(queue, ^{
                while (atomic_load(&activeConnections) > 0) {
                    usleep(100000);  // 100ms
                }
                NSLog(@"所有连接已完成，优雅退出");
                exit(0);
            });
        });

        signal(SIGINT, SIG_IGN);  // 忽略默认的 SIGINT 处理
        dispatch_resume(sigintSource);

        // 运行 main dispatch loop
        dispatch_main();
    }
    return 0;
}
