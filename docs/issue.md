# 项目缺口与安全审计（issue）

本文记录把 [`docs/项目申报书.md`](项目申报书.md) 与当前实现逐项对照后的结论，以及一次只读的代码审计发现的问题和修复建议。本文不改代码，只作为后续排期和验收的依据。

审计基线：当前工作树（未参考 git 历史）。`sh scripts/ci.sh` 通过：271/271 测试、`moon check --deny-warn`、`moon fmt --check`、`moon info` 幂等检查、debug + release 构建均通过，core-path 覆盖率 95.8%（894/933，阈值 80%）。文中行号对应这一基线。

> 前一轮审计（基线 `5fbb695`）列出的问题——异步 retry 装饰器、公开异步脚本 transport、示例进入集成 CI、Copilot workflow 安装脚本、错误体无限制解析/打印、整数越界、非幂等写重试、共享 JSON 数组、内部头覆盖、重试上界、数值转换、CI 服务暴露、UUID variant、负数分页、query limit/offset 静默忽略、响应元素类型静默跳过——已逐项核实为**已修复**，不再列为缺口。核对证据分散在 `async_retry.mbt`、`scripted_async_transport.mbt`、`retry.mbt`、`types.mbt`、`guard.mbt`、`client.mbt`、`collections.mbt`、`query.mbt`、`scripts/integration.sh` 等文件及其测试中。

## 已经核实为“已实现”的部分

- 申报书列出的全部 v2 数据面端点均已实现，且每个公开方法都有同步 `xxx` 与异步 `xxx_async` 两个版本；逐端点证据见 [`docs/chroma-api-coverage.md`](chroma-api-coverage.md)。
- 四条非例行约束中的三条——列式写入补 `null`、分块写入 + `PartialFailure`、`where` 归一化 + 破坏性 `delete` 拦截——有代码和测试覆盖。
- 同步/异步双 transport 体系：`AsyncHttpTransport`、`AsyncRetryTransport`、`ScriptedAsyncTransport`、`TimeoutTransport`/`TimeoutAsyncTransport` 均已公开。
- 真实服务器 CI 集成、`cmd/main` 示例（含集成脚本中实际运行示例的步骤）、fmt/check/info/test/覆盖率/双构建质量门均已落实。
- 申报书明确排除的项（`query_texts`、fork/search、`indexing_status`、租户管理、配置修改）属于有意不做，不是遗漏。

下面的条目才是当前仍存在的缺口和问题。

## 一、未实现或不完整的部分

### 1. 批量 query 只返回第一行结果（高优先级，数据正确性）

- 现象：`query_embeddings(embeddings : Array[Embedding])` 接受任意数量的查询向量（[query.mbt:204](../query.mbt#L204)），但 `QueryResult::from_query_json` 只取 `first_row()` 的 `value[0]`，其余行被静默丢弃（[query.mbt:91-124](../query.mbt#L91-L124)）。同步与异步两条路径都走这里（[query.mbt:257-267](../query.mbt#L257-L267)、[async.mbt:341-344](../async.mbt#L341-L344)）。
- 影响：调用方一次传入 10 个 query vector、期望 10 组邻居，实际只拿到第 1 组；其余 9 组即使服务端返回，也不报错地消失。申报书第 44 行的“查询结果定长化”和 docs 中“one row per query embedding”的描述都没有兑现。[protocol-constraints.md:217-238](protocol-constraints.md#L217-L238) 描述的是每行一组结果，但没有标注“只取第一行”。
- 修复建议：二选一——(a) 公开返回 `Array[QueryResult]` 或嵌套列结构，对所有行做 padding；(b) 在 `validate_query_inputs` 中拒绝 `embeddings.length() > 1`，并在 README、申报书与 API 注释中明确“仅支持单 query”。当前测试没有任何多向量查询用例（如 [client_test.mbt:254](../client_test.mbt#L254)、[guard_test.mbt:246](../guard_test.mbt#L246)、[scripted_async_wbtest.mbt:260](../scripted_async_wbtest.mbt#L260)），需要补回归测试。

### 2. `get` 的查询结果不做 padding（中优先级）

- 现象：`pad_query_result` 只在 `QueryResult::from_query_json` 调用（[query.mbt:110](../query.mbt#L110)）；`get` 和 `peek` 使用的 `QueryResult::from_json` 直接拼装字段，不 padding（[query.mbt:80-87](../query.mbt#L80-L87)，调用点 [records.mbt:487](../records.mbt#L487)、[async.mbt:318](../async.mbt#L318)、[async.mbt:361](../async.mbt#L361)）。
- 影响：响应里 `ids: ["a", "b"]` 而 `documents: ["x"]` 时，调用方按下标读 `result.documents[1]` 会越界 abort——正是申报书第 44 行承诺消除的失败。
- 修复建议：让 `from_json` 也走 `pad_query_result`，并补一条“短列 get 响应按 ids 等长”的解码测试。

### 3. query 结果列过长被静默截断（中优先级）

- 现象：`pad_to` / `pad_metadata_to` 在列长度大于 `ids` 时执行 `out[:rows]`（[guard.mbt:380-407](../guard.mbt#L380-L407)）。
- 影响：被篡改或损坏的响应（如 `ids: ["a"]`、`documents: ["x", "y"]`）会悄悄丢掉 `"y"`，表现为“数据莫名缺失”，而不是报错。
- 修复建议：列长超过 `ids.length()` 时抛 `ChromaError::Decode`；测试固定这一行为。

### 4. `update` 无 patch 字段时静默 no-op（低优先级）

- 现象：`update` 允许记录不带 embedding（[records.mbt:346-347](../records.mbt#L346-L347)），`records_to_columns` 始终发送 `embeddings` 列（缺失则为 `[null]`），但若没有 document/metadata 可发，body 不含任何补丁字段（[records.mbt:75-114](../records.mbt#L75-L114)）。
- 场景：`client.update(c, [{id:"r1"}])` 构造出 `{"ids":["r1"],"embeddings":[null]}`，服务端静默 no-op，调用方以为更新成功。
- 建议：本地校验“至少有一个 patch 字段”，抛 `InvalidArgument`。

### 5. 空白 id 未被拒绝（低优先级）

- 现象：`validate_records` 只拒绝 `record.id == ""`（[records.mbt:549-554](../records.mbt#L549-L554)），`"   "` 等空白 id 会通过校验并被发送。
- 场景：服务端返回笼统的 400，违背申报书“指名第几条记录”的本地校验承诺。
- 建议：用 trim 后判空，保留原来的 index 错误信息。

## 二、安全与健壮性残余问题

### H1. 重试没有端到端预算（中危）

- 证据：`AsyncHttpTransport` 每次 attempt 都新建 `@async.with_timeout`（[async_http_transport.mbt:114-128](../async_http_transport.mbt#L114-L128)），而 retry 的 sleep 在 deadline 之外（[async_http_transport.mbt:100-103](../async_http_transport.mbt#L100-L103)）；`RetryTransport` 只重发请求，不累计时间（[retry.mbt:196-220](../retry.mbt#L196-L220)、[async_retry.mbt:79-99](../async_retry.mbt#L79-L99)）。
- 场景：`Config::timeout_ms = 30000`、最多 10 次重试时，backoff 等待约 35 s 加上 10×30 s 的请求时间，总墙钟时间可达数分钟。“30 秒 deadline”名不副实。
- 建议：把 retry 等待与所有 attempt 纳入同一个总预算（如 alongside `x-chroma-timeout-ms` 的剩余时间），或在文档中明确 `timeout_ms` 是“单次请求超时”而非“调用总时限”。

### H2. 明文 HTTP 的凭据检查可绕过（中危）

- 证据：`request_headers` 用 `headers.contains("authorization")` 精确匹配（[client.mbt:73-79](../client.mbt#L73-L79)），`Config` 是 `pub(all)`，`with_header`/`with_headers` 不归一化名称（[types.mbt:7-73](../types.mbt#L7)），`AsyncHttpTransport` 用大小写不敏感键传递头部（[async_http_transport.mbt:86-90](../async_http_transport.mbt#L86-L90)）。
- 场景：配置里写 `"Authorization"` 而不是 `"authorization"`，检查漏过，token 以明文发往远端 `http://` 服务器；直接构造 `Config` 也能绕过。
- 建议：检查前对头部名做大小写归一化；把内部 `x-chroma-*` 过滤下沉到 `Config` 的构造/修改入口，而不只在 `request_headers` 中做。

### H3. 响应体限额仍是“先读完整再检查”（中危）

- 证据：`AsyncHttpTransport` 通过 `@ah.request` / `read_all()` 将整个响应读完后，才检查 `MAX_RESPONSE_BYTES`（[async_http_transport.mbt:106-155](../async_http_transport.mbt#L106-L155)）；`Request`/`Response` 的 `body` 字段是 `String`，客户端侧检查用 `String::length()`（[client.mbt:128、187-197](../client.mbt#L128)），而 MoonBit 的 `String::length` 是 UTF-16 code unit 数（[core/builtin/string.mbt:44-59](/root/.moon/lib/core/builtin/string.mbt#L44-L59)），不是字节数。
- 场景：恶意服务器快速返回一个 500 MiB 响应时，内存在检查前已被吃满；UTF-16 计数让 4 字节字符的 body 实际字节数可达到标称上限的两倍。
- 建议：在 transport 层先查 `Content-Length`，并用带上限的流式读取超限即中止；客户端侧用 `String::to_bytes().length()` 统一字节度量。README 中“bytes”的表述与代码保持一致（[README.mbt.md:557-564](../README.mbt.md#L557-L564)）。

### H4. 错误体只截断、不脱敏（中危）

- 证据：`ApiError::from_json` 保存 4 KiB 原文前缀（[error.mbt:52-56、96-102](../error.mbt#L52)），`Show` 在 `message` 为空时原样打印 body（[error.mbt:155-165](../error.mbt#L155-L165)）。
- 场景：代理把 `Authorization` 回显进 502 错误页时，token 仍会被 `println(err)` 写进日志。代码注释明确把凭据回显列为威胁，但只做了长度限制。
- 建议：对常见的凭据模式（Bearer/Basic）做脱敏后再保存/展示，或只保留解析出的 `error_code`/`message`，不保存原文；文档明确错误体不可信。

### M1. CI 供应链仍未固定（低危，工程 hardening）

- 证据：[.github/workflows/ci.yml:20-29](../.github/workflows/ci.yml#L20)、[scripts/integration.sh:24](../scripts/integration.sh#L24)、[scripts/ci.sh:45-50](../scripts/ci.sh#L45)、[.cnb/Dockerfile](../.cnb/Dockerfile) 仍通过管道安装远程脚本、使用 `chromadb/chroma:latest`、每次 `moon update` 拉最新索引。
- 影响：上游安装脚本或镜像被投毒时，CI 会以仓库权限执行被篡改的代码；`latest` 漂移也可能让构建突然失败。
- 建议：CLI 与容器镜像按版本或 digest 固定；安装脚本 vendored 到仓库并校验 checksum；依赖更新改为显式/定时流程。

## 三、文档漂移（低危，但用户可见）

- [README.mbt.md:625-628](../README.mbt.md#L625-L628) 仍称 `ScriptedAsyncTransport` 是“package-private”、位于 `scripted_transport_wbtest.mbt`；实际上已公开在 [scripted_async_transport.mbt:11](../scripted_async_transport.mbt#L11) 并导出到 `.mbti`。
- [README.mbt.md:563-564](../README.mbt.md#L563-L564) 说“错误体在限额之前读取，长错误消息会完整到达调用方”，与已实现的 4 KiB 截断矛盾。
- README 的 pagination 一节（第 429–432 行）说 query `limit`/`offset` “not forwarded”，而代码已改为直接拒绝（[query.mbt:234-241](../query.mbt#L234-L241)）；需要同步措辞。
- README 的 retry 一节多处提到“bundled transport 会 sleep / 用 setTimeout 的回调”，实际同步 `RetryTransport` 不 sleep、只有自带异步 transport 读延迟头；表述需要统一。

## 四、建议修复顺序

1. 先修数据正确性：批量 query 只返回第一行（一.1）、`get` 结果不 padding（一.2）、query 超长列静默截断（一.3）。三者都直接违背申报书的核心承诺。
2. 再修安全/资源边界：端到端重试预算（H1）、明文凭据检查绕过（H2）、错误体脱敏（H4）、响应体流式限额与字节度量（H3）。
3. 补齐本地校验与文档：无 patch 字段的 update（一.4）、空白 id（一.5）、README 漂移。
4. 最后做工程 hardening：CI 固定版本与镜像（M1）。

每修一项都应同步补测试，并按 [`docs/CONTRIBUTING.md`](CONTRIBUTING.md) 的门禁运行 `moon fmt --check` / `moon check --deny-warn` / `moon test` / `moon info` / 覆盖率门槛；涉及线格式的改动还要跑 `scripts/integration.sh`。
