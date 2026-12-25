# TapKite · 墨锋

<img src="AppIcon/icon-256.png" width="144" alt="墨绿底、白色 T 和独立橙点">

应用图标、菜单栏和字标沿用同一个向右倾斜的 T。横排字标的 TapKite 字形已经转为路径，按 646 × 156 的比例缩放。小尺寸加粗笔画，给 T 和触点留出空隙。AI 工作进度、手势和录音波形仍按原有交互含义显示。

| 位置 | 资源 | 使用方法 |
| --- | --- | --- |
| Dock、访达、引导与磁盘卷 | [AppIcon.icns](../Resources/AppIcon.icns) | 16、32、128、256 和 512 pt 各有 1×、2× |
| 菜单栏和引导演示的菜单栏 | [单色矢量](MenuTemplate.svg) · [1×](../Resources/TapKiteMenuTemplate.png) · [2×](../Resources/TapKiteMenuTemplate@2x.png) | 16 pt。AppKit 使用模板渲染，SwiftUI 继承所在菜单的前景色 |
| 浅色背景 | [独立标志](mark.svg) · [横排字标](lockup.svg) | T 用 #1D1C1B，触点用 #ED5715 |
| 深色背景与安装窗口 | [独立标志](mark-on-dark.svg) · [横排字标](lockup-on-dark.svg) | T 用 #FCFAF4，触点用 #FF7E27 |
| 官网与演示文稿 | [应用图标](AppIcon/icon-512.png) · [浏览器图标](favicon.png) | 页眉使用独立字标，下载位置使用应用图标。浏览器图标使用单独调整留白的 64 px 版本 |

[分层矢量稿](AppIcon.svg)用于编辑外形。细微表面质感和反射已烘焙到 [PNG 定稿](AppIcon/)。16、32、64 px 三张使用专门的小尺寸造型。更新时保留每一档的透明留白。菜单栏模板独立随应用打包，在 [DS.menuIcon](../Sources/DesignSystem.swift) 统一读取。

## 重建

在仓库根目录运行下列命令。常规编译与安装使用已提交的资源，不需要设计工程或额外依赖。

```sh
mkdir -p build
swiftc -O scripts/make-icon.swift -o build/make-icon
build/make-icon --preview build/brand
iconutil --convert iconset Resources/AppIcon.icns --output build/brand/Check.iconset
```

生成器读取七个不同像素尺寸的 PNG，把共享尺寸放入对应的十个 ICNS 槽位。它还用深色底字标生成 640 × 400 pt 安装窗口的两个分辨率，写入 [DMG 背景](../Resources/dmg-background.tiff)。如移动安装箭头，同步核对 [build.sh](../build.sh) 中的两个图标坐标。

`build/brand/icon-sizes.png` 可检查明暗背景下的边缘。运行 `Tests/WorkspaceTests/run.sh` 可检查打包后的菜单栏模板及其辅助功能名称。
