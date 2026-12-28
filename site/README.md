# 官网

静态页面，没有构建步骤，直接打开 `index.html` 就能看。

- `index.html` 是中文页，英文页 `en.html` 由 `python3 scripts/site-en.py` 从它生成，不要手改。
- 动画的先后写在每一屏的 `data-t`（毫秒）里，`main.js` 到点加上 `s1`、`s2`…，画面都在 `style.css`。
- 页面里 `<!--nav-->…<!--/nav-->` 这类成对的标记，方便别处换成自己的入口，改文案时留着。
- 界面字体是思源黑体（Noto Sans SC）的子集，只含页面用到的字，许可见 `assets/OFL.txt`。加了新字要重新取子集。

合进 `main` 后由 `.github/workflows/site.yml` 自动部署到 GitHub Pages。部署前会先跑 `python3 scripts/site-check.py`：英文页是不是最新、引用的文件在不在。改完官网可以先在本机跑一遍。
