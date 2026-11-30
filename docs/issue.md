# 项目缺口与安全审计（issue）

本文把 [`docs/项目申报书.md`](项目申报书.md) 与当前实现逐项对照，记录**当前工作树**中仍然存在的问题、修复建议与验收依据。本文不改实现代码，只作为后续排期和验收的依据。

审计基线：当前工作树（未参考 git 历史）。`sh scripts/ci.sh` 通过：278/278 测试、`moon check --deny-warn`、`moon fmt --check`、`moon info` 幂等检查、debug + release 构建均通过；core-path 覆盖率 95.8%（907/946 行，阈值 80%）。文中行号对应这一基线。

> 上一轮审计中列出的 5 项数据正确性问题（批量 query 只返回第一行、get 结果不 padding、query 超长列静默截断、无 patch 字段的 update、空白 id）已逐项核实为**已修复**，有对应代码与测试，不再列为缺口。证据：`query.mbt:84-117` 两条解码路径都走 `pad_query_result`，`query.mbt:257` 拒绝第二个 query embedding，`guard.mbt:371-430` 对超长列抛 `Decode`，`records.mbt:124-138` 拒绝无 patch 的 update，`records.mbt:581-585` 拒绝空白 id。

## 已经核实为“已实现”的部分

- 申报书列出的全部 v2 数据面端点均已实现，且每个公开方法都有同步 `xxx` 与异步 `xxx_async` 两个版本；逐端点证据见 [`docs/chroma-api-coverage.md`](chroma-api-coverage.md)。公开接口见 `pkg.generated.mbti:169-210`，sync/async 签名一一对应。
- 四条非例行约束中的列式写入、分块写入 + `PartialFailure`、`where` 归一化 + 破坏性 `delete` 拦截、结果定长化都有代码和测试覆盖：`records.mbt:75-114`、`guard.mbt:196-253`、`records.mbt:439-491`、`query.mbt:84-117`。
- 同步/异步双 transport 体系：`AsyncHttpTransport`、`AsyncRetryTransport`、`ScriptedAsyncTransport`、`TimeoutTransport`/`TimeoutAsyncTransport` 均已公开并导出到 `.mbti`。
- 真实服务器 CI 集成、`cmd/main` 示例（含集成脚本中实际运行示例的步骤）、fmt/check/info/test/覆盖率/双构建质量门均已落实。
- 申报书明确排除的项（`query_texts`、fork/search、`indexing_status`、租户管理、配置修改）属于有意不做，不是遗漏。

下面的条目才是当前仍存在的缺口和问题。

## 一、数据正确性与过滤语义（高优先级）

### 1. `normalize_where` 把顶层 AND 变成 OR（高优先级，可能误删数据）

- 现象：`normalize_where` 把顶层 `$and`/`$or` 之外的平铺 key 折进操作符的操作数列表（[guard.mbt:277-316](../guard.mbt#L277-L316)）。代码注释明确说明平铺 key 是合取语义，但 `{"$or":[A],"b":B}`（`A OR B` 之外还要求 `b`）被折叠为 `{"$or":[A,B]}`，即 `A OR B`。
- 影响：`get`/`query` 返回不符合过滤条件的记录；`delete` 会删除调用方明确排除的记录。这是最严重的一类：静默、不可逆、且不是服务端能兜的约束。
- 修复建议：只在操作符为 `$and` 时折叠平铺 key；`$or` 旁边的 key 应包成 `{"$and":[{"$or":[A]},{"b":B}]}` 或原样保留交服务端处理。补 `$or` + 平铺 key 的回归测试（现状只有 `$and` 测试，[guard_test.mbt:185-203](../guard_test.mbt#L185-L203)）。

### 2. `Filter::with_metadata` 丢掉已有 `$and` 对象里的其他 key（高优先级，可能误删数据）

- 现象：`Some(Json::Object(fields)) if fields.contains("$and")` 分支只复制 `$and` 的操作数数组并调用 `where_and(operands)`，丢弃对象里的其他顶层字段（[records.mbt:189-212](../records.mbt#L189-L212)）。
- 场景：`Filter::new(where_clause=Some(@json.parse("{\"$and\":[A],\"b\":B}"))).with_metadata("c", MString("v"))` 得到 `{"$and":[A,c]}`，`b` 条件消失。
- 影响：与 1 类似，构造出来的过滤条件比调用方想要的更宽，`delete` 会多删。手工写 `$and` 再叠加 metadata 的用户会中招，`normalize_where` 也无能恢复已丢的 key。
- 修复建议：追加 metadata 条件时保留 `$and` 对象的其他键，把它们作为操作数包进新的 `$and`（例如 `{"$and":[A,{"b":B},{"c":...}]}`），或拒绝这种形状并提供明确的组合 API。补回归测试。

### 3. 明文 HTTP 的凭据检查可绕过（高优先级，凭据泄露）

- 现象：`request_headers` 用 `headers.contains("authorization")` 精确匹配（[client.mbt:73-79](../client.mbt#L73-L79)），但 `Config` 是 `pub(all)`，`with_header`/`with_headers` 按原名存储（[types.mbt:51-73](../types.mbt#L51-L73)），底层 `@ah.Headers` 是大小写不敏感的（[async_http_transport.mbt:86-90](../async_http_transport.mbt#L86-L90)）。相邻的内部 header 过滤已做 `to_lower()`（[client.mbt:91-93](../client.mbt#L91-L93)），此处不一致。
- 场景：`Config::new(endpoint="http://example.com:8000").with_header("Authorization", "Bearer secret")`，或直接用 `Config` 结构字面量。
- 影响：本地护栏不触发，token 以明文发往远端 HTTP 服务器；现有测试只覆盖小写拼写（[validation_test.mbt:287-297](../validation_test.mbt#L287-L297)）。
- 修复建议：检查前对 header 名做大小写归一化（遍历 key 比较 `to_lower() == "authorization"`）；把 `x-chroma-*` 过滤与凭据检查都下沉到 `Config` 的构造/修改入口，使直接构造也难绕过；补大小写拼写与直接构造的测试。

### 4. 超过 60 秒的 timeout 被静默丢弃（高优先级）

- 现象：`request_headers` 把 `Config::timeout_ms` 原样写成 `x-chroma-timeout-ms`（[client.mbt:80-82](../client.mbt#L80-L82)），但 `request_timeout_ms` 调用的 `parse_delay_ms` 把 `> MAX_RETRY_DELAY_MS`（60000）当作无效值返回 `None`（[timeout.mbt:70-97](../timeout.mbt#L70-L97)）。60 s 是重试退避上限，不是请求 deadline 上限。
- 场景：`Config::new().with_timeout_ms(120000)` 或 `TimeoutAsyncTransport::new(inner, 120000)` 配合 bundled `AsyncHttpTransport`。
- 影响：配置了 2 分钟 deadline，实际请求**没有超时**，与用户意图相反。
- 修复建议：deadline 使用独立的更大上限（或不设上限，只拒绝非正数/溢出）；把 retry-delay 与 timeout 的解析分开。补 120000 ms 的端到端 deadline 测试。

### 5. 默认重试会重发非幂等写（高优先级）

- 现象：`may_retry` 只排除 URL 以 `/add` 结尾的请求（[retry.mbt:235-241](../retry.mbt#L235-L241)、[async_retry.mbt:69-70](../async_retry.mbt#L69-L70)），其他 POST 一律视为可重放。
- 场景：(a) `delete` 带 `Filter(where_clause=..., limit=10)`：首次删 10 条后服务端回 5xx，重试再删 10 条；(b) `create_collection`（`get_or_create=false`）首次已提交后回 5xx，重试得到 409「已存在」；(c) `create_database` 同理。
- 影响：静默多删数据，或对“本次调用自己创建的资源”报告误导性错误；文档称默认重发是安全的，与事实不符。
- 修复建议：默认只重试 GET 与明确的幂等写（PUT/upsert/全量 update），把 DELETE 带 limit、create 类 POST 也列入默认不重试；保留显式 opt-in。补相应测试。

## 二、健壮性与资源边界（中优先级）

### 6. 直接构造 `RetryPolicy` 可导致进程 abort（中优先级）

- 现象：两个 retry transport 的 `send` 只钳制 `max_attempts` 上界（[retry.mbt:182-225](../retry.mbt#L182-L225)、[async_retry.mbt:74-100](../async_retry.mbt#L74-L100)）。`RetryPolicy` 是 `pub(all)`，调用方可绕过构造函数（[retry.mbt:24-48](../retry.mbt#L24-L48)）直接设 `max_attempts=0`，循环不执行，同步路径落到 `abort("retry loop never ran")`，异步路径同样 abort。
- 影响：库调用触发不可恢复的进程终止，而不是返回 `ChromaError`。
- 修复建议：使用处同时钳制下界（`max(1, ...)`）；补直接构造 `max_attempts=0` 的测试。

### 7. 畸形 query 响应静默变空结果（中优先级）

- 现象：`first_row` 只在 `value[0]` 是 `Json::Array` 时返回该数组，否则返回 `[]`（[query.mbt:102-130](../query.mbt#L102-L130)）。`from_query_json` 对扁平响应 `{"ids":["r1"],"documents":["d1"]}` 读出空 ids，padding 还让空结果看起来完整。
- 影响：服务端/代理返回形状不对的 200 响应时，真实命中被静默丢弃，调用方以为“查无结果”。
- 修复建议：对非空但不是嵌套数组的字段抛 `Decode`；保留多向量请求已被本地拒绝的设计，并在 API 注释中明确。

### 8. 已提交的分块在响应解析失败时不被计入 `sent`（中优先级）

- 现象：`send_json` 先解析响应体，`sent` 只在闭包正常返回后推进（[guard.mbt:217-253](../guard.mbt#L217-L253)、[records.mbt:327-331](../records.mbt#L327-L331)）。服务端已接受第 2 块但代理返回 200 + 非 JSON 时，`PartialFailure.sent` 只算到第 1 块。
- 影响：调用方按 `records[sent:]` 续传会重复写第 2 块（`add` 报重复 id，`upsert` 则产生误导性进度）。
- 修复建议：把“HTTP 2xx 已确认”与“响应体可解析”分开——2xx 到达即推进 `sent`，解析失败单独报 `Decode`（或 `PartialFailure` 的 cause），让 `sent` 始终反映真正落库的前缀；补 200 + 非 JSON 的分块测试。

### 9. 响应体限额仍是“先读完整再检查”，且单位不是字节（中优先级）

- 现象：`AsyncHttpTransport` 用 `@ah.request`/`read_all` 读完整响应后才检查 `MAX_RESPONSE_BYTES`（[async_http_transport.mbt:106-151](../async_http_transport.mbt#L106-L151)）；客户端侧的 `guard_response_body` 和 `truncate_error_body` 用 `String::length()` 计 UTF-16 码元而非字节（[client.mbt:187-197](../client.mbt#L187-L197)、[error.mbt:96-102](../error.mbt#L96-L102)），切片还可能切断 surrogate pair。
- 场景：恶意服务端快速返回 500 MiB body；或 4096 个 emoji（约 8192 字节）的错误体。
- 影响：内存在检查前被吃满；非 ASCII body 的实际上限是标称的两倍，截断可能产生非法字符串。
- 修复建议：transport 层先查 `Content-Length`，用带上限的流式读取超限即中止；客户端侧统一用 `String::to_bytes().length()`；README 中“bytes”的表述与实现同步。

### 10. 错误体原文可能被写进日志（中优先级）

- 现象：`ApiError::from_json` 保存最多 4 KiB 的原文前缀（[error.mbt:52-91](../error.mbt#L52-L91)），`Show` 在 `message` 为空时原样打印 body（[error.mbt:155-165](../error.mbt#L155-L165)）。代码注释已承认“代理把 Authorization 回显进错误页”的威胁，但只做了长度限制。
- 场景：代理把请求头中的 Bearer token 回显进 502 页面且不带 JSON envelope。
- 影响：调用方 `println(err)` 把凭据写入日志。
- 修复建议：对常见凭据模式（Bearer/Basic）做脱敏后再保存/展示，或只保留解析出的 `error_code`/`message`、丢弃原文 `body` 字段的自动展示；文档明确错误体不可信。

### 11. 可选列的错类型单元格静默变 `None`（中优先级）

- 现象：`optional_string_array` 与 `optional_number_array` 对非 string / 非 number 的单元格 push `None`（[query.mbt:145-166](../query.mbt#L145-L166)），而 `string_array` 与 `embedding_array` 会抛 `Decode`。
- 场景：`{"ids":["a"],"documents":[42],"distances":["0.1"]}`。
- 影响：损坏的响应里真实数据静默消失，调用方看到 `None` 而不是错误。
- 修复建议：类型不符的单元格抛 `Decode`，只对 JSON `null` 表示缺失；补测试。

### 12. 重试没有端到端预算（中优先级）

- 现象：`AsyncHttpTransport` 每次 attempt 各自新建 `@async.with_timeout`，retry 的 sleep 在 deadline 之外（[async_http_transport.mbt:100-128](../async_http_transport.mbt#L100-L128)）；`RetryTransport` 只重发请求不累计时间。
- 场景：`Config::timeout_ms = 30000`、最多 10 次重试时，backoff 等待约 35 s 加上 10×30 s 请求时间，总墙钟可达数分钟。
- 影响：README/申报书语境下的“30 秒 deadline”名不副实。
- 修复建议：把 retry 等待与所有 attempt 纳入同一个总预算；或明确把 `timeout_ms` 文档化为“单次请求超时”而非调用总时限。

## 三、本地校验的边界情况（低优先级）

- **`delete` 空子句判断不对称**（[records.mbt:446-458](../records.mbt#L446-L458)、[guard.mbt:333-348](../guard.mbt#L333-L348)）：带 `ids` 时 `{"$or":[]}` 被直接发送、静默删不到任何东西；反过来 `{"$and":[],"b":...}` 被 `is_empty_clause` 误判为空而拒绝，尽管 `normalize_where` 本可折叠成合法过滤。建议：无论有无 ids 都拒绝 `$or: []`，并让空 `$and` 与其他键共存时先归一化再判断。
- **`heartbeat_value` 取对象第一个任意字段当时间戳**（[client.mbt:349-379](../client.mbt#L349-L379)）：`{"elapsed":5}` 会返回 `5`。建议：只认文档字段名，或对重命名 envelope 施加更严格的形状检查。
- **小数 count 被截断**（[guard.mbt:12-19](../guard.mbt#L12-L19)、[client.mbt:262-281](../client.mbt#L262-L281)）：`3.9` 被 `Double::to_int()` 静默变成 `3`。建议：非整数值抛 `Decode`。
- **loopback 检测解析不完整**（[client.mbt:98-113](../client.mbt#L98-L113)）：`http://[::1]:8000` 被当作非本地，`http://localhost:8000@evil.com/` 被误判为本地。建议：用正确的 URL authority 解析（去 userinfo、识别 `[::1]`）。

## 四、文档漂移（低优先级，用户可见）

- [README.mbt.md:639-641](../README.mbt.md#L639-L641) 仍称 `ScriptedAsyncTransport` 是“package-private”、位于 `scripted_transport_wbtest.mbt`；实际已公开在 [scripted_async_transport.mbt:11](../scripted_async_transport.mbt#L11) 并导出到 `.mbti`。
- [README.mbt.md:570](../README.mbt.md#L570) 说“错误体在限额之前读取，长错误消息会完整到达调用方”，与已实现的 4 KiB 截断矛盾。
- [README.mbt.md:735-736](../README.mbt.md#L735-L736) 说 query 的 `limit`/`offset` “still dropped”，而代码已改为本地拒绝（[query.mbt:244-252](../query.mbt#L244-L252)）。
- [README.mbt.md:51-53](../README.mbt.md#L51-L53) 声称 native/wasm/js 都可运行，但 CI 质量门只在 native 上 check/test/build；跨平台声称未被验证（见 `scripts/ci.sh:24`、`moon.pkg` 的 `options(targets)`）。
- `query.mbt:207-209` 的 API 文档仍说 query 的 `limit`/`offset` “not forwarded”，而代码已改为本地拒绝（[query.mbt:244-252](../query.mbt#L244-L252)）；README 正文已是“rejected locally”，所以滞后的是生成 API 文档所依赖的注释。
- [README.mbt.md:647-649](../README.mbt.md#L647-L649) 列出的门禁步骤漏了 `update` 和 `docs`（[scripts/ci.sh:26](../scripts/ci.sh#L26)、[scripts/ci.sh:45-90](../scripts/ci.sh#L45-L90)），并把 `moon info` 步骤称为“freshness”，实际检查的是幂等性。
- 覆盖率门排除了真实 socket transport `async_http_transport.mbt` 与 `cmd/main`（[scripts/coverage_gate.sh:53-56](../scripts/coverage_gate.sh#L53-L56)）：申报书的“核心路径 ≥ 80%”达标，但最容易出问题的 HTTP 层不在 unit 覆盖率内，只靠真服务器集成跑。cobertura 显示该文件的行覆盖率仅约 65%，恰好被排除。
- `docs/issue.md`（本文）未从 README 的 Docs 列表（[README.mbt.md:10-23](../README.mbt.md#L10-L23)）链接，读者可能据旧结论排期；每次审计后应同步刷新本文。

## 五、验收产物与质量门未完全兑现（中低优先级）

- **接口漂移检查与文档承诺不符**（[scripts/ci.sh:97-122](../scripts/ci.sh#L97-L122)）：脚本注释和 `docs/CONTRIBUTING.md:232-236` 声称 `moon info` 运行两次、比较两次结果，实际只运行一次并与工作树中已提交的 `.mbti` 比较。工具链故意不固定，`Int`/`Int32` 渲染差异会让 CI 在没有源码改动的情况下失败。另只检查根包 `pkg.generated.mbti`，未检查 `cmd/main/pkg.generated.mbti`。建议：按注释实现“跑两次再比较”，并把所有包的 `.mbti` 纳入检查；同步修正 CONTRIBUTING 的描述。
- **示例进程的退出码不可信**（[cmd/main/main.mbt:30-35](../cmd/main/main.mbt#L30-L35)）：heartbeat 失败时捕获错误后直接 `return`，`moon run cmd/main ...` 以 0 退出，未做任何 create/write/query/cleanup。集成脚本 [scripts/integration.sh:114](../scripts/integration.sh#L114) 用退出码判定示例通过，无法区分“跑通全流程”和“服务端不可达”。建议：失败时以非零退出码结束；并用 `defer` 保证中途 raise 也清理集合。
- **`PUT` 要求 UUID 的验收项只有 happy path**（[scripts/integration.sh](../scripts/integration.sh) 与 `chroma_wbtest.mbt:302-329`）：真服务器测试先把名字解析成 id 再 PUT，没有断言服务端对非 UUID 的 `400 ... not a valid UUIDv4`，也没有用 UUID 形状但 variant 错误的名字走 `is_uuid_v4` 分支（[collections.mbt:153-200](../collections.mbt#L153-L200)）。`docs/chroma-api-coverage.md:52-57` 声称该约束有 live-server 测试，实际没有。建议：补两条 live 断言（合法 UUID 名字跳过 GET；非 UUID/variant 错误名字走 GET 并成功返回），或更正文档措辞。
- **编译/测试只覆盖 native**：所有门禁使用 `TARGET="native"`（[scripts/ci.sh:24](../scripts/ci.sh#L24)、[scripts/ci.sh:94](../scripts/ci.sh#L94)、[scripts/ci.sh:127](../scripts/ci.sh#L127)、[scripts/ci.sh:154-156](../scripts/ci.sh#L154-L156)），而 README 声称 native/wasm/js 均可运行；没有 wasm/js 的 check 或 build 门禁。

## 六、工程 hardening（低优先级）

- `.github/workflows/ci.yml:24-27`、`.github/workflows/ci.yml:51-55` 通过管道安装 MoonBit CLI；`.cnb/Dockerfile:2-14` 使用 `cnbcool/default-dev-env:latest` 与多个 `curl | bash`；`scripts/integration.sh:24` 默认 `chromadb/chroma:latest`；`scripts/ci.sh:45-50` 每次 `moon update` 拉最新索引。上游安装脚本或镜像被投毒时，CI 会以仓库权限执行被篡改的代码；`latest` 漂移也可能让构建突然失败。
- 建议：CLI 与容器镜像按版本或 digest 固定；安装脚本 vendored 到仓库并校验 checksum；依赖更新改为显式/定时流程。

## 七、建议修复顺序

1. **数据正确性 / 凭据安全**：一.1（`normalize_where`）、一.2（`with_metadata` 丢键）、一.3（明文凭据）、一.4（>60s timeout）、一.5（非幂等重试）。前两项可直接误删数据，优先修。
2. **健壮性与资源边界**：二.6（`max_attempts=0` abort）、二.7（畸形 query 行）、二.8（分块 `sent` 准确性）、二.9（响应体限额/字节单位）、二.10（错误体脱敏）、二.11（错类型列）、二.12（端到端预算）。
3. **本地校验、文档与验收门**：三的边界情况、四的 README 漂移，以及五的接口漂移检查、示例退出码、UUID live 断言、跨平台门禁。
4. **工程 hardening**：六的 CI 固定版本与镜像。

每修一项都应同步补测试，并按 [`docs/CONTRIBUTING.md`](CONTRIBUTING.md) 的门禁运行 `moon fmt --check` / `moon check --deny-warn` / `moon test` / `moon info` / 覆盖率门槛；涉及线格式的改动还要跑 `scripts/integration.sh`。
