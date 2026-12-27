# 乐句模型

[Phrasing.json](Phrasing.json) 是 Ivory 根据 [MazurkaBL](https://github.com/katkost/MazurkaBL/tree/00c5b67cc5a1a0d9b7cce401729f2bca666aa6f5) 的逐拍时间与归一化响度标注训练的参数和验证统计。按上游数据相同的 [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/) 许可提供这一派生文件，仅限非商业使用。应用离线推理，模型不含音频、音高、可演奏的序列或演奏者标识。

数据作者为 Katerina Kosta、Oscar F. Bandtlow 和 Elaine Chew。论文见 [MazurkaBL，TENOR 2018](https://doi.org/10.5281/zenodo.1289691)。论文的初版和当前仓库的数量有差别。这里报告固定提交的实测数量。

## 复现

在 macOS 项目根目录使用已登录的 GitHub CLI、curl 和带有 NumPy 的 Python 3。已有本地 Pop2Piano 环境时可以省略 IVORY_NUMPY。下载器仅接受指定提交下两个目录的 CSV，逐文件比对 Git 对象 ID。训练阶段离线运行。

```sh
export IVORY_TASK="ivory-phrasing-$$"
export IVORY_NUMPY="$(command -v python3)"
./script/build_and_run.sh --beat-data
./script/build_and_run.sh --train-phrasing
```

核对命令打印的目录下 `work/Phrasing.json` 与随应用分发的文件。训练命令不会直接替换应用资源。验收后执行 `./script/build_and_run.sh --clean`。

## 训练与验证

- 将同一演奏的响度和时刻按作品、小节、拍位和录音列匹配。剔除无效拍超过 2% 的录音和跨越缺失拍的输入窗。去掉录音增益、局部速度基线和三拍子固定重音。
- 以九拍的粗量化对数响度为输入，用正则化线性回归预测另一组演奏在中心拍的相对对数响度和到下一拍的相对对数时长。两组按列交替划分并交换方向。按录音列隔离，未要求验证集中的演奏家与训练集完全不同。
- 按作品文件名排序，从第一个开始每五首留出一首。训练集含 36 首、1,622 份录音的 510,038 个窗口，留出集含 10 首、430 份录音的 143,439 个窗口。相邻窗口有重叠。误差按窗口汇总。

| 留出集均方根误差 | 响度 | 拍长 |
|---|---:|---:|
| 无起伏 | 0.1745 | 0.1867 |
| 只看当前一拍的回归 | 0.1179 | 0.1796 |
| 九拍模型 | 0.1170 | 0.1732 |

这是对另一组演奏中位走势的预测。九拍上下文对拍长的帮助大于对响度的帮助。验证未衡量听众偏好，也没有验证流行歌曲与专业录音的一致性。

## 应用

示范用旋律音的力度、持续时间和速度图估算每拍的强弱。对已有强弱的双手谱，保留长线条，减少过大的短时跳动，伴奏随乐句小幅变化。模型对拍长的影响经衰减并局部消除累计漂移。既有声音和画面时钟仍限制在谱面前后 10 毫秒内，局部速度变化不超过 1.8%。不改谱面、踏板顺序或跟弹评分。没有足够上下文时保留谱面或原有分句规则。

可用 `./script/build_and_run.sh --piano-render live modelB /path/to/local.mid` 在任务目录离线渲染本机文件。版本参数可换为 77fa9b6 或 973c229，需有相应本地 Git 历史。音源后加 `--unshaped` 可跳过力度和连奏修饰，保持该版本的示范时钟。三者都使用相同的按键规划、音源、采样率和踏板设置。逐音数据和音频只保存在任务目录，验收后清理。
