# gdsubpack

<center>
    <img src="./docs/cover.png"/>
</center>

`gdsubpack` 是 **Godot分包插件** 的官方展示项目和下载源。这个仓库不是插件源码仓库，而是给用户直接克隆、打开、体验和安装的示例工程。

插件用于在 Godot 编辑器中配置、校验和导出 PCK 分包，适合 Web、小游戏、移动端和资源较大的项目做按需加载。

## 适用版本

- Godot 4.4 或更高版本。
- 当前随仓库附带 Windows x86_64 和 macOS universal 插件二进制。
- 当前插件版本：`0.1.13`；运行时版本：`1.0.6`。
- 游戏运行时加载分包只依赖纯 GDScript，不需要 GDExtension/DLL 进入正式游戏包。

## 快速体验

1. 克隆本仓库：

```bash
git clone https://github.com/citizenll/gdsubpack.git
```

2. 用 Godot 打开克隆后的 `gdsubpack` 目录。
3. 如果插件没有自动启用，进入 `项目 -> 项目设置 -> 插件`，启用 **Godot分包插件**。
4. 打开并运行：

```text
res://runtime_demo/subpack_demo.tscn
```

5. 在 Demo 界面点击：

- **重新加载分包**：加载本地 `dist/subpacks` 中的 PCK。
- **加载远程分包**：从 OSS/CDN 下载远程分包并写入本地缓存。
- **播放 pack1 音频**：确认分包里的资源已经成功挂载。

## 仓库内容

- `addons/godot_subpack/`：编辑器插件，包含 Windows 和 macOS 二进制。
- `addons/godot_subpack_runtime/`：纯 GDScript 运行时加载器，正式游戏需要带上它。
- `runtime_demo/`：本地分包和远程分包加载示例。
- `pack1/`、`pack2/`、`pack3/`：示例资源目录。
- `dist/subpacks/`：已经导出的示例 PCK 和清单。
- `releases/`：当前版本插件安装包，方便直接下载或做更新源镜像。
- `r2_runtime_subpack_cors.json`：Cloudflare R2 跨域配置示例。

## 安装到你的项目

只想安装插件时，直接下载 [GodotSubpack-windows-macos-v0.1.13.zip](releases/GodotSubpack-windows-macos-v0.1.13.zip)。解压后把里面的 `addons/` 复制到你的 Godot 项目根目录，然后在项目设置中启用插件。

编辑器插件只在 Godot 编辑器内工作，用来制作和导出分包。导出的游戏运行时只需要：

```text
addons/godot_subpack_runtime/subpack_runtime.gd
```

## 运行时加载示例

本地分包：

```gdscript
const SUBPACK_RUNTIME_SCRIPT := preload("res://addons/godot_subpack_runtime/subpack_runtime.gd")

var runtime := SUBPACK_RUNTIME_SCRIPT.new()
runtime.load_manifest()
await runtime.ensure_subpack_with_dependencies("pack1")
```

所有平台统一使用 `ensure_subpack_with_dependencies()`。运行时严格执行清单中的 `delivery_mode`：`local` 只走本地文件或微信原生分包，`remote` 只走 HTTPS 下载和校验缓存，不会在两种交付方式之间隐式回退。同步接口仅适用于已经存在于本地文件系统中的包。

远程分包(仅供测试)：

```gdscript
const SUBPACK_RUNTIME_SCRIPT := preload("res://addons/godot_subpack_runtime/subpack_runtime.gd")

var runtime := SUBPACK_RUNTIME_SCRIPT.new()
await runtime.load_remote_manifest("https://oss.godots.app/godot-exporter/subpack/runtime-demo/latest/subpack_manifest.json")
await runtime.ensure_subpack_with_dependencies("pack1")
```

远程分包会自动下载到 `user://godot_subpack_cache`，并按签名清单和 SHA-256 校验后再挂载。本示例仓库已经放入演示环境的公钥；你自己的项目在首次导出远程分包时会生成对应的项目公钥。

## 远程分包和 CORS

Web、小游戏和浏览器环境会受 CORS 限制。远程清单和 PCK 所在的 OSS/CDN 必须允许 `GET` 和 `HEAD`。

Cloudflare R2 示例：

```bash
wrangler r2 bucket cors set godot-exporter --file r2_runtime_subpack_cors.json --force
```

如果日志出现 `Remote Manifest: 读取失败`，优先检查：

- URL 是否能直接访问。
- CORS 是否返回 `Access-Control-Allow-Origin`。
- HTTPS 证书是否有效。
- 微信小游戏等平台是否配置了合法域名。

## 微信小游戏导出

在 Godot 的 Web 导出预设里开启 `subpack/minigame_mode` 后，插件会按小游戏发布形态输出：

- `subpack/minigame_template_path` 选择的小游戏工程是最终输出目录，不使用 Web 预设里的导出路径。
- 只保留 `.bin` 包体，不输出 `html/js/wasm`。
- 主包会导出为 `engine/<主包>.bin`。
- 分包默认直接导出到根目录，例如 `pack1/pack1.bin`、`pack2/pack2.bin`。
- 清单默认输出为根目录的 `subpack_manifest.json`。
- 每个分包目录会自动生成空 `game.js`，不需要用户手写。
- 一次导出会原子生成主包和全部分包，避免模板中出现新旧包混用。
- 兼容旧工程时可切换为 `subpackages/<分包名>/<分包>.bin` 分组布局。
- 微信原生音频优化默认关闭；只有导出产物中存在有效音频清单和音频文件时才会同步处理。

点击插件顶部的 **小游戏分包** 可以可视化配置根目录 `game.json`：开启“写入 game.json”表示微信原生分包，关闭后必须填写 HTTPS 地址并改为远程分包。不要手工删除 `game.json` 条目来切换交付方式。

如果你已经有微信小游戏运行时模板，把 `subpack/minigame_template_path` 指向模板工程目录，插件会把主包、分包和 `game.json` 的 `subpackages` 配置直接同步到该工程；存在有效原生音频产物时才额外同步音频清单。

## 授权方式

插件提供免费版和商业版：

- 免费版：适合体验和小项目验证。
- 商业版：永久授权，支持 2 台机器，不限项目数量。

## 许可证

本仓库中的插件二进制和商业功能不是开源软件。示例项目可以用于学习、评估和演示 Godot 分包流程；禁止反编译、绕过授权或重新分发插件二进制作为自己的产品。

详细条款见 [LICENSE.md](LICENSE.md)。
