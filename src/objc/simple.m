/*
 * Simple Web Server - 简单的阻塞式 HTTP 服务器
 *
 * 这是 Rust 版本 src/bin/simple.rs 的 Objective-C 实现
 *
 * 核心特性：
 * - 使用阻塞 I/O（accept、read、write 都会阻塞）
 * - 单线程串行处理，一次只能处理一个连接
 * - HTTP 请求解析：检测 \r\n\r\n 结束符
 * - 固定响应："Hello world!"
 *
 * 编译：
 *   clang -framework Foundation -fobjc-arc -o simple_objc src/objc/simple.m
 *
 * 运行：
 *   ./simple_objc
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

#define PORT 3000
#define BUFFER_SIZE 1024

// 处理单个客户端连接（阻塞式）
void handle_connection(int client_fd) {
    uint8_t request[BUFFER_SIZE];
    size_t bytes_read = 0;

    // 循环读取 HTTP 请求，直到遇到 \r\n\r\n
    while (1) {
        ssize_t n = read(client_fd, request + bytes_read, BUFFER_SIZE - bytes_read);

        if (n < 0) {
            NSLog(@"read() 失败: %s", strerror(errno));
            close(client_fd);
            return;
        }

        // 客户端断开连接
        if (n == 0) {
            NSLog(@"客户端意外断开连接");
            close(client_fd);
            return;
        }

        bytes_read += n;

        // 检查是否读取到完整的 HTTP 请求头（以 \r\n\r\n 结束）
        if (bytes_read >= 4 &&
            memcmp(request + bytes_read - 4, "\r\n\r\n", 4) == 0) {
            break;
        }

        // 防止缓冲区溢出
        if (bytes_read >= BUFFER_SIZE) {
            NSLog(@"请求过大，超过缓冲区大小");
            close(client_fd);
            return;
        }
    }

    // 打印收到的 HTTP 请求
    NSString *requestStr = [[NSString alloc] initWithBytes:request
                                                    length:bytes_read
                                                  encoding:NSUTF8StringEncoding];
    NSLog(@"%@", requestStr);

    // HTTP 响应：Hello world!
    const char *response =
        "HTTP/1.1 200 OK\r\n"
        "Content-Length: 12\r\n"
        "Connection: close\r\n"
        "\r\n"
        "Hello world!";

    size_t response_len = strlen(response);
    size_t bytes_written = 0;

    // 循环写入响应，直到全部发送完毕
    while (bytes_written < response_len) {
        ssize_t n = write(client_fd, response + bytes_written, response_len - bytes_written);

        if (n < 0) {
            NSLog(@"write() 失败: %s", strerror(errno));
            close(client_fd);
            return;
        }

        // 客户端断开连接
        if (n == 0) {
            NSLog(@"客户端意外断开连接");
            close(client_fd);
            return;
        }

        bytes_written += n;
    }

    // 关闭连接
    close(client_fd);
}

int main(int argc, const char * argv[]) {
    @autoreleasepool {
        // 创建 TCP socket
        int server_fd = socket(AF_INET, SOCK_STREAM, 0);
        if (server_fd < 0) {
            NSLog(@"socket() 失败: %s", strerror(errno));
            return 1;
        }

        // 设置 SO_REUSEADDR，允许快速重启服务器
        int optval = 1;
        if (setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR, &optval, sizeof(optval)) < 0) {
            NSLog(@"setsockopt() 失败: %s", strerror(errno));
            close(server_fd);
            return 1;
        }

        // 绑定到 localhost:3000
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

        // 开始监听
        if (listen(server_fd, 128) < 0) {
            NSLog(@"listen() 失败: %s", strerror(errno));
            close(server_fd);
            return 1;
        }

        NSLog(@"服务器监听在 http://localhost:%d", PORT);

        // 主循环：接受连接并串行处理
        while (1) {
            struct sockaddr_in client_addr;
            socklen_t client_len = sizeof(client_addr);

            // 阻塞等待新连接（accept 会阻塞）
            int client_fd = accept(server_fd, (struct sockaddr *)&client_addr, &client_len);

            if (client_fd < 0) {
                NSLog(@"accept() 失败: %s", strerror(errno));
                continue;
            }

            // 处理连接（阻塞式，直到处理完毕才会接受下一个连接）
            handle_connection(client_fd);
        }

        // 关闭服务器 socket（实际上永远不会执行到这里）
        close(server_fd);
    }
    return 0;
}
