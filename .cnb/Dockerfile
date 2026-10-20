# CNB 统一基础镜像：云原生构建（CI）与云原生开发（dev env）共用同一份 Dockerfile
# 基础镜像用 CNB 官方默认开发环境 cnbcool/default-dev-env（内含 code-server、node、git、ssh 等）
# MoonBit 工具链下载源固定为中国站 cli.moonbitlang.cn（CNB 侧统一使用 .cn）
# GitHub 侧（Actions）不使用本镜像，改为直接走 cli.moonbitlang.com
#
# 工具链版本钉在 scripts/moon-version.sh：`moon info` 生成 .mbti 时，同一个
# 内建整数类型在 2026-10-12 那版印 `Int`、2026-10-16 那版印 `Int32`，本机、
# CNB、Actions 三处得看同一份输出。
#
# 安装走 scripts/install-moonbit.sh：unix.sh 只认 `latest` / `nightly`，
# 直接传版本号会被 CDN 回 403（镜像构建就挂在 403 上）。脚本装 latest 再核对
# 版本号，核对不过就让构建失败，而不是让另一个渲染器混进后面的检查。
FROM cnbcool/default-dev-env:latest

ARG MOONBIT_CLI=https://cli.moonbitlang.cn

# cnbcool/default-dev-env 预装里没有 C 编译器与 glibc 头文件，
# 而 `moon test --target all` 的 native 后端需要它们，这里补上。
# 该镜像已把 apt 源换成腾讯云镜像，安装速度有保障。
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl git bash \
        gcc libc6-dev \
        protobuf-compiler \
    && rm -rf /var/lib/apt/lists/*

# 落到 /opt/scripts/ 而不是 /opt/。install-moonbit.sh 读的是自己旁边的
# moon-version.sh，平铺到 /opt 也能找到；保留 scripts/ 是为了让镜像里的路径
# 与仓库一致，`.cnb.yml` 的 `by`、本机 `sh scripts/install-moonbit.sh` 说的是
# 同一件事，翻日志时不用换算落脚点。
#
# install-moonbit.sh 装完会跑 `moon version --all` 核对版本，所以 PATH 得先有
# ~/.moon/bin。原先 ENV 写在它后面，那条 RUN 是在没有 moon 的环境里跑的：
#
#   /opt/scripts/install-moonbit.sh: 行 37: moon: 未找到命令   (exit 127)
#
# install/unix.sh 只往 ~/.zshrc / ~/.bashrc 里追加 PATH，不动当前进程，所以
# 这一步必须自己带上。ENV 挪到 RUN 之前，`moon version --all` 那份核对才真
# 正跑在镜像里。
ENV PATH="/root/.moon/bin:${PATH}"

COPY scripts/moon-version.sh scripts/install-moonbit.sh /opt/scripts/
RUN MOONBIT_CLI="${MOONBIT_CLI}" sh /opt/scripts/install-moonbit.sh

# 独立再跑一次，出问题时能一眼看出是安装还是安装后的核对挂了。
RUN moon version --all
