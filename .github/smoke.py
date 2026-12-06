"""CI 冒烟测试：在 Xvfb 虚拟屏上真启动一次有头 Chrome，确认镜像里的 Selenium 链路可用。

由 .github/workflows/docker-publish.yml 以
  DISPLAY=:99 python3 /smoke.py
的形式挂载进容器执行。
"""
from selenium import webdriver
from selenium.webdriver.chrome.service import Service

o = webdriver.ChromeOptions()
for a in ("--no-sandbox", "--disable-dev-shm-usage", "--window-size=1280,900"):
    o.add_argument(a)
d = webdriver.Chrome(service=Service("/usr/bin/chromedriver"), options=o)
d.get("about:blank")
print("title:", d.title or "blank")
d.quit()
print("selenium ok")
