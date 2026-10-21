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

# MoonBit 工具链版本。固定版本号是为了让镜像可复现，但要注意上游只长期
# 保留 `latest` 与 `nightly` 的产物：按版本号取
# /binaries/<version>/moonbit-linux-x86_64.tar.gz 会 404/403（0.1.20261016 已经如此），
# 而这两个别名的地址一直可下载。默认走 latest；要复现旧镜像就改成 nightly。
ARG MOONBIT_VERSION=latest

# 安装脚本内部把下载域名写死成 cli.moonbitlang.com，不看任何自定义域名的环境变量：
# cli.moonbitlang.cn 上的 install/unix.sh 与 .com 那份字节相同，只是 302 跳回 .com。
# 之前这里设的 MOONBIT_CLI=https://cli.moonbitlang.cn 因此从未生效；真正的失败原因是
# 固定版本号取不到产物，跟域名无关。
#
# 版本通过脚本的第一个位置参数传入（脚本里的 MOONBIT_INSTALL_VERSION 也认，
# 但显式传参更好读）。安装完成后用 `moon version --all` 把实际装到的版本打进层
# 日志里，这样镜像里到底是哪一版一查日志就知道，不用猜。
RUN curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash -s -- "${MOONBIT_VERSION}"

ENV PATH="/root/.moon/bin:${PATH}"

RUN moon version --all
