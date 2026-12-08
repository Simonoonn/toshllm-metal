<p align="center">
  <img src="docs/images/banner.webp" alt="ToshLLM" width="100%">
</p>

# ToshLLM · Metal 分支

在 **AMD Ryzen 5 3600 + RX 6800 16 GB 的黑苹果主机**上跑本地大模型与本地视频生成。
这是 [Engelbert Delgado 的 ToshLLM](https://github.com/engeldlgado/toshllm) 的一个个人分支，重点不在聊天，而在**把视频生成这条路真正跑通**——MiniMax-H3 与 Wan 2.2 5B，全程本地、无云、无 Python 环境。

上游提供的是 macOS 上的本地推理壳（SwiftUI + llama.cpp / stable-diffusion.cpp）。这个分支在它的基础上补上了视频模块的一整套工程问题：分段续接、显存预算、画布降采样、参数复用、画质预设、LoRA 跟随、全中文界面。

> 上游项目：[ToshLLM](https://github.com/engeldlgado/toshllm) — Developed by Engelbert Delgado ([@engeldlgado](https://github.com/engeldlgado)).

> 如果你是 Apple Silicon，直接用上游原版就好。这个分支针对的是"AMD 平台黑苹果 + 一张 16 GB 的 A 卡"——正版 Mac 里没有这种组合，主流工具链也不会专门照顾它，所以坑得自己填。

---

## 下载

最新版在 [Releases](https://github.com/Simonoonn/toshllm-metal/releases/latest)：

- `ToshLLM-0.89.1-x86_64.dmg` —— 只有一个包。上游会打 AVX2 / 非 AVX2 两个，这里只发 AVX2 那个：目标平台是 Ryzen 5 3600 + RX 6800，CPU 支持 AVX2。
- 应用内的「检查更新」指向**本仓库**的 release，不会把你送回上游版本；原型和 bug 请提到 [本仓库的 issue](https://github.com/Simonoonn/toshllm-metal/issues)。

---

## 这个分支做了什么

<p align="center">
  <img src="docs/images/pipeline.webp" alt="视频流水线四步" width="100%">
</p>

**视频生成（主战场）**

- 支持三套模型：MiniMax-H3 T2VA / FL2VA / Ref2VA，以及 Wan 2.2 5B，按显存自动切换参数白名单
- 分段续接：长片按段渲染，中途断电可从 checkpoint 续跑，续跑不会二次缩放
- 内部画布：以 50% 分辨率渲染再放大到目标尺寸，DiT 计算量降到四分之一，构图对、细节靠插值
- 显存预算：按模型 + 尺寸 + 画布实时算出需要多少 GB，装不下直接标红而不是跑到一半崩
- 参数复用：一键把上次的提示词、参考图、LoRA、步数、画布全部回填并可继续编辑
- 画质预设：快速 / 均衡 / 画质三档，对应步数与 LoRA 的组合
- LoRA 跟随模型：切模型时只保留能用的那些，加速 LoRA 不会串到 Wan 上
- 提示词模板：H3 与 Wan 各有一套中文模板，含示例
- 参考图：首帧 / 尾帧 / 参考图合并成一个入口，Ref2VA 下按 `<Picture 1>`、`<Video 1>` 引用
- 结果落盘：每次生成写一份 `run.json`，参数可追溯、可重放
- 导出：内置 ESRGAN 放大，输出 PNG 序列 + 音轨封装

<p align="center">
  <img src="docs/images/ui-video.jpg" width="49%">
  <img src="docs/images/ui-image.jpg" width="49%">
</p>
<p align="center">
  <img src="docs/images/ui-home.jpg" width="72%">
</p>
<p align="center"><sub>上：视频页（MiniMax-H3 FL2VA，1280×704 / 81 帧，底部是常显进度条）与生图页（Qwen-Image 2.1 Turbo）；下：主页，GPU / 显存 / 内存实时读数</sub></p>


**界面**

- 全中文，语言包 2271 条，新增文案一律同步 `Assets/lang/zh.json`
- 分区可折叠、状态持久化，默认只展开模型 / 提示词 / 尺寸
- 每个分区带一行说明与实时数值回显
- 生图页与视频页都有本地小模型提示词扩写（可选模型 + 系统提示词模板，生成前自动卸载）

所有改动逐条记录在 [`docs/local-changes.md`](docs/local-changes.md)，包括踩过的坑和死路——那份文档比这份 README 有用。

---

## 这台机器

| 项目 | 配置 |
| --- | --- |
| 机器 | 自建主机，黑苹果（OpenCore 引导） |
| CPU | AMD Ryzen 5 3600，6 核 12 线程 |
| 显卡 | AMD RX 6800 16 GB（Metal 3） |
| 内存 | 32 GB |
| 系统 | macOS 26.7.3 |
| 存储 | 931 GB（预留 300 GB 给模型） |

AMD 平台装 macOS 要打 AMD Vanilla 内核补丁，不同的 EFI 表现差别很大——同一张卡在别人机器上能跑，不代表在你的机器上能跑。这份配置表只代表我这台机器上的实测。

其他 AMD 显卡理论上同理，只要 Metal 能起来。显存小于 12 GB 的话，124 帧的长片基本不要想。

---

## 构建与安装

```bash
git clone https://github.com/simonoonn/toshllm-metal.git
cd toshllm

swift build                 # 编译
./scripts/test.sh           # 跑测试，基线 689 passed / 23 skipped / 0 failed
TOSH_NO_BUMP=1 ./make-app.sh # 打包，约 4 分钟
```

安装（生成过程中不要覆盖，会打断正在跑的渲染）：

```bash
osascript -e 'quit app "ToshLLM"'
rsync -a --delete dist/ToshLLM.app/ /Applications/ToshLLM.app/
open -a ToshLLM
```

首次启动后把模型放到 `~/toshllm/models/`：

```
imagen/h3/     minimax_h3_fl2va_pruned-Q4_K_M.gguf
               minimax_h3_ref2va_pruned-Q4_K_M.gguf
               minimax_h3_video_vae_fp16.safetensors
               minimax_h3_audio_vae_fp32.safetensors
               qwen3vl_32b_minimax_h3-Q2_K_M.gguf
imagen/lora/   h3_fl2v_turbo_4step_sd.safetensors
               h3_fl2v_turbo_8step_sd.safetensors
```

成片输出到 `~/toshllm/video/`，日志在 `~/Library/Application Support/ToshLLM/logs`。

---

## 16 GB 卡怎么选参数

实测数据，同一张卡、同一段提示词：

| 尺寸 | 步数 | 耗时 | 结论 |
| --- | --- | --- | --- |
| 864×480 | 4 + 4step LoRA | 最快 | 只能看构图，细节是糊的 |
| 864×480 | 8 + 8step LoRA | 中 | 可用，性价比最高 |
| 960×544 | 8 + 8step LoRA | 257 s | 细节明显更好 |
| 1024×576 | 8 + 8step LoRA | 278 s | 这个尺寸下最锐 |
| 1280×736 | 8 + 8step LoRA | 慢 | 必须开内部画布 50%，否则 graph buffer 一次预分配就爆 |

经验：**4 步是给大卡配的**，16 GB 上用 8 步 + 8step LoRA。长片（124 帧以上）优先降尺寸而不是降步数。

---

## 跟着上游更新

```bash
git remote add origin https://github.com/engeldlgado/toshllm.git   # 上游
git remote add local  https://github.com/simonoonn/toshllm-metal.git   # 这个分支

git fetch origin
git checkout -b merge-x.y
git merge origin/main
```

冲突一般只出现在 `README.md`（本文件被整份重写过）和版本号。合并后按 `docs/local-changes.md` 逐节重放本地改动，`swift build && ./scripts/test.sh` 过了再合 main，最后 `git push local HEAD:main`。

---

## 已知限制

- 39 帧有噪点，别用；56 帧在 32 线程编译下容易超时
- `--vae-tile-overlap 0.5` 会让画面整体偏棕
- `--vae-conv-direct` 慢 8–15 倍，只适合救画面
- H3 的 keyframes 和 Ref2VA 的 references 不能同时用，引擎会拒绝
- 1344×768 在这张卡上必崩：ggml 的 graph buffer 是一次性预分配的，跟画布比例无关
- Wan 2.2 5B 在 1280×704 81 帧 30 步下约 51 分钟一段，能用但慢

---

## 这个分支是怎么写出来的

**视频模块的代码大量由 AI 编程助手生成。**

需求、设计和取舍是我的：哪些坑值得填、显存怎么折算、界面为什么分区、哪个尺寸在 16 GB 上不划算。写代码、查引擎报错、反复改 bug 的过程，AI 助手承担了大部分。我给方向，它落笔，我跑真机看结果。

之所以把这件事写在这里，是因为这类 fork 最容易出的问题不是"AI 写的"，而是**看起来能跑，其实没人验证过**。所以这一条比"谁写的"更重要：

> README 里出现的每一个数字——20 GB 降到 13.5 GB、278 秒、689 个测试、1344×768 必崩——都来自这台机器上真实跑过的一遍，不是估的，也不是抄的。

代码质量和上游没法比。上游那 1126 次提交背后是一个长期维护的团队，这里是业余时间加一台机器。你会看到别扭的命名、不够干净的抽象、只对一条路径成立的判断。发现问题请提 issue，能改的我改。

如果你要给上游提 PR，别直接甩这个仓库的链接。挑出与视频无关的孤立修复，翻译成英文，在描述里说明工具使用情况——这对双方都更省事。

<details>
<summary><b>English · How this branch was written</b></summary>

<br>

Most of the code in the video module was written by an AI coding assistant.

The requirements, the design and the trade-offs are mine: which problems are worth solving, how the VRAM figure is derived, why the panel is split into sections, which resolution is not worth it on 16 GB. The assistant did most of the writing, the engine-error chasing and the iterative bug fixing. I set the direction, it typed, I ran it on real hardware and looked at the frames.

This is stated here because the failure mode of a fork like this is rarely "written by AI" — it is **looks like it runs, nobody actually verified it**. So this matters more than who typed:

> Every number in this README — 20 GB down to 13.5 GB, 278 seconds, 689 tests, 1344×768 always crashing — comes from a run that actually happened on this machine. Not estimated, not copied.

The code quality is nowhere near upstream. Those 1126 commits are a maintained project; this is spare time and one machine. Expect awkward names, abstractions that aren't clean, conditions that only hold on one path. Open an issue and I'll fix what I can.

If you want to send something upstream, don't link this repository. Pick an isolated fix unrelated to video, translate it to English, and mention the tooling in the description — that is easier for everyone involved.

</details>

---

## 许可

本项目沿用上游的 **GPL-3.0** 许可。仓库里不含任何模型权重，权重版权归各自作者：MiniMax-H3 遵循其社区许可，Wan 2.2 遵循 Apache-2.0。

---

## 致谢

这个分支是站在别人肩膀上改出来的。下面这些人写的代码，构成了我按下"生成"之后能出画面的全部前提。

这个分支由我维护，所有改动逐条记在 [`docs/local-changes.md`](docs/local-changes.md)，提交信息统一用 `local: ...` 前缀，拉上游之后按那份文档重放。

### 原作者

**[Engelbert Delgado](https://github.com/engeldlgado)**（[@engeldlgado](https://github.com/engeldlgado)，[原项目](https://github.com/engeldlgado/toshllm)）——ToshLLM 的作者，1126 次提交里他一个人占 1091 次。

他写的是这个应用从零到能用的那部分：SwiftUI 外壳、llama.cpp 与 stable-diffusion.cpp 的引擎构建管线、约 90 个引擎补丁的维护、模型目录与量化检测、聊天与 Agent、多语言框架。视频模块不是我另起炉灶做的，是在他的架构上加的——分区模型、设置持久化、引擎调用约定、语言包的生成方式，全都是他定下来的。这个分支如果有一点价值，地基是他的。

### 一起把 AMD 这条路铺出来的人

这几位的提交直接决定了这张 RX 6800 能不能跑：

- **[@andruwa13](https://github.com/andruwa13)**——Metal 的 wave64 内核（含协作式 turbo_wht 量化内核）、Dynamic MoE 规划器对 wave64 gate/up 融合的修正、dGPU fit 补丁（0082–0084）的拆分、不支持类型时的显式拒绝、MCP 配置导入时 Keychain 头的保真，以及乌克兰语术语打磨。AMD 卡上很多"为什么这里会崩"的答案，在他那几个 commit 里。
- **Mallory M.**——wave64 多 token 路径的 ext matvec 内核、AMD FlashAttention 的 dk384/640 门控与空指针防护、fused QKV 解码、allreduce 出错时的显式失败。注意力这块的底子是她打的。
- **Chris Hafey**——多卡张量并行、prefill allreduce 的 f16 传输（+10% pp512）、零填充 collective 与一次性 allreduce、llama 的构建/清理/增量脚本和 tp-baseline 压测工具。

### 其他的贡献

- **Andrii Vitiuc**——完整的乌克兰语界面
- **SergeySlice**——俄语界面
- **Basten7**——网页聊天的 sepia / ocean / forest / lavender 配色
- **eliasMan**——inkling2 与 inkling2_loop 架构支持
- **Andrey Elizarov**——模型目录里 gpt-oss-20b 的 HF 文件名修正
- **Rhys-T**——引擎升级失败时更新日志的显示
- **dependabot**——依赖更新

（以上按上游 git 历史统计，`git log --format='%an'` 去重后逐条核对过。）

### 上游工程

- **[llama.cpp](https://github.com/ggml-org/llama.cpp) / [ggml](https://github.com/ggml-org/ggml)**——Georgi Gerganov 与所有贡献者。本地推理这件事的公共基础设施。
- **[stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp)**——leejet。视频这条路能离开 Python 环境，靠的是它。
- **[Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN)**——Xintao Wang，导出放大用的就是它。

### 模型

- **MiniMax-H3**——MiniMax
- **Wan 2.2**——阿里通义万相团队

---

**最后一句**：这个分支里出的问题请提给我（[Issues](../../issues)），别去打扰上面任何一位。他们的项目有自己的 issue 区，跟他们无关的锅不该他们背。

提了不一定会改——时间有限，能力也有限，很多问题我确实修不了。但至少会有人看、会回一句，而不是石沉大海。

---

<sub>English summary: A personal fork of ToshLLM focused on local video generation (MiniMax-H3, Wan 2.2 5B) on an AMD Ryzen 5 3600 hackintosh with an AMD RX 6800 16 GB. Adds segmented rendering with resumable checkpoints, VRAM budgeting, inner-canvas downscaling, parameter reuse, quality presets, model-aware LoRA filtering, Chinese UI. Developed with heavy AI assistance; every benchmark number in this README was measured on real hardware. Built on Engelbert Delgado's ToshLLM, GPL-3.0.</sub>