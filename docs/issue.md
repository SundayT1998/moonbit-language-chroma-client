# 项目缺口与安全审计（issue）

本文记录把 [`docs/项目申报书.md`](项目申报书.md) 与当前实现逐项对照后的结论，以及一次只读的代码审计发现的问题和修复建议。本文不改代码，只作为后续排期和验收的依据。

审计基线：`main` 分支 `5fbb695`；`moon update && moon test` 通过（258/258），`moon check --deny-warn` 通过。文中行号对应这一基线。

## 已经核实为“已实现”的部分

为避免把已完成的项误报为缺口，先列出核对过的内容：

- 申报书列出的全部 v2 数据面端点均已实现，且每个公开方法都有同步 `xxx` 与异步 `xxx_async` 两个版本；逐端点的证据见 [`docs/chroma-api-coverage.md`](chroma-api-coverage.md)。
- 列式写入补 `null`、查询结果定长化、`delete` 的空过滤器拦截、`where` 归一化、基于 preflight 的分块写入与 `PartialFailure` 都有代码和测试覆盖。
- 自带的 `AsyncHttpTransport`、公开的同步 `MemoryTransport`、同步 retry/timeout 装饰器、真实服务器 CI 集成和 `cmd/main` 示例均存在。
- 申报书明确排除的项（`query_texts`、fork/search、`indexing_status`、租户管理、配置修改）属于有意不做，不是遗漏。

下面的条目才是真正的缺口和问题。

## 一、未实现或不完整的部分

### 1. 没有异步 retry 装饰器（高优先级）

- 现象：`RetryTransport` 只实现同步的 `Transport`（[retry.mbt:134](../retry.mbt#L134)），而自带的 `AsyncHttpTransport` 只实现 `AsyncTransport`（[async_http_transport.mbt:72](../async_http_transport.mbt#L72)）。所有 `*_async` 方法都要求 `T : AsyncTransport`。
- 影响：README 的示例（[README.mbt.md:507](../README.mbt.md#L507)，编译副本 [readme_test.mbt:199](../readme_test.mbt#L199)）把 `AsyncHttpTransport` 包进 `RetryTransport` 后得到的客户端根本不能调用异步方法；README 同一段还声称“bundled `AsyncHttpTransport` 会实际等待”，但同步 retry 链到不了它。申报书的“同步/异步双 flavour”在 retry 这一层没有兑现。
- 修复建议：新增 `pub(all) struct AsyncRetryTransport[T]` 实现 `AsyncTransport`，复用 `RetryPolicy` 和 `api_error`，在 `send_async` 里按状态重试；同时实现同步版异步版的 `on_retry` 与 `x-chroma-retry-delay-ms` 语义。修正 README/README 测试示例：要么展示 `AsyncRetryTransport` 包 `AsyncHttpTransport`，要么明确示例只适用于同步自定义 transport。

### 2. 异步内存脚本 transport 未公开

- 现象：同步 `MemoryTransport` 是公开 API（[request.mbt:58-98](../request.mbt#L58)），异步对应物只存在于白盒测试 [scripted_transport_wbtest.mbt](../scripted_transport_wbtest.mbt)，未出现在 [pkg.generated.mbti](../pkg.generated.mbti)。
- 影响：宿主想用脚本化响应测试自己的异步调用链时，必须自己写一遍录制/回放逻辑。
- 修复建议：把脚本结构提升到常规源文件，公开 `ScriptedAsyncTransport`（以及同步版的共用部分），保留 wbtest 中的行为测试；更新 `.mbti` 和 API 文档。

### 3. 示例程序未被 CI 真正执行

- 现象：`cmd/main` 实现了完整流程（[cmd/main/main.mbt:17-82](../cmd/main/main.mbt#L17)），但 [scripts/integration.sh:98](../scripts/integration.sh#L98) 只运行库测试；CI 其他步骤只编译该包。
- 影响：示例的端到端路径（真实 HTTP、清理集合）即使退化，CI 也不会发现；申报书第 50 行要求的“跑通全流程”只靠人工验证。
- 修复建议：在集成脚本里增加 `moon run cmd/main --target native -- "$ENDPOINT" <run-id>-demo`，把它放在库集成测试之后；示例已有的“先删后建/最后删除”语义保证可重复运行。

### 4. Copilot setup workflow 引用了不存在的文件

- 现象：[.github/workflows/copilot-setup-steps.yml:34](../.github/workflows/copilot-setup-steps.yml#L34) 调用 `sh scripts/install-moonbit.sh`，该脚本已在提交 `6180eb1` 中删除；[docs/CONTRIBUTING.md:15](CONTRIBUTING.md#L15) 也有同样的指引。
- 影响：该 workflow 的 MoonBit 安装步骤必然失败；新贡献者按 CONTRIBUTING 操作会卡住。
- 修复建议：把安装步骤改成与 [.github/workflows/ci.yml:20-29](../.github/workflows/ci.yml#L20) 一致的内联命令，并同步修正 CONTRIBUTING.md。

## 二、安全与健壮性问题

本节按严重性排序。凡涉及不可信输入（服务器响应、代理、配置、调用方构造的 filter），都给出具体的失败场景与建议。

### 高危

#### H1. 非 2xx 错误体无限制解析与打印

- 证据：32 MiB 检查只对成功路径生效（[client.mbt:114](../client.mbt#L114)、[async.mbt:46](../async.mbt#L46)）；错误路径直接把 body 交给 `api_error`（[client.mbt:111-113](../client.mbt#L111)），`ApiError::from_json` 解析并保存完整原文（[error.mbt:52-87](../error.mbt#L52)），`Show` 实现会原样打印 body（[error.mbt:139-151](../error.mbt#L139)）。
- 场景：恶意/被入侵的服务器或代理返回几 GB 的错误页，客户端在能报错之前就耗尽内存；若代理把请求头回显到错误页，token/Basic 凭据会被完整写进用户日志。
- 建议：把 `guard_response_body` 提到状态判断之前，对所有响应体统一限额；`ApiError::from_json` 只保留截断后的 body（例如 4 KiB）用于诊断，不保存全文；`Show` 对 body 做脱敏/截断，并在文档里说明错误体不可信。

#### H2. 响应限额在读取之后才执行

- 证据：自带 transport 用 `response_body.text()` 将整个响应读为字符串（[async_http_transport.mbt:130-138](../async_http_transport.mbt#L130)），客户端随后才检查长度（[client.mbt:124-134](../client.mbt#L124)）；限额常量在 [client.mbt:76](../client.mbt#L76)。
- 场景：服务端持续流式输出，32 MiB 的客户端检查永远等不到——内存在检查前已被吃满。
- 建议：在 transport 层先检查 `Content-Length`，并用带上限的流式读取（超过 `MAX_RESPONSE_BYTES` 立即中止）；客户端的检查保留作第二道防线。回复包体统一以字节数度量，避免 UTF-8 字符数与字节数混淆。

#### H3. 元数据整数转换越界

- 证据：`MetadataValue::from_json` 对 `abs() < 9.007e15`（2^53）的“整数”一律 `to_int()` 成 `Int32`（[types.mbt:108-118](../types.mbt#L108)）。
- 场景：服务器返回 `{"size": 5000000000}` 时得到溢出/回绕后的 `MInt`；调用方把结果写回会破坏已存数据。
- 建议：转换前检查 `Int32` 的最小/最大值和数值有限性；越界时返回 `MFloat`，或在严格模式下抛 `Decode`。补一条 2^31 边界的单元测试。

#### H4. 非幂等写入被自动重试

- 证据：`RetryTransport` 对 429/5xx 重试所有请求（[retry.mbt:151-175](../retry.mbt#L151)），包括 `add`（[records.mbt:266-281](../records.mbt#L266)）。
- 场景：服务器已提交某次 `add`、但响应是 5xx（超时/代理故障），重试会重发同一批 id，最终以 duplicate-id 400 失败，并掩盖分块写入的 `PartialFailure` 进度信息。
- 建议：默认只重试幂等方法（GET/DELETE/upsert/update 可按语义决定），`add` 默认不重试；若要重试非幂等写，必须要求显式开关并说明用 `upsert` 重放尾部，同时把重试与 `PartialFailure` 的 `sent` 语义打通。

### 中危

#### M1. `Filter::with_metadata` 修改共享的 JSON 状态

- 证据：[records.mbt:173-179](../records.mbt#L173) 从已有 clause 取出 `$and` 操作数数组后直接 `push`，没有复制；对比 `normalize_where` 的正确做法（[guard.mbt:279](../guard.mbt#L279)）。
- 场景：`let f2 = f1.with_metadata("b", ...)` 会同时改掉 `f1`。若 `f1` 是复用给 `delete` 的基础过滤器，后续调用会悄悄扩大或改变破坏性操作的过滤条件。这直接违背申报书“本地拦截破坏性操作”的承诺。
- 建议：`operands.copy()` 后再 push；补一条“派生 filter 不修改原 filter”的回归测试，覆盖 `get` 和 `delete` 两条路径。

#### M2. 内部头可被覆盖，retry 等待不受 deadline 约束

- 证据：配置头直接合并进请求头，不保留 `x-chroma-*` 前缀（[client.mbt:50-61](../client.mbt#L50)）；retry 睡眠发生在 `with_timeout` 包装之前（[async_http_transport.mbt:100-103](../async_http_transport.mbt#L100) 与 [114-128](../async_http_transport.mbt#L114)）；内部头的解析见 [timeout.mbt:70-96](../timeout.mbt#L70)。
- 场景：配置里设置 `x-chroma-retry-delay-ms = 2147483647` 会让每个请求阻塞约 24 天，且不受超时限制。
- 建议：在 `request_headers` 中拒绝/剥离保留前缀；把 retry 等待纳入 deadline 计时；内部头的数值解析加范围检查。

#### M3. 重试策略与数值转换缺少上界

- 证据：`RetryPolicy` 是 `pub(all)`，构造函数只 clamp 下界（[retry.mbt:8-19](../retry.mbt#L8)、[31-53](../retry.mbt#L31)）；`max_attempts` 直接用于循环条件（[retry.mbt:151](../retry.mbt#L151)）。
- 场景：调用方（或反序列化配置）直接构造 `max_attempts = 2147483647` 会导致近乎无限的请求。
- 建议：构造函数和使用点都设硬上界（例如 attempts ≤ 10、delay ≤ 60 s）；把字段改为私有并提供受校验的 setter。

#### M4. 不可信响应里的数值转换未校验

- 证据：`count` 解码（[client.mbt:199-218](../client.mbt#L199)）、集合字段（[collection.mbt:61-70](../collection.mbt#L61)）、preflight 的 `max_batch_size`（[preflight.mbt:19-29](../preflight.mbt#L19)）都直接 `Double.to_int()`。
- 场景：代理返回 `{"count": 1e30}` 或 `NaN` 会得到回绕的计数，影响分页决策；伪造的 `max_batch_size` 可让客户端关掉分块，把大批量写入压成单个必然失败的请求。
- 建议：所有外部数字先检查有限性和 `Int32` 范围，再转换；越界抛 `Decode` 而非静默使用垃圾值。

#### M5. CI 供应链未固定

- 证据：[.github/workflows/ci.yml:20-29](../.github/workflows/ci.yml#L20)、[48-57](../.github/workflows/ci.yml#L48)、[scripts/ci.sh:45-50](../scripts/ci.sh#L45)、[scripts/integration.sh:24](../scripts/integration.sh#L24)、[.cnb/Dockerfile:11-14](../.cnb/Dockerfile#L11) 通过管道执行远程安装脚本，镜像使用 `latest`，依赖索引每次 `moon update`。
- 场景：上游安装脚本或镜像被投毒时，CI 会以仓库权限执行被篡改的代码；`latest` 漂移也可能让构建突然失败。
- 建议：CLI 与容器镜像按版本或 digest 固定；安装脚本 vendored 到仓库并校验 checksum；受保护分支上的依赖更新改为显式/定时流程，而非每次构建都拉取最新索引。

#### M6. 集成测试的 Chroma 服务暴露在所有网卡

- 证据：[scripts/integration.sh:49-51](../scripts/integration.sh#L49) 使用 `-p "${PORT}:8000"`，绑定 0.0.0.0 且无认证。
- 场景：共享 runner 上的其他租户可直接读写/删除测试集合，导致集成测试随机失败或污染。
- 建议：改成 `-p "127.0.0.1:${PORT}:8000"`。

#### M7. 凭据可经明文 HTTP 发送，头部值未校验

- 证据：`with_token` / `with_basic_auth` 把凭据挂到任意 `endpoint`（[types.mbt:31-46](../types.mbt#L31)）；配置头不做校验直接进请求（[client.mbt:50-61](../client.mbt#L50)）。
- 场景：用户按 README 示例把 endpoint 指向非本机 `http://` 地址时，token/口令以明文上线；自定义 `Transport` 若不做 CRLF 过滤，含换行的头部值可能造成头注入。
- 建议：对非 loopback 的 `http://` + 凭据组合给出警告或直接拒绝（提供显式 `allow_insecure` 开关）；在 `with_header` 中拒绝 CR/LF 和空字节；文档明确凭据只应走 HTTPS。

#### M8. UUID 形态判断不完整

- 证据：`is_uuid_v4` 只检查 36 字符形状与版本位 `4`（[collections.mbt:157-196](../collections.mbt#L157)），命中就直接当 id 使用，跳过按名字查找。
- 场景：名为 `00000000-0000-4000-0000-000000000001` 的集合传给 `modify_collection` 时，PUT 会打到这个 id 而不是同名集合。
- 建议：同时校验 variant nibble（`8/9/a/b`）；更稳妥的做法是任何“名字”都先走 `get_collection`，只有显式声明“这是 id”时才跳过。

### 低危

#### L1. `list_collections` 的负数分页被静默丢弃

- 证据：[collections.mbt:7-12](../collections.mbt#L7) 和 [302-316](../collections.mbt#L302) 只在 `> 0` 时附加参数，不做 `validate_limit_offset`。
- 场景：调用者传入负数以为拿到了有界页，实际收到全部集合。
- 建议：与 `get` 保持一致，负数抛 `InvalidArgument`。

#### L2. query 的 `limit` / `offset` 被校验后忽略

- 证据：query body 构造在 [query.mbt:207-240](../query.mbt#L207)，而 `append_filter` 从不发送这两个字段（[query.mbt:273-296](../query.mbt#L273)）；行为已写在注释里，但调用方容易忽略。
- 场景：调用方用 `Filter::with_limit` 期望缩小搜索范围，实际得到未过滤集合的 `n_results` 条。
- 建议：直接拒绝 query filter 上的 `limit`/`offset`（抛 `InvalidArgument`），或在公开文档与 API 注释中显著标注“仅 get 有效”。

#### L3. 响应元素类型错误被静默跳过

- 证据：`string_array` 跳过非字符串 id（[query.mbt:80-86](../query.mbt#L80)），`embedding_array` 跳过非数字向量元素（[query.mbt:170-188](../query.mbt#L170)）。
- 场景：被篡改或损坏的响应 `ids: ["a", 123]` 返回 1 条结果而不报错，表现为“数据莫名缺失”。
- 建议：遇到意外元素类型抛 `ChromaError::Decode`，并在测试中固定该行为。

## 三、建议修复顺序

1. 先修数据正确性风险：M1（共享数组）、H3（整数越界）、M4（数值转换）、L3（静默丢元素）。
2. 再修资源与数据安全：H1、H2（响应体限额）、H4（重试非幂等写）、M2/M3（内部头与重试上界）。
3. 补齐承诺：1（异步 retry + 修正 README）、2（公开异步脚本 transport）、3（CI 跑示例）、4（Copilot workflow / CONTRIBUTING）。
4. 最后做工程 hardening：M5（CI 固定版本）、M6（绑定 loopback）、M7（凭据与头部校验）、M8（UUID variant）、L1/L2（参数语义）。

每修一项都应同步补测试，并按 [`docs/CONTRIBUTING.md`](CONTRIBUTING.md) 的门禁运行 `moon fmt --check` / `moon check --deny-warn` / `moon test` / `moon info` / 覆盖率门槛；涉及线格式的改动还要跑 `scripts/integration.sh`。
