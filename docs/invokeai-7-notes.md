# InvokeAI 7.0 beta 里能学什么（对照 ToshLLM）

调研时间：2026-12-04。版本：InvokeAI 7.0.0 beta 1 / beta 2 / beta 3（2026-10 起 alpha，v7 是重写版，独立 root 目录）。

## 结论先说

能抄的只有两点，都已经落地；其余要么是它的形态跟我们不同，要么引擎层面做不到。

## 已经照做的

### 1. 扩写时把参考图一起交给模型（beta 2：FLUX.3 prompt upsampler 看参考图）

v7 的 Generate 里，FLUX.3 的提示词扩写器能拿到你这次的参考图，"for edits it sees your reference images too"。
我们原来只把「识别出的那一句话」当文本喂给扩写模型，现在改成把图本身（最多 2 张，长边缩到 768）作为多模态输入一起发过去：

- 视频页：首帧 / 尾帧 / 每张参考图按 `<Picture N>` 顺序传进去（`VideoPromptExpander.Context.pictures`）。
- 生图页：init 图 + 参考图（`ImagePromptExpander.Context.pictures`）。
- 系统提示词里加一句「这些画面已经作为图片一起发给你了，按图上的细节写，不要加图上没有的东西」。

效果上就是：参考图里是红色风衣，扩写出来的提示词不会再写成「一件外套」。

### 2. 多段续接（不是 InvokeAI 的功能，是被它提醒去验证的）

InvokeAI 不做分段，所以这块没有参照。我们自己的做法：Ref2VA 没有首帧入口，段 2 起把上一段末帧当作多出来的一张参考图（编号排在用户参考图之后），提示词里说明「这是上一段的最后一帧，从它接着往下演」。
真机验证：段 2 的第 1 帧几乎就是段 1 的最后一帧（只有手部姿态微差）。

## 看着好但做不了的

### H3 的 hybrid checkpoint，每次生成切任务（beta 2，PR #10141）

InvokeAI 允许一个同时支持 FL2VA 和 Ref2VA 的 H3 checkpoint 在 Video 面板里按次选择任务。

我们做不了，原因在引擎：`vendor/stable-diffusion.cpp/src/pipeline/video.cpp` 里 H3 分支

```cpp
if (has_references && (!start_image.empty() || !end_image.empty())) {
    LOG_ERROR("MiniMax-H3 keyframes and Ref2VA references cannot be used together");
    return std::nullopt;
}
```

即使拿到了 hybrid 权重，`--init-img` 和 `-r` 也是互斥的。想真做要改 vendor 那一段（把 ref_images 和 keyframe latents 分开放），风险是 H3 的 AdaLN 条件是否接受两者叠加没人验证过。目前界面用一行说明挡住，不当开关用。

### 其余

- **参考图「Match generation size」开关**：我们已经是强制缩放到生成尺寸（第十六节），不再加开关。用户明确砍过「高细节」这类开关。
- **Tiny AutoEncoder CPU 预览**：省 VRAM 的低分辨率预览。H3 解码本来就慢，再加一路预览只会更慢，不做。
- **vector layers / spline 编辑**：图像画布的事，视频页用不上。
- **multiuser 登录、项目/工作台**：我们是单机单用户的 SwiftUI 应用，加登录没有收益。
- **每个 denoise 节点的 metadata 输出**：我们每个 run 已经写 `run.json`，等价。
- **Queue 的 Recall / Remix**：我们视频页的 `restoreRequest` 就是这件事。
