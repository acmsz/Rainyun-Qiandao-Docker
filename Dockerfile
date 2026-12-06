# 基础镜像只用它的运行环境（Xvfb/supervisord、浏览器依赖库、matplotlib 字体等），
# 浏览器本身在下方统一替换为 Chrome for Testing，两个架构版本完全一致
FROM selenium/standalone-chrome:4.54.0-20261124

# 切换到 root 用户进行安装
USER root

# 只装缺的工具与中文字体（基础镜像自带 /home/seluser/venv 的 Python 3.14 与 pip，就是默认的 python3/pip3）
# 中文字体 fonts-wqy-zenhei（文泉驿正黑），否则验证码/签到页中文会显示成方块
RUN apt-get update && \
    apt-get install -y unzip curl tzdata fonts-wqy-zenhei && \
    rm -rf /var/lib/apt/lists/*

# 设置工作目录
WORKDIR /app

# 复制 requirements 文件
COPY requirements.txt .

# 安装依赖（官方 PyPI 源）
# opencv 声明的 numpy<2.3.0 在 Python 3.14 上没有 wheel，会让 pip 回退到源码编译并失败；
# numpy 按实际 ABI 兼容性另行安装，opencv 用 --no-deps 跳过该版本约束（实测 2.5.5 + opencv 4.12 可用）
RUN pip3 install --no-cache-dir "numpy>=2.3" && \
    pip3 install --no-cache-dir --no-deps "$(grep -i '^opencv' requirements.txt)" && \
    grep -vi '^opencv' requirements.txt > /tmp/req.txt && \
    pip3 install --no-cache-dir -r /tmp/req.txt

# 安装 Chrome for Testing：Google 官方自动化构建，amd64 / arm64 都有官方 chromedriver，
# 两端版本完全相同（selenium 自带的 chrome-for-testing 镜像只发 amd64，所以自己下）
ARG TARGETARCH
ARG CFT_VERSION=158.0.8127.107
RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64) plat="linux64" ;; \
      arm64) plat="linux-arm64" ;; \
      *) echo "unsupported arch: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    base="https://storage.googleapis.com/chrome-for-testing-public/${CFT_VERSION}/${plat}"; \
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 "${base}/chrome-${plat}.zip" -o /tmp/chrome.zip; \
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 "${base}/chromedriver-${plat}.zip" -o /tmp/chromedriver.zip; \
    mkdir -p /opt/cft; \
    unzip -q /tmp/chrome.zip -d /opt/cft; \
    unzip -q /tmp/chromedriver.zip -d /opt/cft; \
    rm -f /tmp/chrome.zip /tmp/chromedriver.zip; \
    chmod +x "/opt/cft/chrome-${plat}/chrome" "/opt/cft/chromedriver-${plat}/chromedriver"; \
    ln -sfn "/opt/cft/chrome-${plat}/chrome" /usr/bin/google-chrome; \
    ln -sfn "/opt/cft/chrome-${plat}/chrome" /usr/bin/google-chrome-stable; \
    ln -sfn "/opt/cft/chromedriver-${plat}/chromedriver" /usr/bin/chromedriver; \
    mkdir -p temp logs; \
    google-chrome --version; chromedriver --version

# 复制应用代码（放在最后：代码改动不会让上面的依赖安装和 CfT 下载层失效）
COPY . .

# 设置环境变量
ENV PYTHONUNBUFFERED=1
ENV DISPLAY=:99
ENV TZ=Asia/Shanghai
# 基础镜像自带 Xvfb，默认使用干净浏览器让页面自己的 Cap widget 完成验证
ENV CLEAN_BROWSER=true

RUN ln -snf /usr/share/zoneinfo/${TZ} /etc/localtime && \
    echo ${TZ} > /etc/timezone

# 运行应用
# 基础镜像没有 ENTRYPOINT（默认 CMD 才是启 supervisord/Xvfb 的 entry_point.sh），
# 我们覆盖了 CMD 就必须自己拉起虚拟屏，否则 CLEAN_BROWSER 的有头 Chrome 会直接崩溃
CMD ["sh", "-c", "Xvfb :99 -screen 0 1280x1024x24 >/tmp/xvfb.log 2>&1 & exec python3 rainyun.py"]
