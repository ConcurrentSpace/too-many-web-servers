# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 项目概述

这是一个教育性质的代码仓库,展示了如何在Rust中构建异步Web服务器的演进过程。每个实现都是一个独立的二进制文件,展示了从简单到复杂的不同并发模型。

**重要**: 这是一个学习项目,每个服务器实现都是独立的、自包含的示例。不要试图在不同实现之间共享代码或创建通用抽象。

## 构建和运行

### 列出所有可用的服务器实现
```bash
cargo build --bins
```

### 运行特定的服务器
每个服务器都绑定到 `localhost:3000`:

```bash
# 简单的阻塞式服务器
cargo run --bin simple

# 多线程服务器
cargo run --bin multithreaded

# 非阻塞服务器
cargo run --bin non_blocking

# 基于epoll的多路复用服务器
cargo run --bin multiplexed

# 自定义runtime的异步服务器
cargo run --bin asynchronous

# 函数式API的服务器
cargo run --bin functional

# 支持优雅关闭的服务器
cargo run --bin graceful

# 使用Tokio的服务器
cargo run --bin tokio
```

### 测试服务器
服务器运行后,可以使用curl测试:
```bash
curl http://localhost:3000
```

所有服务器都返回相同的"Hello world!"响应。

## 代码架构

### 服务器实现的演进路径

1. **[simple.rs](src/bin/simple.rs)** - 基础的同步阻塞式服务器
   - 单线程,每次处理一个连接
   - 使用 `TcpListener::accept()` 和阻塞I/O

2. **[multithreaded.rs](src/bin/multithreaded.rs)** - 多线程服务器
   - 为每个连接创建新线程
   - 使用线程池避免无限制的线程创建

3. **[non_blocking.rs](src/bin/non_blocking.rs)** - 非阻塞服务器
   - 使用 `set_nonblocking(true)`
   - 手动轮询多个连接的就绪状态

4. **[multiplexed.rs](src/bin/multiplexed.rs)** - I/O多路复用服务器
   - 使用 `epoll` 系统调用 (仅限Linux)
   - 通过 `ConnectionState` 枚举管理连接状态机
   - 在 `HashMap` 中跟踪多个连接

5. **[asynchronous.rs](src/bin/asynchronous.rs)** - 自定义异步runtime
   - 实现了自定义的 `Future` trait (不同于std的Future)
   - 包含内嵌的 `runtime` 模块,提供:
     - `Scheduler`: 管理可运行任务队列
     - `Reactor`: 基于epoll的事件通知系统
     - `Waker`: 用于唤醒被阻塞的任务
   - 使用状态机模式 (`HandlerState` 枚举)

6. **[functional.rs](src/bin/functional.rs)** - 函数式API的异步服务器
   - 在自定义runtime基础上构建
   - 提供链式API: `poll_fn().chain().race()`
   - 展示如何构建更符合人体工程学的异步抽象

7. **[graceful.rs](src/bin/graceful.rs)** - 支持优雅关闭
   - 基于functional.rs的扩展
   - 处理 SIGINT (Ctrl+C) 信号
   - 等待活跃连接完成(最多30秒超时)
   - 使用 `Counter` 跟踪活跃连接数

8. **[tokio.rs](src/bin/tokio.rs)** - 使用成熟的Tokio runtime
   - 展示如何使用生产级异步runtime
   - 使用 `#[tokio::main]` 和 `async/await` 语法
   - 实现优雅关闭,使用 `tokio::select!` 宏

### 关键概念

**Runtime模块**: `asynchronous.rs`, `functional.rs`, 和 `graceful.rs` 包含内嵌的 `mod runtime` 模块。这些是教育性的自定义async runtime实现,不是可重用的库。每个文件的runtime可能略有不同以展示不同特性。

**状态机模式**: 异步实现使用枚举来跟踪连接状态:
- `Read { request, read }` - 读取HTTP请求
- `Write { response, written }` - 写入HTTP响应
- `Flush` - 刷新响应到客户端

**Epoll集成**: `multiplexed.rs` 及后续实现使用Linux的epoll进行高效的I/O事件通知。这使得单个线程可以管理数千个并发连接。

## 开发约定

- **不要跨实现重构**: 每个 `src/bin/*.rs` 文件都是独立的教学示例,即使有代码重复也要保持独立
- **不要提取共享模块**: runtime代码特意内嵌在每个文件中以保持示例的自包含性
- **保持简单性**: 这些是演示代码,优先考虑清晰度而非性能或生产就绪性
- **平台限制**: epoll是Linux特定的;这些示例在macOS或Windows上无法运行

## 依赖项

- `epoll = "4.3.3"` - Linux epoll系统调用的绑定
- `signal-hook = "0.3.17"` - Unix信号处理
- `tokio = { version = "1.30.0", features = ["full"] }` - 仅用于tokio.rs示例

## 相关资源

完整的教程文章: https://ibraheem.ca/posts/too-many-web-servers/
