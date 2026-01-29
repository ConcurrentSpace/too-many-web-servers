/*
 * Multithreaded Web Server - 多线程 HTTP 服务器
 *
 * 这是 Rust 版本 src/bin/multithreaded.rs 的 Objective-C 实现
 *
 * 核心特性：
 * - 使用 pthread 为每个连接创建新线程
 * - 支持多个并发连接
 * - 每个连接在独立线程中处理（阻塞I/O）
 * - 主线程持续 accept 新连接
 *
 * 编译：
 *   clang -framework Foundation -fobjc-arc -o multithreaded_objc src/objc/multithreaded.m
 *
 * 运行：
 *   ./multithreaded_objc
 *
 * 测试：
 *   curl http://localhost:3000
 */

#import <Foundation/Foundation.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <pthread.h>

#define PORT 3000
#define BUFFER_SIZE 1024

// 线程函数：处理单个客户端连接
void* handle_connection(void* arg) {
    int client_fd = (int)(intptr_t)arg;
    uint8_t request[BUFFER_SIZE];
    size_t bytes_read = 0;

    // 循环读取 HTTP 请求，直到遇到 \r\n\r\n
    while (1) {
        ssize_t n = read(client_fd, request + bytes_read, BUFFER_SIZE - bytes_read);

        if (n < 0) {
            NSLog(@"read() 失败: %s", strerror(errno));
            close(client_fd);
            return NULL;
        }

        if (n == 0) {
            NSLog(@"客户端意外断开连接");
            close(client_fd);
            return NULL;
        }

        bytes_read += n;

        if (bytes_read >= 4 &&
            memcmp(request + bytes_read - 4, "\r\n\r\n", 4) == 0) {
            break;
        }

        if (bytes_read >= BUFFER_SIZE) {
            NSLog(@"请求过大");
            close(client_fd);
            return NULL;
        }
    }

    // 打印 HTTP 请求
    NSString *requestStr = [[NSString alloc] initWithBytes:request
                                                    length:bytes_read
                                                  encoding:NSUTF8StringEncoding];
    NSLog(@"%@", requestStr);

    // HTTP 响应
    const char *response =
        "HTTP/1.1 200 OK\r\n"
        "Content-Length: 12\r\n"
        "Connection: close\r\n"
        "\r\n"
        "Hello world!";

    size_t response_len = strlen(response);
    size_t bytes_written = 0;

    while (bytes_written < response_len) {
        ssize_t n = write(client_fd, response + bytes_written, response_len - bytes_written);

        if (n <= 0) {
            NSLog(@"write() 失败");
            close(client_fd);
            return NULL;
        }

        bytes_written += n;
    }

    close(client_fd);
    return NULL;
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

        NSLog(@"多线程服务器监听在 http://localhost:%d", PORT);

        // 主循环：接受连接并为每个连接创建新线程
        while (1) {
            struct sockaddr_in client_addr;
            socklen_t client_len = sizeof(client_addr);

            int client_fd = accept(server_fd, (struct sockaddr *)&client_addr, &client_len);

            if (client_fd < 0) {
                NSLog(@"accept() 失败: %s", strerror(errno));
                continue;
            }

            // 创建新线程处理连接
            pthread_t thread;
            int ret = pthread_create(&thread, NULL, handle_connection, (void*)(intptr_t)client_fd);

            if (ret != 0) {
                NSLog(@"pthread_create() 失败");
                close(client_fd);
                continue;
            }

            // 分离线程，让它自动清理资源
            pthread_detach(thread);
        }

        close(server_fd);
    }
    return 0;
}
