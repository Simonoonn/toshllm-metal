# ToshLLM（Simon 分支）

在 Intel Mac + AMD 独显上本地跑大语言模型、生图、生视频的 macOS 原生应用。

这一份是个人分支的说明，不是上游的发行版文档。它只服务一件事：把这台机器（Mac Pro 7.1 黑苹果 + RX 6800 16 GB）上真正用得起来的东西做出来、记下来，并且能跟着上游继续更新。

---

## 这是什么

ToshLLM 本体是一个 SwiftUI 应用，把 `llama.cpp`、`stable-diffusion.cpp`、`whisper.cpp` 打包进来，用 Metal 在 AMD 显卡上跑推理：聊天、模型管理、OpenAI 兼容服务、生图、视频、字幕，都在本机完成，不联网、不登录。

上游主要面向 Apple Silicon；Intel + AMD 独显（尤其黑苹果）一直是被落下的那一类——原版引擎在 AMD 上输出是花的，权重走 PCIe 也慢。上游把这块补上了，这个分支接着做的是**视频**：MiniMax-H3 与 Wan 2.2 在这张 16 GB 卡上到底怎么跑得动。

> 上游：**[engeldlgado/toshllm](https://github.com/engeldlgado/toshllm)**，作者 **Engelbert Delgado**。
> 本仓库是它的衍生分支（fork），沿用 GPL-3.0，源码里原有的版权头一律保留。AMD Metal 补丁、引擎集成和整个应用骨架都是他的工作；这个分支只加了下面这些，出了问题也先怀疑这些。

## 这个分支做了什么

改动逐条记在 **[docs/local-changes.md](docs/local-changes.md)**（目前六十九节），提交信息统一用 `local: ...`，拉上游之后按那份文档重放。这里只列能感知到的部分。

**视频**

- **三套模型**：MiniMax-H3 FL2VA（首帧/尾帧，自带立体声）、MiniMax-H3 Ref2VA（参考图 / 参考视频 / 参考音频，无关键帧）、Wan 2.2 TI2V 5B。
- **分段与续接**：单段帧数按卡给上限（H3 在 16 GB 上是 22 帧），长片自动分段，段与段用上一段末帧接续，音轨按接缝拼起来；中途断了可以**断点续渲**。
- **内部画布**（思路来自 antirez 的 `h3.c`）：先按 75% / 50% 画布采样，再把帧放大回去。像素少一半，显存和 DiT 时间都按平方降，1280×736 这种原本直接 abort 的形状因此能跑。
- **参数复用**：成片之后一键把提示词、参考图、内部画布、LoRA 和全部参数整份带回面板，改一句再跑——不是「原样重跑」，也不只是回填滑块。
- **画质预设**：实测 4 步在这张卡上画面是糊的，8 步 + 1024×576 才是清晰那档，所以给了「快速 / 画质」两个预设，LoRA、步数、尺寸、画布一起切。
- **LoRA 跟模型走**：H3 的加速包不再粘到 Wan 上；异族 LoRA 保留勾选但置灰，并明说「已忽略」。
- **提示词**：H3 的五段结构（`integrated_multimodal_description` / `overall_soundscape` / `non_diegetic_music`）与 Wan 的单段描述各给一套模板；可选用本地小模型扩写，生成前自动卸载它。
- **参考图**：最多 9 张，`<Picture N>` 自动对应，本地视觉模型认图并可一键写进提示词；参考音频有 2–15 秒硬约束。
- **run.json**：每次生成都留下完整参数与耗时，历史片段可回读、可复用、可接着渲。
- **导出**：逐帧 ESRGAN ×2 放大后重新封装。

**界面**

- 视频页与生图页分区可折叠、状态持久化，每个分区带一行说明与实时数值回显。
- 全中文界面：文案与提示词一律中文，新增字符串补进 `Assets/lang/zh.json`。
- 参考区按 InvokeAI 的 References 重排：一个「添加参考」框，不摆空槽。

## 这台机器

| | |
|---|---|
| 主机 | Mac Pro 7.1（黑苹果，Intel Xeon） |
| 显卡 | AMD RX 6800 16 GB |
| 内存 | 32 GB |
| 系统 | macOS 14 |
| 引擎 | `stable-diffusion.cpp` / `llama.cpp`，Metal，随 app 打包 |

模型放在 `~/toshllm/models`（`imagen/h3`、`imagen/wan`、`imagen/lora`），输入图在 `~/toshllm/input`，成片在 `~/toshllm/video`，日志在 `~/Library/Application Support/ToshLLM/logs`。

## 构建与安装

```bash
swift build                 # 编译
./scripts/test.sh           # 全量测试（689 条，23 条跳过）
TOSH_NO_BUMP=1 ./make-app.sh
osascript -e 'quit app "ToshLLM"' 2>/dev/null
rsync -a --delete dist/ToshLLM.app/ /Applications/ToshLLM.app/
open -a ToshLLM
```

- 打包会覆盖安装到 `/Applications`；**生成/推理正在跑的时候不要覆盖安装**，那会把引擎进程一起杀掉。
- 只编译、不碰引擎：`./scripts/run-debug-app.sh`。
- 新增界面文案后跑 `python3 scripts/extract-strings.py` 生成 `Assets/lang/_template.json`，再补 `zh.json`。

## 跟着上游更新

```bash
git remote -v     # origin = 上游 engeldlgado/toshllm，local = 本仓库镜像
git fetch origin
git merge origin/main
# 冲突按 docs/local-changes.md 逐节重放，解决后跑 ./scripts/test.sh
git push local HEAD:main
```

`scripts/sync-upstream.sh` 与 `scripts/check-patch-series.sh` 仍是上游那套补丁序列的辅助脚本，继续可用。

## 已知限制（16 GB 上实测）

- H3 在 1280×736 / 1344×768 全尺寸会一次性预分配 9–11 GB 的 graph buffer，直接 abort；只能靠内部画布绕开。
- H3 单段超过 22 帧不是显存问题，是 GPU 看门狗和噪点，长片必须分段。
- 4 步加速 LoRA 在这张卡上不够（画面糊）；Q8 的 H3 权重（约 22 GB）加 13 GB 文本编码器不现实。
- Wan 5B 1280×704 × 81 帧 × 30 步约 51 分钟，能一次跑成，但期间不能覆盖安装。
- 参考图超过 6 张后每一步的显存会明显上涨。

## 许可与致谢

- 许可证：**GPL-3.0-or-later**（见 [LICENSE](LICENSE)）。衍生作品，分发时请保留原版权声明。
- 上游 ToshLLM 与全部 AMD Metal 补丁：**Engelbert Delgado**（[engeldlgado/toshllm](https://github.com/engeldlgado/toshllm)），引用信息见 [CITATION.cff](CITATION.cff)。这份 README 按本地实际情况重写，不是上游文档的副本；想了解上游完整功能，请看上游仓库。
- 引擎与权重：`llama.cpp`、`stable-diffusion.cpp`（leejet）、`whisper.cpp`；MiniMax-H3、Wan 2.2 的权重，以及 LightX2V 的 4/8 步加速 LoRA，版权归各自作者，见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- 内部画布的思路来自 antirez 的 [h3.c](https://github.com/antirez/h3.c)：在小画布上跑 DiT，再放大输出。

---

## English, briefly

A personal fork of [ToshLLM](https://github.com/engeldlgado/toshllm) by Engelbert Delgado — a native macOS app that runs LLMs, image and video generation locally on Intel Macs with AMD GPUs. Upstream provides the app, the AMD Metal patches and the engine integration; this fork works on the **video** side of a 16 GB RX 6800: MiniMax-H3 (FL2VA / Ref2VA) and Wan 2.2, multi-segment stitching with resumable runs, an internal canvas that renders below the requested shape and grows the frames back, whole-request reuse from a finished clip, quality presets, per-model LoRA gating, model-specific prompt templates, and a Chinese UI. Every change is logged in [docs/local-changes.md](docs/local-changes.md) and replayed after each upstream merge. GPL-3.0; all original copyright notices are kept.
