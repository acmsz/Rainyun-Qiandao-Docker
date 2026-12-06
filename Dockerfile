# 轻量基础镜像：官方 Debian slim + 系统 Python，只装 Chrome 运行库、Xvfb 和中文字体。
# 旧版用 selenium/standalone-chrome 做基础镜像，自带整套 Selenium Grid(Java)/Node/supervisord，
# 又把 CfT Chrome 重下一份，镜像体积翻倍，这里全部换成最小依赖集。
#
# 两阶段构建：curl/unzip 只在下载解压 Chrome for Testing 时用，不进最终镜像。
# 所有 apt/pip/下载目录都挂了 BuildKit 缓存，重复构建不会重新下载（缓存不进镜像）。

# ---------------------------------------------------------------- 构建阶段
FROM debian:bookworm-slim AS cft

# 国内本地构建可传 --build-arg DEB_MIRROR=mirrors.aliyun.com 换源；CI 不传，走官方源
ARG DEB_MIRROR=deb.debian.org
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    [ "${DEB_MIRROR}" = "deb.debian.org" ] || \
      sed -i "s|deb.debian.org|${DEB_MIRROR}|g" /etc/apt/sources.list /etc/apt/sources.list.d/*; \
    apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates curl unzip

# Chrome for Testing：Google 官方自动化构建，amd64 / arm64 都有官方 chromedriver，
# 两端版本完全相同（selenium 自带的 chrome-for-testing 镜像只发 amd64，所以自己下）
ARG TARGETARCH
ARG CFT_VERSION=158.0.8127.107
RUN --mount=type=cache,target=/tmp/cft-dl,sharing=locked \
    set -eux; \
    case "${TARGETARCH}" in \
      amd64) plat="linux64" ;; \
      arm64) plat="linux-arm64" ;; \
      *) echo "unsupported arch: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    base="https://storage.googleapis.com/chrome-for-testing-public/${CFT_VERSION}/${plat}"; \
    dl="/tmp/cft-dl/${CFT_VERSION}-${plat}"; \
    mkdir -p "${dl}"; \
    [ -s "${dl}/chrome.zip" ] || \
      curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 "${base}/chrome-${plat}.zip" -o "${dl}/chrome.zip"; \
    [ -s "${dl}/chromedriver.zip" ] || \
      curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 "${base}/chromedriver-${plat}.zip" -o "${dl}/chromedriver.zip"; \
    mkdir -p /opt/cft; \
    unzip -q -o "${dl}/chrome.zip" -d /opt/cft; \
    unzip -q -o "${dl}/chromedriver.zip" -d /opt/cft; \
    cd "/opt/cft/chrome-${plat}"; \
    # 语言包只留中文，其余几十种 locale pak 删掉
    find locales -type f ! -name 'zh-CN.pak' -delete; \
    # WidevineCdm 是 DRM 解密模块，签到/验证码用不到，21MB 直接不要
    rm -rf WidevineCdm; \
    chmod +x chrome; \
    chmod +x "/opt/cft/chromedriver-${plat}/chromedriver"

# ---------------------------------------------------------------- 运行阶段
FROM debian:bookworm-slim

ENV PYTHONUNBUFFERED=1 \
    DISPLAY=:99 \
    TZ=Asia/Shanghai \
    LANG=zh_CN.UTF-8 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    # 干净浏览器：跳过 stealth/指纹脚本，让页面自己的 Cap widget 完成验证
    CLEAN_BROWSER=true

# Chrome 官方运行库清单 + Xvfb 虚拟屏 + 中文字体（fonts-wqy-zenhei，否则中文显示成方块）
ARG DEB_MIRROR=deb.debian.org
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    [ "${DEB_MIRROR}" = "deb.debian.org" ] || \
      sed -i "s|deb.debian.org|${DEB_MIRROR}|g" /etc/apt/sources.list /etc/apt/sources.list.d/*; \
    apt-get update && \
    apt-get install -y --no-install-recommends \
      ca-certificates tzdata xvfb fonts-wqy-zenhei \
      python3 python3-venv \
      libasound2 libatk1.0-0 libatk-bridge2.0-0 libatspi2.0-0 libcairo2 libcups2 \
      libdbus-1-3 libdrm2 libexpat1 libgbm1 libglib2.0-0 libnspr4 libnss3 \
      libpango-1.0-0 libx11-6 libxcb1 libxcomposite1 libxdamage1 libxext6 \
      libxfixes3 libxkbcommon0 libxrandr2 && \
    # xvfb -> libgl1 -> libglx-mesa0 -> libgl1-mesa-dri 会带进 114MB 的 libLLVM15、
    # 25MB 的 DRI 驱动和 23MB 的 libz3（外加 libxml2/libicu 共 ~200MB）。
    # Chrome 走自带 SwiftShader 软渲染，用不到这套 GLX 软件渲染栈，强制摘掉；
    # 注意必须和 apt-get install 同层删除，否则文件仍留在上一层镜像里。
    dpkg --purge --force-depends libgl1-mesa-dri libllvm15 libz3-4 libxml2 libicu72 && \
    rm -rf /usr/lib/x86_64-linux-gnu/gconv \
           /var/cache/apt/* /usr/share/doc/* /usr/share/man/* && \
    ln -snf /usr/share/zoneinfo/${TZ} /etc/localtime && echo ${TZ} > /etc/timezone

WORKDIR /app

# 依赖装进 venv；pip 缓存挂到构建缓存，重复构建不用重下 95MB 的 opencv/numpy。
# 不预编译 .pyc；venv 建好后 ensurepip 用的系统 wheel 也用不上了，同层删掉
COPY requirements.txt .
RUN --mount=type=cache,target=/root/.cache/pip,sharing=locked \
    python3 -m venv /opt/venv && \
    /opt/venv/bin/pip install --no-compile --retries 10 --timeout 60 -r requirements.txt && \
    rm -rf /usr/share/python-wheels
ENV PATH=/opt/venv/bin:$PATH

# 只复制构建阶段准备好的 Chrome/ChromeDriver（curl、unzip 等构建工具不进最终镜像）
COPY --from=cft /opt/cft /opt/cft
ARG TARGETARCH
RUN set -eux; \
    case "${TARGETARCH}" in \
      arm64) plat="linux-arm64" ;; \
      *) plat="linux64" ;; \
    esac; \
    ln -sfn "/opt/cft/chrome-${plat}/chrome" /usr/bin/google-chrome; \
    ln -sfn "/opt/cft/chrome-${plat}/chrome" /usr/bin/google-chrome-stable; \
    ln -sfn "/opt/cft/chromedriver-${plat}/chromedriver" /usr/bin/chromedriver; \
    mkdir -p temp logs; \
    google-chrome --version; chromedriver --version

# 复制应用代码（放在最后：代码改动不会让上面的依赖安装和 CfT 下载层失效）
COPY . .

# 运行应用：Xvfb 虚拟屏必须常驻，否则 CLEAN_BROWSER 的有头 Chrome 会直接崩溃
CMD ["sh", "-c", "Xvfb :99 -screen 0 1280x1024x24 >/tmp/xvfb.log 2>&1 & exec python3 rainyun.py"]
