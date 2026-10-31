# CNB 统一基础镜像：云原生构建（CI）与云原生开发（dev env）共用同一份 Dockerfile
# 基础镜像用 CNB 官方默认开发环境 cnbcool/default-dev-env（内含 code-server、node、git、ssh 等）
FROM cnbcool/default-dev-env:latest

# cnbcool/default-dev-env 预装里没有 C 编译器与 glibc 头文件，
# 而 `moon test --target all` 的 native 后端需要它们，这里补上。
# 该镜像已把 apt 源换成腾讯云镜像，安装速度有保障。
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl git bash \
        gcc libc6-dev \
        protobuf-compiler \
    && rm -rf /var/lib/apt/lists/*

# 工具链的版本不在这里决定，由 scripts/moon-version.sh 钉住，安装脚本负责核对：
# 上游只保留 `latest` 与 `nightly` 的产物，按版本号取 binaries/<version>/... 会 403。
#
# 之前这里直接 `curl ... | bash -s -- latest` 装完就完事，结果 Prepare 阶段挂在
# `Failed to download core from cores/core-latest.tar.gz` 上：一次 TLS 抖动
# (curl 35, unexpected eof) 就整层失败，重试要等整条流水线重跑。
# 现在走仓库里的 scripts/install-moonbit.sh —— 与 GitHub Actions、本地开发同一份
# 脚本，下载带重试，装完再核对是不是 scripts/moon-version.sh 那一版。
# 两个脚本由 .cnb.yml 的 `by` 拷进构建上下文，所以 COPY 得到。
COPY scripts/install-moonbit.sh scripts/moon-version.sh /opt/moonbit-install/

RUN sh /opt/moonbit-install/install-moonbit.sh

ENV PATH="/root/.moon/bin:${PATH}"

RUN moon version --all
