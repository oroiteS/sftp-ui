# 前后端通信协议（NDJSON JSON-RPC 2.0）

本文档为 `frontend/`（SwiftUI）与 `backend/`（Go `sftp-core`）并行开发的**单一事实来源（Single Source of Truth）**。双方必须严格按本协议定义的字段名、数据类型、单位与错误码编解码，未经协调者同步更新本文档不得擅自修改字段。

`frontend` 启动 `sftp-core` 子进程后，双方通过标准输入/输出（`stdin` / `stdout`）交换**按换行符（`\n`）分隔的 JSON（NDJSON）**消息；`stderr` 仅用于输出诊断日志，不承载协议帧。

---

## 1. 通用编码约定

| 规则项 | 规范 |
| --- | --- |
| 字段命名 | 全部采用 `camelCase` |
| 协议版本 | `"1.0"` |
| 时间戳 | 统一为 UTC Unix 秒级整数（`int64`） |
| 文件大小 / 速率 | 统一为字节整数（`int64`），`0` 表示 0 字节或在限速场景表示不限速 |
| POSIX 权限 | 统一为无符号整数（`uint32`，如 `0755` 对应十进制 `493`，同时返回可读字符串 `modeString` 如 `drwxr-xr-x`） |
| 路径格式 | 远程路径统一为 POSIX `/` 绝对路径；本地路径为 macOS 绝对路径（已展开 `~`） |
| 可选字段 | 协议中标 `?` 的字段在 Go 中使用指针或 `omitempty`，在 Swift 中声明为 `Optional` |

---

## 2. 帧格式定义

### 2.1 请求帧（Frontend -> Backend）

```json
{
  "jsonrpc": "2.0",
  "id": "req-001",
  "method": "sftp.list",
  "params": {
    "connectionId": "conn-1",
    "path": "/var/www",
    "showHidden": false
  }
}
```

- `id`：字符串，调用方在当前进程周期内保持唯一。
- 每条 JSON 消息必须序列化为**单行**并以 `\n` 结尾。

### 2.2 成功响应帧（Backend -> Frontend）

```json
{
  "jsonrpc": "2.0",
  "id": "req-001",
  "result": {
    "path": "/var/www",
    "entries": []
  }
}
```

### 2.3 错误响应帧（Backend -> Frontend）

```json
{
  "jsonrpc": "2.0",
  "id": "req-001",
  "error": {
    "code": -32010,
    "message": "Remote command zip is not installed",
    "data": {
      "errorKey": "ERR_REMOTE_COMMAND_MISSING",
      "command": "zip",
      "suggestion": "tar.gz",
      "detail": "sh: zip: command not found"
    }
  }
}
```

### 2.4 异步事件通知帧（Backend -> Frontend，不含 `id`）

```json
{
  "jsonrpc": "2.0",
  "method": "transfer.progress",
  "params": {
    "batchId": "batch-1",
    "itemId": "item-1",
    "transferredBytes": 524288,
    "totalBytes": 1048576,
    "speedBytesPerSec": 262144
  }
}
```

---

## 3. 共享数据结构

### 3.1 `FileEntry`

```json
{
  "name": "nginx.conf",
  "path": "/etc/nginx/nginx.conf",
  "isDir": false,
  "isSymlink": false,
  "linkTarget": "",
  "size": 2480,
  "modTime": 1733900120,
  "mode": 420,
  "modeString": "-rw-r--r--"
}
```

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `name` | `string` | 是 | 文件或目录名 |
| `path` | `string` | 是 | 完整绝对路径 |
| `isDir` | `bool` | 是 | 是否为目录（指向目录的软链亦按目标或 `Stat` 判定） |
| `isSymlink` | `bool` | 是 | 是否为符号链接 |
| `linkTarget` | `string` | 否 | 符号链接指向目标，非软链可为空串或省略 |
| `size` | `int64` | 是 | 字节数 |
| `modTime` | `int64` | 是 | 最后修改时间（Unix 秒） |
| `mode` | `uint32` | 是 | 权限位（仅低 12 位，如 `0644` = `420`） |
| `modeString` | `string` | 是 | 可读权限串，如 `-rw-r--r--` |

### 3.2 `SSHConfigHost`

```json
{
  "alias": "prod-web",
  "hostName": "10.0.1.24",
  "user": "deploy",
  "port": 22,
  "identityFiles": ["/Users/syn/.ssh/id_ed25519"],
  "proxyJump": "bastion",
  "proxyCommand": "nc -X 5 -x 127.0.0.1:11080 %h %p",
  "sourceFile": "/Users/syn/.ssh/config"
}
```

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `alias` | `string` | 是 | `~/.ssh/config` 中的具名 `Host` 别名 |
| `hostName` | `string` | 是 | 实际主机名或 IP（未显式配置时回退为 `alias`） |
| `user` | `string` | 否 | 登录用户名 |
| `port` | `int` | 是 | 端口（默认 `22`） |
| `identityFiles` | `string[]` | 否 | 已展开 `~` 的私钥路径列表 |
| `proxyJump` | `string` | 否 | 跳板机配置 |
| `proxyCommand` | `string` | 否 | OpenSSH `ProxyCommand` 代理命令（如 SOCKS5 / HTTP 转发） |
| `sourceFile` | `string` | 否 | 定义所在的配置文件路径 |

### 3.3 `TransferFileMeta`

```json
{
  "path": "/var/www/index.html",
  "size": 4096,
  "modTime": 1733900120,
  "isDir": false
}
```

### 3.4 `DiffItem` 与 `DiffSummary`

```json
{
  "relativePath": "src/main.go",
  "isDir": false,
  "status": "local_newer",
  "localMeta": {
    "path": "/Users/syn/proj/src/main.go",
    "size": 4210,
    "modTime": 1733900120,
    "isDir": false
  },
  "remoteMeta": {
    "path": "/srv/proj/src/main.go",
    "size": 4096,
    "modTime": 1733899000,
    "isDir": false
  }
}
```

- `status` 枚举（精确字符串）：`"local_only"` | `"remote_only"` | `"local_newer"` | `"remote_newer"` | `"size_mismatch"` | `"same"`。
- `localMeta` 仅在本地存在时非空；`remoteMeta` 仅在远程存在时非空。
- `DiffSummary` 字段：`totalCount`、`localOnlyCount`、`remoteOnlyCount`、`localNewerCount`、`remoteNewerCount`、`sizeMismatchCount`、`sameCount`（均为 `int`）。

---

## 4. 请求方法详细定义

### 4.1 系统与取消

#### `system.ping`

- `params`: `{}`
- `result`:

```json
{
  "version": "0.1.0",
  "protocolVersion": "1.0",
  "pid": 12345
}
```

#### `system.cancel`

- `params`: `{"requestId": "req-042"}`
- `result`: `{"cancelled": true}`

#### `system.setDiagnostics`

开启或关闭后端 SSH/SFTP 诊断与错误日志写入（按 `YYYY-MM-DD.log` 切分，严禁记录密码或私钥口令）。

- `params`: `{"enabled": true, "logDir": "/Users/syn/Library/Logs/SFTPUI"}`
- `result`: `{"enabled": true, "logDir": "/Users/syn/Library/Logs/SFTPUI"}`

#### `system.listLogs`

列举诊断日志目录中按日期倒序排列的日志文件摘要。

- `params`: `{"logDir": "/Users/syn/Library/Logs/SFTPUI"}`
- `result`:

```json
{
  "logDir": "/Users/syn/Library/Logs/SFTPUI",
  "files": [
    {
      "date": "2026-12-11",
      "path": "/Users/syn/Library/Logs/SFTPUI/2026-12-11.log",
      "size": 1618,
      "entryCount": 5
    }
  ]
}
```

#### `system.readLog`

读取单个诊断日志文件末尾内容。

- `params`: `{"path": "/Users/syn/Library/Logs/SFTPUI/2026-12-11.log", "maxBytes": 65536}`
- `result`: `{"path": "/Users/syn/Library/Logs/SFTPUI/2026-12-11.log", "content": "...", "truncated": false}`

#### `system.clearLogs`

清空诊断日志目录中的所有 `.log` 文件。

- `params`: `{"logDir": "/Users/syn/Library/Logs/SFTPUI"}`
- `result`: `{"removedCount": 3}`

---

### 4.2 SSH 配置与连接池

#### `ssh.listConfigHosts`

扫描 `~/.ssh/config` 及递归 `Include` 文件，过滤包含 `*`、`?`、`!` 的通配规则，返回所有具名主机。

- `params`: `{}`
- `result`:

```json
{
  "hosts": [
    {
      "alias": "prod-web",
      "hostName": "10.0.1.24",
      "user": "deploy",
      "port": 22,
      "identityFiles": ["/Users/syn/.ssh/id_ed25519"],
      "proxyJump": "",
      "sourceFile": "/Users/syn/.ssh/config"
    }
  ]
}
```

#### `ssh.resolveAlias`

调用 `ssh -G <alias>` 解析最终生效参数（若本机无 `ssh` 或失败则回退本地 parser）。

- `params`: `{"alias": "prod-web"}`
- `result`: 单个 `SSHConfigHost` 对象（额外带 `forwardAgent: bool`、`identitiesOnly: bool`）。

#### `ssh.connect`

建立或复用一个 SSH/SFTP 连接。同一主机多个标签页传入相同目标时，`backend` 可复用底层连接并递增引用计数。

- `params`:

```json
{
  "hostKey": "config:prod-web",
  "alias": "prod-web",
  "hostName": "10.0.1.24",
  "port": 22,
  "user": "deploy",
  "authType": "auto",
  "password": "",
  "keyPath": "",
  "passphrase": "",
  "proxyJump": "",
  "proxyCommand": "",
  "forceNew": false,
  "trustUnknownHost": false
}
```

- `authType` 枚举：`"auto"`（按 `ssh-agent` -> `keyPath`/`identityFiles` -> `password` 顺序尝试）| `"agent"` | `"key"` | `"password"`。
- 当提供 `alias` 时，`backend` 自动通过 `ssh -G <alias>` 补齐未显式覆盖的 `hostName`、`port`、`user`、`identityFiles`、`proxyJump`、`proxyCommand`；当未提供 `alias` 但 `proxyCommand`/`proxyJump` 均为空时，也会按 `hostName` 尝试从 OpenSSH 配置解析动态代理规则。
- 若遇到未知主机且 `trustUnknownHost == false`，`backend` 发送 `ssh.hostKeyPrompt` 事件并等待前端调用 `ssh.respondHostKey` 后继续或中止。
- `result`:

```json
{
  "connectionId": "conn-1",
  "homeDir": "/home/deploy",
  "reused": false,
  "resolvedHost": "10.0.1.24",
  "resolvedUser": "deploy",
  "resolvedPort": 22
}
```

#### `ssh.respondHostKey`

回应 `ssh.hostKeyPrompt` 事件。

- `params`: `{"promptId": "hk-1", "accept": true, "saveToKnownHosts": true}`
- `result`: `{"ok": true}`

#### `ssh.disconnect`

释放一个标签页对 `connectionId` 的引用；引用归零时关闭底层 SSH/SFTP 连接。

- `params`: `{"connectionId": "conn-1"}`
- `result`: `{"disconnected": true, "remainingRefs": 0}`

#### `ssh.status`

- `params`: `{"connectionId": "conn-1"}`
- `result`: `{"connected": true, "latencyMs": 18}`

#### `ssh.setPoolOptions`

设置共享 SSH 连接在引用归零（最后一个使用它的标签页关闭）后的保活宽限时间。

- `params`: `{"keepAliveIdleSec": 300}`（`0` 表示引用归零立即断开；范围 `0` ~ `3600`）
- `result`: `{"keepAliveIdleSec": 300}`

---

### 4.3 远程文件系统（SFTP）

#### `sftp.list`

- `params`: `{"connectionId": "conn-1", "path": "/var/www", "showHidden": false}`
- `result`: `{"path": "/var/www", "entries": [ /* FileEntry[] */ ]}`

#### `sftp.stat`

- `params`: `{"connectionId": "conn-1", "path": "/var/www/index.html"}`
- `result`: `{"entry": { /* FileEntry */ }}`

#### `sftp.mkdir`

- `params`: `{"connectionId": "conn-1", "path": "/var/www/new-dir"}`
- `result`: `{"ok": true}`

#### `sftp.createFile`

- `params`: `{"connectionId": "conn-1", "path": "/var/www/notes.txt"}`
- `result`: `{"ok": true}`

#### `sftp.rename`

- `params`: `{"connectionId": "conn-1", "oldPath": "/var/www/a.txt", "newPath": "/var/www/b.txt"}`
- `result`: `{"ok": true}`

#### `sftp.delete`

- `params`: `{"connectionId": "conn-1", "paths": ["/var/www/old-dir"], "recursive": true}`
- `result`: `{"deletedCount": 1}`

#### `sftp.chmod`

- `params`: `{"connectionId": "conn-1", "path": "/var/www/run.sh", "mode": 493}`
- `result`: `{"ok": true}`

---

### 4.4 传输、冲突决策与限速

#### `transfer.enqueue`

投递一批上传或下载任务；`items` 中的目录由 `backend` 负责递归展开并防符号链接循环。

- `params`:

```json
{
  "connectionId": "conn-1",
  "direction": "upload",
  "items": [
    {
      "localPath": "/Users/syn/Desktop/app.zip",
      "remotePath": "/var/www/app.zip",
      "isDir": false
    }
  ],
  "defaultConflictPolicy": "ask",
  "resume": false
}
```

- `direction` 枚举：`"upload"` | `"download"`。
- 可选布尔值 `resume` 默认为 `false`。新任务按原冲突策略处理，从零写入暂存文件。恢复未完成任务时传 `true`，保留原路径和冲突策略，使用本次响应的新 `batchId` 和 `itemId` 接收事件。
- 恢复时校验主机、方向、路径、源大小和秒级修改时间，时间差不得超过 `mtimeToleranceSec`。暂存文件缺失、为空、过大或检查点无效时从零传输。下载沿用连续的本地字节。
- 上传按最多 2 MiB 分段，每段最多并发写入 64 个 32 KiB 数据包。当前段全部确认后才发送下一段，无需逐段写入检查点。正常暂停且远端长度匹配安全偏移时从该偏移继续。否则以远端长度为准，若有已知安全偏移则取两者较小值，再回退 2 MiB，最低为零。
- 恢复目录走递归 SFTP。子文件发布后，检查点标记 `published: true` 并清空 `partPath`。仅本任务已发布且源与目标大小相同、修改时间在容差内的子文件自动计入已完成字节。其余文件按各自断点、`skipUnchanged` 和冲突策略处理。顶层目录完成后统一清除检查点。进度事件中的已传字节包含复用的字节，速率只计算本轮新增字节。
- 「防休眠中」由前端根据实际持有的系统活动断言显示。开启防休眠后，排队或运行中的任务以及正在进行的直接下载会持有断言。引擎事件流意外结束时，前端将排队、运行和等待冲突的任务保存为可恢复的暂停项并释放断言。
- `defaultConflictPolicy` 枚举（可选，默认 `"ask"`）：`"ask"` | `"overwrite"` | `"skip"` | `"keep_both"`。
- `result`:

```json
{
  "batchId": "batch-1",
  "items": [
    {
      "itemId": "item-1",
      "localPath": "/Users/syn/Desktop/app.zip",
      "remotePath": "/var/www/app.zip",
      "isDir": false,
      "state": "queued"
    }
  ]
}
```

#### `transfer.downloadPreview`

将单个远程文件下载至本地临时缓存目录，用于本机默认应用打开（只读语义，不参与冲突弹窗，同名缓存直接覆盖）。

- `params`: `{"connectionId": "conn-1", "remotePath": "/var/www/report.pdf", "cacheDir": "/Users/syn/Library/Caches/com.sftpui.app/preview"}`
- `result`: `{"localPath": "/Users/syn/Library/Caches/com.sftpui.app/preview/report.pdf", "size": 102400}`

#### `transfer.resolveConflict`

响应 `transfer.conflict` 异步事件。

- `params`:

```json
{
  "conflictId": "conf-1",
  "action": "overwrite",
  "applyToAll": false
}
```

- `action` 枚举：`"overwrite"` | `"skip"` | `"keep_both"` | `"cancel"`。
- `result`: `{"ok": true}`

#### `transfer.control`

- `params`: `{"batchId": "batch-1", "itemId": "item-1", "action": "pause"}`
- `action` 枚举：`"pause"` | `"resume"` | `"cancel"` | `"retry"`（`itemId` 为空时对整个 `batchId` 生效）。
- `result`: `{"ok": true}`

`pause` 等待当前尝试关闭文件、释放并发槽位与目标锁，保留暂存文件及检查点。传输失败和进程退出也会保留未完成数据。`resume` 可继续 `paused` 和 `failed` 项。`cancel` 会清理未完成数据，包括已暂停或失败的任务。取消后再 `retry` 从头传输。

重连后可向 `resume` 或 `retry` 传入可选字符串 `connectionId`。后端验证活跃连接及原端点，仅更新选中的任务。清理暂停或失败的上传时也可提供新连接。

```json
{"batchId": "batch-1", "itemId": "item-1", "action": "resume", "connectionId": "conn-2"}
```

#### `transfer.cleanupPartial`

取消从磁盘恢复、尚未在当前进程注册的任务。传入原始方向、两端绝对路径和 `isDir`。下载可离线清理，传入原 `hostKey` 以定位检查点。上传需提供当前主机的有效 `connectionId`。只删除与该任务匹配的暂存数据，保留已发布的文件。成功返回 `{"ok": true}`。

```json
{
  "connectionId": "conn-2",
  "hostKey": "config:prod-web",
  "direction": "upload",
  "localPath": "/Users/syn/Desktop/app.zip",
  "remotePath": "/var/www/app.zip",
  "isDir": false
}
```

#### `transfer.setRateLimit`

实时设置全局上传与下载限速，立即作用于所有进行中及后续传输任务。

- `params`: `{"uploadBytesPerSec": 1048576, "downloadBytesPerSec": 0}`
- `result`: `{"uploadBytesPerSec": 1048576, "downloadBytesPerSec": 0}`

#### `transfer.setOptions`

实时配置后端传输引擎并发数、跳过未改文件与 `tar` 打包压缩传输选项。

- `params`:

```json
{
  "maxConcurrentFiles": 4,
  "skipUnchanged": false,
  "mtimeToleranceSec": 2,
  "compressFolderUpload": false,
  "archiveFolderDownload": false,
  "checkpointDir": "/Users/syn/Library/Application Support/SFTPUI/transfer-checkpoints"
}
```

- 字段说明：
  - 可选字符串 `checkpointDir` 指定新任务的本地检查点目录。省略或为空时使用进程内存。设置目录后，后端原子写入 JSON，发布或取消后删除记录。远端只保存数据暂存文件。
  - `maxConcurrentFiles`：单任务文件并发数（范围 `1` ~ `12`，默认 `4`）。
  - `skipUnchanged`：当目标文件已存在且大小一致、修改时间差不超过 `mtimeToleranceSec` 秒时，直接跳过该文件（状态置为 `skipped`），不触发冲突弹窗。
  - `mtimeToleranceSec`：跳过未改文件的时间容差（秒，默认 `2`）。
  - `compressFolderUpload`：开启后上传目录尝试通过本地 `tar.gz` 流式打包并经 SSH exec 远端解压；远端无 `tar` 或禁止 shell exec 或目标目录已存在需合并冲突时，自动静默回退普通 SFTP 逐文件上传。
  - `archiveFolderDownload`：开启后下载目录尝试通过远端 `tar -czf -` 流式传回本地解压还原（严格校验路径防 `../` 穿越）；远端不支持或需要逐文件冲突决策时，自动静默回退普通 SFTP 逐文件下载。
- `result`: 回显当前生效的完整 `TransferOptions` 对象（同 `params` 结构）。

---

### 4.5 压缩与解压缩

#### `archive.compress`

- `params`:

```json
{
  "scope": "remote",
  "connectionId": "conn-1",
  "workingDir": "/var/www",
  "targets": ["dist", "index.html"],
  "outputName": "release.zip",
  "format": "zip"
}
```

- `scope` 枚举：`"local"` | `"remote"`（`local` 时 `connectionId` 可省略）。
- `format` 枚举：`"zip"` | `"tar.gz"`。
- `targets` 为相对 `workingDir` 的名称列表。
- `result`: `{"outputPath": "/var/www/release.zip"}`

#### `archive.extract`

- `params`:

```json
{
  "scope": "remote",
  "connectionId": "conn-1",
  "archivePath": "/var/www/release.zip",
  "destDir": "/var/www"
}
```

- 自动按扩展名识别 `.zip`、`.tar.gz`、`.tgz`、`.tar`。
- `result`: `{"destDir": "/var/www"}`

---

### 4.6 本机与远程目录差异对比

#### `diff.compare`

- `params`:

```json
{
  "connectionId": "conn-1",
  "localDir": "/Users/syn/proj",
  "remoteDir": "/srv/proj",
  "ignorePatterns": [".git", "node_modules", ".DS_Store", "__pycache__", ".build"],
  "mtimeToleranceSec": 2,
  "includeSame": false
}
```

- `result`:

```json
{
  "scanId": "scan-1",
  "localDir": "/Users/syn/proj",
  "remoteDir": "/srv/proj",
  "summary": {
    "totalCount": 12,
    "localOnlyCount": 2,
    "remoteOnlyCount": 1,
    "localNewerCount": 3,
    "remoteNewerCount": 0,
    "sizeMismatchCount": 0,
    "sameCount": 6
  },
  "items": []
}
```

---

## 5. 异步事件通知详细定义（Backend -> Frontend）

### 5.1 `ssh.hostKeyPrompt`

```json
{
  "promptId": "hk-1",
  "hostName": "10.0.1.24:22",
  "keyType": "ssh-ed25519",
  "fingerprint": "SHA256:abcdef123456...",
  "mismatch": false
}
```

### 5.2 `transfer.stateChanged`

```json
{
  "batchId": "batch-1",
  "itemId": "item-1",
  "direction": "upload",
  "localPath": "/Users/syn/Desktop/app.zip",
  "remotePath": "/var/www/app.zip",
  "state": "running",
  "totalBytes": 1048576,
  "transferredBytes": 0,
  "error": "",
  "errorKey": ""
}
```

- `state` 枚举：`"queued"` | `"running"` | `"paused"` | `"waiting_conflict"` | `"completed"` | `"skipped"` | `"failed"` | `"cancelled"`。

### 5.3 `transfer.progress`

```json
{
  "batchId": "batch-1",
  "itemId": "item-1",
  "transferredBytes": 524288,
  "totalBytes": 1048576,
  "speedBytesPerSec": 262144
}
```

### 5.4 `transfer.conflict`

```json
{
  "conflictId": "conf-1",
  "batchId": "batch-1",
  "itemId": "item-1",
  "direction": "upload",
  "source": {
    "path": "/Users/syn/Desktop/app.zip",
    "size": 1048576,
    "modTime": 1733900200,
    "isDir": false
  },
  "target": {
    "path": "/var/www/app.zip",
    "size": 900000,
    "modTime": 1733800000,
    "isDir": false
  }
}
```

### 5.5 `diff.progress`

```json
{
  "scanId": "scan-1",
  "scannedLocal": 120,
  "scannedRemote": 95,
  "currentPath": "src/components"
}
```

### 5.6 `connection.stateChanged`

```json
{
  "connectionId": "conn-1",
  "state": "disconnected",
  "reason": "EOF"
}
```

- `state` 枚举：`"connected"` | `"disconnected"` | `"reconnecting"`。

---

## 6. 标准错误码与 `errorKey` 枚举

| JSON-RPC `code` | `data.errorKey` | 说明 | 额外 `data` 字段 |
| --- | --- | --- | --- |
| `-32600` | `ERR_INVALID_REQUEST` | 非法 JSON-RPC 请求 | `detail` |
| `-32601` | `ERR_METHOD_NOT_FOUND` | 未知方法名 | `method` |
| `-32602` | `ERR_INVALID_PARAMS` | 参数缺失或类型非法 | `detail` |
| `-32001` | `ERR_AUTH_FAILED` | SSH 认证失败 | `detail` |
| `-32002` | `ERR_HOST_KEY_MISMATCH` | `known_hosts` 指纹不匹配 | `hostName`, `fingerprint` |
| `-32003` | `ERR_HOST_KEY_REJECTED` | 用户拒绝信任主机指纹 | `hostName` |
| `-32004` | `ERR_CONNECTION_NOT_FOUND` | `connectionId` 不存在或已关闭 | `connectionId` |
| `-32005` | `ERR_CONNECTION_LOST` | 远程连接中断 | `detail` |
| `-32006` | `ERR_PERMISSION_DENIED` | 权限不足 | `path`, `detail` |
| `-32007` | `ERR_NOT_FOUND` | 目标文件或目录不存在 | `path` |
| `-32008` | `ERR_ALREADY_EXISTS` | 目标路径已存在 | `path` |
| `-32010` | `ERR_REMOTE_COMMAND_MISSING` | 远端缺少压缩/解压命令 | `command`, `suggestion`, `detail` |
| `-32011` | `ERR_REMOTE_EXEC_UNSUPPORTED` | 远端账号禁止 shell exec | `detail` |
| `-32012` | `ERR_ARCHIVE_UNSUPPORTED_FORMAT` | 不支持的归档扩展名或格式 | `path` |
| `-32020` | `ERR_CANCELLED` | 请求被用户取消 | `requestId` |
| `-32099` | `ERR_INTERNAL` | 其他未分类内部错误 | `detail` |
