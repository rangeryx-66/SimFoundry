# SimFoundry：给 Codex 的完整流水线运行手册

这份文档是本机 SimFoundry 的操作入口。目标不是“把命令跑完”，而是从一个视频稳定产出经过视觉检查的场景、物体 mesh、位姿和（环境具备时）OmniGibson 场景。

Codex 接到任何 SimFoundry 安装、运行、续跑、调试或验收任务时，先完整读完本文，再读与当前阶段直接相关的脚本。不要把 README 中的默认 Gemini 工作流原样执行；本机工作流由 Codex 接管语义判断，并在生成式图像编辑节点调用 imagegen skill。

## 1. 实用的通过标准

默认目标是先得到一条可用的端到端结果，再按用户反馈改善，不追求一次做到研究级完美。问题分三级：

- PASS：关键文件可读，下游接口能消费，结果大体正确。轻微 mask 毛边、纹理接缝、小面片或不影响使用的瑕疵记录后继续。
- RETRY：有明显问题但仍可生成下游产物。优先只重试当前对象，通常最多两次；仍不理想就保留最佳结果并记 WARN。
- STOP：缺关键文件、格式不兼容、对象完全错误、尺度数量级错误、持续崩溃，或下游无法消费。只有这类问题才阻塞。

最低完成条件是命令成功、关键输出能被下一阶段读取，并对关键节点做快速视觉抽查。批量对象可先看 contact sheet，只深入检查异常项。最终报告简洁记录 PASS、WARN、BLOCKED 和续跑命令。

缺少 OmniGibson 等后段环境时，只把相关后段标为 BLOCKED；已跑通的重建阶段仍算可用，不让一个可选后段卡住全部工作。

## 2. 本机不可破坏的约束

- 仓库：/root/autodl-tmp/SimFoundry-official
- Conda 环境：fantasyworld
- A 流水线启动器：/root/autodl-tmp/SimFoundry-official/run_fantasyworld.sh
- 所有新缓存、模型和输出留在 /root/autodl-tmp。
- 不得安装、升级或降级 torch、torchvision、xformers。
- 当前基线：torch 2.8.0+cu128，torchvision 0.23.0+cu128，xformers 0.0.32.post2。
- 不使用 Gemini，不索要 Gemini key，也不把图片上传给 Gemini。
- 需要联网时，在 /root 执行 source ./proxyon.sh。
- Hugging Face 禁用 Xet：export HF_HUB_DISABLE_XET=1。
- 不重复下载已有 checkpoint；先查软链接、HF cache、checkpoints 和相邻仓库。
- 不覆盖一份已认可的结果；比较实验使用新 scene_name，或先做可恢复备份。
- 不因单个 import error 大范围升级依赖，更不能让 pip 改 Torch。

每次会话先做只读预检：

    cd /root/autodl-tmp/SimFoundry-official
    source /root/miniconda3/etc/profile.d/conda.sh
    conda activate fantasyworld
    export HF_HUB_DISABLE_XET=1
    python - <<'PY'
    import torch, torchvision, xformers
    print("torch", torch.__version__)
    print("torchvision", torchvision.__version__)
    print("xformers", xformers.__version__)
    print("cuda", torch.cuda.is_available())
    print("gpu", torch.cuda.get_device_name(0) if torch.cuda.is_available() else None)
    PY
    nvidia-smi
    df -h / /root/autodl-tmp

若版本与基线不同，先停下并报告，不要尝试“修复”Torch。

## 3. 项目地图

    SimFoundry-official/
    ├── run_fantasyworld.sh
    ├── scripts/cfg/real2sim_cfg.yaml
    ├── scripts/pipeline/
    │   ├── A_reconstruction/
    │   ├── B_augmentation/
    │   ├── C_application/
    │   └── A_reconstruction/stages/
    │       ├── 5b_visualize_decomposition.py
    │       └── visualize_stage_outputs.py
    ├── simfoundry/
    ├── deps/
    ├── checkpoints/
    ├── Data/<scene>/
    ├── README.md
    └── scripts/pipeline/README.md

A 重建的数据流：

    video
      -> 1b 抽帧
      -> 2 DA3 相机和深度
      -> 3 选 canonical frame + SAM3 支撑面
      -> 4 世界坐标对齐
      -> 5 逐物体分割、移除、深度补全
      -> 6 逐物体补全、提质、透明背景
      -> 7 Hunyuan3D 2.1 生成 GLB
      -> 8 mesh 对深度点云的尺度与 6D pose
      -> 9 汇总场景
      -> 10 URDF、碰撞和物性
      -> 11 物理 settle
      -> 12 导入 USD dataset
      -> 13 最终 OmniGibson scene JSON + preview

Stage 3 选出的单帧决定 Stage 3-13。因此 canonical frame、首帧 SAM3 提示词和 Stage 5 物体清单是高风险决策，必须由 Codex 看图后决定。

## 4. Codex 与脚本的职责边界

| 节点 | 脚本负责 | Codex 必须负责 |
|---|---|---|
| 1b | 视频抽帧 | 检查模糊、裁切、对象是否始终可见 |
| 2 | DA3 相机与深度 | 看深度预览，排除翻转、断层、严重漂移 |
| 3 | 几何评分、SAM3、平面拟合 | 选 canonical frame；看图写支撑面 SAM3 提示词 |
| 4 | 世界坐标变换 | 检查桌面水平、尺度和相机方向 |
| 5 | 分割、移除顺序、深度更新 | 列物体类别；审每个 mask；生成式移除调用 imagegen |
| 6 | padding、去背景、产物编排 | 遮挡/截断物体补全必须调用 imagegen；逐物体验收 |
| 7 | Hunyuan shape + PBR texture | 渲染每个 GLB，检查几何、纹理、薄片和面数 |
| 8 | FoundationPose/几何匹配 | 检查正面朝向和 RGB 中的带纹理 GLB overlay |
| 9 | 汇总元数据 | 检查物体数量、索引和路径一致 |
| 10 | mesh/URDF/碰撞转换 | 不用 Gemini；提供本地物性 override，检查碰撞代理 |
| 11-13 | OG 物理、USD、场景创建 | 跑 smoke、看 preview；缺环境则明确报 blocker |
| B | cousin 和任务脚本 | cousin 图用 imagegen；审核尺度、功能和任务可行性 |
| C | 仿真应用 | 看视频和运行错误，不能只接受退出码 |

## 5. 推荐调度：一次只过一个质量门

定义本次运行变量，不要为一次运行直接修改公共 YAML：

    REPO=/root/autodl-tmp/SimFoundry-official
    DATA_ROOT="$REPO/Data"
    SCENE=<唯一场景名>
    VIDEO=<输入视频绝对路径>
    cd "$REPO"

先 dry-run：

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include 1b,2,3 --dry-run

本项目固定使用 --no-stream，并按完整 Stage 批处理。即使对象很多，也不允许某个对象先从 mask 一路跑到 Hunyuan，而其他对象仍停在分割阶段。

### Stage 5–7 的批处理屏障

Stage 5–7 必须按下面的全量批次调度：

1. Mask 批次：先为场景中所有对象运行 SAM3，产出全部 removal_mask、masked_object、类别和预览。
2. Mask 检查：用 contact sheet 一次检查整批 mask；只修有问题的对象。所有主要 mask 可用后才进入背景步骤。
3. 背景批次：基于已确认的全部 mask，按移除顺序集中生成 post_object_removal，并完成整批 PDA 深度更新。背景生成内部可以按依赖顺序执行，但此时不得启动 Stage 6/7。
4. Imagegen 批次：收齐所有对象 crop/padded 输入后，集中调用 imagegen 补全需要补全的对象；不需要生成式补全的对象走普通整理和 rembg。全部对象输出统一检查。
5. Hunyuan 批次：只有整批 Stage 6 输入齐全后，才一次启动 Hunyuan，为所有对象批量生成 mesh/PBR。完成后统一看 GLB contact sheet。
6. Pose 批次：全部 mesh 准备好后再进入 Stage 8，批量估计姿态。

禁止以下串行方式：

    object_0 mask -> imagegen -> Hunyuan -> pose
    object_1 mask -> imagegen -> Hunyuan -> pose

正确方式：

    all masks -> review -> all backgrounds/depth
              -> all imagegen/rembg -> review
              -> all Hunyuan meshes -> review
              -> all poses

这里的“批量”表示同一阶段的输入先收齐、统一执行和统一验收；底层因显存限制逐个推理没有问题，但调度上不能提前跨 Stage。

通用单阶段模板：

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include <stage_id> -- <hydra overrides>

Codex 在 Data/$SCENE/codex_run_log.md 维护日志：时间、精确命令、输入、override、结果、看过的文件、是否通过和下一个动作。命令失败后先读完整 traceback 和 stage_info.json，不要盲目重装。

## 6. A Reconstruction 逐阶段手册

### Stage 1b：视频抽帧

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include 1b

检查 Data/$SCENE/s1_video 下的抽帧。合格视频应有一个主要平面、相机斜向下、有平移视差、所有对象尽量全程可见、无强运动模糊。若原视频不满足，应先报告输入问题，不要靠后处理掩盖。

### Stage 2：DA3 深度与相机

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include 2 -- s2_depth.backend=da3

查看 s2_da/da 的深度预览和相机输出。至少检查首、中、末三帧：前后关系一致、桌面连续、没有整帧翻转或大量 NaN。

可用审阅器；无 GUI 时由 Codex 直接打开图片：

    python scripts/pipeline/A_reconstruction/stages/visualize_stage_outputs.py       root_dir="$DATA_ROOT" scene_name="$SCENE" stage_review.mode=depth

权重注意：DA3NESTED-GIANT-LARGE 和 DA3NESTED-GIANT-LARGE-1.1 不是同一 checkpoint。不要只凭目录名认定 1.1 完整，应检查实际 blob 非 .incomplete，且大小/哈希匹配。Prior-Depth-Anything 有 vitb 权重，但官方 Stage 5 默认代码可能期待不同 variant，以实际加载日志为准。

### Stage 3：canonical frame + 首帧 SAM3 支撑面提示词

先禁止 Gemini，让启发式产生候选：

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include 3 --       s3_ground.frame_selection.mode=heuristic       's3_ground.floor_categories=[table,desk,counter]'

Codex 至少快速查看 frame_selection.png 和最终 raw_img；候选接近或结果异常时再逐张查看：

- s3_ground/frame_selection.png
- s3_ground/frame_selection_candidates/option_*_frame_*.png
- s3_ground/frame_selection.json
- 最终 s3_ground/raw_img.png 和支撑面 mask/平面可视化

anchor 选择顺序：对象覆盖完整且少遮挡 > 清晰 > 对象像素足够大 > 支撑面充足 > 相机不过度俯视/侧视。不要机械选视频第一帧。

然后 Codex 根据选中帧写 SAM3 提示词。提示词是图中可见支撑面的短英文名词，而不是长句：

- 木桌：[wooden table,table,desk]
- 厨房台面：[kitchen counter,countertop,counter]
- 地面：[floor,ground]

只描述承载所有目标对象的同一平面；不要写 background 或 scene，也不要吞入第二张桌子或墙。顺序从最具体到最通用。

若启发式选错，固定 frame index 重跑：

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include 3 --       s3_ground.img_idx=<frame_index>       's3_ground.floor_categories=[wooden table,table,desk]'

SAM3 文本失败时先换准确名词，再谨慎降低 floor_threshold。mask 覆盖主要支撑面、没有大面积吞掉对象即可继续；小边缘误差记 WARN。修改 frame index 后重跑实际受影响的下游阶段。

### Stage 4：统一世界坐标

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include 4

检查 s4_frame 点云/相机可视化：支撑面水平，对象位于平面上方，单位尺度合理。失败优先回查 Stage 2 深度和 Stage 3 mask，不在 Stage 4 强行补偿错误输入。

### Stage 5：物体分解、移除和深度补全

默认 detection_model 和 removal_model 是 Gemini，禁止按默认配置直接运行。

Codex 先看 canonical RGB，列出需要重建的独立对象，写成 SAM3 友好的英文短语。相邻但独立的对象必须分开，物体部件不能误拆。用 force_categories 绕开 Gemini 检测：

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include 5 --       's5_scene.force_categories=["red mug","pliers","spray can"]'       s5_scene.start_iter=0 s5_scene.end_iter=<最后索引>

Stage 5A 先只做全量对象发现和 mask 生产。收齐所有 iteration 后生成 contact sheet，统一检查类别、实例数量、相邻对象串 mask 和细长结构；只返修异常 mask。此时不要启动背景补全、Stage 6 或 Hunyuan：

Stage 5A 只要求以下产物齐全：

    s5_scene/detected_phrases/iter_N.png
    s5_scene/removal_mask/iter_N.png
    s5_scene/masked_object/iter_N.png
    s5_scene/obj_cat_list/iter_N.json

当前官方 Stage 5 在一个循环里交错执行 mask、背景和深度。Codex 调度时应优先复用或增加最小的 masks/backgrounds phase 开关：masks phase 在全量 mask 写完后停止，backgrounds phase 从已确认 mask 继续。这个拆分是为了形成批处理屏障，不需要重构整条算法。

mask 错误时，用 5b_visualize_decomposition.py 生成 s5_scene/rerun_feedback.json，可为 iteration 指定新 category 和 [x,y] point prompt，再以 s5_scene.use_feedback=true 重跑。无 GUI 时 Codex 可按该脚本现有 JSON schema 写 feedback；写前先读脚本，写后校验 JSON。

Stage 5B 只有在整批 mask 通过后才开始。根据移除依赖顺序集中生成所有 post_object_removal，并在本批结束时统一运行/确认 PDA 深度更新。涉及明显不可见背景且本地后端效果不足时调用 imagegen skill；不要为某个对象生成完背景后立刻进入其 mesh。推荐指令：

> Remove only the green-marked target object. Reconstruct the newly revealed support surface and any previously occluded background consistently. Preserve the camera, geometry, lighting, resolution, and every unmarked object. Remove all green marks. Do not add, move, resize, or redesign anything else.

官方 Stage 5 没有原生 Codex-imagegen handoff。优先复用当前可用的本地后端；确实需要 imagegen 时，只做服务当前样例的最小 manual_override，把图片注入对应 iteration 后继续深度更新。无需先设计通用框架或补齐大量测试。

仍应让深度更新继续运行。目标消失、主要背景合理即可继续；轻微纹理不连续或小绿边记 WARN，复制对象、大洞或改变其他主要对象时才重试。

Stage 5B 批次结束时应统一得到：

    s5_scene/pre_object_removal/iter_N.png
    s5_scene/post_object_removal/iter_N.png
    s5_scene/metric_depth/iter_N.png

### Stage 6：遮挡物体补完整、提质、透明背景

Stage 6 开始前先枚举并核对 Stage 5 的完整 iteration 集合。一次收齐所有 s5_scene/masked_object/iter_N.png 和类别，生成批次清单；随后集中调用 imagegen 补全所有被遮挡、被边界截断、缺少背面或底部的对象。不要一生成完单个对象就启动 Hunyuan。

先看 s6_upsample/padded/iter_N.png，再使用类似指令：

> Create a faithful, complete single-object product view of the pictured <category>. Preserve its identity, proportions, color, material, visible details, and pose. Complete only genuinely occluded or cropped geometry using the simplest physically plausible continuation. Do not invent handles, labels, parts, decorations, or a different design. Use a clean plain background and include exactly one object.

整批 imagegen 完成后，再统一交给 Stage 6 本地 override 和 rembg，确保每个 iteration 都得到：

    s6_upsample/padded/iter_N.png
    s6_upsample/infilled/iter_N.png
    s6_upsample/upsampled/iter_N.png
    s6_upsample/upsampled/iter_N_transparent.png

官方 Stage 6 同样默认 Gemini。没有 adapter 时，按 Stage 5 原则增加可选本地输入 override，不能绕过透明背景和完成标记。不要用 s6_upsample.model=gemini。已验证的本地 Flux 可做普通提质；遮挡补全仍按要求优先 imagegen。

Stage 6 结束时用 contact sheet 统一检查整批对象：主体为单个对象、轮廓基本完整、alpha 可用即可。异常对象最多重试两次；整批输入齐全后才放行 Stage 7。

### Stage 7：整批 Hunyuan3D 2.1 mesh + PBR

运行 Stage 7 前先比较 Stage 6 的透明 PNG 索引与 Stage 5 对象索引；数量和 iter_N 集合一致后，才执行下面一次整批命令。即使 Hunyuan 内部逐对象推理，也不要在同一时间回头生成新的 Stage 6 输入。

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include 7 --       s7_mesh.shape_model=hunyuan s7_mesh.texture_model=hunyuan       s7_mesh.low_vram=true

关键输出：

    s7_mesh/textured_mesh/hunyuan/iter_N_mesh.glb
    s7_mesh/manifest/iter_N.json

优先复用本机权重：

- /root/autodl-tmp/hf_cache_hunyuan3d21/hy3dgen
- /root/autodl-tmp/Hunyuan3D-2.1/models/dinov2-giant

为每个 GLB 生成至少一张缩略渲染，优先用 contact sheet 快速审阅。小面片、接缝和轻微减面记 WARN 后继续；主体拓扑错误、缺大部件或完全不像输入时才重试。

### Stage 8：姿态和尺度

本机保持官方默认 FoundationPose，不启用旧 rerank：

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include 8 --       s8_pose.use_foundationpose=true visualize=false

关键输出：

    s8_pose/front_views/iter_N/
    s8_pose/canonical_mesh/iter_N.glb
    s8_pose/canonical_mesh/iter_N_orientation.json
    s8_pose/info/iter_N.json
    s8_pose/fit/iter_N_foundationpose_fit.png

正面朝向默认可能尝试 Gemini，但它是 fail-soft。Codex 应直接检查 front_views 的 yaw render；自动结果不可用或错误时，显式禁用自动 canonicalization，或增加经过验证的本地 yaw override 后重跑该对象。任何 override 都应可选、可复现且不改变默认行为。

服务器默认使用 visualize=false，避免 Open3D GUI 在 headless 环境阻塞。s8_pose/fit/iter_N_foundationpose_fit.png 只会在 visualize=true 时由官方脚本保存；只有显示环境可用时才开启它。通常应使用仓库已有或最小的 headless GLB renderer，把 canonical mesh、info 中的 pose、相机内参和 canonical RGB 合成为带纹理 overlay。

优先看带纹理 GLB 的 RGB overlay；暂时没有 headless renderer 时，看 GLB 渲染、info 数值和已有 fit 图即可继续并记 WARN。明显错误的平移、尺度、悬空或严重穿插才阻塞，轻微 yaw 偏差可留给用户复核。

### Stage 9：汇总场景

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT"       --video-fpath "$VIDEO" --no-stream --include 9

核对 Stage 5、7、8 的 iteration 集合一致，不能漏对象或复用错 mesh。检查类别、mesh 路径、变换和 scale。

### Stage 10：sim-ready、碰撞和物性

官方脚本会无条件创建 Gemini client 来估计质量/摩擦。需要 Stage 10 时，增加最简单的本地 fallback 即可：按常见材料给保守密度和摩擦默认值，不要求为每个对象做精确物性研究。

有本地值时跳过 Gemini，但继续调用现有 import_custom_object 和碰撞生成，写出：

    s10_sim/scene_objects_info.json

快速确认 URDF、visual mesh、collision mesh 路径存在即可。明显空 mesh 或超大 collision 才重试；物性只是近似时记 WARN。若用户当前只要 GLB 或 pose，Stage 10-13 可直接列为“未请求”，不阻塞本次交付。

### Stage 11-13：OmniGibson 收尾

    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT" --no-stream --include 11
    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT" --no-stream --include 12
    ./run_fantasyworld.sh --scene-name "$SCENE" --root-dir "$DATA_ROOT" --no-stream --include 13

最终检查：

    s13_og/reconstructed_og_scene.json
    s13_og/reconstructed_scene.png
    s13_og/settled_poses.json

当前本机已知状态：fantasyworld 尚未验证安装完整 OmniGibson/BEHAVIOR，因此 Stage 11-13 可能是环境 blocker。此时应报告重建可到哪一阶段、缺哪个包/数据集、安装是否可能影响 Torch，不能擅自改 Torch。只有成功加载场景、step 若干帧并查看 preview，才能说 OG 跑通。

## 7. imagegen skill 的实用调用协议

以下情况必须用 imagegen skill，而不是普通图像脚本：

- Stage 5 删除对象后生成不可见背景。
- Stage 6 补全遮挡、截断或缺失的对象几何。
- B1 生成 digital cousin 图。
- 用户明确要求生成或编辑视觉资产。

调用流程：

1. 完整读取 imagegen SKILL.md，并在 commentary 告诉用户为何调用。
2. 先实际查看输入图；编辑本地图片时按 skill 要求引用图片路径。
3. prompt 明确可改区域、必须保留区域、对象数量、身份/材质/姿态和禁止新增内容。
4. 保存原始生成结果与最终注入产物，记录 prompt、来源 iteration 和目标路径。
5. 再次看图验收；主体错误时重试，默认最多两次，然后选择最佳结果继续。
6. 通过 adapter 让官方阶段继续计算几何、深度、alpha 和元数据，不能伪造完成标记。

若 imagegen 图片尺寸不同，可做确定性的居中裁剪/缩放满足接口，但不得借此改变内容或掩盖错误。输入输出必须按 iteration 一一对应，禁止串图。

## 8. SAM3 提示词规则

SAM3 提示词由 Codex 根据当前实际图片编写，不能沿用别的场景清单。

- 使用短、可见、具体的英文名词，如 red cylindrical can、metal pliers、white ceramic mug。
- 颜色/材质只在有助消歧时加入。
- 一个 prompt 对应一个实例类别；同类多实例时结合 point prompt。
- 不描述动作、用途或不可见属性。
- 支撑面和对象使用不同词表。
- 每次看 mask：宁可内部略收缩，也不能吞邻居；细长结构和孔洞特别检查。
- 文本失败再用对象内部点；点远离边缘、高光和遮挡交界。

最终 prompt、阈值、point 和 iteration 写入 codex_run_log.md，保证重跑可复现。

## 9. 失败、重跑和依赖失效

失败时：

1. 保存完整 traceback、精确命令、GPU和磁盘状态。
2. 判断环境/权重、OOM、输入质量、模型结果或接口契约错误。
3. 只修最小根因，不为一个错误升级整套环境。
4. 用单对象/单 iteration 验证，再批量跑。
5. 快速抽查视觉结果；轻微问题记 WARN 后继续。

失效范围：

- Stage 3 frame 或平面改变：重跑 4-13。
- Stage 5 类别、mask、移除图或 depth 改变：该对象的 6-13；若影响移除顺序，后续 iteration 也重跑。
- Stage 6 图改变：对应对象 7-13。
- Stage 7 mesh 改变：对应对象 8-13。
- Stage 8 pose/scale 改变：9-13。
- Stage 10 collision/物性改变：11-13。

--skip-successful 不会自动处理依赖。只在上游改动会实质影响下游时重跑对应范围；纯视觉小瑕疵或日志改动不触发整条重跑。

## 10. B Augmentation 和 C Application

B 只能在 A Stage 12-13 真正完成后运行。B1 cousin 图片属于 imagegen 节点：从 Stage 6 对象图和类别出发，保留功能拓扑与大致尺度，只改变允许的外观/类别属性；每张先审核再进入 B3 mesh。B7 任务由 Codex 检查对象真实存在、predicate 被支持、初始/目标状态物理可达。

    bash scripts/pipeline/B_augmentation/run.sh --scene-name "$SCENE"       --root-dir "$DATA_ROOT" --phases object-cousins
    bash scripts/pipeline/B_augmentation/run.sh --scene-name "$SCENE"       --root-dir "$DATA_ROOT" --phases scene-variations,task-generation

C 依赖可用的 OmniGibson/BEHAVIOR 和 A 的最终场景。先最小 smoke：

    bash scripts/pipeline/C_application/run.sh --scene-name "$SCENE"       --root-dir "$DATA_ROOT" --mode smoke-random

通过标准是场景加载、仿真 step 成功并产生可查看视频；import 成功不算 smoke 通过。

## 11. 最终报告模板

    # SimFoundry run report

    - 日期：
    - repo commit / dirty state：
    - scene：
    - input video：
    - environment：fantasyworld
    - torch / torchvision / xformers：
    - GPU：

    | Stage | PASS/FAIL/BLOCKED | 关键输入 | 关键输出 | Codex 决策/override | 视觉检查 |
    |---|---|---|---|---|---|
    | 1b | | | | | |
    | 2 | | | | | |
    | 3 | | | | canonical frame；SAM3 prompts | |
    | 4 | | | | | |
    | 5 | | | | object prompts；imagegen edits | |
    | 6 | | | | imagegen completions | |
    | 7 | | | | | GLB renders |
    | 8 | | | | yaw / pose | textured GLB overlay |
    | 9 | | | | | |
    | 10 | | | | physical overrides | collision review |
    | 11-13 | | | | | OG smoke/preview |

    ## 可直接使用的产物
    - ...

    ## 尚有问题
    - 问题：
      - 证据：
      - 根因：
      - 已尝试：
      - 下一条精确命令：

最后，Codex 应给出绝对路径链接到最终 preview、场景 JSON、每个 GLB 的渲染图和运行报告。把“脚本成功”“视觉验收通过”“环境阻塞”分开写，避免含糊的“应该能跑”。

## 12. 2026-08-16 实跑补充：Hunyuan、FAISS、Stage 10 与无 OG 收尾

以下问题已在 `dining_1_official_20260815` 实际复现，不要再次从头猜依赖：

- Hunyuan3D 2.1 纹理阶段报 `custom_rasterizer has no attribute rasterize` 时，是源码目录被当成空 namespace package。保持现有 Torch 不变，在 `deps/Hunyuan3D-2.1/hy3dpaint/custom_rasterizer` 执行 `MAX_JOBS=8 python -m pip install -e . --no-build-isolation`，再确认 `hasattr(custom_rasterizer, "rasterize")`。
- 98 GiB GPU 上 `s7_mesh.low_vram=true` 会触发 CPU offload 混合设备错误；本机此配置用 `s7_mesh.low_vram=false`。纹理 remesh 还需要 `fast-simplification`，不要让 pip 改 Torch。
- Stage 8 当前环境是 CPU FAISS，但代码默认 `ENFORCE_FAISS_GPU=1`。不替换 FAISS，运行前设 `export ENFORCE_FAISS_GPU=0`；这只让 CPD 最近邻距离走 CPU，FoundationPose 仍走 GPU。
- 禁用 Gemini 正面选择时显式传 `s8_pose.canonicalize_front=false`；FoundationPose 保持官方默认，不启用旧 rerank。
- Stage 10 需要 `lxml`。本仓库已加入可选 `s10_sim.use_local_physics=true`，用确定性的类别/体积规则估计质量和摩擦，但仍走官方 `import_custom_object` 与 CoACD。
- Stage 11 的 PyBullet headless settle 可在 `fantasyworld` 中运行。Stage 12–13 则必须有完整 OmniGibson/BEHAVIOR-1K 环境和数据集；缺失时标记 BLOCKED，不要在现有 GPU 环境内盲装或升级 Torch。
- 需要先交付可看视频时，可用 Stage 10 带纹理 visual OBJ 加 `s11_physics/pb_scene_poses.json` 在 Blender 渲染。visual OBJ 已是 Z-up；Blender OBJ 导入应使用 `forward_axis=Y, up_axis=Z`；使用 `NEGATIVE_Y` 会额外引入绕 Z 轴 180° 的局部旋转。
