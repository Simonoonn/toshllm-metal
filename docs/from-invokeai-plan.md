# 从 InvokeAI 与 antirez h3.c 借什么

两处参考：本机 Windows 上的 InvokeAI 7 beta（RTX 4070 12 GB 跑 H3），和 antirez 的 [h3.c](https://github.com/antirez/h3.c)（Apple Silicon 上的 MiniMax-H3 原生 Metal 引擎）。

前者的可学点是「用时间换显存」：显存不够就降一档重跑，而不是让用户手工改参数再等十分钟。后者的可学点是内部分辨率与参考输入的约束。架构本身搬不了（统一内存 vs 独显 PCIe），这里只记能真正落地的部分。

## 一、已落地

### 1. 自动降档重试 — `Sources/Video/VideoFallback.swift`

- 失败先归因：`outOfMemory` / `watchdogTimeout` / `engineRefused`。前两种值得重试，第三种重试只是再烧十分钟。
- 归因顺序：状态码（15/2 = 取消，永不重试）→ 日志关键词。OOM 在引擎里有四种说法，超时看 `command buffer` / `Timeout` / `status 5`。
- 阶梯：同朝向、严格更小、跳过卡片声明装不下的形状，最多两档，最后一档保住形状只加 `--offload-to-cpu`。
- 接在 `VideoGen.finish` 的失败分支，原地重跑同目录，先清掉失败那次写了一半的 PNG。

### 2. VAE tile 按画布自适应 — `Sources/Video/VideoVAETiles.swift`

| 长边 | tile | overlap |
| --- | --- | --- |
| ≤ 640 | 256 | 0.20 |
| ≤ 832 | 288 | 0.25 |
| 其余 | 320 | 0.25 |

- 已知约束：H3 的视频 VAE 在 CLI 默认 0.5 下整段解成一块棕片；真机实测 640×384 / 5 帧下 0.20 与 0.25 **逐像素完全相同**，小画布用 0.20 安全。
- 只有声明了 `vaeTileOverlap` 的模型才调（目前仅 H3），Wan 完全不动。
- `tilingArgs(..., size:)` 的 `size` 是默认参数，不传时行为与旧版一致。

### 3. 剩余时间外推 — `VideoEstimate`

按已完成的步数外推，不再用写死的表；`words()` 把秒数折成「14 min 30 s」。

### 4. 内部画布（已落地，`VideoInnerCanvas`）

尺寸分区里可选 75% / 50%：按小画布渲染、解码后放大到所选尺寸。672×384 真机跑通（53 s / 5 帧 / 4 步），全尺寸路径逐字节不变。

原设计（保留作背景）：


h3.c 在 128 GB 的 M3 Max 上用 384 宽渲染再放到 512，DiT 时间降 33%、VAE 降 18%。我们能做的是同一个思路：低于目标尺寸采样、解码后放大。

- 新增 `VideoUpscale.swift`：给定目标尺寸与「省多少」档位，算出内部画布（保持长宽比、对齐到 16 的倍数）。
- 风险：画面细节是插值出来的，UI 必须明确标注，默认关闭。
- 好处：不动 vendor，也不改 attention，就能把 1344×768 这类现在直接 abort 的形状跑起来。

### 5. 参考输入约束（已落地，`ReferenceAudio`）

音频 2–15 秒、单独音频必须配图片或视频、参考视频的音轨用 `--ref-video-audio` 按位置配对送回去（配对是全有或全无）。下一步可以考虑多段音频（引擎支持多个 `--ref-audio`），UI 目前只有一个槽。

原设计（保留作背景）：


- 参考音频 2–15 秒、最多 3 段、总时长 ≤ 15 秒；独立音频必须配图片或视频。
- `--ref-video-audio VIDEO AUDIO` 可单独给参考视频配一条音轨。
- 现在这些都不校验，超了就是引擎自己报错或者静默截断。

## 三、判断：ggml 的两条「我们自己能做吗」

- **双 command buffer**：ggml Metal 后端本来就有（`GGML_METAL_NCB`，已试 32/64/128）。它解决看门狗超时，解决不了装不下。
- **激活别名复用**：`ggml_gallocr` 已按生命周期复用，h3.c 省下的那几十 MiB 在 ggml 里已被吃掉大半。
- 1344×768 的真病根是 attention 的 O(n²)：1344×768×124 帧的 latent token 上万，11 GB 里绝大部分是 scores 矩阵。要么分块 attention（改 vendor），要么内部画布（不动引擎）。
- 结论：**不 fork vendor**。`local-changes.md` 已有五十九节本地改动，重放成本太高；顺序是内部画布 → 查 `--diffusion-fa` 是否真进了 H3 分支 → 再考虑提 issue/PR 给 stable-diffusion.cpp。
