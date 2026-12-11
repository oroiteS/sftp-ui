# 系统架构设计

## 1. 技术选型与分层原则

项目采用 **SwiftUI 原生前端 + 内嵌 Go 核心引擎** 的双进程本地架构，仓库严格按职责拆分为 `frontend/` 与 `backend/`：

| 层级 | 目录 | 技术栈 | 核心职责 |
| --- | --- | --- | --- |
| 原生桌面界面层 | `frontend/` | Swift 6 / SwiftUI / AppKit（SwiftPM） | 多标签双栏 UI、原生拖拽（含 Finder 拖出）、Keychain 凭据管理、收藏夹与偏好设置、原生弹窗与右键菜单 |
| 核心协议与传输引擎 | `backend/` | Go（`x/crypto/ssh`、`pkg/sftp`、`x/time/rate`） | `~/.ssh/config` 解析、SSH 连接池、SFTP 文件系统、流式传输队列与令牌桶限速、SSH exec 归档压缩/解压、目录差异对比 |
| 进程间通信 | 进程管道 | stdin / stdout NDJSON（JSON-RPC 2.0） | 双向 RPC 请求/响应 + 异步事件流（进度、冲突、连接状态） |

### 1.1 为什么选择双进程与 stdin/stdout 管道

- **稳定性隔离**：SSH 协议兼容、并发目录扫描、限速流式拷贝全部由 Go 协程处理，避免 C 库（`libssh2`/OpenSSL）交叉编译与内存管理风险，也不阻塞 SwiftUI 主线程。
- **零网络暴露**：前后端通过父子进程 `stdin` / `stdout` 管道通信，不监听本地 TCP 端口，不存在端口冲突、防火墙提示或本机越权调用风险。
- **自动生命周期清理**：`frontend` 退出或异常终止时，操作系统关闭子进程 `stdin`，`backend` 捕获 `EOF` 后主动释放所有 SSH 连接并退出。

---

## 2. 系统总体架构图

```mermaid
flowchart TB
    accTitle: SFTP UI Dual-Process Architecture
    accDescr: Interaction between the macOS SwiftUI frontend and the embedded Go SFTP core engine over an NDJSON stdin/stdout pipe

    subgraph frontend_layer ["macOS Frontend (SwiftUI + AppKit)"]
        workspace_ui[Multi-Tab Dual-Pane UI]
        drag_drop[AppKit Drag and File Promise]
        keychain_store[(macOS Keychain)]
        local_store[(App Support JSON Store)]
        rpc_client[JSON-RPC Process Bridge]
    end

    subgraph backend_layer ["Embedded Go Core (sftp-core)"]
        rpc_router[NDJSON RPC Router]
        ssh_cfg[SSH Config Parser]
        ssh_pool[SSH Connection Pool]
        sftp_fs[SFTP File Operations]
        transfer_mgr[Transfer Queue and Rate Limiter]
        archive_svc[Remote and Local Archive]
        diff_svc[Directory Diff Engine]
    end

    remote_server([Remote SSH / SFTP Host])
    local_fs[(macOS Local Filesystem)]

    workspace_ui --> rpc_client
    drag_drop --> workspace_ui
    workspace_ui --> keychain_store
    workspace_ui --> local_store

    rpc_client <-->|NDJSON stdin/stdout| rpc_router

    rpc_router --> ssh_cfg
    rpc_router --> ssh_pool
    rpc_router --> sftp_fs
    rpc_router --> transfer_mgr
    rpc_router --> archive_svc
    rpc_router --> diff_svc

    ssh_pool --> remote_server
    sftp_fs --> ssh_pool
    transfer_mgr --> ssh_pool
    transfer_mgr --> local_fs
    archive_svc --> ssh_pool
    archive_svc --> local_fs
    diff_svc --> ssh_pool
    diff_svc --> local_fs

    classDef ui_node fill:#dbeafe,stroke:#2563eb,stroke-width:2px,color:#1e3a5f
    classDef core_node fill:#dcfce7,stroke:#16a34a,stroke-width:2px,color:#14532d
    classDef ext_node fill:#f3f4f6,stroke:#6b7280,stroke-width:2px,color:#1f2937

    class workspace_ui,drag_drop,rpc_client ui_node
    class rpc_router,ssh_cfg,ssh_pool,sftp_fs,transfer_mgr,archive_svc,diff_svc core_node
    class remote_server,local_fs,keychain_store,local_store ext_node
```

---

## 3. 仓库目录规划

```text
sftp-ui/
├── README.md                          # 项目功能说明
├── .gitignore
├── docs/                              # 需求、架构、协议与路线文档
│   ├── requirements.md
│   ├── architecture.md
│   ├── protocol.md
│   └── roadmap.md
├── backend/                           # Go 核心引擎
│   ├── go.mod
│   ├── go.sum
│   ├── cmd/
│   │   └── sftp-core/
│   │       └── main.go                # 进程入口与优雅退出
│   └── internal/
│       ├── rpc/                       # NDJSON JSON-RPC 2.0 编解码、分发与取消
│       ├── sshcfg/                    # ~/.ssh/config 别名枚举 + ssh -G 解析
│       ├── sshpool/                   # 连接池、认证、known_hosts、ProxyJump
│       ├── sftpfs/                    # 远程目录列表与基础文件操作
│       ├── transfer/                  # 传输队列、冲突挂起/恢复、令牌桶限速
│       ├── archive/                   # 远程 SSH exec 压缩/解压与本地归档
│       └── diff/                      # 递归目录对比与同步规划
├── frontend/                          # SwiftPM macOS 原生应用
│   ├── Package.swift
│   └── Sources/
│       └── SFTPUI/
│           ├── App/                   # 应用入口、菜单命令与快捷键
│           ├── Bridge/                # sftp-core 子进程管理与 RPC 客户端
│           ├── Models/                # 主机、标签页、文件项、收藏、传输、Diff 模型
│           ├── Security/              # macOS Keychain 封装
│           ├── Storage/               # 主机元数据、收藏夹、偏好持久化
│           ├── State/                 # AppStore、WorkspaceTabState、TransferStore
│           └── Views/
│               ├── Sidebar/           # 主机列表、SSH Config 别名、收藏夹
│               ├── Workspace/         # 顶栏多标签、左右双栏文件表格、路径栏
│               ├── Diff/              # 差异对比视图与同步确认栏
│               ├── Transfer/          # 底部传输抽屉、限速控制条、冲突弹窗
│               └── Sheets/            # 新建/编辑主机、压缩选项、主机指纹确认
└── scripts/
    └── package.sh                     # 编译 backend + frontend 组装 .app 与 .dmg
```

---

## 4. 关键机制设计

### 4.1 多标签页与 SSH 连接池解耦

每个标签页（`WorkspaceTab`）是独立的 UI 状态对象，持有：

- `localPath`：当前标签页左侧本机目录
- `hostKey`：关联的主机标识（SSH Config 别名或自定义主机 ID）
- `connectionID`：指向 `backend` 中连接池的句柄
- `remotePath`：当前标签页右侧远程目录
- `viewMode`：常规双栏模式（`browser`）或差异对比模式（`diff`）

当用户打开多个标签页连接**同一台 SSH 主机**时，`sshpool` 可按 `(hostKey, user, port, authFingerprint)` 复用底层 `*ssh.Client` 与 `*sftp.Client`（并做好并发安全与引用计数），新标签秒开且无需重复输入密码或完成二次握手；标签关闭时递减引用计数，归零后关闭底层连接。

### 4.2 `~/.ssh/config` 解析与别名直连

1. **枚举别名**：轻量扫描 `~/.ssh/config` 及递归 `Include` 文件，提取具名 `Host` 条目（过滤含 `*`、`?`、`!` 的通配规则），供侧边栏展示和快捷搜索。
2. **精确参数求值**：真正连接某个别名时，调用系统 `ssh -G <alias>` 获取 OpenSSH 自身解析后的完整键值对（`hostname`、`user`、`port`、`identityfile`、`proxyjump`、`identitiesonly` 等），保证与命令行 `ssh <alias>` 行为高度一致。
3. **认证链路顺序**：按 `ssh-agent`（`SSH_AUTH_SOCK`） -> 指定私钥文件（含 Keychain 缓存口令或弹窗询问） -> 密码认证依次尝试。

### 4.3 传输冲突交互与实时限速

传输遇到同名文件时，Go 侧通过**事件推送 + 挂起等待通道**向前端请求决策，避免提前全量扫盘导致的 TOCTOU 竞争问题：

```mermaid
sequenceDiagram
    accTitle: Transfer Conflict Resolution Flow
    accDescr: How the Go transfer worker pauses on a destination name conflict, requests a user decision from SwiftUI, and resumes with rate-limited streaming

    participant ui as SwiftUI Frontend
    participant rpc as RPC Bridge
    participant worker as Go Transfer Worker
    participant remote as Remote SFTP Host

    ui->>rpc: transfer.enqueue(items)
    rpc->>worker: Start batch transfer
    worker->>remote: Stat destination path
    remote-->>worker: Destination exists (size, mtime)

    alt Batch conflict policy already set
        worker->>worker: Apply remembered policy
    else No batch policy yet
        worker-->>rpc: Event transfer.conflict(conflictId, srcMeta, dstMeta)
        rpc-->>ui: Present conflict sheet
        ui->>rpc: transfer.resolveConflict(conflictId, action, applyToAll)
        rpc->>worker: Unblock waiting channel
    end

    alt Action is overwrite or keepBoth
        worker->>remote: Stream bytes via rate.Limiter
        loop Every 150ms
            worker-->>rpc: Event transfer.progress(bytes, speed)
            rpc-->>ui: Update progress bar
        end
    else Action is skip
        worker-->>rpc: Event transfer.itemSkipped
    end
```

**限速实现**：

- `transfer` 模块维护两个全局 `*rate.Limiter` 实例：`uploadLimiter` 与 `downloadLimiter`。
- 所有正在执行的上传/下载均通过包装 `io.Reader` / `io.Writer` 的限速流按块申请令牌（chunk 大小如 32 KB）。
- 前端调整限速时调用 `transfer.setRateLimit`，Go 侧直接调用 `SetLimit(rate.Limit(bytesPerSec))`（不限速时设为 `rate.Inf`），所有进行中的任务**立即生效**且多任务天然共享同一带宽池。

### 4.4 远程压缩/解压缩与缺命令识别

SFTP 协议不提供压缩指令，因此 `archive` 模块复用当前 `connectionID` 对应的 `*ssh.Client` 创建独立 `ssh.Session` 执行远端命令：

1. **安全转义**：所有路径与文件名通过 POSIX 单引号转义函数包装（将 `'` 替换为 `'\''`），杜绝空格与命令注入风险。
2. **前置命令探测**：执行前在远端执行 `command -v <tool>`（例如 `zip`、`unzip`、`tar`）。若返回非零，直接返回结构化错误码 `ERR_REMOTE_COMMAND_MISSING`，附带缺失的命令名与前端可展示的替代建议（如「远端主机未安装 `zip` 命令，请安装 `zip` 或改用 `.tar.gz` 压缩」）。
3. **受限账号识别**：若远端拒绝 `session` / `exec`（例如纯 SFTP-only chroot 账号），返回 `ERR_REMOTE_EXEC_UNSUPPORTED`，由前端给出友好提示。

### 4.5 原生拖拽与本机默认应用打开

- **应用内双栏拖拽**：使用 SwiftUI / AppKit 拖拽传输自定义 payload（源侧、路径列表、目标目录），释放时统一调用 `transfer.enqueue`。
- **Finder 拖入**：接收 `UTType.fileURL` 列表，调用上传队列。
- **拖出到 Finder**：通过 AppKit `NSFilePromiseProvider` 提供文件承诺；用户松手至 Finder 某目录后，系统回调提供目标 URL，前端向 `backend` 发起下载请求，完成后回调 `completionHandler(nil)`。
- **本机默认应用打开**：调用 `transfer.downloadPreview` 将远程文件下载至 `~/Library/Caches/<BundleID>/preview/<hostHash>/<relativePath>`，下载完成后调用 `NSWorkspace.shared.open(fileURL)`。

### 4.6 本机与远程目录差异对比

1. **双端并发扫描**：本地通过 `filepath.WalkDir` 扫描，远程通过 SFTP 并发目录遍历（受控并发度如 4~8，避免压垮远端连接），均绑定 `context.Context` 支持随时取消。
2. **忽略规则过滤**：在遍历阶段直接跳过匹配忽略目录（如 `.git`、`node_modules`），大幅减少远程 SFTP RTT 往返次数。
3. **差异判定**：按相对路径归一化比对，结合可配置的 `mtimeToleranceSec`（默认 2 秒）输出 `local_only`、`remote_only`、`local_newer`、`remote_newer`、`size_mismatch`、`same` 六类状态。
4. **一键同步**：用户在 Diff 视图勾选条目并选择方向后，直接组装成一批任务提交给 `transfer.enqueue`，复用冲突弹窗、进度条与限速机制。

---

## 5. 打包与后续 Homebrew 分发预留

应用 Bundle 组装结构如下：

```text
SFTPUI.app/
└── Contents/
    ├── Info.plist
    ├── MacOS/
    │   └── SFTPUI                     # SwiftUI 主可执行文件
    ├── Helpers/
    │   └── sftp-core                  # Go 编译产物（支持 arm64/x64 lipo universal）
    └── Resources/
        └── AppIcon.icns
```

- 本地开发与验收阶段通过 `scripts/package.sh` 一键构建 `backend` 与 `frontend`、组装 `.app`、执行 ad-hoc 签名并生成 `.dmg`。
- 待上游仓库名称确定后，可直接补充 GitHub Actions Release workflow，并按 `homebrew-tap` 现有 `Casks/` 与 `script/sync.sh` 规范接入自动同步（未公证阶段通过 Cask `caveats` 提示 `xattr -dr com.apple.quarantine` 递归清除主应用与内置 `Helpers/sftp-core` 的隔离标记）。

---

## 6. 前后端并行开发约定

### 6.1 目录隔离与契约冻结

- `backend/` 独占全部 Go 核心引擎源码、`go.mod` 与自测代码，不得修改 `frontend/`。
- `frontend/` 独占全部 SwiftUI 原生应用源码、`Package.swift` 与本地 Mock 实现，不得修改 `backend/`。
- 双方严格遵守 [前后端通信协议](./protocol.md) 定义的字段名、数据类型、事件名与 `errorKey`，不得擅自更改字段。

### 6.2 独立运行与自测要求

- **Frontend**：通过 `CoreClientProtocol` 抽象通信层，同时提供 `ProcessCoreClient`（对接真实 `sftp-core`）与 `MockCoreClient`（支持命令行参数 `--mock` 或环境变量 `SFTP_UI_MOCK=1` 启动纯内存预览模式，覆盖主机、目录、传输进度、冲突、缺 `zip` 提示与 Diff 演示）。
- **Backend**：通过 `go test ./...` 实现无 UI、无外网依赖的完整单测与本地 loopback SSH/SFTP 集成测试，并产出可执行二进制 `sftp-core`。

### 6.3 通用代码风格

- 坚持目录解耦与就近归属：每个子模块自包含，同级目录存在多文件子模块时避免专属代码外溢到父目录。
- 以函数/方法为职责边界，**每个函数与方法必须编写清晰的文档注释**（Go 使用标准 `// FuncName ...`，Swift 使用 `/// ...`）。

