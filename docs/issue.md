# 项目缺口与安全审计（issue）

本文把 [`docs/项目申报书.md`](项目申报书.md) 与当前实现逐项对照，记录工作树中仍存在的问题、已修复项与验收依据。本文不改实现代码，只作为后续排期和验收的依据。

审计基线：本轮修复后的工作树。`sh scripts/ci.sh fmt docs check info test coverage gate build` 通过：311/311 测试、`moon check --deny-warn`、`moon fmt --check`、`moon info` 幂等检查、debug + release 构建均通过；core-path 覆盖率 95.6%（1037/1084 行，阈值 80%）。文中行号对应这一基线。

## 本轮已修复

以下条目来自上一轮审计或本轮源码审查，现已有代码与回归测试，不再列为缺口：

- `normalize_where` 把 `$or` 旁的平铺 key 折进 OR 操作数：`$or` 现在被包进 `$and`，语义为合取（[guard.mbt](../guard.mbt)）。
- `Filter::with_metadata` 丢掉手写 `$and` 的兄弟 key：兄弟 key 现在作为新 `$and` 的操作数保留（[records.mbt](../records.mbt)）。
- 明文 HTTP 凭据检查的大小写绕过：改为遍历 header 名比较 `to_lower() == "authorization"`（[client.mbt](../client.mbt)）。
- URL userinfo 绕过 loopback 护栏：`http://localhost:8000@evil.example` 现在解析出真实 host `evil.example`，凭据被拒绝；`[::1]` IPv6 环路地址同时可用（[client.mbt](../client.mbt)）。
- 超过 60 秒的 timeout 被静默丢弃：deadline 与 retry backoff 使用不同的解析器（[timeout.mbt](../timeout.mbt)）。
- 直接构造 `RetryPolicy(max_attempts=0)` 导致 abort：使用处同时钳制上下界（[retry.mbt](../retry.mbt)）。
- 错误体 4 KiB 上限按字符而非 UTF-8 字节计：`truncate_error_body` 现在按字节截断且不切断字符（[error.mbt](../error.mbt)）。
- 错误体原文可能进日志：看起来回显 `Authorization` / Bearer / Basic / API key / 密码的响应体被替换为脱敏标记（[error.mbt](../error.mbt)）。
- 日志注入：拒绝非法 header 时不再把原始 header 名拼进错误信息；超时错误里的 URL 去掉 userinfo 与 query（[client.mbt](../client.mbt)、[url.mbt](../url.mbt)）。
- 路径段穿越：`..` / `.` 编码为 `%2E%2E` / `%2E`；`append_query` 在 `#fragment` 之前插入参数（[url.mbt](../url.mbt)）。
- NaN / ±Inf 进入 embedding 与 float metadata：`validate_finite` / `validate_embedding_values` / `validate_metadata_values` 在序列化前拒绝（[guard.mbt](../guard.mbt)）。
- 畸形 query 响应静默变空：`first_row` 对非空但非嵌套数组的字段抛 `Decode`；错类型的可选列单元格也抛 `Decode`（[query.mbt](../query.mbt)）。
- 小数 count 被截断、`heartbeat_value` 取对象第一个任意字段：`checked_int` 拒绝非整数；heartbeat 只认 `nanosecond heartbeat`（[guard.mbt](../guard.mbt)、[client.mbt](../client.mbt)）。
- 分块写入的 `sent` 在「2xx + 响应体损坏」时少算：2xx 到达即推进 `sent`，解析失败单独报 `Decode` 并计入 `PartialFailure`（[records.mbt](../records.mbt)、[guard.mbt](../guard.mbt)）。
- `PartialFailure` 被 `send` / `send_async` 的 catch-all 降级：透传列表补上该变体（[client.mbt](../client.mbt)、[async.mbt](../async.mbt)）。
- 空 `where` 子句判断不对称：`delete` 现在先归一化再判断，带 ids 时也拒绝 `$or: []`（[records.mbt](../records.mbt)）。
- 默认重发非幂等写：`may_retry` 默认只重试 `GET`、`PUT`、`/get`、`/query`、`/upsert`、`/update`；`/add`、`/delete`、create 类 POST 需显式 opt-in（[retry.mbt](../retry.mbt)）。
- 明文 HTTP 凭据护栏只认 `Authorization`：`X-Api-Key` / token / cookie 等凭据头与 URL 中的 `user:pass@` 现在同样被拒绝（[client.mbt](../client.mbt)）。
- 错误体脱敏只按关键字匹配：服务器原文回显已配置的凭据值时，整段错误体被替换为脱敏标记（[error.mbt](../error.mbt)、[client.mbt](../client.mbt)、[async.mbt](../async.mbt)）。
- 日志注入：服务端错误文本与调用方传入的 id / key / name 现在统一折叠 CR / LF / NUL 等控制字符（[error.mbt](../error.mbt) 及各校验点）。
- 畸形 query 列静默变空：顶层错类型列与错类型 embedding 单元格现在都抛 `Decode`（[query.mbt](../query.mbt)）。
- 规范化后隐藏的空 `$or`：`is_empty_clause` 递归检查嵌套布尔操作数，`delete` 不再看似成功却什么都没删（[guard.mbt](../guard.mbt)）。
- 内部 header 大小写敏感：`x-chroma-*` 指令现在按大小写不敏感读取并剥离，手写的 `Request` 也能获得 deadline（[timeout.mbt](../timeout.mbt)）。

## 仍然存在的问题

### 一、语义与文档（中低优先级）

- **重试没有端到端预算**（[async_http_transport.mbt](../async_http_transport.mbt)）：`Config::timeout_ms` 现在是明确的「单次请求超时」——每次 attempt 各自新建 `@async.with_timeout`，retry 的 sleep 在 deadline 之外，10 次重试 + backoff 的总墙钟可达数分钟。README 已按此语义写明；若需要调用级总时限，应新增独立的 `total_budget_ms` 并把 sleep 与所有 attempt 纳入同一预算。
- **README 漂移**（[README.mbt.md](../README.mbt.md)）：仍称 `ScriptedAsyncTransport` 是 package-private、query 的 `limit`/`offset` “still dropped”（实际为本地拒绝）、native/wasm/js 均可运行但 CI 门禁只在 native 上跑。
- **`docs/issue.md` 未从 README 的 Docs 列表链接**：读者可能据旧结论排期。

### 二、验收产物与质量门（中低优先级）

- **接口漂移检查范围不全**（[scripts/ci.sh](../scripts/ci.sh)）：脚本已经用「运行两次 `moon info` 再比较」检查幂等性，但只检查根包 `pkg.generated.mbti`，未检查 `cmd/main/pkg.generated.mbti`。`docs/CONTRIBUTING.md` 中关于这一步的描述需与实际行为同步。
- **示例进程退出码不可信**（[cmd/main/main.mbt](../cmd/main/main.mbt)）：heartbeat 失败时捕获错误后直接 `return`，`moon run cmd/main ...` 以 0 退出，集成脚本据此误判通过。失败应以非零码退出，并用 `defer` 保证中途 raise 时也清理集合。
- **`PUT` 要求 UUID 的验收项只有 happy path**（[scripts/integration.sh](../scripts/integration.sh)）：真服务器测试先把名字解析成 id 再 PUT，没有断言服务端对非 UUID 的 `400 ... not a valid UUIDv4`，也没有覆盖 variant 错误但版本为 4 的名字。
- **覆盖率门排除真实 socket transport**（[scripts/coverage_gate.sh](../scripts/coverage_gate.sh)）：`async_http_transport.mbt` 与 `cmd/main` 不在 unit 覆盖率内，只靠真服务器集成跑。
- **编译/测试只覆盖 native**：所有门禁使用 `TARGET="native"`，没有 wasm/js 的 check 或 build 门禁。

### 三、工程 hardening（低优先级）

- `.github/workflows/ci.yml` 通过管道安装 MoonBit CLI；`.cnb/Dockerfile` 使用 `cnbcool/default-dev-env:latest` 与多个 `curl | bash`；`scripts/integration.sh` 默认 `chromadb/chroma:latest`；`scripts/ci.sh` 每次 `moon update` 拉最新索引。上游安装脚本或镜像被投毒时，CI 会以仓库权限执行被篡改的代码；`latest` 漂移也可能让构建突然失败。
- 建议：CLI 与容器镜像按版本或 digest 固定；安装脚本 vendored 到仓库并校验 checksum；依赖更新改为显式/定时流程。

## 建议后续顺序

1. 给重试加入独立的调用级总预算，替代当前「每次 attempt 一个 deadline」的语义。
2. 修示例退出码与 `defer` 清理，避免集成测试假通过。
3. 同步 README 文档漂移，把本文链接进 Docs 列表。
4. 收紧质量门：两次 `moon info` 比较、纳入所有包的 `.mbti`、增加 wasm/js check/build。
5. CI 固定版本与镜像 digest。

每修一项都应同步补测试，并按 [`docs/CONTRIBUTING.md`](CONTRIBUTING.md) 的门禁运行 `moon fmt --check` / `moon check --deny-warn` / `moon test` / `moon info` / 覆盖率门槛；涉及线格式的改动还要跑 `scripts/integration.sh`。
