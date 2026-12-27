# Mutopia 钢琴谱

2026 年 12 月 26 日核对 [Mutopia Project](https://www.mutopiaproject.org/) 的钢琴独奏目录。Ivory 的[本机索引](./Mutopia.tsv)收录 168 份标注为 Public Domain 的历史版钢琴谱，按文件计数，独立乐章或同曲不同版本各计一份。中文检索名、拼音与别名由 Ivory 补充。[Recital.zip](./Recital.zip) 只收录上述历史版次的原始 MIDI，每个成员以 Mutopia 编号命名。逐份来源见索引第六列（相对 https://www.mutopiaproject.org/ftp/）和第九列，文件须通过第七列的 SHA-256 校验才能离线打开。

| 可尝试的关键词 | 谱源记录 | 历史版本 |
|---|---|---|
| 坦诉、tansu | [布格缪勒 Op. 100 No. 1](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=202) | Collection Litolff，19 世纪 |
| 布格缪勒 100 2 | [阿拉伯风格曲](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=203) | Collection Litolff，19 世纪 |
| 车尔尼 821 3 | [八小节练习曲](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=2062) | Edition Peters，约 1888 |
| 贝多芬、致爱丽丝 | [Für Elise](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=931) | Breitkopf & Härtel，1888 |
| 德彪西 月光 | [Clair de lune](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=1778) | E. Fromont，1905 |
| 舒曼 梦幻曲 | [Träumerei](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=504) | Leichte Stucke，1900 |

### 联网查找

点「联网查找」后，Ivory 向 [Mutopia 搜索](https://www.mutopiaproject.org/advsearch.html)请求关键词与钢琴独奏筛选条件。没有自动上传本机曲库、文件或演奏数据。只解析结果表格，检查公版标记、已核对的历史版次、作曲家年代、乐器和官方 MIDI 路径。不跟随跨站链接。重复条目按编号合并，内置条目沿用固定摘要。示例为 [Polonaise in F major](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=1013)，Bach-Gesellschaft 1894 年版，来自联网检索。

内置谱的 SHA-256 来自已核对的原文件。目录外的谱在首次成功解码后记录文件摘要和来源，用于检测本地副本的变化。这个摘要不能证明源文件的真实性。未通过检查的文件不会列为已下载。谱面录入与演奏效果仍需听评。

### 乔普林选曲

[乔普林曲集](https://www.mutopiaproject.org/cgibin/make-table.cgi?collection=joplin&preview=1)中《Sun Flower Slow Drag》与 Scott Hayden 合作。

| 原谱条目 | 版本年份 | 检索名 |
|---|---|---|
| [The Entertainer](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=263) | 1902 | 演艺人 |
| [Maple Leaf Rag](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=23) | 1899 | 枫叶拉格 |
| [Solace](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=482) | 1909 | 慰藉 |
| [Pineapple Rag](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=1899) | 1908 | 菠萝拉格 |
| [Peacherine Rag](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=335) | 1901 | 桃子拉格 |
| [Search-Light Rag](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=275) | 1907 | 探照灯拉格 |
| [Sugar Cane](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=467) | 1908 | 甘蔗 |
| [A Breeze From Alabama](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=485) | 1902 | 阿拉巴马的微风 |
| [Sun Flower Slow Drag](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=465) | 1901 | 向日葵慢舞 |

### 目录核对与复测

TSV 各列依次为 Mutopia 编号、显示名、作曲家、作品号或版次、版本年份上界、官方相对路径、SHA-256、原名与别名、原始版本说明。年份上界用于校验，19 世纪记作 1900，具体版本以最后一列为准。可在 `https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=<编号>` 查看对应条目。在线文件变更需重新核对来源与版本。

在 Ivory 目录运行 `./script/build_and_run.sh --scores` 做离线测试，`./script/build_and_run.sh --editions` 另查实时目录，逐份校验公版 MIDI、双手分配和禁用下载回调后的读取。全部验证谱写进隔离测试区。复测使用同一 IVORY_TASK 可复用已通过校验的副本，完整冷启动测试使用新的任务编号。结束运行 `./script/build_and_run.sh --clean` 清理对应任务区。

本轮用同一版 Yamaha C5 音源和事件调度器渲染 168 份索引谱及实时检索的 1 份谱。各从首次触键开始渲染 1.5 秒，采样率 44.1 kHz。169 份的两声道均有有效输出。此项在内存中运行，只核对开头的信号，未评估整曲听感和系统扬声器。

下载《坦诉》后可运行 `./script/build_and_run.sh --edition-preview 202`。它从个人曲库只读加载这份已核对的谱，使用默认双手编排、指法、踏板和采样调度器，在隔离区生成 `work/mutopia-202.wav`。试听测试需要另行安装采样库。音色取自 Alexander Holm 的 [Salamander Grand Piano V3](https://sfzinstruments.github.io/pianos/salamander/)，Ivory 已处理录音头尾和力度映射，使用 [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) 许可。
