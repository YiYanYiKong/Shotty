<p align="center"><img src="Icon/preview.png" width="128" alt="Shotty 图标"></p>

<h1 align="center">Shotty</h1>

<p align="center">macOS 菜单栏截图工具：截完在右下角弹出缩略图，原地标注，离线识别文字和翻译。<br>
A lightweight macOS menu-bar screenshot tool with a floating thumbnail, in-place annotation, offline OCR and translation.</p>

---

原生 Swift + AppKit 写的，没有第三方依赖，不联网。需要 macOS 14 或更新版本（翻译功能需要 macOS 15）。

## 功能

- **截图**（默认 ⌃⌥A）：十字参考线、像素放大镜和取色；鼠标悬停自动识别窗口，**单击截窗口、拖动截范围**；窗口截图不受遮挡，可选带系统阴影
- **原地标注**：矩形、椭圆、线条（直线 / 箭头 / 双箭头，可虚线）、画笔和荧光笔、文字、马赛克、序号；画完还能选中再改颜色、粗细、位置
- **右下角缩略图**：截完只复制，右下角弹出带白边的缩略图，8 秒后自动收起
  - 单击进入标注，拖出去就是文件（拖到 Finder、聊天软件、邮件……）
  - 触控板双指往右扫关闭、往左扫保存；右键有复制、识别文字、钉住、删除等
- **滚动长截图**：选区后点「长截图」，自己往下滚页面，实时拼接预览，回车完成
- **识别文字**（默认 ⌃⌥O）：系统 Vision 离线识别简繁中文和英文，可合并段落、转英文标点；「译文」页用系统翻译离线翻译（⌘T 切换）
- **钉图**：把截图钉在原来的位置、置于最上层，缩放，底部滑块调透明度，可开鼠标穿透拿来对照
- **截图历史**（默认 ⌃⌥H）：最近 100 张；不想留的不用管，想留的点「保存」放进截图文件夹
- **编辑器**：重新打开图片标注、裁剪
- 快捷键可在菜单「快捷键设置…」里改

## 安装

1. 到 [Releases](../../releases) 下载最新的 `Shotty-x.y.z.zip`，解压后把 `Shotty.app` 拖进「应用程序」文件夹
2. 第一次打开：这个 app 没有经过 Apple 公证，系统会提示「无法验证开发者」。点「完成」，然后到 **系统设置 → 隐私与安全性**，在页面下方找到 Shotty，点「仍要打开」
3. 第一次截图时按提示给 **屏幕录制** 权限（系统设置 → 隐私与安全性 → 屏幕与系统录音），给完后退出 Shotty 再打开

Shotty 只在菜单栏显示一个图标，没有 Dock 图标。

## 从源码构建

只需要 Xcode 命令行工具（`xcode-select --install`），不需要完整 Xcode：

```bash
./build.sh      # 编译本机架构，安装到 ~/Applications/Shotty.app
./release.sh    # 编译通用版（Apple 芯片 + Intel），打包到 dist/
```

`build.sh` 会优先用钥匙串里名为「Shotty Local Signing」的自签名证书签名，这样重新构建后屏幕录制权限不会失效；没有这个证书就用 ad-hoc 签名，每次重新构建都要重新授权。

开发说明、代码结构和自检方法见 [NOTES.md](NOTES.md)。

## 许可

[MIT](LICENSE)
