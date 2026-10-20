# CNB 统一基础镜像：云原生构建（CI）与云原生开发（dev env）共用同一份 Dockerfile
# 基础镜像用 CNB 官方默认开发环境 cnbcool/default-dev-env（内含 code-server、node、git、ssh 等）
# MoonBit 工具链下载源固定为中国站 cli.moonbitlang.cn（CNB 侧统一使用 .cn）
# GitHub 侧（Actions）不使用本镜像，改为直接走 cli.moonbitlang.com
#
# 工具链版本必须钉死：`moon info` 生成 .mbti 时，同一个内建整数类型在
# 2026-10-12 那版印 `Int`、2026-10-16 那版印 `Int32`。本机、CNB、Actions
# 三处看同一份输出，diff 才说明问题。
#
# 但只认 `latest`：安装脚本固定走 cli.moonbitlang.com，那个源只保留 latest
# 与 nightly 两个 tag，写具体版本号（如 0.1.20261016）会直接 403。所以「钉」
# 在这里等于「钉住 latest 是同一个构建」——脚本装到什么，下面的
# `moon version --all` 就打到 Dockerfile 里，镜像层也一起缓存、跟着变。
FROM cnbcool/default-dev-env:latest

ARG MOONBIT_CLI=https://cli.moonbitlang.cn
ARG MOONBIT_VERSION=latest

# cnbcool/default-dev-env 预装里没有 C 编译器与 glibc 头文件，
# 而 `moon test --target all` 的 native 后端需要它们，这里补上。
# 该镜像已把 apt 源换成腾讯云镜像，安装速度有保障。
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl git bash \
        gcc libc6-dev \
        protobuf-compiler \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL "${MOONBIT_CLI}/install/unix.sh" | bash -s -- "${MOONBIT_VERSION}"

ENV PATH="/root/.moon/bin:${PATH}"

RUN moon version --all
